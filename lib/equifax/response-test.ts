
import "server-only";

import type {
    EquifaxTestNormalizedResponse,
    EquifaxTestResponseInvalid,
    EquifaxTestResponseErrorCode,
} from "./types";

// ======================================================
// EAYA - Equifax TEST / UAT
// Adaptador de respuesta
// EQ-04.5.3
//
// Basado en el ejemplo del manual del proveedor.
// Pendiente de validacion con una respuesta UAT real.
//
// No ejecuta solicitudes HTTP.
// No consulta Supabase.
// No habilita operaciones comerciales.
// ======================================================

const MAX_TRANSACTION_ID_LENGTH = 200;

const MAX_DECISION_LENGTH = 200;

// ======================================================
// 1. Validacion de objetos
// ======================================================

function isRecord(
    value: unknown
): value is Record<string, unknown> {

    return (
        typeof value === "object" &&
        value !== null &&
        !Array.isArray(value)
    );
}

// ======================================================
// 2. Validacion de identificadores de transaccion
// ======================================================

function normalizeTransactionId(
    value: unknown
): string | undefined {

    if (typeof value !== "string") {
        return undefined;
    }

    const normalized = value.trim();

    if (
        !normalized ||
        normalized.length > MAX_TRANSACTION_ID_LENGTH ||
        !/^[A-Za-z0-9_-]+$/.test(normalized)
    ) {
        return undefined;
    }

    return normalized;
}

// ======================================================
// 3. Respuesta que requiere revision
// ======================================================

function requiresReview(
    codigoError: EquifaxTestResponseErrorCode,
    transactionId?: string,
    originalTransactionId?: string
): EquifaxTestResponseInvalid {

    return {

        valido: false,

        ambiente: "test",

        estado: "requiere_revision",

        codigoError,

        ...(transactionId !== undefined
            ? { transactionId }
            : {}),

        ...(originalTransactionId !== undefined
            ? { originalTransactionId }
            : {}),
    };
}

// ======================================================
// 4. Normalizacion de respuesta TEST
// ======================================================

export function normalizeEquifaxTestResponse(
    response: unknown
): EquifaxTestNormalizedResponse {

    // 4.1. Validar estructura principal.

    if (!isRecord(response)) {

        return requiresReview(
            "INVALID_RESPONSE"
        );
    }

    // 4.2. Validar identificador de transaccion.

    const transactionId =
        normalizeTransactionId(
            response.transactionId
        );

    if (!transactionId) {

        return requiresReview(
            "INVALID_TRANSACTION_ID"
        );
    }

    // 4.3. Validar transaccion original, si existe.

    let originalTransactionId:
        string | undefined;

    if (
        response.originalTransactionId !== undefined
    ) {

        originalTransactionId =
            normalizeTransactionId(
                response.originalTransactionId
            );

        if (!originalTransactionId) {

            return requiresReview(
                "INVALID_ORIGINAL_TRANSACTION_ID",
                transactionId
            );
        }
    }

    // 4.4. Confirmar estado tecnico del proveedor.

    if (response.status !== "completed") {

        return requiresReview(
            "UNCONFIRMED_PROVIDER_STATUS",
            transactionId,
            originalTransactionId
        );
    }

    // 4.5. Validar estructura InterConnect.

    const interconnectResponse =
        response.interconnectResponse;

    if (!isRecord(interconnectResponse)) {

        return requiresReview(
            "INVALID_RESPONSE",
            transactionId,
            originalTransactionId
        );
    }

    const applicants =
        interconnectResponse.applicants;

    if (!isRecord(applicants)) {

        return requiresReview(
            "INVALID_RESPONSE",
            transactionId,
            originalTransactionId
        );
    }

    const primaryConsumer =
        applicants.primaryConsumer;

    if (!isRecord(primaryConsumer)) {

        return requiresReview(
            "INVALID_RESPONSE",
            transactionId,
            originalTransactionId
        );
    }

    // 4.6. Validar variables crediticias.

    const variablesDeSalida =
        primaryConsumer.variablesDeSalida;

    const decision =
        primaryConsumer.decision;

    if (
        !isRecord(variablesDeSalida) ||
        !isRecord(decision)
    ) {

        return requiresReview(
            "INVALID_CREDIT_RESULT",
            transactionId,
            originalTransactionId
        );
    }

    const score =
        variablesDeSalida.score_veraz;

    const categoria =
        decision.categoria;

    // 4.7. Validar score.

    if (
        typeof score !== "number" ||
        !Number.isFinite(score)
    ) {

        return requiresReview(
            "INVALID_CREDIT_RESULT",
            transactionId,
            originalTransactionId
        );
    }

    // 4.8. Validar decision.

    if (
        typeof categoria !== "string" ||
        !categoria.trim() ||
        categoria.length > MAX_DECISION_LENGTH ||
        /[\u0000-\u001F\u007F]/.test(categoria)
    ) {

        return requiresReview(
            "INVALID_CREDIT_RESULT",
            transactionId,
            originalTransactionId
        );
    }

    // 4.9. Devolver exclusivamente los campos
    // necesarios para la integracion.

    return {

        valido: true,

        ambiente: "test",

        estadoProveedor: "completed",

        transactionId,

        ...(originalTransactionId !== undefined
            ? { originalTransactionId }
            : {}),

        decisionCrediticia: categoria.trim(),

        scoreCrediticio: score,
    };
}
