import { NextResponse } from "next/server";
import { supabaseAdmin } from "@/lib/supabaseAdmin";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

const ROLES_PERMITIDOS = [
  "admin",
  "gerente",
  "supervisor",
  "vendedor",
];

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export async function POST(req) {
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

    const {
      email,
      password,
      full_name,
      role,
      punto_venta_id,
    } = body;

    if (
      typeof email !== "string" ||
      typeof password !== "string" ||
      typeof full_name !== "string" ||
      !email.trim() ||
      !full_name.trim()
    ) {
      return NextResponse.json(
        { error: "Email, contraseña y nombre son obligatorios." },
        { status: 400 }
      );
    }

    const emailFinal = email.trim().toLowerCase();
    const nombreFinal = full_name.trim();
    const roleFinal = role;

    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(emailFinal)) {
      return NextResponse.json(
        { error: "El correo electrónico no es válido." },
        { status: 400 }
      );
    }

    if (password.length < 6) {
      return NextResponse.json(
        { error: "La contraseña debe tener al menos 6 caracteres." },
        { status: 400 }
      );
    }

    if (!ROLES_PERMITIDOS.includes(roleFinal)) {
      return NextResponse.json(
        { error: "El rol seleccionado no es válido." },
        { status: 400 }
      );
    }

    // ==========================================
    // 3. VALIDAR PUNTO DE VENTA
    // ==========================================

    let puntoVentaId = null;

    if (roleFinal === "vendedor") {
      if (
        typeof punto_venta_id !== "string" ||
        !UUID_REGEX.test(punto_venta_id)
      ) {
        return NextResponse.json(
          { error: "El vendedor debe tener un punto de venta válido." },
          { status: 400 }
        );
      }

      const {
        data: puntoVenta,
        error: errorPuntoVenta,
      } = await supabaseAdmin
        .from("puntos_venta")
        .select("id, activo")
        .eq("id", punto_venta_id)
        .maybeSingle();

      if (errorPuntoVenta) {
        return NextResponse.json(
          { error: "No se pudo verificar el punto de venta." },
          { status: 500 }
        );
      }

      if (!puntoVenta || !puntoVenta.activo) {
        return NextResponse.json(
          { error: "El punto de venta no existe o está inactivo." },
          { status: 400 }
        );
      }

      puntoVentaId = puntoVenta.id;
    }

    // ==========================================
    // 4. CREAR USUARIO EN AUTH
    // ==========================================

    const {
      data,
      error: errorAuth,
    } = await supabaseAdmin.auth.admin.createUser({
      email: emailFinal,
      password,
      email_confirm: true,

      user_metadata: {
        full_name: nombreFinal,
      },

      app_metadata: {
        role: roleFinal,
      },
    });

    if (errorAuth || !data?.user) {
      console.error("CREATE_USER_AUTH_ERROR", {
        code: errorAuth?.code,
        status: errorAuth?.status,
      });

      return NextResponse.json(
        { error: "No se pudo crear el usuario. Verificá los datos ingresados." },
        { status: 400 }
      );
    }

    const nuevoUsuarioId = data.user.id;

    // ==========================================
    // 5. CONFIGURAR PERFIL
    // ==========================================

    const {
      data: profile,
      error: errorProfile,
    } = await supabaseAdmin
      .from("profiles")
      .update({
        role: roleFinal,
        punto_venta_id: puntoVentaId,
        activo: true,
      })
      .eq("id", nuevoUsuarioId)
      .select("id, role, activo, punto_venta_id")
      .single();

    if (errorProfile || !profile) {
      console.error("CREATE_USER_PROFILE_ERROR", {
        userId: nuevoUsuarioId,
        code: errorProfile?.code,
      });

      // Revertir exclusivamente el usuario recién creado.

      const { error: rollbackError } =
        await supabaseAdmin.auth.admin.deleteUser(
          nuevoUsuarioId
        );

      if (rollbackError) {
        console.error("CREATE_USER_ROLLBACK_ERROR", {
          userId: nuevoUsuarioId,
          code: rollbackError.code,
        });

        return NextResponse.json(
          {
            error:
              "El alta quedó incompleta y requiere revisión administrativa.",
          },
          { status: 500 }
        );
      }

      return NextResponse.json(
        { error: "No se pudo configurar el perfil del usuario." },
        { status: 500 }
      );
    }

    // ==========================================
    // 6. REGISTRO TÉCNICO
    // ==========================================

    console.info("ADMIN_USER_CREATED", {
      adminId: authorization.userId,
      userId: nuevoUsuarioId,
      role: roleFinal,
    });

    return NextResponse.json(
      {
        success: true,
        userId: nuevoUsuarioId,
      },
      { status: 201 }
    );

  } catch (err) {
    console.error("CREATE_USER_UNEXPECTED_ERROR", {
      name: err?.name,
    });

    return NextResponse.json(
      { error: "Error interno del servidor." },
      { status: 500 }
    );
  }
}