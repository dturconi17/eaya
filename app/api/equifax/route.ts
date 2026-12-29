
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

export async function GET(req: NextRequest) {
    try {

        // Validar configuración antes de acceder
        // a Supabase o recuperar información crediticia.

        const config = getEquifaxConfig();

        const ambiente = config.environment;

        if (ambiente !== "sandbox") {
            return responder({
                success: false,
                error: "Ambiente Equifax no habilitado",
                codigo: "ENVIRONMENT_NOT_ALLOWED",
            }, 503);
        }

        const token = /^Bearer\s+(.+)$/i.exec(
            req.headers.get("authorization") ?? ""
        )?.[1];

        if (!token) {
            return responder({
                success: false,
                error: "Sesión inválida",
            }, 401);
        }

        const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
        const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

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

        const { data: sesion, error: errorSesion } =
            await auth.auth.getUser(token);

        if (errorSesion || !sesion.user) {
            return responder({
                success: false,
                error: "Sesión inválida",
            }, 401);
        }

        const { data: perfil, error: errorPerfil } =
            await supabaseAdmin
                .from("profiles")
                .select("role, activo")
                .eq("id", sesion.user.id)
                .single();

        if (
            errorPerfil ||
            perfil?.activo !== true ||
            String(perfil.role).trim().toLowerCase() !== "admin"
        ) {
            return responder({
                success: false,
                error: "Usuario no autorizado",
            }, 403);
        }


        const leadProductoId =
            req.nextUrl.searchParams.get("leadProductoId");

        if (!leadProductoId || !UUID.test(leadProductoId)) {
            return responder({
                success: false,
                error: "Operación inválida",
            }, 400);
        }

        const sandboxClientId =
            config.operation.crmClientId;

        const sandboxOperationId =
            config.operation.operationId;

        if (leadProductoId !== sandboxOperationId) {
            return responder({
                success: false,
                error: "Operación no autorizada para Sandbox",
            }, 403);
        }

        const { data: operacion, error: errorOperacion } =
            await supabaseAdmin
                .from("lead_producto")
                .select("id, cliente_id, producto_id")
                .eq("id", leadProductoId)
                .maybeSingle();

        if (
            errorOperacion ||
            !operacion ||
            operacion.cliente_id !== sandboxClientId
        ) {
            return responder({
                success: false,
                error: "Operación Sandbox inválida",
            }, 403);
        }

        const { data: permiso, error: errorPermiso } =
            await supabaseAdmin.rpc(
                "usuario_puede_gestionar_operacion",
                {
                    p_usuario_id: sesion.user.id,
                    p_operacion_id: leadProductoId,
                }
            );

        if (errorPermiso || permiso !== true) {
            return responder({
                success: false,
                error: "Operación no autorizada",
            }, 403);
        }

        const { data: verificacion, error: errorVerificacion } =
            await supabaseAdmin
                .from("cliente_verificaciones_crediticias")
                .select("id, estado, ambiente, updated_at")
                .eq("lead_producto_id", leadProductoId)
                .eq("cliente_id", sandboxClientId)
                .eq("producto_id", operacion.producto_id)
                .eq("ambiente", ambiente)
                .maybeSingle();

        if (errorVerificacion) {
            throw errorVerificacion;
        }

        if (!verificacion) {
            return responder({
                success: true,
                ambiente: ambiente,
                estado: "pendiente",
                verificacion: null,
                habilitaAlta: false,
            });
        }

        const { data: intento, error: errorIntento } =
            await supabaseAdmin
                .from("equifax_solicitudes_consulta")
                .select(`
                    id,
                    estado,
                    decision_crediticia,
                    score_crediticio,
                    finalizado_at
                `)
                .eq(
                    "verificacion_crediticia_id",
                    verificacion.id
                )
                .order("created_at", { ascending: false })
                .order("id", { ascending: false })
                .limit(1)
                .maybeSingle();

        if (errorIntento) {
            throw errorIntento;
        }

        const completado =
            verificacion.estado === "completado" &&
            intento?.estado === "completado" &&
            typeof intento.decision_crediticia === "string" &&
            Boolean(intento.decision_crediticia.trim()) &&
            typeof intento.score_crediticio === "number" &&
            Number.isFinite(intento.score_crediticio);

        const estado =
            verificacion.estado === "completado" && !completado
                ? "requiere_revision"
                : verificacion.estado;

        return responder({
            success: true,
            ambiente: ambiente,
            estado,
            habilitaAlta: false,
            verificacion: {
                id: verificacion.id,
                estado,
                decisionCrediticia: completado
                    ? intento?.decision_crediticia
                    : null,
                scoreCrediticio: completado
                    ? intento?.score_crediticio
                    : null,
                fechaConsulta: intento?.finalizado_at ?? null,
            },
        });

        } catch (error) {

        // No exponer credenciales ni detalles
        // internos de configuración.

        if (error instanceof EquifaxConfigError) {

            const mensaje =
                error.code === "DISABLED"
                    ? "Integración Equifax no habilitada"
                    : "La configuración Equifax no está habilitada";

            return responder({
                success: false,
                error: mensaje,
                codigo: error.code,
            }, 503);
        }

        console.error("Equifax GET: error interno");

        return responder({
            success: false,
            error: "No se pudo recuperar el estado crediticio",
            codigo: "INTERNAL_ERROR",
        }, 500);
    }
}
