import "server-only";

import { NextResponse } from "next/server";
import { supabaseAdmin } from "@/lib/supabaseAdmin";

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const HEADERS = { "Cache-Control": "private, no-store" };
const ESTADOS = ["pending", "started", "success", "rejected"] as const;
export type EstadoVU = (typeof ESTADOS)[number];

type Verificacion = {
  id: string;
  verification_id: string | null;
  link_id: string | null;
  link_url: string | null;
  status: EstadoVU;
  step: string | null;
  created_at: string;
  updated_at: string;
};
export type ConsultaVU = {
  existe: boolean;
  verificacion: Verificacion | null;
  puedeContinuarAlta: boolean;
  puede_actualizar: boolean;
  estado_generacion: string | null;
};
type ConfigVU = { base: string; clientId: string; secret: string };
type ErrorRPC = { code?: string };

export function esUUID(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

function esObjeto(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function esEstado(value: unknown): value is EstadoVU {
  return typeof value === "string" && (ESTADOS as readonly string[]).includes(value);
}

export function fallo(error: string, status: number) {
  return NextResponse.json({ error }, { status, headers: HEADERS });
}

// No devolver errores internos de PostgreSQL ni contenidos del proveedor al navegador.
export function errorRPC(error: ErrorRPC | null, operacion: string) {
  if (error?.code === "42501") return fallo("No tenés permiso para esta operación.", 403);
  if (error?.code === "23514" || error?.code === "23505") {
    return fallo("La operación no está habilitada o la verificación requiere revisión.", 409);
  }
  if (error?.code === "22023") return fallo("Datos de verificación inválidos.", 400);
  if (error?.code === "55P03" || error?.code === "40P01" || error?.code === "40001") {
    return fallo("La operación está siendo procesada. Consultá nuevamente.", 409);
  }
  console.error("VU RPC:", operacion, error?.code ?? "error_desconocido");
  return fallo("No se pudo procesar la verificación.", 500);
}

export function validarConsulta(value: unknown): value is ConsultaVU {
  if (
    !esObjeto(value) ||
    typeof value.existe !== "boolean" ||
    typeof value.puedeContinuarAlta !== "boolean" ||
    typeof value.puede_actualizar !== "boolean"
  ) return false;
  if (!value.existe) return value.verificacion === null;
  const v = value.verificacion;
  return esObjeto(v) && esUUID(v.id) && esEstado(v.status) &&
    (v.verification_id === null || esUUID(v.verification_id)) &&
    (v.link_id === null || esUUID(v.link_id)) &&
    (v.link_url === null || typeof v.link_url === "string");
}

export async function leerVU(usuarioId: string, operacionId: string) {
  return supabaseAdmin.rpc("vu_consultar_verificacion", {
    p_usuario_id: usuarioId,
    p_operacion_id: operacionId,
  });
}

export function respuestaEstado(consulta: ConsultaVU) {
  const { existe, verificacion, puedeContinuarAlta, estado_generacion } = consulta;
  const message = existe
    ? undefined
    : estado_generacion === "generando" || estado_generacion === "requiere_revision" || estado_generacion === "generado"
      ? "La generación está en curso o requiere revisión. No se generará otro enlace automáticamente."
      : "Esta operación todavía no tiene una verificación VU";
  return NextResponse.json(
    { existe, verificacion, puedeContinuarAlta, estado_generacion, ...(message ? { message } : {}) },
    { headers: HEADERS }
  );
}

// Las credenciales y el host son exclusivamente configuración del servidor.
export function configurarVU(): ConfigVU {
  const raw = process.env.VU_API_BASE_URL?.trim();
  const clientId = process.env.VU_CLIENT_ID;
  const secret = process.env.VU_CLIENT_SECRET;
  if (!raw || !clientId || !secret) throw new Error("VU_CONFIG");
  const url = new URL(raw);
  if (url.protocol !== "https:" || !url.hostname || url.username || url.password || url.search || url.hash) {
    throw new Error("VU_CONFIG");
  }
  return { base: raw.replace(/\/+$/, ""), clientId, secret };
}

async function obtenerToken(config: ConfigVU): Promise<string> {
  const basic = Buffer.from(`${config.clientId}:${config.secret}`, "utf8").toString("base64");
  const resp = await fetch(`${config.base}/oauth/token`, {
    method: "POST",
    headers: { Authorization: `Basic ${basic}`, "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "client_credentials" }),
    cache: "no-store",
    signal: AbortSignal.timeout(15000),
    redirect: "error",
  });
  if (!resp.ok) {
    console.error("VU OAuth HTTP:", resp.status);
    throw new Error("VU_OAUTH");
  }
  const datos: unknown = await resp.json();
  if (!esObjeto(datos) || typeof datos.access_token !== "string" || !datos.access_token.trim()) {
    throw new Error("VU_TOKEN");
  }
  return datos.access_token;
}

function enlaceValido(value: unknown): value is string {
  if (typeof value !== "string" || value.length > 8192 || /[\s\\\u0000-\u001f\u007f]/.test(value)) return false;
  try {
    const u = new URL(value);
    return value.startsWith("https://") && u.protocol === "https:" && Boolean(u.hostname) && !u.username && !u.password;
  } catch {
    return false;
  }
}

export async function generarEnVU(config: ConfigVU, operacionId: string) {
  const token = await obtenerToken(config);
  const resp = await fetch(`${config.base}/links`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      type: "FULL FLOW",
      externalUserId: operacionId,
      adaptiveFlow: true,
      metadata: { origen: "EAYA", tipo: "lead_producto", leadProductoId: operacionId },
    }),
    cache: "no-store",
    signal: AbortSignal.timeout(15000),
    redirect: "error",
  });
  if (!resp.ok) {
    console.error("VU Links HTTP:", resp.status);
    throw new Error("VU_LINK");
  }
  const datos: unknown = await resp.json();
  if (!esObjeto(datos) || !esUUID(datos.linkId) || !esUUID(datos.verificationId) || !enlaceValido(datos.linkUrl)) {
    throw new Error("VU_LINK_INVALIDO");
  }
  return { linkId: datos.linkId, verificationId: datos.verificationId, linkUrl: datos.linkUrl };
}

export async function consultarEnVU(config: ConfigVU, verificationId: string) {
  if (!esUUID(verificationId)) throw new Error("VU_ID");
  const token = await obtenerToken(config);
  const resp = await fetch(`${config.base}/verifications/${encodeURIComponent(verificationId)}`, {
    method: "GET",
    headers: { Authorization: `Bearer ${token}`, Accept: "application/json" },
    cache: "no-store",
    signal: AbortSignal.timeout(15000),
    redirect: "error",
  });
  if (!resp.ok) {
    console.error("VU estado HTTP:", resp.status);
    throw new Error("VU_ESTADO");
  }
  const datos: unknown = await resp.json();
  if (!esObjeto(datos) || !esEstado(datos.status)) throw new Error("VU_ESTADO_DESCONOCIDO");
  // No persistir el payload completo ni documentos o atributos de identidad.
  const paso = typeof datos.step === "string" ? datos.step.slice(0, 200) : null;
  return { estado: datos.status, paso };
}
