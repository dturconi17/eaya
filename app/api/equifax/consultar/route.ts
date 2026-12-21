
import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@supabase/supabase-js";

import {
    consultarRiesgoCrediticio,
    EquifaxServiceError,
} from "@/lib/equifax/consultar-riesgo";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 60;

const UUID =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function fallo(
    mensaje: string,
    codigo: string,
    status: number
) {
    return NextResponse.json(
        {
            success: false,
            error: mensaje,
            codigo,
        },
        {
            status,
            headers: {
                "Cache-Control": "no-store",
            },
        }
    );
}

async function obtenerUsuario(
    req: NextRequest
): Promise<string | null> {
    const cabecera =
        req.headers.get("authorization") || "";

    const token =
        /^Bearer\s+(.+)$/i.exec(cabecera)?.[1];

    if (!token) {
        return null;
    }

    const url =
        process.env.NEXT_PUBLIC_SUPABASE_URL;

    const key =
        process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

    if (!url || !key) {
        throw new Error(
            "Configuración Supabase incompleta"
        );
    }

    const auth = createClient(url, key, {
        auth: {
            persistSession: false,
            autoRefreshToken: false,
            detectSessionInUrl: false,
        },
    });

    const { data, error } =
        await auth.auth.getUser(token);

    if (error || !data.user) {
        return null;
    }

    return data.user.id;
}

export async function POST(req: NextRequest) {
    try {
        // 1. Interruptor general de seguridad.

        if (
            process.env.EQUIFAX_ENABLED !== "true"
        ) {
            return fallo(
                "La integración Equifax está deshabilitada",
                "DISABLED",
                503
            );
        }

        // 2. Autenticar al usuario.

        const usuarioId = await obtenerUsuario(req);

        if (!usuarioId) {
            return fallo(
                "Sesión inválida",
                "UNAUTHORIZED",
                401
            );
        }

        // 3. Validar el cuerpo de la solicitud.

        let body: unknown;

        try {
            body = await req.json();
        } catch {
            return fallo(
                "Solicitud JSON inválida",
                "INVALID_JSON",
                400
            );
        }

        if (
            !body ||
            typeof body !== "object" ||
            Array.isArray(body)
        ) {
            return fallo(
                "Solicitud inválida",
                "INVALID_REQUEST",
                400
            );
        }

        const datos = body as Record<string, unknown>;

        // Solo se permite recibir el ID
        // de la operación comercial.

        if (
            Object.keys(datos).some(
                (key) => key !== "leadProductoId"
            )
        ) {
            return fallo(
                "La solicitud contiene campos no permitidos",
                "UNEXPECTED_FIELDS",
                400
            );
        }

        const leadProductoId = datos.leadProductoId;

        if (
            typeof leadProductoId !== "string" ||
            !UUID.test(leadProductoId)
        ) {
            return fallo(
                "leadProductoId inválido",
                "INVALID_OPERATION_ID",
                400
            );
        }

        // 4. Ejecutar el orquestador.

        const resultado =
            await consultarRiesgoCrediticio({
                usuarioId,
                leadProductoId,
            });

        // 5. Devolver información técnica.

        return NextResponse.json(resultado, {
            status: resultado.existente ? 200 : 201,
            headers: {
                "Cache-Control": "no-store",
            },
        });

    } catch (error) {
        if (error instanceof EquifaxServiceError) {
            return fallo(
                error.message,
                error.codigo,
                error.httpStatus
            );
        }

        // No registrar tokens, credenciales,
        // documentos ni respuestas crediticias.

        console.error(
            "Equifax POST: error interno"
        );

        return fallo(
            "Error interno al procesar la consulta",
            "INTERNAL_ERROR",
            500
        );
    }
}
