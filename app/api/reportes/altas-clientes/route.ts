import { NextRequest, NextResponse } from "next/server";
import { requireActiveUser } from "@/lib/auth/requireActiveUser";
import { getAltasClientes } from "@/lib/sql/reportes/altas-clientes";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

export async function GET(req: NextRequest) {
  try {
    // ========================================================
    // AUTENTICACIÓN
    // ========================================================

    const auth = await requireActiveUser(req);

    if (!auth.ok) {
      return NextResponse.json(
        { error: auth.error },
        {
          status: auth.status,
          headers: {
            "Cache-Control": "private, no-store",
          },
        }
      );
    }

    if (!auth.userId) {
      return NextResponse.json(
        { error: "No se pudo identificar al usuario" },
        { status: 500 }
      );
    }

    // ========================================================
    // FILTROS
    // ========================================================

    const params = req.nextUrl.searchParams;

    const desde = params.get("desde");
    const hasta = params.get("hasta");

    if (!desde || !hasta) {
      return NextResponse.json(
        { error: "Debe indicar fecha desde y hasta" },
        { status: 400 }
      );
    }

    const supervisorId =
      params.get("supervisorId") || undefined;

    const vendedorId =
      params.get("vendedorId") || undefined;

    // ========================================================
    // CONSULTA DEL REPORTE
    // Los permisos se validan dentro de getAltasClientes.
    // ========================================================

    const dashboard = await getAltasClientes(auth.userId, {
      desde,
      hasta,
      supervisorId,
      vendedorId,
    });

    return NextResponse.json(dashboard, {
      headers: {
        "Cache-Control": "private, no-store",
      },
    });

  } catch (error) {
    console.error("Error reporte altas clientes:", error);

    const mensaje =
      error instanceof Error ? error.message : "";

    const esAutorizacion =
      /no autorizado/i.test(mensaje);

    const esValidacion =
      /fecha|inválid|supera|período máximo/i.test(mensaje);

    return NextResponse.json(
      {
        error: esAutorizacion
          ? "No autorizado"
          : esValidacion
            ? mensaje
            : "Error obteniendo el reporte",
      },
      {
        status: esAutorizacion
          ? 403
          : esValidacion
            ? 400
            : 500,

        headers: {
          "Cache-Control": "private, no-store",
        },
      }
    );
  }
}