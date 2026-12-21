
import { NextRequest, NextResponse } from "next/server";
import { supabaseAdmin } from "@/lib/supabaseAdmin";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const ROLES_PERMITIDOS = [
    "admin",
    "gerente",
    "supervisor",
    "vendedor",
] as const;

type Role = (typeof ROLES_PERMITIDOS)[number];

const UUID_REGEX =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function responder(data: unknown, status = 200) {
    return NextResponse.json(data, {
        status,
        headers: {
            "Cache-Control": "private, no-store",
        },
    });
}

function esUUID(value: unknown): value is string {
    return (
        typeof value === "string" &&
        UUID_REGEX.test(value)
    );
}

function esRol(value: unknown): value is Role {
    return ROLES_PERMITIDOS.includes(value as Role);
}

export async function PATCH(req: NextRequest) {
    try {
        // ==========================================
        // 1. AUTENTICACION Y AUTORIZACION
        // ==========================================

        const authorization = await requireActiveAdmin(req);

        if (!authorization.ok) {
            return responder(
                { error: authorization.error },
                authorization.status
            );
        }

        const adminId = authorization.userId;

        if (!esUUID(adminId)) {
            return responder(
                { error: "No se pudo identificar al administrador." },
                403
            );
        }

        // ==========================================
        // 2. VALIDAR SOLICITUD
        // ==========================================

        const body = await req.json().catch(() => null);

        if (
            !body ||
            typeof body !== "object" ||
            Array.isArray(body)
        ) {
            return responder(
                { error: "Solicitud inválida." },
                400
            );
        }

        const camposPermitidos = [
            "id",
            "role",
            "supervisor_id",
            "punto_venta_id",
        ];

        if (
            Object.keys(body).some(
                (campo) => !camposPermitidos.includes(campo)
            )
        ) {
            return responder(
                { error: "La solicitud contiene campos no permitidos." },
                400
            );
        }

        const { id } = body;

        if (!esUUID(id)) {
            return responder(
                { error: "Identificador de usuario inválido." },
                400
            );
        }

        const modificaRol = Object.hasOwn(body, "role");
        const modificaSupervisor = Object.hasOwn(body, "supervisor_id");
        const modificaPuntoVenta = Object.hasOwn(body, "punto_venta_id");

        const cantidadCambios = [
            modificaRol,
            modificaSupervisor,
            modificaPuntoVenta,
        ].filter(Boolean).length;

        if (cantidadCambios !== 1) {
            return responder(
                { error: "Debe solicitar una modificación por vez." },
                400
            );
        }

        // ==========================================
        // 3. OBTENER PERFIL OBJETIVO
        // ==========================================

        const {
            data: profile,
            error: profileError,
        } = await supabaseAdmin
            .from("profiles")
            .select(`
        id,
        role,
        supervisor_id,
        punto_venta_id,
        activo
      `)
            .eq("id", id)
            .maybeSingle();

        if (profileError) {
            return responder(
                { error: "No se pudo verificar el usuario." },
                500
            );
        }

        if (!profile) {
            return responder(
                { error: "Usuario no encontrado." },
                404
            );
        }

        const cambios: {
            role?: Role;
            supervisor_id?: string | null;
            punto_venta_id?: string | null;
        } = {};

        // ==========================================
        // 4. CAMBIO DE ROL
        // ==========================================

        if (modificaRol) {
            const nuevoRol = body.role;

            if (!esRol(nuevoRol)) {
                return responder(
                    { error: "Rol no permitido." },
                    400
                );
            }

            if (
                id.toLowerCase() === adminId.toLowerCase() &&
                nuevoRol !== "admin"
            ) {
                return responder(
                    { error: "No podés modificar tu propio rol de administrador." },
                    403
                );
            }

            // No quitar el rol supervisor mientras
            // existan vendedores asignados.

            if (
                profile.role === "supervisor" &&
                nuevoRol !== "supervisor"
            ) {
                const {
                    count,
                    error: asignacionesError,
                } = await supabaseAdmin
                    .from("profiles")
                    .select("id", {
                        count: "exact",
                        head: true,
                    })
                    .eq("supervisor_id", id);

                if (asignacionesError) {
                    return responder(
                        { error: "No se pudieron verificar las asignaciones." },
                        500
                    );
                }

                if ((count ?? 0) > 0) {
                    return responder(
                        {
                            error:
                                "Primero debés reasignar los usuarios de este supervisor.",
                        },
                        409
                    );
                }
            }

            cambios.role = nuevoRol;

            if (nuevoRol !== "vendedor") {
                cambios.supervisor_id = null;
                cambios.punto_venta_id = null;
            }
        }

        // ==========================================
        // 5. CAMBIO DE SUPERVISOR
        // ==========================================

        if (modificaSupervisor) {
            if (profile.role !== "vendedor") {
                return responder(
                    { error: "Solo los vendedores pueden tener supervisor." },
                    400
                );
            }

            const supervisorId = body.supervisor_id;

            if (
                supervisorId !== null &&
                !esUUID(supervisorId)
            ) {
                return responder(
                    { error: "Identificador de supervisor inválido." },
                    400
                );
            }

            if (supervisorId !== null) {
                if (
                    supervisorId.toLowerCase() === id.toLowerCase()
                ) {
                    return responder(
                        { error: "Un usuario no puede supervisarse a sí mismo." },
                        400
                    );
                }

                const {
                    data: supervisor,
                    error: supervisorError,
                } = await supabaseAdmin
                    .from("profiles")
                    .select("id, role, activo")
                    .eq("id", supervisorId)
                    .maybeSingle();

                if (supervisorError) {
                    return responder(
                        { error: "No se pudo verificar el supervisor." },
                        500
                    );
                }

                if (
                    !supervisor ||
                    supervisor.role !== "supervisor" ||
                    supervisor.activo !== true
                ) {
                    return responder(
                        { error: "El supervisor no existe o no está habilitado." },
                        400
                    );
                }
            }

            cambios.supervisor_id = supervisorId;
        }

        // ==========================================
        // 6. CAMBIO DE PUNTO DE VENTA
        // ==========================================

        if (modificaPuntoVenta) {
            if (profile.role !== "vendedor") {
                return responder(
                    { error: "Solo los vendedores pueden tener punto de venta." },
                    400
                );
            }

            const puntoVentaId = body.punto_venta_id;

            if (
                puntoVentaId !== null &&
                !esUUID(puntoVentaId)
            ) {
                return responder(
                    { error: "Identificador de punto de venta inválido." },
                    400
                );
            }

            if (puntoVentaId !== null) {
                const {
                    data: puntoVenta,
                    error: puntoVentaError,
                } = await supabaseAdmin
                    .from("puntos_venta")
                    .select("id, activo")
                    .eq("id", puntoVentaId)
                    .maybeSingle();

                if (puntoVentaError) {
                    return responder(
                        { error: "No se pudo verificar el punto de venta." },
                        500
                    );
                }

                if (
                    !puntoVenta ||
                    puntoVenta.activo !== true
                ) {
                    return responder(
                        { error: "El punto de venta no existe o está inactivo." },
                        400
                    );
                }
            }

            cambios.punto_venta_id = puntoVentaId;
        }

        // ==========================================
        // 7. ACTUALIZAR PERFIL
        // ==========================================

        let consulta = supabaseAdmin
            .from("profiles")
            .update(cambios)
            .eq("id", id)
            .eq("role", profile.role);

        // Evitar sobrescribir cambios concurrentes
        // sobre las asignaciones del usuario.

        consulta = profile.supervisor_id === null
            ? consulta.is("supervisor_id", null)
            : consulta.eq("supervisor_id", profile.supervisor_id);

        consulta = profile.punto_venta_id === null
            ? consulta.is("punto_venta_id", null)
            : consulta.eq("punto_venta_id", profile.punto_venta_id);

        const {
            data: actualizado,
            error: updateError,
        } = await consulta
            .select(`
        id,
        role,
        supervisor_id,
        punto_venta_id,
        activo
      `)
            .maybeSingle();

        if (updateError) {
            console.error("ADMIN_UPDATE_USER_ERROR", {
                userId: id,
                code: updateError.code,
            });

            return responder(
                { error: "No se pudo actualizar el usuario." },
                500
            );
        }

        if (!actualizado) {
            return responder(
                {
                    error:
                        "El usuario fue modificado. Actualizá la pantalla e intentá nuevamente.",
                },
                409
            );
        }

        // ==========================================
        // 8. REGISTRO TECNICO
        // ==========================================

        console.info("ADMIN_USER_UPDATED", {
            adminId,
            userId: id,
            anterior: {
                role: profile.role,
                supervisor_id: profile.supervisor_id,
                punto_venta_id: profile.punto_venta_id,
            },
            cambios,
        });

        return responder({
            success: true,
            profile: actualizado,
        });

    } catch (error) {
        console.error("ADMIN_UPDATE_USER_UNEXPECTED_ERROR", {
            name: error instanceof Error
                ? error.name
                : "UnknownError",
        });

        return responder(
            { error: "Error interno del servidor." },
            500
        );
    }
}
