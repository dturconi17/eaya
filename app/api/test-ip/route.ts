import { NextResponse } from "next/server";
import { requireActiveAdmin } from "@/lib/auth/requireActiveAdmin";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const preferredRegion = "iad1";

export async function GET(req: Request) {
  try {
    // ==========================================
    // VALIDAR ADMINISTRADOR ACTIVO
    // ==========================================

    const auth = await requireActiveAdmin(req);

    if (!auth.ok) {
      return NextResponse.json(
        { error: auth.error },
        {
          status: auth.status,
          headers: {
            "Cache-Control": "no-store",
          },
        }
      );
    }

    // ==========================================
    // CONSULTAR IP PUBLICA DE SALIDA
    // ==========================================

    const response = await fetch(
      "https://api.ipify.org?format=json",
      {
        cache: "no-store",
        signal: AbortSignal.timeout(10000),
      }
    );

    if (!response.ok) {
      throw new Error(`HTTP ${response.status}`);
    }

    const data = await response.json();

    return NextResponse.json(
      {
        mensaje: "IP publica de salida de EAYA",
        ip: data.ip,
        region: "iad1",
      },
      {
        headers: {
          "Cache-Control": "no-store",
        },
      }
    );

  } catch {
    return NextResponse.json(
      {
        error: "No se pudo obtener la IP de salida",
      },
      {
        status: 500,
        headers: {
          "Cache-Control": "no-store",
        },
      }
    );
  }
}