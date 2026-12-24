
import { NextResponse } from "next/server";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const preferredRegion = "iad1";
export const maxDuration = 30;

// ==========================================
// CONFIGURACION
// ==========================================

const CASH_URL =
  "https://www.cash.com.ar/api/v1/partners/eaya/lead";

const CAMPOS_CASH = [
  "affiliate_user_id",
  "identity_code",
  "gender",
  "first_name",
  "last_name",
  "email",
  "telephone",
  "birthday",
  "second_last_name",
  "province",
  "city",
  "employment_type",
  "bank_code",
] as const;

// ==========================================
// RESPUESTA EAYA
// ==========================================

function responder(data: object, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: {
      "Cache-Control": "no-store",
    },
  });
}

// ==========================================
// DIAGNOSTICO SEGURO DE RESPUESTA CASH
// ==========================================

function analizarRespuesta(
  contenido: string,
  contentType: string
) {
  let jsonValido = false;
  let datos: unknown = null;

  try {
    datos = JSON.parse(contenido);
    jsonValido = true;
  } catch {
    // El proveedor puede devolver texto o HTML.
  }

  const camposDetectados = CAMPOS_CASH.filter(
    (campo) =>
      new RegExp(`\\b${campo}\\b`, "i").test(contenido)
  );

  const indicaCampoObligatorio =
    /required|obligatorio|requerido|missing|faltante|falta/i
      .test(contenido);

  const indicaValidacion =
    /validation|validaci[oó]n|invalid|inv[aá]lido/i
      .test(contenido);

  const clavesPermitidas = [
    "status",
    "code",
    "error",
    "error_code",
    "message",
    "errors",
    "detail",
    "details",
    "success",
    "data",
  ];

  const clavesDetectadas =
    datos &&
    typeof datos === "object" &&
    !Array.isArray(datos)
      ? Object.keys(datos).filter((clave) =>
          clavesPermitidas.includes(clave)
        )
      : [];

  const codigosPermitidos = [
    "validation_error",
    "invalid_request",
    "bad_request",
    "missing_fields",
    "required_fields",
    "unauthorized",
    "forbidden",
    "invalid_api_key",
    "rate_limit_exceeded",
    "ok",
    "ko",
  ];

  const codigosDetectados =
    codigosPermitidos.filter((codigo) =>
      new RegExp(`\\b${codigo}\\b`, "i")
        .test(contenido)
    );

  return {
    content_type: contentType,
    json_valido: jsonValido,
    claves_detectadas: clavesDetectadas,
    codigos_detectados: codigosDetectados,
    campos_detectados: camposDetectados,
    indica_campos_obligatorios:
      indicaCampoObligatorio,
    indica_error_validacion:
      indicaValidacion,
  };
}

// ==========================================
// ENDPOINT DE PRUEBA
// ==========================================

export async function POST(req: Request) {

  // 1. VALIDAR AMBIENTE TEST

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

  // 2. VALIDAR ADMINISTRADOR ACTIVO

  const auth = await requireActiveAdmin(req);

  if (!auth.ok) {
    return responder(
      { error: auth.error },
      auth.status
    );
  }

  // 3. VALIDAR CONFIGURACION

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

  // 4. EJECUTAR PRUEBA DE CONECTIVIDAD

  const inicio = Date.now();

  try {
    const response = await fetch(CASH_URL, {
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
    });

    // 5. ANALIZAR RESPUESTA

    const contentType =
      response.headers.get("content-type") ?? "desconocido";

    // Limitar el volumen de respuesta procesado.
    const reader = response.body?.getReader();
    const decoder = new TextDecoder();

    let contenido = "";
    let bytesLeidos = 0;
    let respuestaTruncada = false;

    const MAX_BYTES = 16384;

    if (reader) {
      try {
        while (true) {
          const { done, value } = await reader.read();

          if (done) break;

          const disponibles = MAX_BYTES - bytesLeidos;

          if (value.byteLength > disponibles) {
            contenido += decoder.decode(
              value.subarray(0, disponibles),
              { stream: true }
            );

            bytesLeidos += disponibles;
            respuestaTruncada = true;

            await reader.cancel();
            break;
          }

          bytesLeidos += value.byteLength;

          contenido += decoder.decode(value, {
            stream: true,
          });
        }

        contenido += decoder.decode();

      } finally {
        reader.releaseLock();
      }
    }

    const diagnostico = analizarRespuesta(
      contenido,
      contentType
    );

    const requestId =
      response.headers.get("x-request-id");

    const requestIdSeguro =
      requestId &&
      /^[a-zA-Z0-9._-]{1,100}$/.test(requestId) &&
      !requestId.includes(apiKey)
        ? requestId
        : null;

    // 6. DEVOLVER RESULTADO TECNICO

    return responder({
      prueba: "CASH - Diagnostico de respuesta",
      ambiente_crm: "test",
      ambiente_cash: "produccion",
      http_status_cash: response.status,
      duracion_ms: Date.now() - inicio,
      region: process.env.VERCEL_REGION ?? "desconocida",
      request_id: requestIdSeguro,
      respuesta_truncada: respuestaTruncada,
      diagnostico_cash: diagnostico,
      requiere_revision_respuesta: true,
      datos_personales_enviados: false,
    });

  } catch (error) {
    return responder(
      {
        prueba: "CASH - Diagnostico de respuesta",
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
