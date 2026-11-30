
import { NextRequest, NextResponse } from "next/server";

import { supabaseAdmin } from "@/lib/supabaseAdmin";

import {
  obtenerLeadParaEditar,
  editarLead,
  ErrorEdicionLead,
} from "@/lib/sql/reportes/editar-lead";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

// ======================================================
// RESPUESTA JSON
// ======================================================

function responder(
  data: unknown,
  status = 200
) {
  return NextResponse.json(data, {
    status,
    headers: {
      "Cache-Control": "private, no-store",
    },
  });
}

// ======================================================
// AUTENTICACIÓN
// ======================================================

async function obtenerUsuario(
  request: NextRequest
) {
  const authorization =
    request.headers.get("authorization");

  const match = authorization?.match(
    /^Bearer\s+(\S+)$/i
  );

  if (!match) {
    throw new ErrorEdicionLead(
      "Usuario no autenticado",
      401
    );
  }

  const token = match[1];

  const { data, error } =
    await supabaseAdmin.auth.getUser(token);

  if (error || !data.user) {
    throw new ErrorEdicionLead(
      "Sesión inválida o vencida",
      401
    );
  }

  return data.user;
}

// ======================================================
// MANEJO DE ERRORES
// ======================================================

function manejarError(error: unknown) {
  if (error instanceof ErrorEdicionLead) {
    return responder(
      {
        ok: false,
        error: error.message,
      },
      error.status
    );
  }

  console.error(
    "Error en endpoint de edición de leads"
  );

  return responder(
    {
      ok: false,
      error: "Error interno del servidor",
    },
    500
  );
}

// ======================================================
// GET - OBTENER DATOS Y PERMISOS
// ======================================================

export async function GET(
  request: NextRequest,
  context: {
    params: Promise<{ id: string }>;
  }
) {
  try {
    const usuario =
      await obtenerUsuario(request);

    const { id } = await context.params;

    const lead =
      await obtenerLeadParaEditar(
        usuario.id,
        id
      );

    return responder({
      ok: true,
      lead,
    });
  } catch (error) {
    return manejarError(error);
  }
}

// ======================================================
// PATCH - MODIFICAR LEAD
// ======================================================

export async function PATCH(
  request: NextRequest,
  context: {
    params: Promise<{ id: string }>;
  }
) {
  try {
    const usuario =
      await obtenerUsuario(request);

    const { id } = await context.params;

    let body;

    try {
      body = await request.json();
    } catch {
      return responder(
        {
          ok: false,
          error: "El cuerpo de la solicitud no es válido",
        },
        400
      );
    }

    const resultado = await editarLead(
      usuario.id,
      id,
      body
    );

    return responder(resultado);
  } catch (error) {
    return manejarError(error);
  }
}
