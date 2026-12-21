"use client";

import { useEffect, useRef, useState } from "react";
import { supabase } from "@/lib/supabase";
import {
    ShieldCheck,
    AlertCircle,
    CheckCircle2,
    Loader2,
    RefreshCw,
} from "lucide-react";

type EstadoCrediticio =
    | "pendiente"
    | "consultando"
    | "completado"
    | "error"
    | "requiere_revision";

interface ResultadoCrediticio {
    success: true;
    ambiente: "sandbox";
    estado: EstadoCrediticio;
    verificacionId: string | null;
    intentoId?: string | null;
    decisionCrediticia: string | null;
    scoreCrediticio: number | null;
    codigoError?: string | null;
    fechaConsulta?: string | null;
    puedeConsultar: boolean;
    habilitaContratacion: false;
    simulado: true;
}

interface Props {
    leadProductoId: string;
}

const mensajes: Record<string, string> = {
    DISABLED: "La integración Equifax está deshabilitada.",
    UNAUTHORIZED: "La sesión no es válida.",
    FORBIDDEN: "No tenés permisos para consultar Veraz.",
    SANDBOX_RESTRICTED: "Operación no habilitada para Sandbox.",
    ENVIRONMENT_NOT_ALLOWED: "Ambiente Equifax no habilitado.",
    CONFIG_ERROR: "Configuración Equifax incompleta.",
    OAUTH_ERROR: "No se pudo autenticar con Equifax.",
    CONSULTATION_BLOCKED: "Existe una consulta en curso o pendiente de revisión.",
    REQUIRES_REVIEW: "La consulta requiere revisión.",
    PERSISTENCE_ERROR: "No se pudo confirmar el registro. No repetir la consulta.",
};

function esResultadoValido(
    data: any
): data is ResultadoCrediticio {
    return (
        data?.success === true &&
        data.ambiente === "sandbox" &&
        data.simulado === true &&
        data.habilitaContratacion === false &&
        typeof data.puedeConsultar === "boolean" &&
        [
            "pendiente",
            "consultando",
            "completado",
            "error",
            "requiere_revision",
        ].includes(data.estado) &&
        (
            data.estado !== "completado" ||
            (
                typeof data.decisionCrediticia === "string" &&
                Boolean(data.decisionCrediticia.trim()) &&
                typeof data.scoreCrediticio === "number" &&
                Number.isFinite(data.scoreCrediticio)
            )
        )
    );
}

async function obtenerToken() {
    const { data, error } =
        await supabase.auth.getSession();

    if (error || !data.session?.access_token) {
        throw new Error("La sesión no es válida.");
    }

    return data.session.access_token;
}

async function solicitarEstado(
    leadProductoId: string,
    signal: AbortSignal
): Promise<ResultadoCrediticio> {
    const token = await obtenerToken();

    const response = await fetch(
        `/api/equifax/estado?leadProductoId=${encodeURIComponent(leadProductoId)}`,
        {
            method: "GET",
            cache: "no-store",
            signal,
            headers: {
                Authorization: `Bearer ${token}`,
            },
        }
    );

    const data = await response.json();

    if (!response.ok || !esResultadoValido(data)) {
        throw new Error(
            mensajes[data?.codigo] ??
            "No se pudo confirmar el estado crediticio."
        );
    }

    return data;
}

export default function ValidacionCrediticia(
    props: Props
) {
    return (
        <PanelCrediticio
            key={props.leadProductoId}
            leadProductoId={props.leadProductoId}
        />
    );
}

function PanelCrediticio({ leadProductoId }: Props) {
    const [resultado, setResultado] =
        useState<ResultadoCrediticio | null>(null);

    const [cargando, setCargando] = useState(true);
    const [consultando, setConsultando] = useState(false);
    const [error, setError] = useState<string | null>(null);

    const ocupado = useRef(false);
    const controlador = useRef<AbortController | null>(null);

    useEffect(() => {
        const ctrl = new AbortController();
        controlador.current = ctrl;

        solicitarEstado(leadProductoId, ctrl.signal)
            .then((data) => {
                if (!ctrl.signal.aborted) {
                    setResultado(data);
                }
            })
            .catch((err) => {
                if (!ctrl.signal.aborted) {
                    setResultado(null);
                    setError(
                        err instanceof Error
                            ? err.message
                            : "No se pudo recuperar el estado."
                    );
                }
            })
            .finally(() => {
                if (!ctrl.signal.aborted) {
                    setCargando(false);
                }
            });

        return () => {
            controlador.current?.abort();
        };
    }, [leadProductoId]);

    async function actualizarEstado() {
        if (ocupado.current || cargando) return;

        ocupado.current = true;

        controlador.current?.abort();

        const ctrl = new AbortController();
        controlador.current = ctrl;

        setCargando(true);
        setResultado(null);
        setError(null);

        try {
            const data = await solicitarEstado(
                leadProductoId,
                ctrl.signal
            );

            if (!ctrl.signal.aborted) {
                setResultado(data);
            }
        } catch (err) {
            if (!ctrl.signal.aborted) {
                setError(
                    err instanceof Error
                        ? err.message
                        : "No se pudo recuperar el estado."
                );
            }
        } finally {
            ocupado.current = false;

            if (!ctrl.signal.aborted) {
                setCargando(false);
            }
        }
    }

    async function consultarVeraz() {
        if (
            ocupado.current ||
            cargando ||
            consultando ||
            resultado?.puedeConsultar !== true ||
            !["pendiente", "error"].includes(resultado.estado)
        ) {
            return;
        }

        ocupado.current = true;

        controlador.current?.abort();

        const ctrl = new AbortController();
        controlador.current = ctrl;

        setConsultando(true);
        setError(null);
        setResultado(null);

        let mensajeConsulta: string | null = null;

        try {
            const token = await obtenerToken();

            const response = await fetch(
                "/api/equifax/consultar",
                {
                    method: "POST",
                    cache: "no-store",
                    signal: ctrl.signal,
                    headers: {
                        "Content-Type": "application/json",
                        Authorization: `Bearer ${token}`,
                    },
                    body: JSON.stringify({
                        leadProductoId,
                    }),
                }
            );

            const data = await response.json();

            if (!response.ok || data?.success !== true) {
                mensajeConsulta =
                    mensajes[data?.codigo] ??
                    "No se pudo confirmar la consulta.";
            }
        } catch {
            mensajeConsulta =
                "No se pudo confirmar la ejecución. Verificá el estado antes de repetir.";
        }

        // Consultar únicamente el estado persistido.
        // Nunca repetir automáticamente el POST.

        try {
            if (!ctrl.signal.aborted) {
                const data = await solicitarEstado(
                    leadProductoId,
                    ctrl.signal
                );

                if (!ctrl.signal.aborted) {
                    setResultado(data);
                    setError(
                        data.estado === "completado"
                            ? null
                            : mensajeConsulta
                    );
                }
            }
        } catch {
            if (!ctrl.signal.aborted) {
                setResultado(null);
                setError(
                    "No se pudo confirmar el estado. Actualizalo antes de continuar."
                );
            }
        } finally {
            ocupado.current = false;

            if (!ctrl.signal.aborted) {
                setConsultando(false);
            }
        }
    }

    const procesando = cargando || consultando;

    const puedeConsultar =
        !procesando &&
        resultado?.puedeConsultar === true &&
        ["pendiente", "error"].includes(resultado.estado);

    const boton = {
        width: "100%", padding: "9px 10px", borderRadius: 8,
        fontSize: 12, fontWeight: 600, cursor: procesando ? "not-allowed" : "pointer",
        opacity: procesando ? 0.6 : 1,
    } as const;

    return (
        <section style={{ marginTop: 12, padding: 12, border: "1px solid #cbd5e1", borderRadius: 10, background: "#fff", color: "#0f172a", fontSize: 13, minWidth: 0 }}>
            <div style={{ display: "flex", alignItems: "center", gap: 8, flexWrap: "wrap" }}>
                <ShieldCheck size={20} color="#2563eb" />
                <div style={{ flex: 1 }}>
                    <strong style={{ fontSize: 13 }}>Validación crediticia</strong>
                    <div style={{ fontSize: 11, color: "#64748b", marginTop: 2 }}>Equifax · Veraz</div>
                </div>
                <span style={{ background: "#fef3c7", color: "#92400e", borderRadius: 12, padding: "3px 7px", fontSize: 10, fontWeight: 600 }}>Sandbox</span>
            </div>
            <div aria-live="polite" style={{ borderTop: "1px solid #e2e8f0", marginTop: 10, paddingTop: 10 }}>
                {procesando && <div style={{ display: "flex", alignItems: "center", gap: 6, color: "#1d4ed8" }}><Loader2 size={16} />{consultando ? "Consultando Equifax..." : "Recuperando estado..."}</div>}
                {error && <div style={{ display: "flex", gap: 6, padding: 8, background: "#fffbeb", color: "#92400e", borderRadius: 6 }}><AlertCircle size={16} style={{ flexShrink: 0 }} /><span>{error}</span></div>}
                {!procesando && resultado && <>
                    {resultado.estado === "pendiente" && <div style={{ color: "#475569" }}>Pendiente de consulta crediticia.</div>}
                    {resultado.estado === "consultando" && <div style={{ color: "#1d4ed8" }}>Consulta en proceso. Actualizá el estado.</div>}
                    {resultado.estado === "completado" && <>
                        <div style={{ display: "grid", gridTemplateColumns: "minmax(0, 1fr) auto", gap: 10, alignItems: "center", background: "#f8fafc", borderRadius: 8, padding: 10 }}>
                            <div style={{ minWidth: 0 }}>
                                <div style={{ fontSize: 11, color: "#64748b" }}>Decisión simulada</div>
                                <div style={{ fontSize: 14, fontWeight: 700, marginTop: 4, overflowWrap: "anywhere" }}>{resultado.decisionCrediticia}</div>
                            </div>
                            <div style={{ textAlign: "right" }}>
                                <div style={{ fontSize: 11, color: "#64748b" }}>Score simulado</div>
                                <div style={{ fontSize: 24, fontWeight: 700, lineHeight: 1.2 }}>{resultado.scoreCrediticio}</div>
                            </div>
                        </div>
                        <div style={{ display: "flex", alignItems: "center", gap: 5, marginTop: 8, fontSize: 11, color: "#166534" }}><CheckCircle2 size={14} />Consulta completada</div>
                    </>}
                    {resultado.estado === "error" && <div style={{ color: "#991b1b" }}>No se pudo completar la consulta. {resultado.puedeConsultar ? "Se permite un nuevo intento." : "No se permite reintentar."}</div>}
                    {resultado.estado === "requiere_revision" && <div style={{ color: "#92400e" }}>Consulta pendiente de revisión. No se permite generar una nueva consulta.</div>}
                </>}
            </div>
            <div style={{ display: "grid", gap: 6, marginTop: 10 }}>
                {puedeConsultar && <button type="button" onClick={consultarVeraz} disabled={procesando} style={{ ...boton, background: "#2563eb", color: "#fff", border: "1px solid #2563eb" }}>{resultado?.estado === "error" ? "Reintentar consulta" : "Consultar Veraz"}</button>}
                <button type="button" onClick={actualizarEstado} disabled={procesando} style={{ ...boton, display: "flex", alignItems: "center", justifyContent: "center", gap: 6, background: "#fff", color: "#475569", border: "1px solid #cbd5e1" }}><RefreshCw size={13} />Actualizar estado</button>
            </div>
            <div style={{ borderTop: "1px solid #e2e8f0", marginTop: 10, paddingTop: 8, fontSize: 11, lineHeight: 1.4, color: "#92400e" }}>Resultado de prueba. No habilita contrataciones reales.</div>
        </section>
    );
}
