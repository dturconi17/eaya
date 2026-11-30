
import "server-only";

import { supabaseAdmin } from "@/lib/supabaseAdmin";

// ======================================================
// TIPOS
// ======================================================

export type RolEdicionLead =
  | "admin"
  | "gerente"
  | "supervisor"
  | "vendedor";

export type CambiosLead = {
  nombre?: string;
  apellido?: string;
  numero_documento?: string;
  celular?: string;
};

export type EditarLeadInput = {
  cambios: CambiosLead;
  motivo: string;
};

export type LeadParaEditar = {
  id: string;
  nombre: string;
  apellido: string;
  tipoDocumento: string;
  numeroDocumento: string;
  celular: string | null;
  updatedAt: string;

  rol: RolEdicionLead;

  identidadBloqueada: boolean;

  permisos: {
    nombre: boolean;
    apellido: boolean;
    numeroDocumento: boolean;
    celular: boolean;
  };
};

export class ErrorEdicionLead extends Error {
  status: number;

  constructor(message: string, status = 400) {
    super(message);
    this.name = "ErrorEdicionLead";
    this.status = status;
  }
}

// ======================================================
// CONSTANTES
// ======================================================

const ROLES_PERMITIDOS = [
  "admin",
  "gerente",
  "supervisor",
  "vendedor",
];

const CAMPOS_PERMITIDOS = [
  "nombre",
  "apellido",
  "numero_documento",
  "celular",
];

// ======================================================
// VALIDAR UUID
// ======================================================

function validarUUID(id: string) {
  const regex =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

  if (typeof id !== "string" || !regex.test(id)) {
    throw new ErrorEdicionLead(
      "Identificador inválido",
      400
    );
  }
}

// ======================================================
// OBTENER ROL DEL USUARIO
// ======================================================

async function obtenerRolUsuario(
  usuarioId: string
): Promise<RolEdicionLead> {
  validarUUID(usuarioId);

  const { data, error } = await supabaseAdmin
    .from("profiles")
    .select("id, role, activo")
    .eq("id", usuarioId)
    .maybeSingle();

  if (error) {
    throw new ErrorEdicionLead(
      "No se pudo consultar el perfil",
      500
    );
  }

  if (!data || data.activo !== true) {
    throw new ErrorEdicionLead(
      "Usuario no autorizado",
      403
    );
  }

  const rol = String(data.role ?? "")
    .trim()
    .toLowerCase();

  if (!ROLES_PERMITIDOS.includes(rol)) {
    throw new ErrorEdicionLead(
      "Rol no autorizado",
      403
    );
  }

  return rol as RolEdicionLead;
}

// ======================================================
// VALIDAR ALCANCE COMERCIAL
// ======================================================

async function validarAlcanceComercial(
  usuarioId: string,
  clienteId: string
) {
  const { data, error } = await supabaseAdmin.rpc(
    "usuario_puede_gestionar_cliente",
    {
      p_usuario_id: usuarioId,
      p_cliente_id: clienteId,
    }
  );

  if (error) {
    throw new ErrorEdicionLead(
      "No se pudieron validar los permisos",
      500
    );
  }

  if (data !== true) {
    throw new ErrorEdicionLead(
      "No tiene permisos sobre este cliente",
      403
    );
  }
}

// ======================================================
// OBTENER LEAD PARA EDITAR
// ======================================================

export async function obtenerLeadParaEditar(
  usuarioId: string,
  clienteId: string
): Promise<LeadParaEditar> {
  validarUUID(clienteId);

  const rol = await obtenerRolUsuario(usuarioId);

  await validarAlcanceComercial(
    usuarioId,
    clienteId
  );

  const [clienteRes, identidadRes] =
    await Promise.all([
      supabaseAdmin
        .from("clientes")
        .select(`
          id,
          nombre,
          apellido,
          tipo_documento,
          numero_documento,
          celular,
          updated_at
        `)
        .eq("id", clienteId)
        .maybeSingle(),

      supabaseAdmin.rpc(
        "lead_identidad_bloqueada",
        {
          p_cliente_id: clienteId,
        }
      ),
    ]);

  if (clienteRes.error) {
    throw new ErrorEdicionLead(
      "No se pudieron obtener los datos del cliente",
      500
    );
  }

  if (!clienteRes.data) {
    throw new ErrorEdicionLead(
      "Cliente no encontrado",
      404
    );
  }

  if (
    identidadRes.error ||
    typeof identidadRes.data !== "boolean"
  ) {
    throw new ErrorEdicionLead(
      "No se pudo validar el estado de identidad",
      500
    );
  }

  const cliente = clienteRes.data;

  const identidadBloqueada =
    identidadRes.data === true;

  const puedeEditarIdentidad =
    rol !== "vendedor" &&
    !identidadBloqueada;

  return {
    id: cliente.id,
    nombre: cliente.nombre,
    apellido: cliente.apellido,
    tipoDocumento: cliente.tipo_documento,
    numeroDocumento: cliente.numero_documento,
    celular: cliente.celular,
    updatedAt: cliente.updated_at,

    rol,

    identidadBloqueada,

    permisos: {
      nombre: puedeEditarIdentidad,
      apellido: puedeEditarIdentidad,
      numeroDocumento: puedeEditarIdentidad,
      celular: true,
    },
  };
}

// ======================================================
// EDITAR LEAD
// ======================================================

export async function editarLead(
  usuarioId: string,
  clienteId: string,
  input: EditarLeadInput
) {
  validarUUID(clienteId);

  const rol = await obtenerRolUsuario(usuarioId);

  await validarAlcanceComercial(
    usuarioId,
    clienteId
  );

  // ----------------------------------------------------
  // Validar estructura
  // ----------------------------------------------------

  if (
    !input ||
    typeof input !== "object" ||
    !input.cambios ||
    typeof input.cambios !== "object" ||
    Array.isArray(input.cambios)
  ) {
    throw new ErrorEdicionLead(
      "Los cambios recibidos no son válidos"
    );
  }

  if (typeof input.motivo !== "string") {
    throw new ErrorEdicionLead(
      "Debe indicar el motivo de la modificación"
    );
  }

  const motivo = input.motivo.trim();

  if (!motivo || motivo.length > 1000) {
    throw new ErrorEdicionLead(
      "Debe indicar un motivo válido de hasta 1000 caracteres"
    );
  }

  const campos = Object.keys(input.cambios);

  if (campos.length === 0) {
    throw new ErrorEdicionLead(
      "No se recibieron modificaciones"
    );
  }

  const cambios: Record<string, string> = {};

  // ----------------------------------------------------
  // Validar campos autorizados
  // ----------------------------------------------------

  for (const campo of campos) {
    if (!CAMPOS_PERMITIDOS.includes(campo)) {
      throw new ErrorEdicionLead(
        `Campo no permitido: ${campo}`
      );
    }

    if (
      rol === "vendedor" &&
      campo !== "celular"
    ) {
      throw new ErrorEdicionLead(
        "El vendedor solo puede modificar el teléfono",
        403
      );
    }

    const valor =
      input.cambios[campo as keyof CambiosLead];

    if (
      typeof valor !== "string" ||
      !valor.trim()
    ) {
      throw new ErrorEdicionLead(
        `Valor inválido para el campo ${campo}`
      );
    }

    cambios[campo] = valor.trim();
  }

  // ----------------------------------------------------
  // Ejecutar RPC transaccional
  // ----------------------------------------------------

  const { data, error } = await supabaseAdmin.rpc(
    "editar_datos_lead",
    {
      p_usuario_id: usuarioId,
      p_cliente_id: clienteId,
      p_cambios: cambios,
      p_motivo: motivo,
    }
  );

  if (error) {
    switch (error.code) {
      case "23505":
        throw new ErrorEdicionLead(
          "Ya existe un cliente registrado con ese documento",
          409
        );

      case "23514":
        throw new ErrorEdicionLead(
          "No se pudo realizar el cambio. Los datos de identidad pueden estar protegidos.",
          409
        );

      case "42501":
        throw new ErrorEdicionLead(
          "No tiene permisos para realizar esta modificación",
          403
        );

      case "22023":
        throw new ErrorEdicionLead(
          error.message,
          400
        );

      case "P0002":
        throw new ErrorEdicionLead(
          "Cliente no encontrado",
          404
        );

      case "40P01":
      case "40001":
      case "55P03":
        throw new ErrorEdicionLead(
          "El cliente está siendo procesado. Intente nuevamente.",
          409
        );

      default:
        console.error(
          "Error RPC editar_datos_lead:",
          error.code
        );

        throw new ErrorEdicionLead(
          "No se pudo actualizar el cliente",
          500
        );
    }
  }

  if (!data || data.ok !== true) {
    throw new ErrorEdicionLead(
      "No se pudo confirmar la actualización",
      500
    );
  }

  return data;
}
