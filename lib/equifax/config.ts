import "server-only";
const EAYA_TEST_PROJECT_REF = "qgiqxoevdzbxzhbqnxyx";

// ======================================================
// EAYA - Equifax / Veraz
// Configuración centralizada de ambientes
// ======================================================

export type EquifaxEnvironment =
    | "sandbox"
    | "test"
    | "live";

export type EquifaxNonProductionEnvironment =
    | "sandbox"
    | "test";

export type EquifaxConfigErrorCode =
    | "DISABLED"
    | "ENVIRONMENT_NOT_ALLOWED"
    | "DATABASE_ENVIRONMENT_MISMATCH"
    | "CONFIG_ERROR";

// ======================================================
// Interfaces de configuración
// ======================================================

export interface EquifaxOAuthConfig {
    clientId: string;
    clientSecret: string;
    scope: string;
    tokenUrl: string;
}

export interface EquifaxOAuthRuntimeConfig {
    environment: EquifaxNonProductionEnvironment;
    oauth: EquifaxOAuthConfig;
}

export interface EquifaxProductConfig {
    productName: string;
    productOrch: string;
    configuration: string;
    customer: string;
    model: string;
}

export interface EquifaxTestProductConfig
    extends EquifaxProductConfig {

    sector: string;
    billTo: string;
    shipTo: string;
    formatReport: string;
    producto: string;
}

export interface EquifaxTestCommercialConfig {
    environment: "test";
    executionUrl: string;
    product: EquifaxTestProductConfig;
}

export interface EquifaxOperationConfig {
    crmClientId: string;
    operationId: string;
    entityKey: string;
}

export interface EquifaxRuntimeConfig {
    environment: EquifaxNonProductionEnvironment;
    baseUrl: string;
    executionUrl: string;
    oauth: EquifaxOAuthConfig;
    product: EquifaxProductConfig;
    operation: EquifaxOperationConfig;
}

// ======================================================
// Errores de configuración
// ======================================================

export class EquifaxConfigError extends Error {

    constructor(
        public readonly code: EquifaxConfigErrorCode,
        message: string
    ) {
        super(message);
        this.name = "EquifaxConfigError";
    }
}

// ======================================================
// Estado de la integración
// ======================================================

export function isEquifaxEnabled(): boolean {

    return process.env.EQUIFAX_ENABLED === "true";
}

// ======================================================
// Ambiente seleccionado
// ======================================================

export function getEquifaxEnvironment():
    EquifaxNonProductionEnvironment {

    if (!isEquifaxEnabled()) {
        throw new EquifaxConfigError(
            "DISABLED",
            "La integración Equifax está deshabilitada."
        );
    }

    const environment =
        process.env.EQUIFAX_ENVIRONMENT;

    if (
        environment !== "sandbox" &&
        environment !== "test"
    ) {
        throw new EquifaxConfigError(
            "ENVIRONMENT_NOT_ALLOWED",
            "Ambiente Equifax no habilitado."
        );
    }

    return environment;
}

// ======================================================
// Identificación del proyecto Supabase
// ======================================================

function getSupabaseProjectRef(): string {

    const supabaseUrl =
        process.env.NEXT_PUBLIC_SUPABASE_URL;

    if (!supabaseUrl) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Configuración de Supabase incompleta."
        );
    }

    let url: URL;

    try {
        url = new URL(supabaseUrl);
    } catch {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "URL de Supabase inválida."
        );
    }

    const match = /^([a-z0-9]{20})\.supabase\.co$/
        .exec(url.hostname);

    if (
        url.protocol !== "https:" ||
        !match ||
        url.username ||
        url.password ||
        url.port
    ) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Proyecto Supabase no reconocido."
        );
    }

    return match[1];
}

// ======================================================
// Protección de ambientes internos
// ======================================================

export function assertEquifaxDatabaseEnvironment(): void {

    // 1. Bloquear ejecuciones en Vercel Production

    if (process.env.VERCEL_ENV === "production") {
        throw new EquifaxConfigError(
            "DATABASE_ENVIRONMENT_MISMATCH",
            "Equifax de prueba no está permitido en producción."
        );
    }

    // 2. Validar la variable de entorno

    const expectedProjectRef =
        process.env.EQUIFAX_ALLOWED_TEST_SUPABASE_REF;

    if (
        !expectedProjectRef ||
        !/^[a-z0-9]{20}$/.test(expectedProjectRef)
    ) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Proyecto Supabase de pruebas no configurado."
        );
    }

    // 3. Comparar contra la referencia fija de Eaya-Test

    if (expectedProjectRef !== EAYA_TEST_PROJECT_REF) {
        throw new EquifaxConfigError(
            "DATABASE_ENVIRONMENT_MISMATCH",
            "El proyecto autorizado no corresponde a Eaya-Test."
        );
    }

    // 4. Identificar el proyecto configurado en Supabase

    const currentProjectRef =
        getSupabaseProjectRef();

    // 5. Validar que ambas referencias coincidan

    if (
        currentProjectRef !== expectedProjectRef ||
        currentProjectRef !== EAYA_TEST_PROJECT_REF
    ) {
        throw new EquifaxConfigError(
            "DATABASE_ENVIRONMENT_MISMATCH",
            "La base de datos no corresponde al ambiente autorizado."
        );
    }
}

// ======================================================
// Validación integral del ambiente
// ======================================================

export function getEquifaxRuntimeEnvironment():
    EquifaxNonProductionEnvironment {

    const environment =
        getEquifaxEnvironment();

    assertEquifaxDatabaseEnvironment();

    return environment;
}

// ======================================================
// Lectura segura de variables de entorno
// ======================================================

function getRequiredEnv(name: string): string {

    const value = process.env[name]?.trim();

    if (!value) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            `Variable Equifax faltante: ${name}`
        );
    }

    return value;
}

// ======================================================
// Validación de identificadores internos
// ======================================================

const UUID =
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function getRequiredUUID(name: string): string {

    const value = getRequiredEnv(name);

    if (!UUID.test(value)) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            `Identificador Equifax inválido: ${name}`
        );
    }

    return value;
}

// ======================================================
// URLs autorizadas de Sandbox
// ======================================================

const SANDBOX_BASE_URL =
    "https://api.sandbox.latam.equifax.com";

const SANDBOX_TOKEN_URL =
    `${SANDBOX_BASE_URL}/v2/oauth/token`;

const SANDBOX_EXECUTION_URL =
    `${SANDBOX_BASE_URL}/business/interconnect/v1/` +
    "decision-orchestrations/execute";

// ======================================================
// URLs autorizadas de TEST / UAT
// ======================================================

const TEST_BASE_URL =
    "https://api.uat.latam.equifax.com";

const TEST_TOKEN_URL =
    `${TEST_BASE_URL}/v2/oauth/token`;

const TEST_EXECUTION_URL =
    `${TEST_BASE_URL}/business/interconnect/v1/` +
    "decision-orchestrations/execute";

const TEST_SCOPE =
    "https://api.latam.equifax.com/business/" +
    "interconnect/v1/decision-orchestrations";

    // ======================================================
// Parámetros comerciales autorizados EAYA TEST
// ======================================================

const TEST_PRODUCT_EXPECTED: EquifaxTestProductConfig = {
    sector: "XX",
    billTo: "027492B001",
    shipTo: "027492B001S0001",
    formatReport: "H",
    producto: "experto",
    productName: "ARBOX",
    productOrch: "ICBOXLITE",
    configuration: "ICBOXLITE",
    customer: "ARICEAYACONSULTING",
    model: "ICBOXLITEEAYACONSULTING",
};

// ======================================================
// Configuración integral de Sandbox
// ======================================================

function getSandboxConfig(): EquifaxRuntimeConfig {

    const baseUrl = getRequiredEnv("EQUIFAX_BASE_URL")
        .replace(/\/+$/, "");

    if (baseUrl !== SANDBOX_BASE_URL) {
        throw new EquifaxConfigError(
            "ENVIRONMENT_NOT_ALLOWED",
            "URL Equifax Sandbox no autorizada."
        );
    }

    const entityKey = getRequiredEnv(
        "EQUIFAX_SANDBOX_ENTITY_KEY"
    );

    if (!["987654321", "123456789"].includes(entityKey)) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Identificador no autorizado para Sandbox."
        );
    }

    return {
        environment: "sandbox",

        baseUrl,

        executionUrl: SANDBOX_EXECUTION_URL,

        oauth: {
            clientId: getRequiredEnv(
                "EQUIFAX_CLIENT_ID"
            ),
            clientSecret: getRequiredEnv(
                "EQUIFAX_CLIENT_SECRET"
            ),
            scope: getRequiredEnv(
                "EQUIFAX_SCOPE"
            ),
            tokenUrl: SANDBOX_TOKEN_URL,
        },

        product: {
            productName: getRequiredEnv(
                "EQUIFAX_PRODUCT_NAME"
            ),
            productOrch: getRequiredEnv(
                "EQUIFAX_PRODUCT_ORCH"
            ),
            configuration: getRequiredEnv(
                "EQUIFAX_CONFIGURATION"
            ),
            customer: getRequiredEnv(
                "EQUIFAX_CUSTOMER"
            ),
            model: getRequiredEnv(
                "EQUIFAX_MODEL"
            ),
        },

        operation: {
            crmClientId: getRequiredUUID(
                "EQUIFAX_SANDBOX_CLIENT_ID"
            ),
            operationId: getRequiredUUID(
                "EQUIFAX_SANDBOX_OPERATION_ID"
            ),
            entityKey,
        },
    };
}

// ======================================================
// Configuración OAuth de TEST / UAT
// ======================================================

function getTestOAuthConfig():
    EquifaxOAuthRuntimeConfig {

    const baseUrl = getRequiredEnv(
        "EQUIFAX_TEST_BASE_URL"
    ).replace(/\/+$/, "");

    if (baseUrl !== TEST_BASE_URL) {
        throw new EquifaxConfigError(
            "ENVIRONMENT_NOT_ALLOWED",
            "URL Equifax TEST no autorizada."
        );
    }

    const scope = getRequiredEnv(
        "EQUIFAX_TEST_SCOPE"
    );

    if (scope !== TEST_SCOPE) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Scope Equifax TEST no autorizado."
        );
    }

    return {
        environment: "test",

        oauth: {
            clientId: getRequiredEnv(
                "EQUIFAX_TEST_CLIENT_ID"
            ),

            clientSecret: getRequiredEnv(
                "EQUIFAX_TEST_CLIENT_SECRET"
            ),

            scope,

            tokenUrl: TEST_TOKEN_URL,
        },
    };
}

// ======================================================
// Configuración comercial TEST / UAT
// ======================================================

export function getEquifaxTestCommercialConfig():
    EquifaxTestCommercialConfig {

    const environment =
        getEquifaxRuntimeEnvironment();

    if (environment !== "test") {
        throw new EquifaxConfigError(
            "ENVIRONMENT_NOT_ALLOWED",
            "Configuración comercial exclusiva de TEST."
        );
    }

    // Validar también la configuración OAuth TEST.
    getTestOAuthConfig();

    const product: EquifaxTestProductConfig = {

        sector: getRequiredEnv(
            "EQUIFAX_TEST_SECTOR"
        ),

        billTo: getRequiredEnv(
            "EQUIFAX_TEST_BILL_TO"
        ),

        shipTo: getRequiredEnv(
            "EQUIFAX_TEST_SHIP_TO"
        ),

        formatReport: getRequiredEnv(
            "EQUIFAX_TEST_FORMAT_REPORT"
        ),

        producto: getRequiredEnv(
            "EQUIFAX_TEST_PRODUCTO"
        ),

        productName: getRequiredEnv(
            "EQUIFAX_TEST_PRODUCT_NAME"
        ),

        productOrch: getRequiredEnv(
            "EQUIFAX_TEST_PRODUCT_ORCH"
        ),

        configuration: getRequiredEnv(
            "EQUIFAX_TEST_CONFIGURATION"
        ),

        customer: getRequiredEnv(
            "EQUIFAX_TEST_CUSTOMER"
        ),

        model: getRequiredEnv(
            "EQUIFAX_TEST_MODEL"
        ),
    };

    const keys = Object.keys(
        TEST_PRODUCT_EXPECTED
    ) as Array<keyof EquifaxTestProductConfig>;

    for (const key of keys) {

        if (product[key] !== TEST_PRODUCT_EXPECTED[key]) {

            throw new EquifaxConfigError(
                "CONFIG_ERROR",
                `Parámetro comercial TEST no autorizado: ${key}`
            );
        }
    }

    return {
        environment: "test",
        executionUrl: TEST_EXECUTION_URL,
        product,
    };
}

// ======================================================
// Configuración integral de TEST
// ======================================================

function getTestConfig(): EquifaxRuntimeConfig {

    // OAuth TEST/UAT validado desde Postman.
    // URLs confirmadas mediante la colección oficial.
    //
    // La ejecución crediticia permanece bloqueada
    // hasta completar la configuración, los adaptadores,
    // las protecciones y las pruebas correspondientes.

    throw new EquifaxConfigError(
        "ENVIRONMENT_NOT_ALLOWED",
        "La configuración Equifax TEST aún no está habilitada."
    );
}

// ======================================================
// Configuración centralizada de Equifax
// ======================================================

export function getEquifaxConfig(): EquifaxRuntimeConfig {

    const environment =
        getEquifaxRuntimeEnvironment();

    switch (environment) {

        case "sandbox":
            return getSandboxConfig();

        case "test":
            return getTestConfig();

        default:
            throw new EquifaxConfigError(
                "ENVIRONMENT_NOT_ALLOWED",
                "Ambiente Equifax no habilitado."
            );
    }
}

// ======================================================
// Configuración centralizada de autenticación OAuth
// ======================================================

export function getEquifaxOAuthConfig():
    EquifaxOAuthRuntimeConfig {

    const environment =
        getEquifaxRuntimeEnvironment();

    switch (environment) {

        case "sandbox": {
            const config = getSandboxConfig();

            return {
                environment: config.environment,
                oauth: config.oauth,
            };
        }

        case "test":
            return getTestOAuthConfig();

        default:
            throw new EquifaxConfigError(
                "ENVIRONMENT_NOT_ALLOWED",
                "Ambiente Equifax OAuth no habilitado."
            );
    }
}

/**
 * Documentos autorizados para pruebas Equifax UAT.
 *
 * No habilita la ejecución de consultas crediticias.
 */
export function getEquifaxTestAllowedDocuments():
    readonly number[] {

    const environment =
        getEquifaxRuntimeEnvironment();

    if (environment !== "test") {
        throw new EquifaxConfigError(
            "ENVIRONMENT_NOT_ALLOWED",
            "Documentos exclusivos de Equifax TEST."
        );
    }

    const raw = getRequiredEnv(
        "EQUIFAX_TEST_ALLOWED_DOCUMENTS"
    );

    const values = raw
        .split(",")
        .map(value => value.trim());

    const documents: number[] = [];

    for (const value of values) {

        if (!/^[1-9][0-9]*$/.test(value)) {
            throw new EquifaxConfigError(
                "CONFIG_ERROR",
                "Configuración de documentos TEST inválida."
            );
        }

        const document = Number(value);

        if (
            !Number.isSafeInteger(document) ||
            document <= 0
        ) {
            throw new EquifaxConfigError(
                "CONFIG_ERROR",
                "Configuración de documentos TEST inválida."
            );
        }

        documents.push(document);
    }

    if (documents.length === 0) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "No existen documentos TEST autorizados."
        );
    }

    return Object.freeze(
        [...new Set(documents)]
    );
}
