import { NextRequest, NextResponse } from "next/server";
import { requireActiveUser } from "@/lib/auth/requireActiveUser";
import { supabaseAdmin } from "@/lib/supabaseAdmin";
import {
  configurarVU, errorRPC, esUUID, fallo, generarEnVU, HEADERS, leerVU, validarConsulta,
} from "@/lib/vu/backend";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
const ROLES = ["admin", "supervisor", "vendedor"];

async function entregar(usuarioId: string, operacionId: string, existente: boolean) {
  // Revalidar el perfil y alcance al momento de devolver un enlace.
  const actual = await leerVU(usuarioId, operacionId);
  if (actual.error) return errorRPC(actual.error, "entregar");
  if (!validarConsulta(actual.data) || !actual.data.existe || !actual.data.verificacion) {
    return fallo("No se pudo confirmar la verificación registrada. Consultá su estado.", 500);
  }
  // El gerente puede leer el estado, pero la RPC nunca le devuelve el enlace.
  if (!actual.data.verificacion.link_url) return fallo("No tenés permiso para utilizar este enlace.", 403);
  return NextResponse.json(
    { existente, verificacion: actual.data.verificacion },
    { status: existente ? 200 : 201, headers: HEADERS }
  );
}

async function bloquear(usuarioId: string, operacionId: string, intentoId: string) {
  try {
    const { error } = await supabaseAdmin.rpc("vu_marcar_revision", {
      p_usuario_id: usuarioId,
      p_operacion_id: operacionId,
      p_intento_id: intentoId,
    });
    if (error) console.error("VU revision RPC:", error.code);
  } catch {
    // Si PostgreSQL no está disponible la reserva 'generando' sigue bloqueando.
    console.error("VU revision: no se pudo confirmar");
  }
}

export async function POST(req: NextRequest) {
  try {
    const auth = await requireActiveUser(req, ROLES);
    if (!auth.ok) return fallo(auth.error ?? "No autorizado", auth.status ?? 403);
    if (!auth.userId || !auth.profile) return fallo("No se pudo identificar al usuario.", 500);
    const usuarioId = auth.userId;
    let body: unknown;
    try { body = await req.json(); } catch { return fallo("Solicitud JSON inválida.", 400); }
    const operacionId = (body as { leadProductoId?: unknown } | null)?.leadProductoId;
    if (!esUUID(operacionId)) return fallo("leadProductoId inválido.", 400);

    // Validar configuración antes de reservar para no bloquear por un error local conocido.
    let config: ReturnType<typeof configurarVU>;
    try { config = configurarVU(); } catch { return fallo("Configuración VU incompleta o inválida.", 500); }

    const reserva = await supabaseAdmin.rpc("vu_reservar_generacion", {
      p_usuario_id: usuarioId,
      p_operacion_id: operacionId,
    });
    if (reserva.error) return errorRPC(reserva.error, "reservar");
    const resultado = reserva.data as { resultado?: unknown; intento_id?: unknown } | null;
    if (resultado?.resultado === "existente") return await entregar(usuarioId, operacionId, true);
    if (resultado?.resultado === "bloqueada") {
      return fallo("Ya existe una generación en curso o pendiente de revisión. No se generará otro enlace.", 409);
    }
    if (resultado?.resultado !== "reservada" || !esUUID(resultado.intento_id)) {
      // No llamar a VU ante una reserva sin confirmación inequívoca.
      return fallo("No se pudo confirmar la reserva de generación.", 500);
    }
    const intentoId = resultado.intento_id;

    try {
      const link = await generarEnVU(config, operacionId);
      const confirmada = await supabaseAdmin.rpc("vu_confirmar_generacion", {
        p_usuario_id: usuarioId,
        p_operacion_id: operacionId,
        p_intento_id: intentoId,
        p_verification_id: link.verificationId,
        p_link_id: link.linkId,
        p_link_url: link.linkUrl,
      });
      if (confirmada.error || confirmada.data?.ok !== true) {
        console.error("VU confirmar RPC:", confirmada.error?.code ?? "sin_confirmacion");
        throw new Error("VU_CONFIRMACION");
      }
    } catch {
      // No reintentar /links. Si la respuesta fue incierta, conservar el bloqueo.
      await bloquear(usuarioId, operacionId, intentoId);
      return fallo("No se pudo confirmar la generación en VU. Consultá el estado; si no aparece el enlace, requiere revisión. No se generará otro enlace automáticamente.", 502);
    }
    // No marcar revisión si la transacción ya terminó y solo falla la lectura.
    return await entregar(usuarioId, operacionId, false);
  } catch {
    console.error("VU POST: error interno");
    return fallo("Error interno al procesar la solicitud.", 500);
  }
}
