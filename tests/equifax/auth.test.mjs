import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";

import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";

// ======================================================
// EAYA - Equifax
// EQ-03C.2 - QA automatizado de autenticación OAuth
// ======================================================

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";

const TOKEN_URL =
    "https://api.sandbox.latam.equifax.com/v2/oauth/token";

const DEFAULT_ENV = {

    EQUIFAX_ENABLED: "true",
    EQUIFAX_ENVIRONMENT: "sandbox",

    EQUIFAX_ALLOWED_TEST_SUPABASE_REF: TEST_REF,

    NEXT_PUBLIC_SUPABASE_URL:
        `https://${TEST_REF}.supabase.co`,

    VERCEL_ENV: "preview",

    EQUIFAX_BASE_URL:
        "https://api.sandbox.latam.equifax.com",

    EQUIFAX_CLIENT_ID: "fake-client-id",
    EQUIFAX_CLIENT_SECRET: "fake-client-secret",
    EQUIFAX_SCOPE: "fake-scope",

    EQUIFAX_PRODUCT_NAME: "fake-product",
    EQUIFAX_PRODUCT_ORCH: "fake-orchestration",
    EQUIFAX_CONFIGURATION: "fake-configuration",
    EQUIFAX_CUSTOMER: "fake-customer",
    EQUIFAX_MODEL: "fake-model",

    EQUIFAX_SANDBOX_CLIENT_ID:
        "11111111-1111-4111-8111-111111111111",

    EQUIFAX_SANDBOX_OPERATION_ID:
        "22222222-2222-4222-8222-222222222222",

    EQUIFAX_SANDBOX_ENTITY_KEY: "987654321",
};
// ======================================================
// Configuración ficticia TEST / UAT
// EQ-04.3.5
// ======================================================

const UAT_TOKEN_URL =
    "https://api.uat.latam.equifax.com/v2/oauth/token";

const UAT_SCOPE =
    "https://api.latam.equifax.com/business/" +
    "interconnect/v1/decision-orchestrations";

const UAT_ENV = {

    EQUIFAX_ENVIRONMENT: "test",

    EQUIFAX_TEST_BASE_URL:
        "https://api.uat.latam.equifax.com",

    EQUIFAX_TEST_CLIENT_ID:
        "fake-uat-client-id",

    EQUIFAX_TEST_CLIENT_SECRET:
        "fake-uat-client-secret",

    EQUIFAX_TEST_SCOPE: UAT_SCOPE,
};
// ======================================================
// Compilar los módulos TypeScript
// ======================================================

const currentDir = path.dirname(
    fileURLToPath(import.meta.url)
);

function compileModule(filename) {

    const sourcePath = path.resolve(
        currentDir,
        "../../lib/equifax",
        filename
    );

    const source = fs.readFileSync(
        sourcePath,
        "utf8"
    );

    return ts.transpileModule(source, {

        compilerOptions: {
            module: ts.ModuleKind.CommonJS,
            target: ts.ScriptTarget.ES2022,
        },

    }).outputText;
}

const compiledConfig = compileModule("config.ts");
const compiledAuth = compileModule("auth.ts");

// ======================================================
// Respuesta OAuth simulada
// ======================================================

function oauthResponse(
    token = "fake-access-token",
    expiresIn = 3600
) {

    return {
        ok: true,
        status: 200,

        async json() {
            return {
                access_token: token,
                token_type: "Bearer",
                expires_in: expiresIn,
            };
        },
    };
}

// ======================================================
// Promesa controlada para pruebas de concurrencia
// ======================================================

function deferred() {

    let resolve;
    let reject;

    const promise = new Promise((res, rej) => {
        resolve = res;
        reject = rej;
    });

    return {
        promise,
        resolve,
        reject,
    };
}

// ======================================================
// Entorno aislado de pruebas
// ======================================================

function createHarness(overrides = {}) {

    const env = {
        ...DEFAULT_ENV,
        ...overrides,
    };

    const calls = [];

    let currentTime = 1700000000000;

    let fetchHandler = async () =>
        oauthResponse();

    class MockDate extends Date {

        static now() {
            return currentTime;
        }
    }

    const configModule = {
        exports: {},
    };

    const configContext = vm.createContext({

        module: configModule,
        exports: configModule.exports,

        process: { env },

        URL,

        require(name) {

            if (name === "server-only") {
                return {};
            }

            throw new Error(
                `Dependencia no permitida: ${name}`
            );
        },
    });

    vm.runInContext(
        compiledConfig,
        configContext
    );

    const authModule = {
        exports: {},
    };

    const authContext = vm.createContext({

        module: authModule,
        exports: authModule.exports,

        process: { env },

        URL,
        URLSearchParams,
        Buffer,
        AbortSignal,

        Date: MockDate,

        async fetch(url, options) {

            calls.push({
                url,
                options,
            });

            return fetchHandler(url, options);
        },

        require(name) {

            if (name === "server-only") {
                return {};
            }

            if (name === "node:crypto") {
                return { createHash };
            }

            if (name === "./config") {
                return configModule.exports;
            }

            throw new Error(
                `Dependencia no permitida: ${name}`
            );
        },
    });

    vm.runInContext(
        compiledAuth,
        authContext
    );

    return {

        auth: authModule.exports,
        config: configModule.exports,

        env,
        calls,

        advanceTime(milliseconds) {
            currentTime += milliseconds;
        },

        setFetchHandler(handler) {
            fetchHandler = handler;
        },
    };
}

// ======================================================
// 01 a 03 - Autenticación OAuth
// ======================================================

test("01 - Autenticación OAuth exitosa", async () => {

    const h = createHarness();

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "fake-access-token");
    assert.equal(h.calls.length, 1);
});

test("02 - URL y método OAuth correctos", async () => {

    const h = createHarness();

    await h.auth.getEquifaxAccessToken();

    const request = h.calls[0];

    assert.equal(request.url, TOKEN_URL);
    assert.equal(request.options.method, "POST");
    assert.equal(request.options.cache, "no-store");
    assert.equal(request.options.redirect, "error");
});

test("03 - Headers y body OAuth correctos", async () => {

    const h = createHarness();

    await h.auth.getEquifaxAccessToken();

    const options = h.calls[0].options;

    const expectedCredentials = Buffer.from(
        "fake-client-id:fake-client-secret"
    ).toString("base64");

    assert.equal(
        options.headers.Authorization,
        `Basic ${expectedCredentials}`
    );

    assert.equal(
        options.headers["Content-Type"],
        "application/x-www-form-urlencoded"
    );

    assert.equal(
        options.headers.Accept,
        "application/json"
    );

    const body = new URLSearchParams(
        options.body
    );

    assert.equal(
        body.get("grant_type"),
        "client_credentials"
    );

    assert.equal(
        body.get("scope"),
        "fake-scope"
    );
});

// ======================================================
// 04 a 06 - Caché y vencimiento
// ======================================================

test("04 - Reutilización de token vigente", async () => {

    const h = createHarness();

    const first =
        await h.auth.getEquifaxAccessToken();

    const second =
        await h.auth.getEquifaxAccessToken();

    assert.equal(first, second);
    assert.equal(h.calls.length, 1);
});

test("05 - Renovación de token vencido", async () => {

    const h = createHarness();

    await h.auth.getEquifaxAccessToken();

    h.advanceTime(3600000);

    h.setFetchHandler(async () =>
        oauthResponse("renewed-token")
    );

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "renewed-token");
    assert.equal(h.calls.length, 2);
});

test("06 - Renovación anticipada del token", async () => {

    const h = createHarness();

    h.setFetchHandler(async () =>
        oauthResponse("short-token", 100)
    );

    await h.auth.getEquifaxAccessToken();

    h.advanceTime(89000);

    await h.auth.getEquifaxAccessToken();

    assert.equal(h.calls.length, 1);

    h.advanceTime(2000);

    h.setFetchHandler(async () =>
        oauthResponse("new-short-token", 100)
    );

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "new-short-token");
    assert.equal(h.calls.length, 2);
});

// ======================================================
// 07 a 08 - Concurrencia
// ======================================================

test("07 - Cinco solicitudes comparten OAuth", async () => {

    const h = createHarness();

    const pending = deferred();

    h.setFetchHandler(() => pending.promise);

    const requests = Array.from(
        { length: 5 },
        () => h.auth.getEquifaxAccessToken()
    );

    assert.equal(h.calls.length, 1);

    pending.resolve(
        oauthResponse("shared-token")
    );

    const tokens = await Promise.all(requests);

    assert.equal(tokens.length, 5);

    assert.ok(
        tokens.every(
            token => token === "shared-token"
        )
    );

    assert.equal(h.calls.length, 1);
});

test("08 - Credenciales concurrentes aisladas", async () => {

    const h = createHarness();

    const firstPending = deferred();
    const secondPending = deferred();

    h.setFetchHandler(
        () => firstPending.promise
    );

    const first =
        h.auth.getEquifaxAccessToken();

    h.env.EQUIFAX_CLIENT_SECRET =
        "rotated-secret";

    h.setFetchHandler(
        () => secondPending.promise
    );

    const second =
        h.auth.getEquifaxAccessToken();

    assert.equal(h.calls.length, 2);

    secondPending.resolve(
        oauthResponse("second-token")
    );

    firstPending.resolve(
        oauthResponse("first-token")
    );

    assert.equal(await first, "first-token");
    assert.equal(await second, "second-token");

    assert.equal(
        await h.auth.getEquifaxAccessToken(),
        "second-token"
    );

    assert.equal(h.calls.length, 2);
});

// ======================================================
// 09 a 11 - Rotación de credenciales
// ======================================================

const rotationCases = [

    {
        number: "09",
        name: "Cambio de Client ID",
        variable: "EQUIFAX_CLIENT_ID",
        value: "new-client-id",
    },

    {
        number: "10",
        name: "Rotación de Client Secret",
        variable: "EQUIFAX_CLIENT_SECRET",
        value: "new-client-secret",
    },

    {
        number: "11",
        name: "Cambio de scope",
        variable: "EQUIFAX_SCOPE",
        value: "new-scope",
    },
];

for (const item of rotationCases) {

    test(`${item.number} - ${item.name}`, async () => {

        const h = createHarness();

        await h.auth.getEquifaxAccessToken();

        h.env[item.variable] = item.value;

        h.setFetchHandler(async () =>
            oauthResponse("rotated-token")
        );

        const token =
            await h.auth.getEquifaxAccessToken();

        assert.equal(token, "rotated-token");
        assert.equal(h.calls.length, 2);
    });
}

// ======================================================
// 12 a 16 - Protección de ambientes
// ======================================================

const blockedCases = [

    {
        number: "12",
        name: "Integración deshabilitada",
        variable: "EQUIFAX_ENABLED",
        value: "false",
        code: "DISABLED",
    },

{
    number: "13",
    name: "Ambiente TEST sin configuración OAuth",
    variable: "EQUIFAX_ENVIRONMENT",
    value: "test",
    code: "CONFIG_ERROR",
},

    {
        number: "14",
        name: "Ambiente LIVE bloqueado",
        variable: "EQUIFAX_ENVIRONMENT",
        value: "live",
        code: "ENVIRONMENT_NOT_ALLOWED",
    },

    {
        number: "15",
        name: "Vercel Production bloqueado",
        variable: "VERCEL_ENV",
        value: "production",
        code: "DATABASE_ENVIRONMENT_MISMATCH",
    },

    {
        number: "16",
        name: "Supabase no autorizado",
        variable: "NEXT_PUBLIC_SUPABASE_URL",
        value:
            "https://abcdefghijklmnopqrst.supabase.co",
        code: "DATABASE_ENVIRONMENT_MISMATCH",
    },
];

for (const item of blockedCases) {

    test(`${item.number} - ${item.name}`, async () => {

        const h = createHarness();

        // Obtener primero un token válido.
        await h.auth.getEquifaxAccessToken();

        // Modificar la configuración con
        // un token todavía vigente en caché.

        h.env[item.variable] = item.value;

        await assert.rejects(

            () => h.auth.getEquifaxAccessToken(),

            error =>
                error.name === "EquifaxConfigError" &&
                error.code === item.code
        );

        // No debe producirse otra llamada HTTP.

        assert.equal(h.calls.length, 1);
    });
}

// ======================================================
// 17 a 22 - Respuestas inválidas del proveedor
// ======================================================

test("17 - Error HTTP 401", async () => {

    const h = createHarness();

    h.setFetchHandler(async () => ({
        ok: false,
        status: 401,
    }));

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        /HTTP 401/
    );

    assert.equal(h.calls.length, 1);
});

test("18 - Error HTTP 500", async () => {

    const h = createHarness();

    h.setFetchHandler(async () => ({
        ok: false,
        status: 500,
    }));

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        /HTTP 500/
    );
});

test("19 - Error de red", async () => {

    const h = createHarness();

    h.setFetchHandler(async () => {
        throw new Error("Simulated network error");
    });

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        /Simulated network error/
    );
});

const invalidResponses = [

    {
        number: "20",
        name: "Token vacío",
        data: {
            access_token: "",
            token_type: "Bearer",
            expires_in: 3600,
        },
    },

    {
        number: "21",
        name: "Tipo de token inválido",
        data: {
            access_token: "fake-token",
            token_type: "Basic",
            expires_in: 3600,
        },
    },

    {
        number: "22",
        name: "Vencimiento inválido",
        data: {
            access_token: "fake-token",
            token_type: "Bearer",
            expires_in: 0,
        },
    },
];

for (const item of invalidResponses) {

    test(`${item.number} - ${item.name}`, async () => {

        const h = createHarness();

        h.setFetchHandler(async () => ({

            ok: true,
            status: 200,

            async json() {
                return item.data;
            },
        }));

        await assert.rejects(
            () => h.auth.getEquifaxAccessToken(),
            /respuesta OAuth inválida/
        );
    });
}

// ======================================================
// 23 a 25 - Invalidación y recuperación
// ======================================================

test("23 - Invalidación de token almacenado", async () => {

    const h = createHarness();

    await h.auth.getEquifaxAccessToken();

    h.auth.invalidateEquifaxToken();

    h.setFetchHandler(async () =>
        oauthResponse("fresh-token")
    );

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "fresh-token");
    assert.equal(h.calls.length, 2);
});

test("24 - Recuperación después de error OAuth", async () => {

    const h = createHarness();

    h.setFetchHandler(async () => ({
        ok: false,
        status: 401,
    }));

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        /HTTP 401/
    );

    h.setFetchHandler(async () =>
        oauthResponse("recovered-token")
    );

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "recovered-token");
    assert.equal(h.calls.length, 2);
});

test("25 - Invalidación durante solicitud OAuth", async () => {

    const h = createHarness();

    const pending = deferred();

    h.setFetchHandler(
        () => pending.promise
    );

    const first =
        h.auth.getEquifaxAccessToken();

    const rejected = assert.rejects(
        first,
        /autenticación Equifax fue invalidada/
    );

    h.auth.invalidateEquifaxToken();

    h.setFetchHandler(async () =>
        oauthResponse("valid-new-token")
    );

    const second =
        await h.auth.getEquifaxAccessToken();

    pending.resolve(
        oauthResponse("obsolete-token")
    );

    await rejected;

    assert.equal(second, "valid-new-token");

    assert.equal(
        await h.auth.getEquifaxAccessToken(),
        "valid-new-token"
    );

    assert.equal(h.calls.length, 2);
});

// ======================================================
// 26 a 45 - Autenticación OAuth TEST / UAT
// EQ-04.3.5
// ======================================================

test("26 - Autenticación OAuth TEST exitosa", async () => {

    const h = createHarness(UAT_ENV);

    h.setFetchHandler(async () =>
        oauthResponse("fake-uat-token")
    );

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "fake-uat-token");
    assert.equal(h.calls.length, 1);
});

test("27 - Endpoint OAuth TEST autorizado", async () => {

    const h = createHarness(UAT_ENV);

    await h.auth.getEquifaxAccessToken();

    const request = h.calls[0];

    assert.equal(request.url, UAT_TOKEN_URL);
    assert.equal(request.options.method, "POST");
    assert.equal(request.options.redirect, "error");
    assert.equal(request.options.cache, "no-store");
});

test("28 - Credenciales y scope TEST correctos", async () => {

    const h = createHarness(UAT_ENV);

    await h.auth.getEquifaxAccessToken();

    const options = h.calls[0].options;

    const expectedCredentials = Buffer.from(
        "fake-uat-client-id:fake-uat-client-secret"
    ).toString("base64");

    assert.equal(
        options.headers.Authorization,
        `Basic ${expectedCredentials}`
    );

    assert.equal(
        options.headers["Content-Type"],
        "application/x-www-form-urlencoded"
    );

    const body = new URLSearchParams(options.body);

    assert.equal(
        body.get("grant_type"),
        "client_credentials"
    );

    assert.equal(
        body.get("scope"),
        UAT_SCOPE
    );
});

// ======================================================
// Variables TEST obligatorias
// ======================================================

const missingUatVariables = [
    "EQUIFAX_TEST_BASE_URL",
    "EQUIFAX_TEST_CLIENT_ID",
    "EQUIFAX_TEST_CLIENT_SECRET",
    "EQUIFAX_TEST_SCOPE",
];

for (const [index, variable] of
    missingUatVariables.entries()) {

    test(
        `${29 + index} - Variable TEST faltante: ${variable}`,
        async () => {

            const h = createHarness({
                ...UAT_ENV,
                [variable]: undefined,
            });

            await assert.rejects(
                () => h.auth.getEquifaxAccessToken(),
                error =>
                    error.name === "EquifaxConfigError" &&
                    error.code === "CONFIG_ERROR"
            );

            assert.equal(h.calls.length, 0);
        }
    );
}

// ======================================================
// Protección de endpoints TEST
// ======================================================

const invalidUatUrls = [
    "https://api.latam.equifax.com",
    "https://api.sandbox.latam.equifax.com",
    "http://api.uat.latam.equifax.com",
    "https://api.uat.latam.equifax.com.example.com",
];

for (const [index, url] of invalidUatUrls.entries()) {

    test(
        `${33 + index} - URL TEST no autorizada`,
        async () => {

            const h = createHarness({
                ...UAT_ENV,
                EQUIFAX_TEST_BASE_URL: url,
            });

            await assert.rejects(
                () => h.auth.getEquifaxAccessToken(),
                error =>
                    error.name === "EquifaxConfigError" &&
                    error.code === "ENVIRONMENT_NOT_ALLOWED"
            );

            assert.equal(h.calls.length, 0);
        }
    );
}

test("37 - Scope TEST incorrecto", async () => {

    const h = createHarness({
        ...UAT_ENV,
        EQUIFAX_TEST_SCOPE: "unauthorized-scope",
    });

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "CONFIG_ERROR"
    );

    assert.equal(h.calls.length, 0);
});

test("38 - OAuth TEST desde Vercel Production", async () => {

    const h = createHarness({
        ...UAT_ENV,
        VERCEL_ENV: "production",
    });

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "DATABASE_ENVIRONMENT_MISMATCH"
    );

    assert.equal(h.calls.length, 0);
});

test("39 - OAuth TEST desde Supabase no autorizado", async () => {

    const h = createHarness({
        ...UAT_ENV,

        NEXT_PUBLIC_SUPABASE_URL:
            "https://abcdefghijklmnopqrst.supabase.co",
    });

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "DATABASE_ENVIRONMENT_MISMATCH"
    );

    assert.equal(h.calls.length, 0);
});

test("40 - OAuth TEST sin fallback a Sandbox", async () => {

    const h = createHarness({
        ...UAT_ENV,

        EQUIFAX_TEST_CLIENT_ID: undefined,
        EQUIFAX_TEST_CLIENT_SECRET: undefined,
    });

    assert.ok(h.env.EQUIFAX_CLIENT_ID);
    assert.ok(h.env.EQUIFAX_CLIENT_SECRET);

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "CONFIG_ERROR"
    );

    assert.equal(h.calls.length, 0);
});

test("41 - Caché TEST independiente de Sandbox", async () => {

    const h = createHarness({
        ...UAT_ENV,
        EQUIFAX_ENVIRONMENT: "sandbox",
    });

    h.setFetchHandler(async () =>
        oauthResponse("sandbox-token")
    );

    const sandboxToken =
        await h.auth.getEquifaxAccessToken();

    h.env.EQUIFAX_ENVIRONMENT = "test";

    h.setFetchHandler(async () =>
        oauthResponse("uat-token")
    );

    const uatToken =
        await h.auth.getEquifaxAccessToken();

    assert.equal(sandboxToken, "sandbox-token");
    assert.equal(uatToken, "uat-token");
    assert.equal(h.calls.length, 2);

    assert.equal(h.calls[0].url, TOKEN_URL);
    assert.equal(h.calls[1].url, UAT_TOKEN_URL);

    assert.equal(
        await h.auth.getEquifaxAccessToken(),
        "uat-token"
    );

    h.env.EQUIFAX_ENVIRONMENT = "sandbox";

    assert.equal(
        await h.auth.getEquifaxAccessToken(),
        "sandbox-token"
    );

    assert.equal(h.calls.length, 2);
});

test("42 - Rotación de credenciales TEST", async () => {

    const h = createHarness(UAT_ENV);

    await h.auth.getEquifaxAccessToken();

    h.env.EQUIFAX_TEST_CLIENT_SECRET =
        "rotated-uat-secret";

    h.setFetchHandler(async () =>
        oauthResponse("rotated-uat-token")
    );

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "rotated-uat-token");
    assert.equal(h.calls.length, 2);

    const expectedCredentials = Buffer.from(
        "fake-uat-client-id:rotated-uat-secret"
    ).toString("base64");

    assert.equal(
        h.calls[1].options.headers.Authorization,
        `Basic ${expectedCredentials}`
    );
});

test("43 - OAuth TEST válido con ejecución bloqueada", async () => {

    const h = createHarness(UAT_ENV);

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "fake-access-token");

    assert.throws(
        () => h.config.getEquifaxConfig(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "ENVIRONMENT_NOT_ALLOWED"
    );

    assert.equal(h.calls.length, 1);
});

test("44 - OAuth TEST deshabilitado con token vigente", async () => {

    const h = createHarness(UAT_ENV);

    await h.auth.getEquifaxAccessToken();

    h.env.EQUIFAX_ENABLED = "false";

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "DISABLED"
    );

    assert.equal(h.calls.length, 1);
});

test("45 - OAuth TEST rechaza scope inválido con token vigente", async () => {

    const h = createHarness(UAT_ENV);

    await h.auth.getEquifaxAccessToken();

    h.env.EQUIFAX_TEST_SCOPE =
        "unauthorized-scope";

    await assert.rejects(
        () => h.auth.getEquifaxAccessToken(),
        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "CONFIG_ERROR"
    );

    assert.equal(h.calls.length, 1);
});
