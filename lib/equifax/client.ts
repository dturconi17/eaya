
import "server-only";

import {
    getEquifaxAccessToken,
    invalidateEquifaxToken,
} from "./auth";

import type {
    EquifaxEnvironment,
    EquifaxExecutionRequest,
    EquifaxExecutionResponse,
    EquifaxExecutionResult,
} from "./types";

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

function getRequiredEnv(name: string): string {
    const value = process.env[name]?.trim();

    if (!value) {
        throw new Error(
            `Variable de entorno Equifax faltante: ${name}`
        );
    }

    return value;
}

export function getEquifaxEnvironment(): EquifaxEnvironment {
    const ambiente = getRequiredEnv("EQUIFAX_ENVIRONMENT");

    if (
        ambiente !== "sandbox" &&
        ambiente !== "test" &&
        ambiente !== "live"
    ) {
        throw new Error("Ambiente Equifax inválido");
    }

    return ambiente;
}

export function buildEquifaxRequest(
    entityKey: string
): EquifaxExecutionRequest {
    if (!entityKey.trim()) {
        throw new Error("Identificador Equifax obligatorio");
    }

    return {
        applicants: {
            primaryConsumer: {
                personalInformation: {
                    entityKey: entityKey.trim(),
                },
            },
        },
        productData: {
            productName: getRequiredEnv(
                "EQUIFAX_PRODUCT_NAME"
            ),
            productOrch: getRequiredEnv(
                "EQUIFAX_PRODUCT_ORCH"
            ),
            configuration: getRequiredEnv(
                "EQUIFAX_CONFIGURATION"
            ),
            customer: getRequiredEnv(
                "EQUIFAX_CUSTOMER"
            ),
            model: getRequiredEnv(
                "EQUIFAX_MODEL"
            ),
        },
    };
}

export async function executeEquifaxTransaction(
    entityKey: string
): Promise<EquifaxExecutionResult> {
    if (process.env.EQUIFAX_ENABLED !== "true") {
        throw new Error(
            "La integración Equifax está deshabilitada"
        );
    }

    const ambiente = getEquifaxEnvironment();
    const baseUrl = getRequiredEnv("EQUIFAX_BASE_URL");

    // Primera etapa: únicamente Sandbox.
    if (
        ambiente !== "sandbox" ||
        baseUrl.replace(/\/+$/, "") !==
            "https://api.sandbox.latam.equifax.com"
    ) {
        throw new Error(
            "Ambiente Equifax todavía no habilitado"
        );
    }

    // Solo identificadores sintéticos de prueba.
    if (!["987654321", "123456789"].includes(entityKey)) {
        throw new Error(
            "Identificador no habilitado para Sandbox"
        );
    }

    const payload = buildEquifaxRequest(entityKey);
    const token = await getEquifaxAccessToken();

    const url =
        `${baseUrl.replace(/\/+$/, "")}` +
        "/business/interconnect/v1/" +
        "decision-orchestrations/execute";

    const inicio = Date.now();

    let response: Response;

    try {
        response = await fetch(url, {
            method: "POST",
            headers: {
                Authorization: `Bearer ${token}`,
                "Content-Type": "application/json",
                Accept: "application/json",
            },
            body: JSON.stringify(payload),
            cache: "no-store",
            redirect: "error",
            signal: AbortSignal.timeout(30000),
        });
    } catch {
        throw new EquifaxApiError(
            "No se pudo confirmar la ejecución en Equifax",
            "NETWORK_OR_TIMEOUT",
            null,
            Date.now() - inicio,
            true
        );
    }

    if (response.status === 401) {
        invalidateEquifaxToken();
    }

    if (!response.ok) {
        throw new EquifaxApiError(
            `Equifax devolvió HTTP ${response.status}`,
            `HTTP_${response.status}`,
            response.status,
            Date.now() - inicio,
            true
        );
    }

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

    return {
        ambiente,
        httpStatus: response.status,
        duracionMs: Date.now() - inicio,
        respuesta: data,
    };
}
