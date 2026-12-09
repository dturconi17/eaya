import { NextRequest, NextResponse } from "next/server";
import { supabaseAdmin } from "@/lib/supabaseAdmin";

const RECURSOS = new Set(["provincias", "localidades"]);

export async function GET(
    request: NextRequest,
    context: { params: Promise<{ recurso: string }> }
) {
    const { recurso } = await context.params;

    if (!RECURSOS.has(recurso)) {
        return NextResponse.json(
            { error: "Recurso inválido" },
            { status: 404 }
        );
    }

    const provincia = request.nextUrl.searchParams.get("provincia");

    if (
        recurso === "localidades" &&
        (!provincia || !/^\d{2}$/.test(provincia))
    ) {
        return NextResponse.json(
            { error: "Provincia inválida" },
            { status: 400 }
        );
    }

    try {
        // ==========================================
        // PROVINCIAS
        // ==========================================

        if (recurso === "provincias") {
            const { data, error } = await supabaseAdmin
                .from("geo_provincias")
                .select("id, nombre")
                .eq("activo", true)
                .order("nombre", { ascending: true });

            if (error) throw error;

            const resultados = data ?? [];

            return NextResponse.json({
                resultados,
                total: resultados.length,
            });
        }

        // ==========================================
        // LOCALIDADES
        // ==========================================

        const resultados: {
            id: string;
            nombre: string;
            centroide: {
                lat: number | null;
                lon: number | null;
            };
        }[] = [];

        const porPagina = 500;
        let inicio = 0;

        while (true) {
            const { data, error } = await supabaseAdmin
                .from("geo_localidades")
                .select("id, nombre, latitud, longitud")
                .eq("activo", true)
                .eq("provincia_id", provincia)
                .order("nombre", { ascending: true })
                .order("id", { ascending: true })
                .range(inicio, inicio + porPagina - 1);

            if (error) throw error;

            const pagina = data ?? [];

            resultados.push(
                ...pagina.map((localidad) => ({
                    id: localidad.id,
                    nombre: localidad.nombre,
                    centroide: {
                        lat: localidad.latitud,
                        lon: localidad.longitud,
                    },
                }))
            );

            if (pagina.length < porPagina) break;

            inicio += pagina.length;
        }

        return NextResponse.json({
            resultados,
            total: resultados.length,
        });

    } catch (error) {
        console.error(
            "Error consultando catálogo geográfico:",
            error
        );

        return NextResponse.json(
            {
                error: "No se pudo consultar el catálogo geográfico",
            },
            { status: 502 }
        );
    }
}