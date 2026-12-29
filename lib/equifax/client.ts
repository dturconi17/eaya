import "server-only";

import {
    getEquifaxAccessToken,
    invalidateEquifaxToken,
} from "./auth";

import {
    getEquifaxConfig,
    getEquifaxRuntimeEnvironment,
    type EquifaxRuntimeConfig,
} from "./config";

import type {
    EquifaxEnvironment,
    EquifaxExecutionRequest,
    EquifaxExecutionResponse,
    EquifaxExecutionResult,
} from "./types";

// ======================================================
// EAYA - Equifax / Veraz
// Cliente HTTP centralizado
// ======================================================

export class EquifaxApiError extends Error {

    constructor(
        message: string,
        public readonly codigo: string,
        public readonly httpStatus: number | null,
        public readonly duracionMs: number,
        public readonly requiereRevision: boolean
    ) {
        super(message);

        this.name = "EquifaxApiError";
    }
}

// ======================================================
// Compatibilidad con los consumidores existentes
// ======================================================

export function getEquifaxEnvironment():
    EquifaxEnvironment {

    return getEquifaxRuntimeEnvironment();
}

// ======================================================
// Validación del identificador autorizado
// ======================================================

function validateEntityKey(
    entityKey: string,
    config: EquifaxRuntimeConfig
): string {

    if (
        typeof entityKey !== "string" ||
        !entityKey.trim()
    ) {
        throw new Error(
            "Identificador Equifax obligatorio"
        );
    }

    const normalizedEntityKey = entityKey.trim();

    if (
        normalizedEntityKey !==
        config.operation.entityKey
    ) {
        throw new Error(
            "Identificador no autorizado para Equifax"
        );
    }

    return normalizedEntityKey;
}

// ======================================================
// Construcción interna de la solicitud
// ======================================================

function createExecutionRequest(
    entityKey: string,
    config: EquifaxRuntimeConfig
): EquifaxExecutionRequest {

    const authorizedEntityKey =
        validateEntityKey(entityKey, config);

    return {

        applicants: {

            primaryConsumer: {

                personalInformation: {

                    entityKey: authorizedEntityKey,
                },
            },
        },

        productData: {

            productName:
                config.product.productName,

            productOrch:
                config.product.productOrch,

            configuration:
                config.product.configuration,

            customer:
                config.product.customer,

            model:
                config.product.model,
        },
    };
}

// ======================================================
// Construcción pública de la solicitud
// ======================================================

export function buildEquifaxRequest(
    entityKey: string
): EquifaxExecutionRequest {

    const config = getEquifaxConfig();

    return createExecutionRequest(
        entityKey,
        config
    );
}

// ======================================================
// Ejecución de consulta crediticia
// ======================================================

export async function executeEquifaxTransaction(
    entityKey: string
): Promise<EquifaxExecutionResult> {

    // 1. Validar la configuración integral.

    const config = getEquifaxConfig();

    // 2. Construir la solicitud autorizada.

    const payload = createExecutionRequest(
        entityKey,
        config
    );

    // 3. Obtener token OAuth.

    const token = await getEquifaxAccessToken();

    // 4. Confirmar que la configuración no cambió
    // durante la autenticación.

    const currentConfig = getEquifaxConfig();

    if (
        JSON.stringify(currentConfig) !==
        JSON.stringify(config)
    ) {
        throw new Error(
            "La configuración Equifax cambió durante la autenticación"
        );
    }

    // 5. Ejecutar la consulta.

    const inicio = Date.now();

    let response: Response;

    try {

        response = await fetch(
            config.executionUrl,
            {
                method: "POST",

                headers: {
                    Authorization: `Bearer ${token}`,

                    "Content-Type":
                        "application/json",

                    Accept: "application/json",
                },

                body: JSON.stringify(payload),

                cache: "no-store",

                redirect: "error",

                signal: AbortSignal.timeout(30000),
            }
        );

    } catch {

        throw new EquifaxApiError(
            "No se pudo confirmar la ejecución en Equifax",
            "NETWORK_OR_TIMEOUT",
            null,
            Date.now() - inicio,
            true
        );
    }

    // 6. Invalidar token ante rechazo de autenticación.
    // No repetir automáticamente la consulta.

    if (response.status === 401) {

        invalidateEquifaxToken();
    }

    // 7. Validar estado HTTP.

    if (!response.ok) {

        throw new EquifaxApiError(
            `Equifax devolvió HTTP ${response.status}`,
            `HTTP_${response.status}`,
            response.status,
            Date.now() - inicio,
            true
        );
    }

    // 8. Interpretar respuesta JSON.

    let data: EquifaxExecutionResponse;

    try {

        data = await response.json();

    } catch {

        throw new EquifaxApiError(
            "Respuesta Equifax no válida",
            "INVALID_JSON",
            response.status,
            Date.now() - inicio,
            true
        );
    }

    // 9. Validar respuesta técnica.

    if (
        !data ||
        typeof data.transactionId !== "string" ||
        !data.transactionId.trim() ||
        typeof data.status !== "string" ||
        !data.status.trim()
    ) {

        throw new EquifaxApiError(
            "Respuesta Equifax incompleta",
            "INVALID_RESPONSE",
            response.status,
            Date.now() - inicio,
            true
        );
    }

    // 10. Devolver resultado técnico.

    return {

        ambiente: config.environment,

        httpStatus: response.status,

        duracionMs: Date.now() - inicio,

        respuesta: data,
    };
}