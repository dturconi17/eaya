import { NextResponse } from "next/server";
import { supabaseAdmin } from "@/lib/supabaseAdmin";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export async function PATCH(req) {
  try {
    // ==========================================
    // 1. AUTENTICACIÓN Y AUTORIZACIÓN
    // ==========================================

    const authorization = await requireActiveAdmin(req);

    if (!authorization.ok) {
      return NextResponse.json(
        { error: authorization.error },
        { status: authorization.status }
      );
    }

    // ==========================================
    // 2. VALIDAR SOLICITUD
    // ==========================================

    const body = await req.json().catch(() => null);

    if (!body || typeof body !== "object" || Array.isArray(body)) {
      return NextResponse.json(
        { error: "Solicitud inválida." },
        { status: 400 }
      );
    }

    const { id, activo } = body;

    if (typeof id !== "string" || !UUID_REGEX.test(id)) {
      return NextResponse.json(
        { error: "Identificador de usuario inválido." },
        { status: 400 }
      );
    }

    if (typeof activo !== "boolean") {
      return NextResponse.json(
        { error: "El estado activo debe ser true o false." },
        { status: 400 }
      );
    }

    // ==========================================
    // 3. IMPEDIR AUTODESACTIVACIÓN
    // ==========================================

    if (
      id.toLowerCase() === authorization.userId.toLowerCase() &&
      activo === false
    ) {
      return NextResponse.json(
        { error: "No podés desactivar tu propio usuario." },
        { status: 403 }
      );
    }

    // ==========================================
    // 4. VERIFICAR USUARIO OBJETIVO
    // ==========================================

    const {
      data: profile,
      error: profileError,
    } = await supabaseAdmin
      .from("profiles")
      .select("id, activo")
      .eq("id", id)
      .maybeSingle();

    if (profileError) {
      return NextResponse.json(
        { error: "No se pudo verificar el usuario." },
        { status: 500 }
      );
    }

    if (!profile) {
      return NextResponse.json(
        { error: "No se encontró el usuario." },
        { status: 404 }
      );
    }

    const estadoAnterior = profile.activo;

    // ==========================================
    // 5. MODIFICAR ACCESO EN AUTH
    // ==========================================

    const { error: authError } =
      await supabaseAdmin.auth.admin.updateUserById(
        id,
        {
          ban_duration: activo ? "none" : "876000h",
        }
      );

    if (authError) {
      console.error("TOGGLE_USER_AUTH_ERROR", {
        userId: id,
        code: authError.code,
      });

      return NextResponse.json(
        { error: "No se pudo modificar el acceso del usuario." },
        { status: 500 }
      );
    }

    // ==========================================
    // 6. ACTUALIZAR PERFIL
    // ==========================================

    const {
      data: updatedProfile,
      error: updateError,
    } = await supabaseAdmin
      .from("profiles")
      .update({ activo })
      .eq("id", id)
      .select("id, activo")
      .single();

    if (updateError || !updatedProfile) {
      console.error("TOGGLE_USER_PROFILE_ERROR", {
        userId: id,
        code: updateError?.code,
      });

      const { error: rollbackError } =
        await supabaseAdmin.auth.admin.updateUserById(
          id,
          {
            ban_duration: estadoAnterior
              ? "none"
              : "876000h",
          }
        );

      if (rollbackError) {
        console.error("TOGGLE_USER_ROLLBACK_ERROR", {
          userId: id,
          code: rollbackError.code,
        });

        return NextResponse.json(
          {
            error:
              "El estado del usuario requiere revisión administrativa.",
          },
          { status: 500 }
        );
      }

      return NextResponse.json(
        { error: "No se pudo actualizar el estado del usuario." },
        { status: 500 }
      );
    }

    // ==========================================
    // 7. REGISTRO TÉCNICO
    // ==========================================

    console.info("ADMIN_USER_STATUS_CHANGED", {
      adminId: authorization.userId,
      userId: id,
      estadoAnterior,
      estadoNuevo: activo,
    });

    return NextResponse.json({
      success: true,
      id,
      activo,
    });

  } catch (err) {
    console.error("TOGGLE_USER_UNEXPECTED_ERROR", {
      name: err?.name,
    });

    return NextResponse.json(
      { error: "Error interno del servidor." },
      { status: 500 }
    );
  }
}