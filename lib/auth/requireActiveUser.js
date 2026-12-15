import "server-only";

import { createClient } from "@supabase/supabase-js";
import { supabaseAdmin } from "@/lib/supabaseAdmin";

const VALID_ROLES = new Set([
  "admin",
  "gerente",
  "supervisor",
  "vendedor",
]);

/**
 * Valida la sesión, el estado activo y los roles autorizados.
 *
 * @param {Request} req
 * @param {string[] | null} [allowedRoles=null]
 */
export async function requireActiveUser(req, allowedRoles = null) {
  try {
    // ==========================================
    // 1. OBTENER TOKEN
    // ==========================================

    const authorization =
      req.headers.get("authorization") || "";

    const match = authorization.match(
      /^Bearer\s+(\S+)$/i
    );

    if (!match) {
      return {
        ok: false,
        status: 401,
        error: "Sesión requerida.",
      };
    }

    const token = match[1];

    // ==========================================
    // 2. VALIDAR CONFIGURACION
    // ==========================================

    const supabaseUrl =
      process.env.NEXT_PUBLIC_SUPABASE_URL;

    const anonKey =
      process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

    if (!supabaseUrl || !anonKey) {
      return {
        ok: false,
        status: 500,
        error: "Configuración del servidor incompleta.",
      };
    }

    // ==========================================
    // 3. CREAR CLIENTE DE AUTENTICACION
    // ==========================================

    const supabaseAuth = createClient(
      supabaseUrl,
      anonKey,
      {
        auth: {
          persistSession: false,
          autoRefreshToken: false,
          detectSessionInUrl: false,
        },
      }
    );

    // ==========================================
    // 4. VALIDAR IDENTIDAD
    // ==========================================

    const {
      data: { user },
      error: authError,
    } = await supabaseAuth.auth.getUser(token);

    if (authError || !user) {
      return {
        ok: false,
        status: 401,
        error: "Sesión inválida o vencida.",
      };
    }

    // ==========================================
    // 5. CONSULTAR PERFIL REAL
    // ==========================================

    const {
      data: profile,
      error: profileError,
    } = await supabaseAdmin
      .from("profiles")
      .select(`
        id,
        role,
        activo,
        supervisor_id,
        punto_venta_id
      `)
      .eq("id", user.id)
      .maybeSingle();

    if (profileError) {
      return {
        ok: false,
        status: 500,
        error: "No se pudieron verificar los permisos.",
      };
    }

    // ==========================================
    // 6. VALIDAR ESTADO DEL USUARIO
    // ==========================================

    if (!profile || profile.activo !== true) {
      return {
        ok: false,
        status: 403,
        error: "No tenés permisos para realizar esta operación.",
      };
    }

    // ==========================================
    // 7. VALIDAR ROL RECONOCIDO
    // ==========================================

    if (!VALID_ROLES.has(profile.role)) {
      return {
        ok: false,
        status: 403,
        error: "No tenés permisos para realizar esta operación.",
      };
    }

    // ==========================================
    // 8. VALIDAR ROLES DEL ENDPOINT
    // ==========================================

    if (
      allowedRoles !== null &&
      (
        !Array.isArray(allowedRoles) ||
        !allowedRoles.includes(profile.role)
      )
    ) {
      return {
        ok: false,
        status: 403,
        error: "No tenés permisos para realizar esta operación.",
      };
    }

    // ==========================================
    // 9. CLIENTE CON PERMISOS DEL USUARIO
    // ==========================================

    const supabaseUser = createClient(
      supabaseUrl,
      anonKey,
      {
        global: {
          headers: {
            Authorization: `Bearer ${token}`,
          },
        },
        auth: {
          persistSession: false,
          autoRefreshToken: false,
          detectSessionInUrl: false,
        },
      }
    );

    // ==========================================
    // 10. DEVOLVER IDENTIDAD AUTORIZADA
    // ==========================================

    return {
      ok: true,
      userId: user.id,
      profile,
      supabaseUser,
    };

  } catch {
    console.error(
      "Error verificando autorización del usuario."
    );

    return {
      ok: false,
      status: 500,
      error: "No se pudo verificar la autorización.",
    };
  }
}