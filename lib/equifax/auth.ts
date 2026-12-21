
import "server-only";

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

let cachedToken: CachedToken | null = null;
let tokenRequest: Promise<string> | null = null;

function getRequiredEnv(name: string): string {
    const value = process.env[name]?.trim();

    if (!value) {
        throw new Error(
            `Variable de entorno Equifax faltante: ${name}`
        );
    }

    return value;
}

async function requestAccessToken(): Promise<string> {
    const baseUrl = getRequiredEnv("EQUIFAX_BASE_URL")
        .replace(/\/+$/, "");

    const ambiente = getRequiredEnv("EQUIFAX_ENVIRONMENT");

    if (
        ambiente !== "sandbox" ||
        baseUrl !== "https://api.sandbox.latam.equifax.com"
    ) {
        throw new Error(
            "Ambiente o URL de autenticación Equifax no habilitados"
        );
    }
    const clientId = getRequiredEnv("EQUIFAX_CLIENT_ID");
    const clientSecret = getRequiredEnv("EQUIFAX_CLIENT_SECRET");
    const scope = getRequiredEnv("EQUIFAX_SCOPE");

    const credentials = Buffer.from(
        `${clientId}:${clientSecret}`
    ).toString("base64");

    const body = new URLSearchParams({
        grant_type: "client_credentials",
        scope,
    });

    const response = await fetch(
        `${baseUrl.replace(/\/+$/, "")}/v2/oauth/token`,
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

    const data: EquifaxTokenResponse = await response.json();

    if (
        typeof data.access_token !== "string" ||
        !data.access_token ||
        typeof data.token_type !== "string" ||
        data.token_type.toLowerCase() !== "bearer" ||
        !Number.isFinite(data.expires_in) ||
        data.expires_in <= 0
    ) {
        throw new Error(
            "Equifax devolvió una respuesta OAuth inválida"
        );
    }

    const safetyMargin = Math.min(
        60,
        data.expires_in * 0.1
    );

    cachedToken = {
        accessToken: data.access_token,
        expiresAt:
            Date.now() +
            (data.expires_in - safetyMargin) * 1000,
    };

    return cachedToken.accessToken;
}

export async function getEquifaxAccessToken(): Promise<string> {
    if (process.env.EQUIFAX_ENABLED !== "true") {
        throw new Error("La integración Equifax está deshabilitada");
    }

    if (cachedToken && Date.now() < cachedToken.expiresAt) {
        return cachedToken.accessToken;
    }

    if (!tokenRequest) {
        tokenRequest = requestAccessToken().finally(() => {
            tokenRequest = null;
        });
    }

    return tokenRequest;
}

export function invalidateEquifaxToken(): void {
    cachedToken = null;
}
