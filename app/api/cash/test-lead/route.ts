
import { NextResponse } from "next/server";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const preferredRegion = "iad1";
export const maxDuration = 30;

const CASH_URL =
  "https://www.cash.com.ar/api/v1/partners/eaya/lead";

const TEST_SUPABASE_URL =
  "https://qgiqxoevdzbxzhbqnxyx.supabase.co";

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
// DATOS DE PRUEBA
// ==========================================

function obtenerDatosPrueba() {
  const affiliateUserId =
    process.env.CASH_TEST_AFFILIATE_USER_ID?.trim() ?? "";

  const dni =
    process.env.CASH_TEST_DNI?.trim() ?? "";

  const email =
    process.env.CASH_TEST_EMAIL?.trim() ?? "";

  const telefono =
    process.env.CASH_TEST_TELEPHONE?.trim() ?? "";

  const errores: string[] = [];

  const idNumerico = Number(affiliateUserId);

  if (
    !/^[1-9]\d*$/.test(affiliateUserId) ||
    !Number.isSafeInteger(idNumerico) ||
    idNumerico <= 0
  ) {
    errores.push("CASH_TEST_AFFILIATE_USER_ID");
  }

  if (!/^\d{7,8}$/.test(dni)) {
    errores.push("CASH_TEST_DNI");
  }

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    errores.push("CASH_TEST_EMAIL");
  }

  if (!/^[1-9]\d{9}$/.test(telefono)) {
    errores.push("CASH_TEST_TELEPHONE");
  }

  if (errores.length > 0) {
    return {
      ok: false as const,
      errores,
    };
  }

  return {
    ok: true as const,
    payload: {
      affiliate_user_id: idNumerico,
      identity_code: dni,
      gender: "M",
      first_name: "Prueba",
      last_name: "Integracion EAYA",
      email,
      telephone: telefono,
      birthday: "1985-01-01",
    },
  };
}

// ==========================================
// LECTURA LIMITADA DE RESPUESTA
// ==========================================

async function leerRespuesta(response: Response) {
  const reader = response.body?.getReader();

  if (!reader) {
    return {
      contenido: "",
      truncada: false,
    };
  }

  const decoder = new TextDecoder();
  const MAX_BYTES = 16384;

  let contenido = "";
  let bytesLeidos = 0;
  let truncada = false;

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

        truncada = true;

        await reader.cancel();
        break;
      }

      bytesLeidos += value.byteLength;

      contenido += decoder.decode(value, {
        stream: true,
      });
    }

    contenido += decoder.decode();

    return {
      contenido,
      truncada,
    };

  } finally {
    reader.releaseLock();
  }
}

// ==========================================
// ANALIZAR RESPUESTA CASH
// ==========================================

function analizarRespuesta(contenido: string) {
  let datos: unknown;

  try {
    datos = JSON.parse(contenido);
  } catch {
    return {
      json_valido: false,
      status_cash: null,
      claves_detectadas: [],
      campos_detectados: [],
      contiene_link: false,
    };
  }

  if (
    !datos ||
    typeof datos !== "object" ||
    Array.isArray(datos)
  ) {
    return {
      json_valido: true,
      status_cash: null,
      claves_detectadas: [],
      campos_detectados: [],
      contiene_link: false,
    };
  }

  const objeto = datos as Record<string, unknown>;

  const status =
    typeof objeto.status === "string"
      ? objeto.status.trim().toLowerCase()
      : null;

  const statusSeguro =
    status === "ok" || status === "ko"
      ? status
      : null;

  const clavesPermitidas = [
    "status",
    "message",
    "error",
    "errors",
    "code",
    "data",
    "url",
    "link",
    "whatsapp",
    "whatsapp_url",
    "whatsapp_link",
  ];

  const camposPermitidos = [
    "affiliate_user_id",
    "identity_code",
    "gender",
    "first_name",
    "last_name",
    "email",
    "telephone",
    "birthday",
  ];

  return {
    json_valido: true,
    status_cash: statusSeguro,

    claves_detectadas:
      Object.keys(objeto).filter((clave) =>
        clavesPermitidas.includes(clave)
      ),

    campos_detectados:
      camposPermitidos.filter((campo) =>
        new RegExp(`\\b${campo}\\b`, "i")
          .test(contenido)
      ),

    contiene_link:
      /https?:\/\/[^\s"<>]+/i.test(contenido),

    indica_error_validacion:
      /required|obligatorio|invalid|inv[aá]lido|validation|validaci[oó]n/i
        .test(contenido),
  };
}

// ==========================================
// ENDPOINT CP-008
// ==========================================

export async function POST(req: Request) {

  // 1. VALIDAR AMBIENTE

  if (
    process.env.VERCEL_ENV !== "preview" ||
    process.env.NEXT_PUBLIC_SUPABASE_URL !==
      TEST_SUPABASE_URL
  ) {
    return responder(
      { error: "Prueba disponible exclusivamente en TEST." },
      403
    );
  }

  // 2. VALIDAR ADMINISTRADOR

  const auth = await requireActiveAdmin(req);

  if (!auth.ok) {
    return responder(
      { error: auth.error },
      auth.status
    );
  }

  // 3. VALIDAR INTERRUPTORES

  if (
    process.env.CASH_ENABLED !== "false" ||
    process.env.CASH_TEST_ENABLED !== "true" ||
    process.env.CASH_TEST_LEAD_ENABLED !== "true"
  ) {
    return responder(
      { error: "Prueba de derivacion CASH no habilitada." },
      403
    );
  }

  // 4. VALIDAR CREDENCIAL

  const apiKey = process.env.CASH_API_KEY;

  if (!apiKey) {
    return responder(
      { error: "Credencial CASH no configurada." },
      503
    );
  }

  // 5. VALIDAR DATOS DE PRUEBA

  const datosPrueba = obtenerDatosPrueba();

  if (!datosPrueba.ok) {
    return responder(
      {
        error: "Datos de prueba incompletos o invalidos.",
        variables_invalidas: datosPrueba.errores,
      },
      422
    );
  }

  // 6. EJECUTAR SOLICITUD

  const inicio = Date.now();

  try {
    const response = await fetch(CASH_URL, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${apiKey}`,
        "Content-Type": "application/json",
        Accept: "application/json",
      },
      body: JSON.stringify(datosPrueba.payload),
      cache: "no-store",
      redirect: "error",
      signal: AbortSignal.timeout(20000),
    });

    // 7. ANALIZAR RESULTADO

    const lectura = await leerRespuesta(response);

    const diagnostico = analizarRespuesta(
      lectura.contenido
    );

    let resultado = "requiere_revision";

    if (!lectura.truncada) {
      if (
        response.status === 200 &&
        diagnostico.status_cash === "ok"
      ) {
        resultado = "solicitud_aceptada";
      } else if (
        response.status === 200 &&
        diagnostico.status_cash === "ko"
      ) {
        resultado = "solicitud_no_aceptada";
      } else if (response.status === 400) {
        resultado = "error_validacion";
      } else if (response.status === 401) {
        resultado = "error_autenticacion";
      } else if (response.status === 403) {
        resultado = "error_autorizacion";
      } else if (response.status === 429) {
        resultado = "limite_solicitudes";
      } else if (response.status >= 500) {
        resultado = "error_proveedor";
      }
    }

    // 8. DEVOLVER DIAGNOSTICO

    return responder({
      prueba: "CP-008 - Solicitud completa CASH",
      ambiente_crm: "test",
      ambiente_cash: "produccion",
      affiliate_user_id:
        datosPrueba.payload.affiliate_user_id,
      http_status_cash: response.status,
      resultado,
      duracion_ms: Date.now() - inicio,
      region: process.env.VERCEL_REGION ?? "desconocida",
      content_type:
        response.headers.get("content-type"),
      respuesta_truncada: lectura.truncada,
      diagnostico_cash: diagnostico,
      datos_prueba_enviados: true,
      reintentos_automaticos: false,
      escritura_supabase: false,
      venta_registrada_eaya: false,
    });

  } catch (error) {
    return responder(
      {
        prueba: "CP-008 - Solicitud completa CASH",
        resultado: "resultado_incierto",
        error: "No se pudo completar la llamada a CASH.",
        tipo_error:
          error instanceof Error
            ? error.name
            : "UnknownError",
        duracion_ms: Date.now() - inicio,
        reintentar_automaticamente: false,
      },
      502
    );
  }
}
