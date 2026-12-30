import "server-only";

import { createHash } from "node:crypto";

import {
    getEquifaxOAuthConfig,
    type EquifaxOAuthRuntimeConfig,
} from "./config";

// ======================================================
// EAYA - Equifax / Veraz
// Autenticación OAuth centralizada
// ======================================================

interface EquifaxTokenResponse {
    access_token: string;
    token_type: string;
    expires_in: number;
    scope?: string;
}

interface CachedToken {
    accessToken: string;
    expiresAt: number;
}

// ======================================================
// Caché de autenticación
// ======================================================

const cachedTokens = new Map<string, CachedToken>();

const tokenRequests = new Map<string, Promise<string>>();

let cacheGeneration = 0;

// ======================================================
// Identificación de la configuración OAuth
// ======================================================

function getTokenCacheKey(
    config: EquifaxOAuthRuntimeConfig
): string {

    return createHash("sha256")
        .update(
            JSON.stringify([
                config.environment,
                config.oauth.tokenUrl,
                config.oauth.clientId,
                config.oauth.clientSecret,
                config.oauth.scope,
            ])
        )
        .digest("hex");
}

// ======================================================
// Solicitud de token OAuth
// ======================================================

async function requestAccessToken(
    config: EquifaxOAuthRuntimeConfig
): Promise<CachedToken> {

    const {
        clientId,
        clientSecret,
        scope,
        tokenUrl,
    } = config.oauth;

    const credentials = Buffer.from(
        `${clientId}:${clientSecret}`
    ).toString("base64");

    const body = new URLSearchParams({
        grant_type: "client_credentials",
        scope,
    });

    const response = await fetch(
        tokenUrl,
        {
            method: "POST",

            headers: {
                Authorization: `Basic ${credentials}`,

                "Content-Type":
                    "application/x-www-form-urlencoded",

                Accept: "application/json",
            },

            body: body.toString(),

            cache: "no-store",

            redirect: "error",

            signal: AbortSignal.timeout(15000),
        }
    );

    if (!response.ok) {
        throw new Error(
            `Error de autenticación Equifax: HTTP ${response.status}`
        );
    }

    const data: EquifaxTokenResponse =
        await response.json();

    if (
        !data ||
        typeof data.access_token !== "string" ||
        !data.access_token.trim() ||
        typeof data.token_type !== "string" ||
        data.token_type.toLowerCase() !== "bearer" ||
        !Number.isFinite(data.expires_in) ||
        data.expires_in <= 0
    ) {
        throw new Error(
            "Equifax devolvió una respuesta OAuth inválida"
        );
    }

    // Renovar el token antes de su vencimiento.

    const safetyMargin = Math.min(
        60,
        data.expires_in * 0.1
    );

    return {
        accessToken: data.access_token,

        expiresAt:
            Date.now() +
            (data.expires_in - safetyMargin) * 1000,
    };
}

// ======================================================
// Obtener token de acceso
// ======================================================

export async function getEquifaxAccessToken():
    Promise<string> {

    // Validar siempre la configuración antes
    // de recuperar un token almacenado.

    const config = getEquifaxOAuthConfig();

    const cacheKey = getTokenCacheKey(config);

    const cachedToken = cachedTokens.get(cacheKey);

    // 1. Reutilizar token vigente.

    if (
        cachedToken &&
        Date.now() < cachedToken.expiresAt
    ) {
        return cachedToken.accessToken;
    }

    // 2. Eliminar token vencido.

    if (cachedToken) {
        cachedTokens.delete(cacheKey);
    }

    // 3. Reutilizar una solicitud OAuth en curso.

    const existingRequest =
        tokenRequests.get(cacheKey);

    if (existingRequest) {
        return existingRequest;
    }

    // 4. Registrar la generación actual de caché.

    const generation = cacheGeneration;

    // 5. Solicitar un nuevo token.

    const tokenRequest = requestAccessToken(config)

        .then((token) => {

            if (generation !== cacheGeneration) {
                throw new Error(
                    "La autenticación Equifax fue invalidada"
                );
            }

            cachedTokens.set(cacheKey, token);

            return token.accessToken;
        })

        .finally(() => {

            if (
                tokenRequests.get(cacheKey) ===
                tokenRequest
            ) {
                tokenRequests.delete(cacheKey);
            }
        });

    tokenRequests.set(cacheKey, tokenRequest);

    return tokenRequest;
}

// ======================================================
// Invalidación de tokens
// ======================================================

export function invalidateEquifaxToken(): void {

    cacheGeneration += 1;

    cachedTokens.clear();

    tokenRequests.clear();
}
