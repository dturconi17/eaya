
import "server-only";

import {
    getEquifaxTestCommercialConfig,
    getEquifaxOAuthConfig,
    getEquifaxTestAllowedDocuments,
} from "./config";

import {
    buildEquifaxTestRequest,
} from "./request-test";

import {
    normalizeEquifaxTestResponse,
} from "./response-test";

import type {
    EquifaxTestExecutionErrorCode,
    EquifaxTestExecutionResult,
} from "./types";

// ======================================================
// EAYA - Equifax TEST / UAT
// Cliente de integracion simulada
// EQ-04.6
//
// No utiliza fetch directamente.
// No importa el cliente OAuth real.
// No accede a Supabase.
// No habilita contrataciones.
// ======================================================

const EXECUTION_TIMEOUT_MS = 30000;

// ======================================================
// 1. Dependencias del circuito simulado
// ======================================================

export interface EquifaxTestSimulationDependencies {

    getAccessToken: () => Promise<string>;

    invalidateToken: () => void;

    transport: (
        url: string,
        options: RequestInit
    ) => Promise<Response>;
}

// ======================================================
// 2. Error controlado de ejecucion
// ======================================================

export class EquifaxTestApiError extends Error {

    constructor(
        message: string,

        public readonly codigo:
            EquifaxTestExecutionErrorCode,

        public readonly httpStatus:
            number | null,

        public readonly duracionMs:
            number,

        public readonly requiereRevision:
            boolean
    ) {

        super(message);

        this.name = "EquifaxTestApiError";
    }
}

// ======================================================
// 3. Captura de configuracion
// ======================================================

function captureConfiguration(
    documento: number
) {

    const commercial =
        getEquifaxTestCommercialConfig();

    const oauth =
        getEquifaxOAuthConfig();

    const allowedDocuments =
        getEquifaxTestAllowedDocuments();

    const payload =
        buildEquifaxTestRequest(documento);

    return {
        commercial,
        oauth,
        allowedDocuments,
        payload,
    };
}

// ======================================================
// 4. Control de cambios de configuracion
// ======================================================

function assertConfigurationUnchanged(
    documento: number,

    initial: ReturnType<
        typeof captureConfiguration
    >,

    duracionMs: number
): void {

    try {

        const current =
            captureConfiguration(documento);

        if (
            JSON.stringify(current) ===
            JSON.stringify(initial)
        ) {
            return;
        }

    } catch {

        // Una configuracion que deja de ser valida
        // tambien se considera un cambio.
    }

    throw new EquifaxTestApiError(
        "La configuracion TEST cambio durante la autenticacion.",
        "CONFIG_CHANGED",
        null,
        duracionMs,
        false
    );
}

// ======================================================
// 5. Validacion del token
// ======================================================

function isValidAccessToken(
    token: unknown
): token is string {

    return (
        typeof token === "string" &&
        token.length > 0 &&
        token.length <= 32768 &&
        /^[A-Za-z0-9._~+/-]+=*$/.test(token)
    );
}

// ======================================================
// 6. Ejecucion exclusivamente simulada
// ======================================================

export async function simulateEquifaxTestTransaction(

    documento: number,

    dependencies:
        EquifaxTestSimulationDependencies

): Promise<EquifaxTestExecutionResult> {

    // 6.1. Validar configuracion y documento
    // antes de invocar cualquier dependencia.

    const initial =
        captureConfiguration(documento);

    const startedAt = Date.now();

    const elapsed = () =>
        Math.max(0, Date.now() - startedAt);

    // 6.2. Obtener token desde la dependencia
    // proporcionada por el entorno de pruebas.

    let token: string;

    try {

        token =
            await dependencies.getAccessToken();

    } catch {

        throw new EquifaxTestApiError(
            "No se pudo obtener el token Equifax TEST.",
            "OAUTH_ERROR",
            null,
            elapsed(),
            false
        );
    }

    // 6.3. Validar token.

    if (!isValidAccessToken(token)) {

        throw new EquifaxTestApiError(
            "Token Equifax TEST invalido.",
            "INVALID_ACCESS_TOKEN",
            null,
            elapsed(),
            false
        );
    }

    // 6.4. Confirmar que la configuracion no cambio.

    assertConfigurationUnchanged(
        documento,
        initial,
        elapsed()
    );

    // 6.5. Ejecutar mediante transporte inyectado.
    // No existe un transporte predeterminado.

    let response: Response;

    try {

        response =
            await dependencies.transport(

                initial.commercial.executionUrl,

                {
                    method: "POST",

                    headers: {

                        Authorization:
                            `Bearer ${token}`,

                        "Content-Type":
                            "application/json",

                        Accept:
                            "application/json",
                    },

                    body: JSON.stringify(
                        initial.payload
                    ),

                    cache: "no-store",

                    redirect: "error",

                    signal: AbortSignal.timeout(
                        EXECUTION_TIMEOUT_MS
                    ),
                }
            );

    } catch {

        throw new EquifaxTestApiError(
            "No se pudo confirmar la ejecucion TEST.",
            "NETWORK_OR_TIMEOUT",
            null,
            elapsed(),
            true
        );
    }

    // 6.6. Invalidar token ante HTTP 401.
    // No realizar un segundo intento.

    if (response.status === 401) {

        dependencies.invalidateToken();
    }

    // 6.7. Validar estado HTTP.

    if (!response.ok) {

        throw new EquifaxTestApiError(
            "Respuesta HTTP TEST no exitosa.",
            "HTTP_ERROR",
            response.status,
            elapsed(),
            true
        );
    }

    // 6.8. Interpretar JSON.

    let rawResponse: unknown;

    try {

        rawResponse = await response.json();

    } catch {

        throw new EquifaxTestApiError(
            "Respuesta JSON TEST invalida.",
            "INVALID_JSON",
            response.status,
            elapsed(),
            true
        );
    }

    // 6.9. Normalizar exclusivamente los datos
    // necesarios para el CRM.

    const normalized =
        normalizeEquifaxTestResponse(
            rawResponse
        );

    // 6.10. Devolver resultado simulado.
    // Nunca autoriza una contratacion.

    return {

        ambiente: "test",

        simulado: true,

        habilitaContratacion: false,

        httpStatus: response.status,

        duracionMs: elapsed(),

        respuesta: normalized,
    };
}
