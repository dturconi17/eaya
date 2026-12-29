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
// EQ-03C.4 - QA automatizado del cliente HTTP
// ======================================================

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";

const BASE_URL =
    "https://api.sandbox.latam.equifax.com";

const TOKEN_URL =
    `${BASE_URL}/v2/oauth/token`;

const EXECUTION_URL =
    `${BASE_URL}/business/interconnect/v1/` +
    "decision-orchestrations/execute";

const ENTITY_KEY = "987654321";

const DEFAULT_ENV = {

    EQUIFAX_ENABLED: "true",
    EQUIFAX_ENVIRONMENT: "sandbox",

    EQUIFAX_ALLOWED_TEST_SUPABASE_REF: TEST_REF,

    NEXT_PUBLIC_SUPABASE_URL:
        `https://${TEST_REF}.supabase.co`,

    VERCEL_ENV: "preview",

    EQUIFAX_BASE_URL: BASE_URL,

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

    EQUIFAX_SANDBOX_ENTITY_KEY: ENTITY_KEY,
};

// ======================================================
// Compilación de módulos TypeScript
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

const compiledModules = {

    "./config": compileModule("config.ts"),

    "./auth": compileModule("auth.ts"),

    "./client": compileModule("client.ts"),
};

// ======================================================
// Respuestas simuladas
// ======================================================

function jsonResponse(data, status = 200) {

    return {

        ok: status >= 200 && status < 300,

        status,

        async json() {
            return data;
        },
    };
}

function oauthResponse(token = "fake-access-token") {

    return jsonResponse({

        access_token: token,

        token_type: "Bearer",

        expires_in: 3600,
    });
}

function executionResponse(overrides = {}) {

    return jsonResponse({

        transactionId: "fake-transaction-id",

        originalTransactionId:
            "fake-original-transaction-id",

        status: "completed",

        rulesEditor: {
            decision: "Pre-aprobado",
            score: 837,
        },

        ...overrides,
    });
}

// ======================================================
// Entorno aislado
// ======================================================

function createHarness(overrides = {}) {

    const env = {
        ...DEFAULT_ENV,
        ...overrides,
    };

    const calls = [];

    const modules = new Map();

    let currentTime = 1700000000000;

    let oauthHandler = async () =>
        oauthResponse();

    let executionHandler = async () =>
        executionResponse();

    class MockDate extends Date {

        static now() {
            return currentTime;
        }
    }

    async function mockFetch(url, options) {

        calls.push({
            url,
            options,
        });

        if (url === TOKEN_URL) {
            return oauthHandler(url, options);
        }

        if (url === EXECUTION_URL) {
            return executionHandler(url, options);
        }

        throw new Error(
            `URL no autorizada en pruebas: ${url}`
        );
    }

    function loadModule(name) {

        if (modules.has(name)) {
            return modules.get(name).exports;
        }

        const compiled = compiledModules[name];

        if (!compiled) {
            throw new Error(
                `Módulo no permitido: ${name}`
            );
        }

        const isolatedModule = {
            exports: {},
        };

        modules.set(name, isolatedModule);

        const context = vm.createContext({

            module: isolatedModule,

            exports: isolatedModule.exports,

            process: { env },

            URL,
            URLSearchParams,
            Buffer,
            AbortSignal,

            Date: MockDate,

            fetch: mockFetch,

            require(dependency) {

                if (dependency === "server-only") {
                    return {};
                }

                if (dependency === "node:crypto") {
                    return { createHash };
                }

                if (
                    Object.hasOwn(
                        compiledModules,
                        dependency
                    )
                ) {
                    return loadModule(dependency);
                }

                throw new Error(
                    `Dependencia no permitida: ${dependency}`
                );
            },
        });

        vm.runInContext(compiled, context);

        return isolatedModule.exports;
    }

    return {

        client: loadModule("./client"),

        auth: loadModule("./auth"),

        env,

        calls,

        oauthCalls() {

            return calls.filter(
                call => call.url === TOKEN_URL
            );
        },

        executionCalls() {

            return calls.filter(
                call => call.url === EXECUTION_URL
            );
        },

        setOAuthHandler(handler) {
            oauthHandler = handler;
        },

        setExecutionHandler(handler) {
            executionHandler = handler;
        },

        advanceTime(milliseconds) {
            currentTime += milliseconds;
        },
    };
}

// ======================================================
// Validación de errores HTTP
// ======================================================

function validateApiError(
    h,
    error,
    codigo,
    httpStatus
) {

    assert.ok(
        error instanceof h.client.EquifaxApiError
    );

    assert.equal(error.codigo, codigo);

    assert.equal(error.httpStatus, httpStatus);

    assert.equal(error.requiereRevision, true);

    assert.ok(error.duracionMs >= 0);

    return true;
}

// ======================================================
// 01 a 05 - Construcción del payload
// ======================================================

test("01 - Payload con identificador correcto", () => {

    const h = createHarness();

    const payload =
        h.client.buildEquifaxRequest(ENTITY_KEY);

    assert.equal(

        payload.applicants
            .primaryConsumer
            .personalInformation
            .entityKey,

        ENTITY_KEY
    );

    assert.equal(h.calls.length, 0);
});

test("02 - Parámetros comerciales correctos", () => {

    const h = createHarness();

    const payload =
        h.client.buildEquifaxRequest(ENTITY_KEY);

    assert.equal(
        payload.productData.productName,
        DEFAULT_ENV.EQUIFAX_PRODUCT_NAME
    );

    assert.equal(
        payload.productData.productOrch,
        DEFAULT_ENV.EQUIFAX_PRODUCT_ORCH
    );

    assert.equal(
        payload.productData.configuration,
        DEFAULT_ENV.EQUIFAX_CONFIGURATION
    );

    assert.equal(
        payload.productData.customer,
        DEFAULT_ENV.EQUIFAX_CUSTOMER
    );

    assert.equal(
        payload.productData.model,
        DEFAULT_ENV.EQUIFAX_MODEL
    );
});

test("03 - Identificador vacío bloqueado", () => {

    const h = createHarness();

    assert.throws(

        () => h.client.buildEquifaxRequest(""),

        /Identificador Equifax obligatorio/
    );

    assert.equal(h.calls.length, 0);
});

test("04 - Segundo identificador no autorizado", async () => {

    const h = createHarness();

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            "123456789"
        ),

        /Identificador no autorizado/
    );

    assert.equal(h.calls.length, 0);
});

test("05 - Normalización del identificador", () => {

    const h = createHarness();

    const payload =
        h.client.buildEquifaxRequest(
            `  ${ENTITY_KEY}  `
        );

    assert.equal(

        payload.applicants
            .primaryConsumer
            .personalInformation
            .entityKey,

        ENTITY_KEY
    );
});

// ======================================================
// 06 a 10 - Ejecución HTTP
// ======================================================

test("06 - Consulta crediticia exitosa", async () => {

    const h = createHarness();

    const result =
        await h.client.executeEquifaxTransaction(
            ENTITY_KEY
        );

    assert.equal(result.ambiente, "sandbox");

    assert.equal(result.httpStatus, 200);

    assert.equal(
        result.respuesta.transactionId,
        "fake-transaction-id"
    );

    assert.equal(
        result.respuesta.status,
        "completed"
    );

    assert.equal(
        result.respuesta.rulesEditor.decision,
        "Pre-aprobado"
    );

    assert.equal(
        result.respuesta.rulesEditor.score,
        837
    );

    assert.equal(h.oauthCalls().length, 1);

    assert.equal(h.executionCalls().length, 1);
});

test("07 - URL y método de ejecución correctos", async () => {

    const h = createHarness();

    await h.client.executeEquifaxTransaction(
        ENTITY_KEY
    );

    const request = h.executionCalls()[0];

    assert.equal(request.url, EXECUTION_URL);

    assert.equal(request.options.method, "POST");

    assert.equal(request.options.cache, "no-store");

    assert.equal(request.options.redirect, "error");
});

test("08 - Headers y token Bearer correctos", async () => {

    const h = createHarness();

    await h.client.executeEquifaxTransaction(
        ENTITY_KEY
    );

    const headers =
        h.executionCalls()[0].options.headers;

    assert.equal(

        headers.Authorization,

        "Bearer fake-access-token"
    );

    assert.equal(
        headers["Content-Type"],
        "application/json"
    );

    assert.equal(
        headers.Accept,
        "application/json"
    );
});

test("09 - Body HTTP correcto", async () => {

    const h = createHarness();

    await h.client.executeEquifaxTransaction(
        ENTITY_KEY
    );

    const body = JSON.parse(
        h.executionCalls()[0].options.body
    );

    const expected =
        h.client.buildEquifaxRequest(ENTITY_KEY);

    assert.deepEqual(

        body,

        JSON.parse(JSON.stringify(expected))
    );
});

test("10 - Medición de duración de ejecución", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => {

        h.advanceTime(1250);

        return executionResponse();
    });

    const result =
        await h.client.executeEquifaxTransaction(
            ENTITY_KEY
        );

    assert.equal(result.duracionMs, 1250);
});

// ======================================================
// 11 a 16 - Protección de ambientes
// ======================================================

const blockedCases = [

    {
        number: "11",
        name: "Integración deshabilitada",
        overrides: {
            EQUIFAX_ENABLED: "false",
        },
        code: "DISABLED",
    },

    {
        number: "12",
        name: "Ambiente TEST bloqueado",
        overrides: {
            EQUIFAX_ENVIRONMENT: "test",
        },
        code: "ENVIRONMENT_NOT_ALLOWED",
    },

    {
        number: "13",
        name: "Ambiente LIVE bloqueado",
        overrides: {
            EQUIFAX_ENVIRONMENT: "live",
        },
        code: "ENVIRONMENT_NOT_ALLOWED",
    },

    {
        number: "14",
        name: "Vercel Production bloqueado",
        overrides: {
            VERCEL_ENV: "production",
        },
        code: "DATABASE_ENVIRONMENT_MISMATCH",
    },

    {
        number: "15",
        name: "Supabase no autorizado",
        overrides: {
            NEXT_PUBLIC_SUPABASE_URL:
                "https://abcdefghijklmnopqrst.supabase.co",
        },
        code: "DATABASE_ENVIRONMENT_MISMATCH",
    },

    {
        number: "16",
        name: "URL del proveedor no autorizada",
        overrides: {
            EQUIFAX_BASE_URL:
                "https://api.latam.equifax.com",
        },
        code: "ENVIRONMENT_NOT_ALLOWED",
    },
];

for (const item of blockedCases) {

    test(`${item.number} - ${item.name}`, async () => {

        const h = createHarness(item.overrides);

        await assert.rejects(

            () => h.client.executeEquifaxTransaction(
                ENTITY_KEY
            ),

            error =>
                error.name === "EquifaxConfigError" &&
                error.code === item.code
        );

        assert.equal(h.calls.length, 0);
    });
}

// ======================================================
// 17 a 18 - Cambios durante OAuth
// ======================================================

test("17 - Cambio de credenciales durante OAuth", async () => {

    const h = createHarness();

    h.setOAuthHandler(async () => {

        h.env.EQUIFAX_CLIENT_SECRET =
            "changed-secret";

        return oauthResponse();
    });

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        /configuración Equifax cambió/
    );

    assert.equal(h.oauthCalls().length, 1);

    assert.equal(h.executionCalls().length, 0);
});

test("18 - Deshabilitación durante OAuth", async () => {

    const h = createHarness();

    h.setOAuthHandler(async () => {

        h.env.EQUIFAX_ENABLED = "false";

        return oauthResponse();
    });

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error =>
            error.name === "EquifaxConfigError" &&
            error.code === "DISABLED"
    );

    assert.equal(h.oauthCalls().length, 1);

    assert.equal(h.executionCalls().length, 0);
});

// ======================================================
// 19 a 23 - Errores HTTP sin reintentos
// ======================================================

const httpCases = [

    { number: "19", status: 400 },

    { number: "20", status: 401 },

    { number: "21", status: 403 },

    { number: "22", status: 429 },

    { number: "23", status: 500 },
];

for (const item of httpCases) {

    test(

        `${item.number} - HTTP ${item.status} sin reintento`,

        async () => {

            const h = createHarness();

            h.setExecutionHandler(async () =>
                jsonResponse({}, item.status)
            );

            await assert.rejects(

                () => h.client.executeEquifaxTransaction(
                    ENTITY_KEY
                ),

                error => validateApiError(
                    h,
                    error,
                    `HTTP_${item.status}`,
                    item.status
                )
            );

            assert.equal(
                h.oauthCalls().length,
                1
            );

            assert.equal(
                h.executionCalls().length,
                1
            );
        }
    );
}

// ======================================================
// 24 a 28 - Errores de red y respuestas inválidas
// ======================================================

test("24 - Error de red sin reintento", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => {

        throw new Error("Simulated network error");
    });

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error => validateApiError(
            h,
            error,
            "NETWORK_OR_TIMEOUT",
            null
        )
    );

    assert.equal(h.executionCalls().length, 1);
});

test("25 - Timeout simulado sin reintento", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => {

        h.advanceTime(30000);

        const error = new Error("Timeout");

        error.name = "TimeoutError";

        throw error;
    });

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error => {

            validateApiError(
                h,
                error,
                "NETWORK_OR_TIMEOUT",
                null
            );

            assert.equal(error.duracionMs, 30000);

            return true;
        }
    );

    assert.equal(h.executionCalls().length, 1);
});

test("26 - JSON inválido requiere revisión", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => ({

        ok: true,

        status: 200,

        async json() {
            throw new SyntaxError("Invalid JSON");
        },
    }));

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error => validateApiError(
            h,
            error,
            "INVALID_JSON",
            200
        )
    );

    assert.equal(h.executionCalls().length, 1);
});

test("27 - Transaction ID ausente", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () =>
        executionResponse({
            transactionId: undefined,
        })
    );

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error => validateApiError(
            h,
            error,
            "INVALID_RESPONSE",
            200
        )
    );

    assert.equal(h.executionCalls().length, 1);
});

test("28 - Estado del proveedor inválido", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () =>
        executionResponse({
            status: "",
        })
    );

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error => validateApiError(
            h,
            error,
            "INVALID_RESPONSE",
            200
        )
    );

    assert.equal(h.executionCalls().length, 1);
});

// ======================================================
// 29 a 30 - Recuperación e invalidación de tokens
// ======================================================

test("29 - HTTP 401 invalida token sin reintento", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () =>
        jsonResponse({}, 401)
    );

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        error => validateApiError(
            h,
            error,
            "HTTP_401",
            401
        )
    );

    assert.equal(h.oauthCalls().length, 1);

    assert.equal(h.executionCalls().length, 1);

    h.setOAuthHandler(async () =>
        oauthResponse("new-access-token")
    );

    // Verificar renovación del token sin repetir
    // la consulta crediticia anterior.

    const token =
        await h.auth.getEquifaxAccessToken();

    assert.equal(token, "new-access-token");

    assert.equal(h.oauthCalls().length, 2);

    assert.equal(h.executionCalls().length, 1);
});

test("30 - Error OAuth impide consulta crediticia", async () => {

    const h = createHarness();

    h.setOAuthHandler(async () =>
        jsonResponse({}, 401)
    );

    await assert.rejects(

        () => h.client.executeEquifaxTransaction(
            ENTITY_KEY
        ),

        /HTTP 401/
    );

    assert.equal(h.oauthCalls().length, 1);

    assert.equal(h.executionCalls().length, 0);
});