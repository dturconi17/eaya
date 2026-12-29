import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { fileURLToPath } from "node:url";

// ======================================================
// EAYA - Equifax
// EQ-03A: pruebas de configuración y seguridad
// ======================================================

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";
const OTHER_REF = "abcdefghijklmnopqrst";

const TEST_URL = `https://${TEST_REF}.supabase.co`;
const OTHER_URL = `https://${OTHER_REF}.supabase.co`;

// ======================================================
// Cargar el módulo TypeScript en un entorno aislado
// ======================================================

const currentFile = fileURLToPath(import.meta.url);

const currentDir = path.dirname(currentFile);

const sourcePath = path.resolve(
    currentDir,
    "../../lib/equifax/config.ts"
);

const source = fs.readFileSync(sourcePath, "utf8");

const compiled = ts.transpileModule(source, {
    compilerOptions: {
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
    },
}).outputText;

function loadConfig(overrides = {}) {

    const env = {
        EQUIFAX_ENABLED: "true",
        EQUIFAX_ENVIRONMENT: "sandbox",
        EQUIFAX_ALLOWED_TEST_SUPABASE_REF: TEST_REF,
        NEXT_PUBLIC_SUPABASE_URL: TEST_URL,
        VERCEL_ENV: "preview",
        ...overrides,
    };

    const isolatedModule = { exports: {} };

    const context = vm.createContext({
        module: isolatedModule,
        exports: isolatedModule.exports,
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

    vm.runInContext(compiled, context, {
        filename: sourcePath,
    });

    return isolatedModule.exports;
}
// ======================================================
// Funciones auxiliares
// ======================================================

function permitido(nombre, overrides, esperado) {

    test(nombre, () => {
        const config = loadConfig(overrides);

        assert.equal(
            config.getEquifaxRuntimeEnvironment(),
            esperado
        );
    });
}

function bloqueado(nombre, overrides, codigo) {

    test(nombre, () => {
        const config = loadConfig(overrides);

        assert.throws(
            () => config.getEquifaxRuntimeEnvironment(),
            (error) =>
                error.name === "EquifaxConfigError" &&
                error.code === codigo
        );
    });
}

// ======================================================
// Escenarios permitidos
// ======================================================

permitido(
    "01 - Preview + Eaya-Test + Sandbox",
    {},
    "sandbox"
);

permitido(
    "02 - Preview + Eaya-Test + TEST",
    {
        EQUIFAX_ENVIRONMENT: "test",
    },
    "test"
);

permitido(
    "03 - Local + Eaya-Test + TEST",
    {
        VERCEL_ENV: undefined,
        EQUIFAX_ENVIRONMENT: "test",
    },
    "test"
);

// ======================================================
// Escenarios bloqueados
// ======================================================

bloqueado(
    "04 - Integración deshabilitada",
    {
        EQUIFAX_ENABLED: "false",
    },
    "DISABLED"
);

bloqueado(
    "05 - Ambiente LIVE",
    {
        EQUIFAX_ENVIRONMENT: "live",
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

bloqueado(
    "06 - Ambiente desconocido",
    {
        EQUIFAX_ENVIRONMENT: "production",
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

bloqueado(
    "07 - Ambiente no configurado",
    {
        EQUIFAX_ENVIRONMENT: undefined,
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

bloqueado(
    "08 - Vercel Production + TEST",
    {
        VERCEL_ENV: "production",
        EQUIFAX_ENVIRONMENT: "test",
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

bloqueado(
    "09 - Vercel Production + Sandbox",
    {
        VERCEL_ENV: "production",
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

bloqueado(
    "10 - Preview conectado a otro proyecto",
    {
        NEXT_PUBLIC_SUPABASE_URL: OTHER_URL,
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

bloqueado(
    "11 - Local conectado a otro proyecto",
    {
        VERCEL_ENV: undefined,
        NEXT_PUBLIC_SUPABASE_URL: OTHER_URL,
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

bloqueado(
    "12 - Ambas variables apuntan a otro proyecto",
    {
        EQUIFAX_ALLOWED_TEST_SUPABASE_REF: OTHER_REF,
        NEXT_PUBLIC_SUPABASE_URL: OTHER_URL,
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

bloqueado(
    "13 - Referencia autorizada ausente",
    {
        EQUIFAX_ALLOWED_TEST_SUPABASE_REF: undefined,
    },
    "CONFIG_ERROR"
);

bloqueado(
    "14 - Referencia autorizada contiene URL completa",
    {
        EQUIFAX_ALLOWED_TEST_SUPABASE_REF: TEST_URL,
    },
    "CONFIG_ERROR"
);

bloqueado(
    "15 - URL Supabase ausente",
    {
        NEXT_PUBLIC_SUPABASE_URL: undefined,
    },
    "CONFIG_ERROR"
);

bloqueado(
    "16 - URL Supabase contiene solo Project Reference",
    {
        NEXT_PUBLIC_SUPABASE_URL: TEST_REF,
    },
    "CONFIG_ERROR"
);

bloqueado(
    "17 - URL Supabase sin HTTPS",
    {
        NEXT_PUBLIC_SUPABASE_URL:
            `http://${TEST_REF}.supabase.co`,
    },
    "CONFIG_ERROR"
);

bloqueado(
    "18 - Dominio Supabase no autorizado",
    {
        NEXT_PUBLIC_SUPABASE_URL:
            `https://${TEST_REF}.example.com`,
    },
    "CONFIG_ERROR"
);

bloqueado(
    "19 - Referencia autorizada incorrecta",
    {
        EQUIFAX_ALLOWED_TEST_SUPABASE_REF: OTHER_REF,
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

bloqueado(
    "20 - Integración sin configuración de habilitación",
    {
        EQUIFAX_ENABLED: undefined,
    },
    "DISABLED"
);

// ======================================================
// EQ-03B.2 - Configuración centralizada de Equifax
// ======================================================

const SANDBOX_ENV = {
    EQUIFAX_BASE_URL:
        "https://api.sandbox.latam.equifax.com",

    EQUIFAX_CLIENT_ID: "fake-sandbox-client-id",
    EQUIFAX_CLIENT_SECRET: "fake-sandbox-secret",
    EQUIFAX_SCOPE: "fake-sandbox-scope",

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
// Funciones auxiliares
// ======================================================

function loadRuntimeConfig(overrides = {}) {

    return loadConfig({
        ...SANDBOX_ENV,
        ...overrides,
    });
}

function configuracionBloqueada(
    nombre,
    overrides,
    codigo
) {

    test(nombre, () => {

        const config = loadRuntimeConfig(overrides);

        assert.throws(
            () => config.getEquifaxConfig(),
            (error) =>
                error.name === "EquifaxConfigError" &&
                error.code === codigo
        );
    });
}

// ======================================================
// Configuración válida de Sandbox
// ======================================================

test("21 - Configuración integral de Sandbox", () => {

    const config = loadRuntimeConfig()
        .getEquifaxConfig();

    assert.equal(config.environment, "sandbox");

    assert.equal(
        config.baseUrl,
        SANDBOX_ENV.EQUIFAX_BASE_URL
    );

    assert.equal(
        config.oauth.tokenUrl,
        "https://api.sandbox.latam.equifax.com/v2/oauth/token"
    );

    assert.equal(
        config.executionUrl,
        "https://api.sandbox.latam.equifax.com" +
        "/business/interconnect/v1/" +
        "decision-orchestrations/execute"
    );
});

test("22 - Credenciales OAuth correctas", () => {

    const config = loadRuntimeConfig()
        .getEquifaxConfig();

    assert.equal(
        config.oauth.clientId,
        SANDBOX_ENV.EQUIFAX_CLIENT_ID
    );

    assert.equal(
        config.oauth.clientSecret,
        SANDBOX_ENV.EQUIFAX_CLIENT_SECRET
    );

    assert.equal(
        config.oauth.scope,
        SANDBOX_ENV.EQUIFAX_SCOPE
    );
});

test("23 - Parámetros comerciales correctos", () => {

    const config = loadRuntimeConfig()
        .getEquifaxConfig();

    assert.equal(
        config.product.productName,
        SANDBOX_ENV.EQUIFAX_PRODUCT_NAME
    );

    assert.equal(
        config.product.productOrch,
        SANDBOX_ENV.EQUIFAX_PRODUCT_ORCH
    );

    assert.equal(
        config.product.configuration,
        SANDBOX_ENV.EQUIFAX_CONFIGURATION
    );

    assert.equal(
        config.product.customer,
        SANDBOX_ENV.EQUIFAX_CUSTOMER
    );

    assert.equal(
        config.product.model,
        SANDBOX_ENV.EQUIFAX_MODEL
    );
});

test("24 - Identificadores comerciales correctos", () => {

    const config = loadRuntimeConfig()
        .getEquifaxConfig();

    assert.equal(
        config.operation.crmClientId,
        SANDBOX_ENV.EQUIFAX_SANDBOX_CLIENT_ID
    );

    assert.equal(
        config.operation.operationId,
        SANDBOX_ENV.EQUIFAX_SANDBOX_OPERATION_ID
    );

    assert.equal(
        config.operation.entityKey,
        SANDBOX_ENV.EQUIFAX_SANDBOX_ENTITY_KEY
    );
});

test("25 - Segundo identificador Sandbox permitido", () => {

    const config = loadRuntimeConfig({
        EQUIFAX_SANDBOX_ENTITY_KEY: "123456789",
    }).getEquifaxConfig();

    assert.equal(
        config.operation.entityKey,
        "123456789"
    );
});

test("26 - Normalización de URL Sandbox", () => {

    const config = loadRuntimeConfig({
        EQUIFAX_BASE_URL:
            "https://api.sandbox.latam.equifax.com///",
    }).getEquifaxConfig();

    assert.equal(
        config.baseUrl,
        SANDBOX_ENV.EQUIFAX_BASE_URL
    );
});

// ======================================================
// Variables obligatorias
// ======================================================

const REQUIRED_SANDBOX_VARIABLES = [
    "EQUIFAX_BASE_URL",
    "EQUIFAX_CLIENT_ID",
    "EQUIFAX_CLIENT_SECRET",
    "EQUIFAX_SCOPE",
    "EQUIFAX_PRODUCT_NAME",
    "EQUIFAX_PRODUCT_ORCH",
    "EQUIFAX_CONFIGURATION",
    "EQUIFAX_CUSTOMER",
    "EQUIFAX_MODEL",
    "EQUIFAX_SANDBOX_CLIENT_ID",
    "EQUIFAX_SANDBOX_OPERATION_ID",
    "EQUIFAX_SANDBOX_ENTITY_KEY",
];

REQUIRED_SANDBOX_VARIABLES.forEach((variable, index) => {

    configuracionBloqueada(
        `${27 + index} - Variable faltante: ${variable}`,
        {
            [variable]: undefined,
        },
        "CONFIG_ERROR"
    );
});

// ======================================================
// Validaciones adicionales de seguridad
// ======================================================

configuracionBloqueada(
    "39 - URL Equifax no autorizada",
    {
        EQUIFAX_BASE_URL:
            "https://api.latam.equifax.com",
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

configuracionBloqueada(
    "40 - URL Sandbox sin HTTPS",
    {
        EQUIFAX_BASE_URL:
            "http://api.sandbox.latam.equifax.com",
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

configuracionBloqueada(
    "41 - Cliente CRM con UUID inválido",
    {
        EQUIFAX_SANDBOX_CLIENT_ID: "123456",
    },
    "CONFIG_ERROR"
);

configuracionBloqueada(
    "42 - Operación CRM con UUID inválido",
    {
        EQUIFAX_SANDBOX_OPERATION_ID: "123456",
    },
    "CONFIG_ERROR"
);

configuracionBloqueada(
    "43 - Identificador Sandbox no autorizado",
    {
        EQUIFAX_SANDBOX_ENTITY_KEY: "999999999",
    },
    "CONFIG_ERROR"
);

configuracionBloqueada(
    "44 - Credencial vacía",
    {
        EQUIFAX_CLIENT_SECRET: "   ",
    },
    "CONFIG_ERROR"
);

configuracionBloqueada(
    "45 - Configuración TEST todavía bloqueada",
    {
        EQUIFAX_ENVIRONMENT: "test",
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

configuracionBloqueada(
    "46 - Configuración LIVE bloqueada",
    {
        EQUIFAX_ENVIRONMENT: "live",
    },
    "ENVIRONMENT_NOT_ALLOWED"
);

configuracionBloqueada(
    "47 - Configuración desde Vercel Production",
    {
        VERCEL_ENV: "production",
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

configuracionBloqueada(
    "48 - Configuración desde Supabase no autorizado",
    {
        NEXT_PUBLIC_SUPABASE_URL: OTHER_URL,
    },
    "DATABASE_ENVIRONMENT_MISMATCH"
);

configuracionBloqueada(
    "49 - Credenciales TEST no reemplazan Sandbox",
    {
        EQUIFAX_CLIENT_ID: undefined,
        EQUIFAX_CLIENT_SECRET: undefined,

        EQUIFAX_TEST_CLIENT_ID: "fake-test-client",
        EQUIFAX_TEST_CLIENT_SECRET: "fake-test-secret",
    },
    "CONFIG_ERROR"
);

test("50 - Credenciales TEST no contaminan Sandbox", () => {

    const config = loadRuntimeConfig({
        EQUIFAX_TEST_CLIENT_ID: "fake-test-client",
        EQUIFAX_TEST_CLIENT_SECRET: "fake-test-secret",
        EQUIFAX_TEST_SCOPE: "fake-test-scope",
    }).getEquifaxConfig();

    assert.equal(
        config.oauth.clientId,
        SANDBOX_ENV.EQUIFAX_CLIENT_ID
    );

    assert.equal(
        config.oauth.clientSecret,
        SANDBOX_ENV.EQUIFAX_CLIENT_SECRET
    );

    assert.equal(
        config.oauth.scope,
        SANDBOX_ENV.EQUIFAX_SCOPE
    );
});