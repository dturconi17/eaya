import { NextRequest } from "next/server";
import { requireActiveUser } from "@/lib/auth/requireActiveUser";
import { supabaseAdmin } from "@/lib/supabaseAdmin";
import {
  configurarVU, consultarEnVU, errorRPC, esUUID, fallo, leerVU, respuestaEstado, validarConsulta,
} from "@/lib/vu/backend";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
const ROLES = ["admin", "gerente", "supervisor", "vendedor"];

export async function GET(req: NextRequest) {
  try {
    const auth = await requireActiveUser(req, ROLES);
    if (!auth.ok) return fallo(auth.error ?? "No autorizado", auth.status ?? 403);
    if (!auth.userId || !auth.profile) return fallo("No se pudo identificar al usuario.", 500);
    const usuarioId = auth.userId;
    const operacionId = req.nextUrl.searchParams.get("leadProductoId");
    if (!esUUID(operacionId)) return fallo("leadProductoId inválido.", 400);

    const actual = await leerVU(usuarioId, operacionId);
    if (actual.error) return errorRPC(actual.error, "consultar");
    if (!validarConsulta(actual.data)) return fallo("No se pudo consultar la verificación.", 500);

    // El gerente solo recibe estado registrado. Tampoco se consulta al proveedor
    // para operaciones finalizadas, canceladas o verificaciones ya exitosas.
    if (!actual.data.puede_actualizar || !actual.data.verificacion) {
      return respuestaEstado(actual.data);
    }
    const verificacion = actual.data.verificacion;
    if (!esUUID(verificacion.verification_id)) {
      return fallo("No se pudo identificar la verificación.", 500);
    }
    let config: ReturnType<typeof configurarVU>;
    try { config = configurarVU(); } catch { return fallo("Configuración VU incompleta o inválida.", 500); }

    let estado: Awaited<ReturnType<typeof consultarEnVU>>;
    try {
      estado = await consultarEnVU(config, verificacion.verification_id);
    } catch {
      return fallo("VU no pudo confirmar el estado de la verificación. Intentá nuevamente.", 502);
    }

    // El SQL obtiene el estado actual bajo bloqueo antes de aplicar la respuesta.
    // Nunca se persiste un estado ni ID recibido del navegador.
    const guardada = await supabaseAdmin.rpc("vu_actualizar_estado", {
      p_usuario_id: usuarioId,
      p_operacion_id: operacionId,
      p_verificacion_id: verificacion.id,
      p_estado: estado.estado,
      p_paso: estado.paso,
    });
    if (guardada.error) return errorRPC(guardada.error, "actualizar");
    if (!validarConsulta(guardada.data)) {
      return fallo("VU respondió, pero no se pudo confirmar el estado registrado.", 500);
    }
    return respuestaEstado(guardada.data);
  } catch {
    console.error("VU GET: error interno");
    return fallo("No se pudo consultar el estado de la verificación.", 500);
  }
}
