
import { NextResponse } from "next/server";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const preferredRegion = "iad1";
export const maxDuration = 30;

function responder(data: object, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: {
      "Cache-Control": "no-store",
    },
  });
}

export async function POST(req: Request) {
  // ==========================================
  // 1. VALIDAR AMBIENTE TEST
  // ==========================================

  if (
    process.env.VERCEL_ENV !== "preview" ||
    process.env.NEXT_PUBLIC_SUPABASE_URL !==
      "https://qgiqxoevdzbxzhbqnxyx.supabase.co"
  ) {
    return responder(
      { error: "Prueba disponible exclusivamente en TEST." },
      403
    );
  }

  // ==========================================
  // 2. VALIDAR ADMINISTRADOR ACTIVO
  // ==========================================

  const auth = await requireActiveAdmin(req);

  if (!auth.ok) {
    return responder(
      { error: auth.error },
      auth.status
    );
  }

  // ==========================================
  // 3. VALIDAR CONFIGURACION
  // ==========================================

  if (
    process.env.CASH_TEST_ENABLED !== "true" ||
    process.env.CASH_ENABLED !== "false"
  ) {
    return responder(
      { error: "Modo de prueba CASH no habilitado." },
      403
    );
  }

  const apiKey = process.env.CASH_API_KEY;

  if (!apiKey) {
    return responder(
      { error: "Credencial CASH no configurada." },
      503
    );
  }

  // ==========================================
  // 4. EJECUTAR PRUEBA DE CONECTIVIDAD
  // ==========================================

  const inicio = Date.now();

  try {
    const response = await fetch(
      "https://www.cash.com.ar/api/v1/partners/eaya/lead",
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${apiKey}`,
          "Content-Type": "application/json",
          Accept: "application/json",
        },
        body: JSON.stringify({}),
        cache: "no-store",
        redirect: "error",
        signal: AbortSignal.timeout(20000),
      }
    );

    // ==========================================
    // 5. DEVOLVER RESULTADO TECNICO
    // ==========================================

    return responder({
      prueba: "CASH - Conectividad y autenticacion",
      ambiente_crm: "test",
      ambiente_cash: "produccion",
      http_status_cash: response.status,
      duracion_ms: Date.now() - inicio,
      region: process.env.VERCEL_REGION ?? "desconocida",
      requiere_revision_respuesta: true,
      datos_personales_enviados: false,
    });

  } catch (error) {
    return responder(
      {
        prueba: "CASH - Conectividad",
        error: "No se pudo completar la llamada a CASH.",
        tipo_error:
          error instanceof Error
            ? error.name
            : "UnknownError",
        duracion_ms: Date.now() - inicio,
      },
      502
    );
  }
}
