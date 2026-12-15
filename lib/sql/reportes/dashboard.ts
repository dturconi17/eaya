
import "server-only";

import { supabaseAdmin } from "@/lib/supabaseAdmin";

export type DashboardResumen = {
  totalClientes: number;
  clientesHoy: number;
  clientesSemana: number;
  clientesMes: number;
};

const ROLES_PERMITIDOS = new Set([
  "admin",
  "gerente",
  "supervisor",
  "vendedor",
]);

export async function getDashboard(userId: string) {
  // ======================================================
  // VALIDAR PERFIL Y ESTADO DEL USUARIO
  // ======================================================

  const { data: profile, error: profileError } =
    await supabaseAdmin
      .from("profiles")
      .select("role, activo")
      .eq("id", userId)
      .maybeSingle();

  if (profileError) {
    throw new Error("No se pudo consultar el perfil");
  }

  if (!profile || profile.activo !== true) {
    throw new Error("No autorizado");
  }

  const role = String(profile.role ?? "")
    .trim()
    .toLowerCase();

  if (!ROLES_PERMITIDOS.has(role)) {
    throw new Error("No autorizado");
  }

  const accesoGeneral =
    role === "admin" ||
    role === "gerente";

  // ======================================================
  // CALCULAR PERIODOS
  // ======================================================

  const ahora = new Date();

  const inicioHoy = new Date(
    ahora.getFullYear(),
    ahora.getMonth(),
    ahora.getDate()
  );

  const inicioSemana = new Date(inicioHoy);

  const dia = inicioHoy.getDay();
  const diferencia = dia === 0 ? 6 : dia - 1;

  inicioSemana.setDate(
    inicioHoy.getDate() - diferencia
  );

  const inicioMes = new Date(
    ahora.getFullYear(),
    ahora.getMonth(),
    1
  );

  // ======================================================
  // CONTAR CLIENTES SEGUN ALCANCE COMERCIAL
  // ======================================================

  async function contarClientes(desde?: Date) {
    let query = supabaseAdmin
      .from("clientes")
      .select("id", {
        count: "exact",
        head: true,
      });

    if (!accesoGeneral) {
      query = query.eq("created_by", userId);
    }

    if (desde) {
      query = query.gte(
        "created_at",
        desde.toISOString()
      );
    }

    const { count, error } = await query;

    if (error || count === null) {
      throw new Error(
        "No se pudo obtener el conteo de clientes"
      );
    }

    return count;
  }

  // ======================================================
  // EJECUTAR CONTEOS EN PARALELO
  // ======================================================

  const [
    totalClientes,
    clientesHoy,
    clientesSemana,
    clientesMes,
  ] = await Promise.all([
    contarClientes(),
    contarClientes(inicioHoy),
    contarClientes(inicioSemana),
    contarClientes(inicioMes),
  ]);

  return {
    role,

    resumen: {
      totalClientes,
      clientesHoy,
      clientesSemana,
      clientesMes,
    },
  };
}
