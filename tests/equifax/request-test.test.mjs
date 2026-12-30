
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";

// ======================================================
// EQ-04.4.6
// Pruebas del adaptador de solicitudes Equifax TEST
// ======================================================

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";

// Valores exclusivamente simulados.
// No representan documentos autorizados por Equifax.

const DOCUMENT_A = 100000001;
const DOCUMENT_B = 100000002;
const DOCUMENT_C = 100000003;

const EXPECTED_PRODUCT = {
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

const DEFAULT_ENV = {
    EQUIFAX_ENABLED: "true",
    EQUIFAX_ENVIRONMENT: "test",

    VERCEL_ENV: "preview",

    EQUIFAX_ALLOWED_TEST_SUPABASE_REF: TEST_REF,

    NEXT_PUBLIC_SUPABASE_URL:
        `https://${TEST_REF}.supabase.co`,

    EQUIFAX_TEST_BASE_URL:
        "https://api.uat.latam.equifax.com",

    EQUIFAX_TEST_SCOPE:
        "https://api.latam.equifax.com/business/" +
        "interconnect/v1/decision-orchestrations",

    EQUIFAX_TEST_CLIENT_ID: "mock-test-client",
    EQUIFAX_TEST_CLIENT_SECRET: "mock-test-secret",

    EQUIFAX_TEST_SECTOR: "XX",
    EQUIFAX_TEST_BILL_TO: "027492B001",
    EQUIFAX_TEST_SHIP_TO: "027492B001S0001",
    EQUIFAX_TEST_FORMAT_REPORT: "H",
    EQUIFAX_TEST_PRODUCTO: "experto",
    EQUIFAX_TEST_PRODUCT_NAME: "ARBOX",
    EQUIFAX_TEST_PRODUCT_ORCH: "ICBOXLITE",
    EQUIFAX_TEST_CONFIGURATION: "ICBOXLITE",
    EQUIFAX_TEST_CUSTOMER: "ARICEAYACONSULTING",
    EQUIFAX_TEST_MODEL: "ICBOXLITEEAYACONSULTING",

    EQUIFAX_TEST_ALLOWED_DOCUMENTS:
        `${DOCUMENT_A},${DOCUMENT_B}`,
};

// ======================================================
// HARNESS
// ======================================================

function compile(relativePath) {
    const source = fs.readFileSync(
        path.resolve(relativePath),
        "utf8"
    );

    return ts.transpileModule(source, {
        compilerOptions: {
            module: ts.ModuleKind.CommonJS,
            target: ts.ScriptTarget.ES2022,
        },
    }).outputText;
}

const configSource = compile(
    "lib/equifax/config.ts"
);

const requestSource = compile(
    "lib/equifax/request-test.ts"
);

function createHarness(overrides = {}) {
    const env = {
        ...DEFAULT_ENV,
        ...overrides,
    };

    const calls = [];

    const blockedFetch = (...args) => {
        calls.push(args);

        throw new Error(
            "Las pruebas no permiten conexiones HTTP."
        );
    };

    const configModule = {
        exports: {},
    };

    vm.runInNewContext(configSource, {
        module: configModule,
        exports: configModule.exports,

        process: { env },

        URL,

        fetch: blockedFetch,

        require(name) {
            if (name === "server-only") {
                return {};
            }

            throw new Error(
                `Dependencia inesperada: ${name}`
            );
        },
    });

    const requestModule = {
        exports: {},
    };

    vm.runInNewContext(requestSource, {
        module: requestModule,
        exports: requestModule.exports,

        process: { env },

        URL,

        fetch: blockedFetch,

        require(name) {
            if (name === "server-only") {
                return {};
            }

            if (name === "./config") {
                return configModule.exports;
            }

            throw new Error(
                `Dependencia inesperada: ${name}`
            );
        },
    });

    return {
        config: configModule.exports,
        request: requestModule.exports,
        env,
        calls,
    };
}

function plain(value) {
    return JSON.parse(JSON.stringify(value));
}

function expectError(action, code) {
    assert.throws(
        action,
        error => (
            error.name === "EquifaxConfigError" &&
            error.code === code
        )
    );
}

// ======================================================
// 01-08: CONSTRUCCION DEL PAYLOAD
// ======================================================

test("01 - Payload TEST completo", () => {
    const { request } = createHarness();

    const result = plain(
        request.buildEquifaxTestRequest(DOCUMENT_A)
    );

    assert.deepEqual(result, {
        applicants: {
            primaryConsumer: {
                variablesDeEntrada: {},
                personalInformation: {
                    documento: DOCUMENT_A,
                    nombre: "",
                    sexo: "",
                },
            },
        },
        productData: EXPECTED_PRODUCT,
    });
});

test("02 - Segundo documento autorizado", () => {
    const { request } = createHarness();

    const result =
        request.buildEquifaxTestRequest(DOCUMENT_B);

    assert.equal(
        result.applicants.primaryConsumer
            .personalInformation.documento,
        DOCUMENT_B
    );
});

test("03 - Documento conserva tipo numerico", () => {
    const { request } = createHarness();

    const result =
        request.buildEquifaxTestRequest(DOCUMENT_A);

    assert.equal(
        typeof result.applicants.primaryConsumer
            .personalInformation.documento,
        "number"
    );
});

test("04 - Diez parametros comerciales exactos", () => {
    const { request } = createHarness();

    const result =
        request.buildEquifaxTestRequest(DOCUMENT_A);

    assert.equal(
        Object.keys(result.productData).length,
        10
    );

    assert.deepEqual(
        plain(result.productData),
        EXPECTED_PRODUCT
    );
});

test("05 - Payload sin entityKey Sandbox", () => {
    const { request } = createHarness();

    const result =
        request.buildEquifaxTestRequest(DOCUMENT_A);

    assert.equal(
        JSON.stringify(result).includes("entityKey"),
        false
    );
});

test("06 - Payload sin credenciales OAuth", () => {
    const { request } = createHarness();

    const serialized = JSON.stringify(
        request.buildEquifaxTestRequest(DOCUMENT_A)
    );

    assert.equal(
        serialized.includes("mock-test-client"),
        false
    );

    assert.equal(
        serialized.includes("mock-test-secret"),
        false
    );
});

test("07 - Construccion sin conexiones HTTP", () => {
    const { request, calls } = createHarness();

    request.buildEquifaxTestRequest(DOCUMENT_A);

    assert.equal(calls.length, 0);
});

test("08 - Payloads independientes", () => {
    const { request } = createHarness();

    const first =
        request.buildEquifaxTestRequest(DOCUMENT_A);

    first.productData.customer = "MODIFICADO";

    const second =
        request.buildEquifaxTestRequest(DOCUMENT_A);

    assert.equal(
        second.productData.customer,
        EXPECTED_PRODUCT.customer
    );
});

// ======================================================
// 09-19: VALIDACION DE DOCUMENTOS
// ======================================================

const INVALID_DOCUMENTS = [
    ["Documento no autorizado", DOCUMENT_C],
    ["Documento cero", 0],
    ["Documento negativo", -1],
    ["Documento decimal", 123.45],
    ["Documento NaN", NaN],
    ["Documento infinito", Infinity],
    ["Documento fuera de rango seguro",
        Number.MAX_SAFE_INTEGER + 1],
    ["Documento enviado como texto", String(DOCUMENT_A)],
    ["Documento nulo", null],
    ["Documento indefinido", undefined],
    ["Documento enviado como objeto", {}],
];

for (const [index, entry] of INVALID_DOCUMENTS.entries()) {
    const [name, value] = entry;

    test(`${index + 9} - ${name}`, () => {
        const { request, calls } = createHarness();

        expectError(
            () => request.buildEquifaxTestRequest(value),
            "CONFIG_ERROR"
        );

        assert.equal(calls.length, 0);
    });
}

// ======================================================
// 20-30: LISTA DE DOCUMENTOS AUTORIZADOS
// ======================================================

const INVALID_LISTS = [
    ["Lista ausente", undefined],
    ["Lista vacia", ""],
    ["Lista con espacios", "   "],
    ["Lista con letras", "abc"],
    ["Lista con cero", "0"],
    ["Lista con negativo", "-123"],
    ["Lista con decimal", "123.45"],
    ["Lista con notacion exponencial", "1e8"],
    ["Lista con cero inicial", "0100000001"],
    ["Lista con elemento vacio", `${DOCUMENT_A},`],
    ["Lista con entero inseguro", "9007199254740992"],
];

for (const [index, entry] of INVALID_LISTS.entries()) {
    const [name, value] = entry;

    test(`${index + 20} - ${name}`, () => {
        const { request, calls } = createHarness({
            EQUIFAX_TEST_ALLOWED_DOCUMENTS: value,
        });

        expectError(
            () => request.buildEquifaxTestRequest(
                DOCUMENT_A
            ),
            "CONFIG_ERROR"
        );

        assert.equal(calls.length, 0);
    });
}

// ======================================================
// 31-33: NORMALIZACION Y REVOCACION
// ======================================================

test("31 - Normalizacion de espacios", () => {
    const { config } = createHarness({
        EQUIFAX_TEST_ALLOWED_DOCUMENTS:
            ` ${DOCUMENT_A} , ${DOCUMENT_B} `,
    });

    assert.deepEqual(
        plain(config.getEquifaxTestAllowedDocuments()),
        [DOCUMENT_A, DOCUMENT_B]
    );
});

test("32 - Eliminacion de duplicados y lista inmutable", () => {
    const { config } = createHarness({
        EQUIFAX_TEST_ALLOWED_DOCUMENTS:
            `${DOCUMENT_A},${DOCUMENT_A},${DOCUMENT_B}`,
    });

    const result =
        config.getEquifaxTestAllowedDocuments();

    assert.deepEqual(
        plain(result),
        [DOCUMENT_A, DOCUMENT_B]
    );

    assert.equal(
        Object.isFrozen(result),
        true
    );
});

test("33 - Revocacion inmediata de documento", () => {
    const { request, env } = createHarness();

    request.buildEquifaxTestRequest(DOCUMENT_A);

    env.EQUIFAX_TEST_ALLOWED_DOCUMENTS =
        String(DOCUMENT_B);

    expectError(
        () => request.buildEquifaxTestRequest(DOCUMENT_A),
        "CONFIG_ERROR"
    );

    const result =
        request.buildEquifaxTestRequest(DOCUMENT_B);

    assert.equal(
        result.applicants.primaryConsumer
            .personalInformation.documento,
        DOCUMENT_B
    );
});

// ======================================================
// 34-39: PROTECCIONES DE AMBIENTE
// ======================================================

const INVALID_ENVIRONMENTS = [
    [
        "Sandbox bloqueado",
        { EQUIFAX_ENVIRONMENT: "sandbox" },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
    [
        "LIVE bloqueado",
        { EQUIFAX_ENVIRONMENT: "live" },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
    [
        "Vercel Production bloqueado",
        { VERCEL_ENV: "production" },
        "DATABASE_ENVIRONMENT_MISMATCH",
    ],
    [
        "Supabase incorrecto",
        {
            NEXT_PUBLIC_SUPABASE_URL:
                "https://aaaaaaaaaaaaaaaaaaaa.supabase.co",
        },
        "DATABASE_ENVIRONMENT_MISMATCH",
    ],
    [
        "Integracion deshabilitada",
        { EQUIFAX_ENABLED: "false" },
        "DISABLED",
    ],
    [
        "Parametro comercial no autorizado",
        { EQUIFAX_TEST_CUSTOMER: "INVALIDO" },
        "CONFIG_ERROR",
    ],
];

for (
    const [index, entry]
    of INVALID_ENVIRONMENTS.entries()
) {
    const [name, overrides, code] = entry;

    test(`${index + 34} - ${name}`, () => {
        const { request, calls } =
            createHarness(overrides);

        expectError(
            () => request.buildEquifaxTestRequest(
                DOCUMENT_A
            ),
            code
        );

        assert.equal(calls.length, 0);
    });
}

// ======================================================
// 40: BLOQUEO DE EJECUCION
// ======================================================

test("40 - Payload valido no habilita ejecucion TEST", () => {
    const { request, config, calls } =
        createHarness();

    const result =
        request.buildEquifaxTestRequest(DOCUMENT_A);

    assert.ok(result);

    expectError(
        () => config.getEquifaxConfig(),
        "ENVIRONMENT_NOT_ALLOWED"
    );

    assert.equal(calls.length, 0);
});
