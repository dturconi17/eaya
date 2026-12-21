import "server-only";

import { supabaseAdmin } from "@/lib/supabaseAdmin";

import { getEquifaxAccessToken } from "./auth";

import {
    executeEquifaxTransaction,
    buildEquifaxRequest,
    getEquifaxEnvironment,
    EquifaxApiError,
} from "./client";

interface ConsultarRiesgoParams {
    usuarioId: string;
    leadProductoId: string;
}

interface ReservaEquifax {
    resultado: "reservado" | "existente" | "bloqueado";
    verificacion_id: string;
    intento_id?: string;
    lead_producto_id?: string;
    cliente_id?: string;
    producto_id?: string;
    estado: string;
    ambiente: string;
}

interface FinalizarConsultaParams {
    intentoId: string;
    estado: "completado" | "error" | "requiere_revision";
    transactionId?: string;
    originalTransactionId?: string;
    httpStatus?: number | null;
    duracionMs?: number;
    codigoError?: string;
    decisionCrediticia?: string;
    scoreCrediticio?: number;
}

export class EquifaxServiceError extends Error {
    constructor(
        message: string,
        public readonly codigo: string,
        public readonly httpStatus: number
    ) {
        super(message);
        this.name = "EquifaxServiceError";
    }
}

const UUID =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function finalizarConsulta(
    params: FinalizarConsultaParams
) {
    const { data, error } = await supabaseAdmin.rpc(
        "equifax_finalizar_consulta",
        {
            p_intento_id: params.intentoId,
            p_estado: params.estado,
            p_transaction_id:
                params.transactionId ?? null,
            p_original_transaction_id:
                params.originalTransactionId ?? null,
            p_http_status:
                params.httpStatus ?? null,
            p_duracion_ms:
                params.duracionMs ?? null,
            p_codigo_error:
                params.codigoError ?? null,
            p_decision_crediticia:
                params.decisionCrediticia ?? null,
            p_score_crediticio:
                params.scoreCrediticio ?? null,
        }
    );

    if (
        error ||
        !data ||
        !["finalizado", "ya_finalizado"].includes(
            data.resultado
        ) ||
        data.estado !== params.estado ||
        data.intento_id !== params.intentoId
    ) {
        console.error(
            "Equifax: error de persistencia",
            error?.code ?? "INVALID_FINALIZATION",
            params.intentoId
        );

        throw new EquifaxServiceError(
            "No se pudo confirmar el registro del resultado. No repetir la consulta.",
            "PERSISTENCE_ERROR",
            500
        );
    }

    return data;
}

export async function consultarRiesgoCrediticio(
    params: ConsultarRiesgoParams
) {
    const { usuarioId, leadProductoId } = params;

    // 1. Interruptor general.

    if (process.env.EQUIFAX_ENABLED !== "true") {
        throw new EquifaxServiceError(
            "La integración Equifax está deshabilitada",
            "DISABLED",
            503
        );
    }

    // 2. Validar identificadores internos.

    if (
        !UUID.test(usuarioId) ||
        !UUID.test(leadProductoId)
    ) {
        throw new EquifaxServiceError(
            "Identificadores inválidos",
            "INVALID_IDS",
            400
        );
    }

    // 3. Validar ambiente y URL.

    const ambiente = getEquifaxEnvironment();

    const baseUrl = process.env.EQUIFAX_BASE_URL
        ?.trim()
        .replace(/\/+$/, "");

    if (
        ambiente !== "sandbox" ||
        baseUrl !==
        "https://api.sandbox.latam.equifax.com"
    ) {
        throw new EquifaxServiceError(
            "Ambiente Equifax no habilitado",
            "ENVIRONMENT_NOT_ALLOWED",
            503
        );
    }

    // 4. Restringir Sandbox a una operación ficticia.

    const sandboxOperationId =
        process.env.EQUIFAX_SANDBOX_OPERATION_ID;

    const sandboxClientId =
        process.env.EQUIFAX_SANDBOX_CLIENT_ID;

    const entityKey =
        process.env.EQUIFAX_SANDBOX_ENTITY_KEY ?? "";

    if (
        !sandboxOperationId ||
        !sandboxClientId ||
        !UUID.test(sandboxOperationId) ||
        !UUID.test(sandboxClientId) ||
        leadProductoId !== sandboxOperationId ||
        !["987654321", "123456789"].includes(entityKey)
    ) {
        throw new EquifaxServiceError(
            "Operación no habilitada para pruebas Sandbox",
            "SANDBOX_RESTRICTED",
            403
        );
    }

    // 5. Validar usuario activo y rol.
    // Gerente pendiente de autorización específica.

    const { data: perfil, error: perfilError } =
        await supabaseAdmin
            .from("profiles")
            .select("id, role, activo")
            .eq("id", usuarioId)
            .single();

    if (
        perfilError ||
        !perfil ||
        perfil.activo !== true ||
        !["admin", "supervisor", "vendedor"].includes(String(perfil.role).trim().toLowerCase())
    ) {
        throw new EquifaxServiceError(
            "Usuario no autorizado",
            "FORBIDDEN",
            403
        );
    }

    // 6. Validar que la operación pertenezca
    // al cliente ficticio configurado.

    const { data: operacion, error: operacionError } =
        await supabaseAdmin
            .from("lead_producto")
            .select("id, cliente_id, producto_id")
            .eq("id", leadProductoId)
            .single();

    if (
        operacionError ||
        !operacion ||
        operacion.cliente_id !== sandboxClientId
    ) {
        throw new EquifaxServiceError(
            "Operación Sandbox inválida",
            "INVALID_SANDBOX_OPERATION",
            403
        );
    }

    // 7. Reservar la consulta en Supabase.

    const { data, error } = await supabaseAdmin.rpc(
        "equifax_reservar_consulta",
        {
            p_usuario_id: usuarioId,
            p_lead_producto_id: leadProductoId,
            p_ambiente: ambiente,
        }
    );

    if (error || !data) {
        console.error(
            "Equifax: error de reserva",
            error?.code
        );

        throw new EquifaxServiceError(
            "No se pudo reservar la consulta crediticia",
            "RESERVATION_ERROR",
            error?.code === "42501" ? 403 : 409
        );
    }

    const reserva = data as ReservaEquifax;

    // 8. Recuperar consulta existente.

    if (reserva.resultado === "existente") {
        return {
            success: true,
            existente: true,
            verificacionId: reserva.verificacion_id,
            estado: reserva.estado,
            ambiente,
        };
    }

    // 9. Impedir consultas duplicadas.

    if (reserva.resultado === "bloqueado") {
        throw new EquifaxServiceError(
            "Existe una consulta en curso o pendiente de revisión",
            "CONSULTATION_BLOCKED",
            409
        );
    }

    if (
        reserva.resultado !== "reservado" ||
        !reserva.intento_id ||
        !UUID.test(reserva.intento_id) ||
        reserva.ambiente !== ambiente ||
        reserva.cliente_id !== sandboxClientId ||
        reserva.lead_producto_id !== leadProductoId ||
        reserva.producto_id !== operacion.producto_id
    ) {
        throw new EquifaxServiceError(
            "Reserva Equifax inválida. Requiere revisión.",
            "INVALID_RESERVATION",
            500
        );
    }

    const intentoId = reserva.intento_id;

    // 10. Validar configuración antes de consultar.

    try {
        buildEquifaxRequest(entityKey);
    } catch {
        await finalizarConsulta({
            intentoId,
            estado: "error",
            codigoError: "CONFIG_ERROR",
        });

        throw new EquifaxServiceError(
            "Configuración Equifax incompleta",
            "CONFIG_ERROR",
            503
        );
    }

    // 11. Autenticación OAuth.
    // Todavía no se ejecutó la consulta crediticia.

    try {
        await getEquifaxAccessToken();
    } catch {
        await finalizarConsulta({
            intentoId,
            estado: "error",
            codigoError: "OAUTH_ERROR",
        });

        throw new EquifaxServiceError(
            "No se pudo autenticar con Equifax",
            "OAUTH_ERROR",
            502
        );
    }

    // 12. Ejecutar la consulta crediticia.

    let resultado: Awaited<
        ReturnType<typeof executeEquifaxTransaction>
    >;

    try {
        resultado = await executeEquifaxTransaction(
            entityKey
        );
    } catch (error) {
        const errorApi =
            error instanceof EquifaxApiError
                ? error
                : null;

        // Tratamiento conservador:
        // no sabemos si Equifax procesó la solicitud.

        await finalizarConsulta({
            intentoId,
            estado: "requiere_revision",
            httpStatus: errorApi?.httpStatus,
            duracionMs: errorApi?.duracionMs,
            codigoError:
                errorApi?.codigo ??
                "EXECUTION_UNCERTAIN",
        });

        throw new EquifaxServiceError(
            "No se pudo confirmar la ejecución. Requiere revisión.",
            "REQUIRES_REVIEW",
            502
        );
    }

    // 13. Validar estado técnico de Equifax.

    const respuesta = resultado.respuesta;

    if (respuesta.status !== "completed") {
        await finalizarConsulta({
            intentoId,
            estado: "requiere_revision",
            transactionId: respuesta.transactionId,
            originalTransactionId:
                typeof respuesta.originalTransactionId ===
                    "string"
                    ? respuesta.originalTransactionId
                    : undefined,
            httpStatus: resultado.httpStatus,
            duracionMs: resultado.duracionMs,
            codigoError: "UNCONFIRMED_PROVIDER_STATUS",
        });

        throw new EquifaxServiceError(
            "Equifax devolvió un estado no confirmado",
            "UNCONFIRMED_PROVIDER_STATUS",
            502
        );
    }


    // 14. Validar resultado crediticio Sandbox.

    const decision = respuesta.rulesEditor?.decision;
    const score = respuesta.rulesEditor?.score;

    if (
        typeof decision !== "string" ||
        !decision.trim() ||
        decision.length > 200 ||
        typeof score !== "number" ||
        !Number.isFinite(score)
    ) {
        await finalizarConsulta({
            intentoId,
            estado: "requiere_revision",
            transactionId: respuesta.transactionId,
            originalTransactionId:
                typeof respuesta.originalTransactionId === "string"
                    ? respuesta.originalTransactionId
                    : undefined,
            httpStatus: resultado.httpStatus,
            duracionMs: resultado.duracionMs,
            codigoError: "INVALID_CREDIT_RESULT",
        });

        throw new EquifaxServiceError(
            "Resultado crediticio incompleto. Requiere revisión.",
            "INVALID_CREDIT_RESULT",
            502
        );
    }

    await finalizarConsulta({
        intentoId,
        estado: "completado",
        transactionId: respuesta.transactionId,
        originalTransactionId:
            typeof respuesta.originalTransactionId === "string"
                ? respuesta.originalTransactionId
                : undefined,
        httpStatus: resultado.httpStatus,
        duracionMs: resultado.duracionMs,
        decisionCrediticia: decision.trim(),
        scoreCrediticio: score,
    });

    // 15. Devolver únicamente información técnica.

    return {
        success: true,
        existente: false,
        verificacionId: reserva.verificacion_id,
        intentoId,
        estado: "completado",
        ambiente,
    };
}
