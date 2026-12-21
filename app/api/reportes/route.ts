import { NextRequest, NextResponse } from "next/server";
import { requireActiveUser } from "@/lib/auth/requireActiveUser";
import { getDashboard } from "@/lib/sql/reportes";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const HEADERS = {
  "Cache-Control": "private, no-store",
};

export async function GET(req: NextRequest) {
  try {
    const auth = await requireActiveUser(req);

    if (!auth.ok) {
      return NextResponse.json(
        { error: auth.error },
        {
          status: auth.status,
          headers: HEADERS,
        }
      );
    }

    if (!auth.userId) {
      return NextResponse.json(
        { error: "No se pudo identificar al usuario" },
        {
          status: 500,
          headers: HEADERS,
        }
      );
    }

    const dashboard = await getDashboard(auth.userId);

    return NextResponse.json(dashboard, {
      headers: HEADERS,
    });

  } catch {
    console.error("Error obteniendo dashboard.");

    return NextResponse.json(
      { error: "Error obteniendo el reporte" },
      {
        status: 500,
        headers: HEADERS,
      }
    );
  }
}