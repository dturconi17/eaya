import "server-only";

import { createClient } from "@supabase/supabase-js";
import { supabaseAdmin } from "@/lib/supabaseAdmin";

export async function requireActiveAdmin(req) {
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

  // 1. Validar la identidad del solicitante.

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

  // 2. Consultar el perfil real en la base.

  const {
    data: profile,
    error: profileError,
  } = await supabaseAdmin
    .from("profiles")
    .select("id, role, activo")
    .eq("id", user.id)
    .maybeSingle();

  if (profileError) {
    return {
      ok: false,
      status: 500,
      error: "No se pudieron verificar los permisos.",
    };
  }

  // 3. Verificar que sea administrador activo.

  if (
    !profile ||
    profile.role !== "admin" ||
    profile.activo !== true
  ) {
    return {
      ok: false,
      status: 403,
      error: "No tenés permisos para realizar esta operación.",
    };
  }

  // 4. Devolver la identidad autorizada.

  return {
    ok: true,
    userId: user.id,
    profile,
  };
}