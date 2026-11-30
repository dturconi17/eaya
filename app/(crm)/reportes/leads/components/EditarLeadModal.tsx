"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import { supabase } from "@/lib/supabase";

type Campos = { nombre: string; apellido: string; numeroDocumento: string; celular: string };
type Lead = Omit<Campos, "celular"> & {
    id: string; celular: string | null; tipoDocumento: string;
    rol: string; identidadBloqueada: boolean;
    permisos: Record<keyof Campos, boolean>;
};
const campos = ["nombre", "apellido", "numeroDocumento", "celular"] as const;
const etiquetas = { nombre: "Nombre", apellido: "Apellido", numeroDocumento: "Número de documento", celular: "Teléfono celular" };
const control = { width: "100%", boxSizing: "border-box" as const, padding: 12, border: "1px solid #d1d5db", borderRadius: 8, fontSize: 14 };
async function solicitar(id: string, init?: RequestInit) {
    const { data: { session }, error } = await supabase.auth.getSession();
    if (error || !session?.access_token) throw new Error("Tu sesión expiró. Volvé a ingresar.");
    const res = await fetch(`/api/reportes/leads/${encodeURIComponent(id)}`, {
        ...init, cache: "no-store", headers: { Authorization: `Bearer ${session.access_token}`, "Content-Type": "application/json" }
    });
    const json = await res.json();
    if (!res.ok || json.ok !== true) throw new Error(json.error || "No se pudo procesar la solicitud");
    return json;
}
export default function EditarLeadModal({ leadId, onClose, onSaved }: {
    leadId: string; onClose: () => void; onSaved: (modificado: boolean) => Promise<void>;
}) {
    const dialog = useRef<HTMLDialogElement>(null);
    const enviando = useRef(false);
    const [lead, setLead] = useState<Lead | null>(null);
    const [valores, setValores] = useState<Campos>({ nombre: "", apellido: "", numeroDocumento: "", celular: "" });
    const [motivo, setMotivo] = useState("");
    const [cargando, setCargando] = useState(true);
    const [guardando, setGuardando] = useState(false);
    const [error, setError] = useState("");
    useEffect(() => {
        const elemento = dialog.current;
        elemento?.showModal();
        return () => elemento?.close();
    }, []);
    useEffect(() => {
        const controller = new AbortController();
        let activo = true;
        setCargando(true); setError(""); setLead(null);
        solicitar(leadId, { signal: controller.signal }).then(json => {
            if (!activo) return;
            const datos: Lead = json.lead;
            setLead(datos);
            setValores({ nombre: datos.nombre, apellido: datos.apellido, numeroDocumento: datos.numeroDocumento, celular: datos.celular ?? "" });
        }).catch(err => { if (activo) setError(err instanceof Error ? err.message : "Error cargando el cliente"); })
          .finally(() => { if (activo) setCargando(false); });
        return () => { activo = false; controller.abort(); };
    }, [leadId]);
    const cambios: Record<string, string> = {};
    if (lead) for (const campo of campos) {
        if (lead.permisos[campo] && valores[campo].trim() !== (lead[campo] ?? "")) {
            cambios[campo === "numeroDocumento" ? "numero_documento" : campo] = valores[campo].trim();
        }
    }
    const hayCambios = Object.keys(cambios).length > 0;
    async function guardar(e: FormEvent<HTMLFormElement>) {
        e.preventDefault();
        if (!lead || enviando.current || !hayCambios || !motivo.trim()) return;
        enviando.current = true; setGuardando(true); setError("");
        try {
            const resultado = await solicitar(leadId, { method: "PATCH", body: JSON.stringify({ cambios, motivo: motivo.trim() }) });
            await onSaved(resultado.modificado === true);
        } catch (err) {
            setError(err instanceof Error ? err.message : "No se pudo guardar");
        } finally { enviando.current = false; setGuardando(false); }
    }
    return (
        <dialog ref={dialog} aria-labelledby="editar-lead-titulo" onCancel={e => { e.preventDefault(); if (!enviando.current) onClose(); }}
            style={{ width: "min(580px, 92vw)", maxHeight: "90vh", overflowY: "auto", border: "1px solid #d1d5db", borderRadius: 14, padding: 24, color: "#111827", background: "white", boxShadow: "0 20px 70px #0004" }}>
            <style>{`dialog::backdrop { background: rgba(15,23,42,.55); }`}</style>
            <h2 id="editar-lead-titulo" style={{ marginTop: 0 }}>Editar lead</h2>
            <p style={{ color: "#6b7280", fontSize: 14 }}>Actualización de datos personales</p>
            {cargando && <p role="status">Consultando datos y permisos...</p>}
            {error && <p role="alert" style={{ background: "#fee2e2", color: "#991b1b", padding: 12, borderRadius: 8 }}>{error}</p>}
            {lead && <form onSubmit={guardar}>
                {(lead.identidadBloqueada || lead.rol === "vendedor") && <p style={{ background: "#fef3c7", padding: 12, borderRadius: 8, color: "#92400e", fontSize: 13 }}>{lead.identidadBloqueada ? "Identidad protegida por una verificación u operación comercial. Solo se puede modificar el teléfono." : "Como vendedor, solo podés modificar el teléfono."}</p>}
                <fieldset disabled={guardando} style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }}>
                    <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(min(100%, 210px), 1fr))", gap: 16 }}>
                        {campos.map(campo => <label key={campo} style={{ display: "grid", gap: 6, fontSize: 14 }}>
                            {etiquetas[campo]}{!lead.permisos[campo] && " (protegido)"}
                            <input style={{ ...control, background: lead.permisos[campo] ? "white" : "#f3f4f6" }} value={valores[campo]} disabled={!lead.permisos[campo]} type={campo === "celular" ? "tel" : "text"} maxLength={campo === "nombre" || campo === "apellido" ? 150 : 30} onChange={e => setValores(prev => ({ ...prev, [campo]: e.target.value }))} />
                        </label>)}
                        <label style={{ display: "grid", gap: 6, fontSize: 14 }}>Tipo de documento<input style={{ ...control, background: "#f3f4f6" }} value={lead.tipoDocumento} disabled /></label>
                    </div>
                    <label style={{ display: "grid", gap: 6, marginTop: 18, fontSize: 14 }}>Motivo de la modificación *
                        <textarea style={control} rows={3} required maxLength={1000} value={motivo} onChange={e => setMotivo(e.target.value)} />
                    </label>
                </fieldset>
                <p style={{ color: "#6b7280", fontSize: 13 }}>Los cambios quedarán registrados en el historial del cliente.</p>
                <div style={{ display: "flex", justifyContent: "flex-end", gap: 10, flexWrap: "wrap" }}>
                    <button
    type="button"
    disabled={guardando}
    onClick={onClose}
    style={{
        ...control,
        width: "auto",
        background: "#f3f4f6",
        color: "#374151",
        fontWeight: 600,
    }}
>
    Cancelar
</button>
                    <button type="submit" disabled={guardando || !hayCambios || !motivo.trim() || Object.values(cambios).some(v => !v)} style={{ ...control, width: "auto", background: "#2563eb", color: "white", opacity: guardando || !hayCambios || !motivo.trim() || Object.values(cambios).some(v => !v) ? .5 : 1 }}>{guardando ? "Guardando..." : "Guardar cambios"}</button>
                </div>
            </form>}
            {!lead && <button type="button" onClick={onClose} style={{ ...control, width: "auto" }}>Cerrar</button>}
        </dialog>
    );
}
