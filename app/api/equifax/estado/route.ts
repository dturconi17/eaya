import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@supabase/supabase-js";
import { supabaseAdmin } from "@/lib/supabaseAdmin";
import {
    getEquifaxConfig,
    EquifaxConfigError,
} from "@/lib/equifax/config";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const UUID =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function responder(body: object, status = 200) {
    return NextResponse.json(body, {
        status,
        headers: {
            "Cache-Control": "no-store",
        },
    });
}

function fallo(
    mensaje: string,
    codigo: string,
    status: number
) {
    return responder({
        success: false,
        error: mensaje,
        codigo,
    }, status);
}

export async function GET(req: NextRequest) {
    try {
        // 1. Validar configuración integral.
        // Antes de realizar cualquier consulta a Supabase.

        const config = getEquifaxConfig();

        const ambiente = config.environment;

        // TEST permanece bloqueado hasta completar
        // la habilitación técnica y comercial.

        if (ambiente !== "sandbox") {
            return fallo(
                "Ambiente Equifax no habilitado",
                "ENVIRONMENT_NOT_ALLOWED",
                503
            );
        }

        // 2. Autenticar al usuario.

        const cabecera =
            req.headers.get("authorization") || "";

        const token =
            /^Bearer\s+(\S+)$/i.exec(cabecera)?.[1];

        if (!token) {
            return fallo(
                "Sesión inválida",
                "UNAUTHORIZED",
                401
            );
        }

        const url =
            process.env.NEXT_PUBLIC_SUPABASE_URL;

        const key =
            process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

        if (!url || !key) {
            throw new Error("Configuración incompleta");
        }

        const auth = createClient(url, key, {
            auth: {
                persistSession: false,
                autoRefreshToken: false,
                detectSessionInUrl: false,
            },
        });

        const { data: sesion, error: authError } =
            await auth.auth.getUser(token);

        if (authError || !sesion.user) {
            return fallo(
                "Sesión inválida",
                "UNAUTHORIZED",
                401
            );
        }

        const usuarioId = sesion.user.id;

                // 3. Validar usuario activo y rol autorizado.
        // El gerente tiene acceso exclusivamente de lectura.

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
            !["admin", "supervisor", "vendedor", "gerente"].includes(String(perfil.role).trim().toLowerCase())
        ) {
            return fallo(
                "Usuario no autorizado",
                "FORBIDDEN",
                403
            );
        }

        const soloLectura = String(perfil.role).trim().toLowerCase() === "gerente";

        // 4. Validar operación Sandbox.

        const leadProductoId =
            req.nextUrl.searchParams.get("leadProductoId");

        const sandboxOperationId =
            config.operation.operationId;

        const sandboxClientId =
            config.operation.crmClientId;

        if (
            !leadProductoId ||
            !UUID.test(leadProductoId)
        ) {
            return fallo(
                "Identificador de operación inválido",
                "INVALID_OPERATION_ID",
                400
            );
        }

                if (leadProductoId !== sandboxOperationId) {
            return fallo(
                "Operación no habilitada para Sandbox",
                "SANDBOX_RESTRICTED",
                403
            );
        }

        // 5. Recuperar operación comercial.

        const { data: operacion, error: operacionError } =
            await supabaseAdmin
                .from("lead_producto")
                .select("id, cliente_id, producto_id, estado")
                .eq("id", leadProductoId)
                .single();

        if (
            operacionError ||
            !operacion ||
            operacion.cliente_id !== sandboxClientId
        ) {
            return fallo(
                "Operación Sandbox inválida",
                "INVALID_SANDBOX_OPERATION",
                403
            );
        }

        // 6. Validar permisos comerciales.

        const [permisoCliente, permisoOperacion] =
            await Promise.all([
                supabaseAdmin.rpc(
                    "usuario_puede_gestionar_cliente",
                    {
                        p_usuario_id: usuarioId,
                        p_cliente_id: operacion.cliente_id,
                    }
                ),
                supabaseAdmin.rpc(
                    "usuario_puede_gestionar_operacion",
                    {
                        p_usuario_id: usuarioId,
                        p_operacion_id: leadProductoId,
                    }
                ),
            ]);

        if (
            permisoCliente.error ||
            permisoOperacion.error ||
            permisoCliente.data !== true ||
            (!soloLectura && permisoOperacion.data !== true)
        ) {
            return fallo(
                "Sin permisos sobre la operación",
                "FORBIDDEN",
                403
            );
        }

        // 7. Recuperar configuración del producto.

        const { data: producto, error: productoError } =
            await supabaseAdmin
                .from("productos")
                .select("id, requiere_validacion_crediticia")
                .eq("id", operacion.producto_id)
                .single();

        if (productoError || !producto) {
            throw new Error("Producto no encontrado");
        }

        if (producto.requiere_validacion_crediticia !== true) {
            return fallo(
                "El producto no requiere validación crediticia",
                "VALIDATION_NOT_REQUIRED",
                409
            );
        }

        // 8. Recuperar verificación Sandbox.

        const { data: verificacion, error: verificacionError } =
            await supabaseAdmin
                .from("cliente_verificaciones_crediticias")
                .select(
                    "id, cliente_id, producto_id, estado, ambiente, updated_at"
                )
                .eq("lead_producto_id", leadProductoId)
                                .eq("ambiente", ambiente)
                .maybeSingle();

        if (verificacionError) {
            throw new Error("Error al recuperar verificación");
        }

        if (!verificacion) {
            return responder({
                success: true,
                ambiente: ambiente,
                estado: "pendiente",
                verificacionId: null,
                decisionCrediticia: null,
                scoreCrediticio: null,
                puedeConsultar:
                    !soloLectura && operacion.estado === "pendiente_datos",
                habilitaContratacion: false,
                simulado: true,
            });
        }

        if (
            verificacion.cliente_id !== operacion.cliente_id ||
            verificacion.producto_id !== operacion.producto_id
        ) {
            return fallo(
                "Verificación crediticia inconsistente",
                "INCONSISTENT_VERIFICATION",
                409
            );
        }

        // 9. Recuperar último intento.

        const { data: intento, error: intentoError } =
            await supabaseAdmin
                .from("equifax_solicitudes_consulta")
                .select(
                    "id, estado, decision_crediticia, score_crediticio, codigo_error, finalizado_at"
                )
                .eq(
                    "verificacion_crediticia_id",
                    verificacion.id
                )
                .order("created_at", { ascending: false })
                .order("id", { ascending: false })
                .limit(1)
                .maybeSingle();

        if (intentoError) {
            throw new Error("Error al recuperar intento");
        }

        // 10. Validar consistencia del resultado.

        const estadosValidos = [
            "pendiente",
            "consultando",
            "completado",
            "error",
            "requiere_revision",
        ];

        if (
            !estadosValidos.includes(verificacion.estado) ||
            (intento && intento.estado !== verificacion.estado) ||
            (!intento && verificacion.estado !== "pendiente")
        ) {
            return fallo(
                "Estado crediticio no confirmado",
                "INCONSISTENT_STATUS",
                409
            );
        }

        const completado =
            verificacion.estado === "completado";

        if (
            completado &&
            (
                typeof intento?.decision_crediticia !== "string" ||
                !intento.decision_crediticia.trim() ||
                typeof intento.score_crediticio !== "number" ||
                !Number.isFinite(intento.score_crediticio)
            )
        ) {
            return fallo(
                "Resultado crediticio incompleto",
                "INVALID_CREDIT_RESULT",
                409
            );
        }

        const errorReintentable =
            verificacion.estado === "error" &&
            [
                "CONFIG_ERROR",
                "OAUTH_ERROR",
                "REQUEST_NOT_SENT",
            ].includes(intento?.codigo_error ?? "");

        // 11. Devolver información autorizada.

        return responder({
            success: true,
                            ambiente: ambiente,
            verificacionId: verificacion.id,
            intentoId: intento?.id ?? null,
            estado: verificacion.estado,
            decisionCrediticia: completado
                ? intento?.decision_crediticia ?? null
                : null,
            scoreCrediticio: completado
                ? intento?.score_crediticio ?? null
                : null,
            codigoError: intento?.codigo_error ?? null,
            fechaConsulta: intento?.finalizado_at ?? null,
            puedeConsultar:
                !soloLectura && operacion.estado === "pendiente_datos" &&
                (
                    verificacion.estado === "pendiente" ||
                    errorReintentable
                ),
            habilitaContratacion: false,
            simulado: true,
        });

    } catch (error) {

        // Errores de configuración y seguridad.
        // No exponer valores de variables de entorno.

        if (error instanceof EquifaxConfigError) {

    console.warn("[EQUIFAX_CONFIG_DIAGNOSTIC]", {
        codigo: error.code,

        enabled:
            process.env.EQUIFAX_ENABLED === "true",

        environmentPresent:
            Boolean(process.env.EQUIFAX_ENVIRONMENT),

        environmentIsSandbox:
            process.env.EQUIFAX_ENVIRONMENT === "sandbox",

        environmentIsTest:
            process.env.EQUIFAX_ENVIRONMENT === "test",

        environmentHasWhitespace:
            typeof process.env.EQUIFAX_ENVIRONMENT === "string" &&
            process.env.EQUIFAX_ENVIRONMENT !==
                process.env.EQUIFAX_ENVIRONMENT.trim(),

        baseUrlPresent:
            Boolean(process.env.EQUIFAX_BASE_URL),

        baseUrlIsAuthorized:
            process.env.EQUIFAX_BASE_URL
                ?.trim()
                .replace(/\/+$/, "") ===
            "https://api.sandbox.latam.equifax.com",

        isVercelPreview:
            process.env.VERCEL_ENV === "preview",

        isVercelProduction:
            process.env.VERCEL_ENV === "production",

        expectedSupabaseRefIsCorrect:
            process.env.EQUIFAX_ALLOWED_TEST_SUPABASE_REF ===
            "qgiqxoevdzbxzhbqnxyx",

        supabaseUrlIsCorrect:
            process.env.NEXT_PUBLIC_SUPABASE_URL ===
            "https://qgiqxoevdzbxzhbqnxyx.supabase.co",
    });

            const mensaje =
                error.code === "DISABLED"
                    ? "La integración Equifax está deshabilitada"
                    : "La configuración Equifax no está habilitada";

            return fallo(
                mensaje,
                error.code,
                503
            );
        }

        console.error("Equifax estado: error interno");

        return fallo(
            "No se pudo recuperar el estado crediticio",
            "INTERNAL_ERROR",
            500
        );
    }
}