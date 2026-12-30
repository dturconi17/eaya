
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { createHash } from "node:crypto";

// ======================================================
// EAYA - Equifax TEST
// EQ-04.6.6 - Pruebas integradas
// ======================================================

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";

const BASE_URL =
    "https://api.uat.latam.equifax.com";

const TOKEN_URL =
    `${BASE_URL}/v2/oauth/token`;

const EXECUTION_URL =
    `${BASE_URL}/business/interconnect/v1/` +
    "decision-orchestrations/execute";

const SCOPE =
    "https://api.latam.equifax.com/business/" +
    "interconnect/v1/decision-orchestrations";

const DOCUMENT = 100000001;
const SECOND_DOCUMENT = 100000002;

const DEFAULT_ENV = {
    EQUIFAX_ENABLED: "true",
    EQUIFAX_ENVIRONMENT: "test",

    EQUIFAX_ALLOWED_TEST_SUPABASE_REF: TEST_REF,

    NEXT_PUBLIC_SUPABASE_URL:
        `https://${TEST_REF}.supabase.co`,

    VERCEL_ENV: "preview",

    EQUIFAX_TEST_BASE_URL: BASE_URL,
    EQUIFAX_TEST_SCOPE: SCOPE,

    EQUIFAX_TEST_CLIENT_ID: "fake-test-client",
    EQUIFAX_TEST_CLIENT_SECRET: "fake-test-secret",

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
        `${DOCUMENT},${SECOND_DOCUMENT}`,
};

// ======================================================
// 1. COMPILACION DE MODULOS REALES
// ======================================================

const compiledModules = {};

for (const name of [
    "config",
    "auth",
    "request-test",
    "response-test",
    "client-test",
]) {

    const source = fs.readFileSync(
        path.resolve(`lib/equifax/${name}.ts`),
        "utf8"
    );

    compiledModules[`./${name}`] =
        ts.transpileModule(source, {
            compilerOptions: {
                module: ts.ModuleKind.CommonJS,
                target: ts.ScriptTarget.ES2022,
            },
        }).outputText;
}

// ======================================================
// 2. RESPUESTAS SIMULADAS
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

function oauthResponse() {

    return jsonResponse({
        access_token: "fake-uat-access-token",
        token_type: "Bearer",
        expires_in: 3600,
    });
}

function creditResponse() {

    return {
        transactionId: "test-transaction-001",

        originalTransactionId:
            "test-original-001",

        status: "completed",

        interconnectResponse: {
            applicants: {
                primaryConsumer: {

                    variablesDeSalida: {
                        score_veraz: 750,

                        income_predictor: 1500000,

                        total_deuda_bcra: 500000,

                        Domicilios: "DOMICILIO SIMULADO",
                    },

                    decision: {
                        categoria: "APROBAR",

                        explicacion: [
                            "Explicacion simulada",
                        ],
                    },
                },
            },
        },
    };
}

function consumer(response) {

    return response.interconnectResponse
        .applicants.primaryConsumer;
}

// ======================================================
// 3. HARNESS AISLADO
// ======================================================

function createHarness(overrides = {}) {

    const env = {
        ...DEFAULT_ENV,
        ...overrides,
    };

    const calls = [];
    const modules = new Map();

    let invalidations = 0;

    let oauthHandler = async () =>
        oauthResponse();

    let executionHandler = async () =>
        jsonResponse(creditResponse());

    async function mockFetch(url, options) {

        calls.push({ url, options });

        if (url === TOKEN_URL) {
            return oauthHandler(url, options);
        }

        if (url === EXECUTION_URL) {
            return executionHandler(url, options);
        }

        throw new Error(
            "URL no autorizada en pruebas"
        );
    }

    function loadModule(name) {

        if (modules.has(name)) {
            return modules.get(name).exports;
        }

        if (!Object.hasOwn(compiledModules, name)) {

            throw new Error(
                `Modulo no autorizado: ${name}`
            );
        }

        const isolatedModule = {
            exports: {},
        };

        modules.set(name, isolatedModule);

        vm.runInNewContext(
            compiledModules[name],
            {
                module: isolatedModule,
                exports: isolatedModule.exports,

                process: { env },

                URL,
                URLSearchParams,
                Buffer,
                AbortSignal,

                fetch: mockFetch,

                require(dependency) {

                    if (dependency === "server-only") {
                        return {};
                    }

                    if (dependency === "node:crypto") {
                        return { createHash };
                    }

                    return loadModule(dependency);
                },
            }
        );

        return isolatedModule.exports;
    }

    const auth = loadModule("./auth");

    const client = loadModule("./client-test");

    const config = loadModule("./config");

    const dependencies = {

        getAccessToken:
            auth.getEquifaxAccessToken,

        invalidateToken() {

            invalidations += 1;

            auth.invalidateEquifaxToken();
        },

        transport: mockFetch,
    };

    return {

        env,
        calls,
        config,
        dependencies,

        run(
            document = DOCUMENT,
            dependencyOverrides = {}
        ) {

            return client.simulateEquifaxTestTransaction(
                document,
                {
                    ...dependencies,
                    ...dependencyOverrides,
                }
            );
        },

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

        invalidations() {
            return invalidations;
        },

        setOAuthHandler(handler) {
            oauthHandler = handler;
        },

        setExecutionHandler(handler) {
            executionHandler = handler;
        },
    };
}

async function expectApiError(
    promise,
    code,
    requiresReview,
    httpStatus = null
) {

    await assert.rejects(
        promise,
        error => {

            assert.equal(
                error.name,
                "EquifaxTestApiError"
            );

            assert.equal(error.codigo, code);

            assert.equal(
                error.requiereRevision,
                requiresReview
            );

            assert.equal(
                error.httpStatus,
                httpStatus
            );

            assert.ok(error.duracionMs >= 0);

            return true;
        }
    );
}

function plain(value) {
    return JSON.parse(JSON.stringify(value));
}

// ======================================================
// 01-10: CIRCUITO INTEGRADO EXITOSO
// ======================================================

test("01 - Ejecucion integrada TEST exitosa", async () => {

    const h = createHarness();

    const result = await h.run();

    assert.equal(result.ambiente, "test");
    assert.equal(result.httpStatus, 200);
    assert.equal(result.respuesta.valido, true);

    assert.equal(
        result.respuesta.scoreCrediticio,
        750
    );

    assert.equal(
        result.respuesta.decisionCrediticia,
        "APROBAR"
    );
});

test("02 - Resultado siempre simulado", async () => {

    const h = createHarness();

    const result = await h.run();

    assert.equal(result.simulado, true);
});

test("03 - No habilita contratacion", async () => {

    const h = createHarness();

    const result = await h.run();

    assert.equal(
        result.habilitaContratacion,
        false
    );
});

test("04 - Orden OAuth y ejecucion", async () => {

    const h = createHarness();

    await h.run();

    assert.deepEqual(
        h.calls.map(call => call.url),
        [TOKEN_URL, EXECUTION_URL]
    );
});

test("05 - OAuth utiliza credenciales TEST", async () => {

    const h = createHarness();

    await h.run();

    const call = h.oauthCalls()[0];

    const expected = Buffer.from(
        "fake-test-client:fake-test-secret"
    ).toString("base64");

    assert.equal(
        call.options.headers.Authorization,
        `Basic ${expected}`
    );
});

test("06 - OAuth utiliza scope autorizado", async () => {

    const h = createHarness();

    await h.run();

    const body = new URLSearchParams(
        h.oauthCalls()[0].options.body
    );

    assert.equal(body.get("scope"), SCOPE);

    assert.equal(
        body.get("grant_type"),
        "client_credentials"
    );
});

test("07 - Ejecucion utiliza token OAuth", async () => {

    const h = createHarness();

    await h.run();

    assert.equal(
        h.executionCalls()[0]
            .options.headers.Authorization,
        "Bearer fake-uat-access-token"
    );
});

test("08 - Payload comercial TEST completo", async () => {

    const h = createHarness();

    await h.run();

    const body = JSON.parse(
        h.executionCalls()[0].options.body
    );

    assert.deepEqual(body.productData, {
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
    });
});

test("09 - Documento autorizado en payload", async () => {

    const h = createHarness();

    await h.run(SECOND_DOCUMENT);

    const body = JSON.parse(
        h.executionCalls()[0].options.body
    );

    assert.deepEqual(
        body.applicants.primaryConsumer,
        {
            variablesDeEntrada: {},
            personalInformation: {
                documento: SECOND_DOCUMENT,
                nombre: "",
                sexo: "",
            },
        }
    );
});

test("10 - Trazabilidad conservada", async () => {

    const h = createHarness();

    const result = await h.run();

    assert.equal(
        result.respuesta.transactionId,
        "test-transaction-001"
    );

    assert.equal(
        result.respuesta.originalTransactionId,
        "test-original-001"
    );
});

// ======================================================
// 11-15: PROTECCIONES HTTP
// ======================================================

const httpOptions = [
    ["Metodo POST", options => {
        assert.equal(options.method, "POST");
    }],
    ["Content-Type JSON", options => {
        assert.equal(
            options.headers["Content-Type"],
            "application/json"
        );
    }],
    ["Accept JSON", options => {
        assert.equal(
            options.headers.Accept,
            "application/json"
        );
    }],
    ["Sin cache HTTP", options => {
        assert.equal(options.cache, "no-store");
    }],
    ["Sin redirecciones y con AbortSignal", options => {
        assert.equal(options.redirect, "error");

        assert.ok(
            options.signal instanceof AbortSignal
        );

        assert.equal(
            options.signal.aborted,
            false
        );
    }],
];

for (const [index, entry] of httpOptions.entries()) {

    const [name, validate] = entry;

    test(`${index + 11} - ${name}`, async () => {

        const h = createHarness();

        await h.run();

        validate(
            h.executionCalls()[0].options
        );
    });
}

// ======================================================
// 16-23: BLOQUEOS PREVIOS A OAUTH
// ======================================================

const blockedConfigurations = [
    [
        "Integracion deshabilitada",
        { EQUIFAX_ENABLED: "false" },
        "DISABLED",
    ],
    [
        "Ambiente Sandbox",
        { EQUIFAX_ENVIRONMENT: "sandbox" },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
    [
        "Ambiente Live",
        { EQUIFAX_ENVIRONMENT: "live" },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
    [
        "Vercel Production",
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
        "Endpoint TEST incorrecto",
        {
            EQUIFAX_TEST_BASE_URL:
                "https://api.latam.equifax.com",
        },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
    [
        "Producto comercial incorrecto",
        {
            EQUIFAX_TEST_PRODUCT_NAME:
                "PRODUCTO-INCORRECTO",
        },
        "CONFIG_ERROR",
    ],
    [
        "Lista de documentos ausente",
        {
            EQUIFAX_TEST_ALLOWED_DOCUMENTS: "",
        },
        "CONFIG_ERROR",
    ],
];

for (
    const [index, entry]
    of blockedConfigurations.entries()
) {

    const [name, overrides, code] = entry;

    test(`${index + 16} - ${name}`, async () => {

        const h = createHarness(overrides);

        await assert.rejects(
            h.run(),
            error => error.code === code
        );

        assert.equal(h.calls.length, 0);
    });
}

// ======================================================
// 24-27: DOCUMENTOS INVALIDOS
// ======================================================

const invalidDocuments = [
    ["Documento no autorizado", 100000003],
    ["Documento como texto", "100000001"],
    ["Documento negativo", -1],
    ["Documento decimal", 100000001.5],
];

for (
    const [index, entry]
    of invalidDocuments.entries()
) {

    const [name, document] = entry;

    test(`${index + 24} - ${name}`, async () => {

        const h = createHarness();

        await assert.rejects(
            h.run(document),
            error => error.code === "CONFIG_ERROR"
        );

        assert.equal(h.calls.length, 0);
    });
}

// ======================================================
// 28-33: CAMBIOS DURANTE OAUTH
// ======================================================

const configurationChanges = [
    [
        "Rotacion de Client ID",
        "EQUIFAX_TEST_CLIENT_ID",
        "new-fake-client",
    ],
    [
        "Rotacion de Client Secret",
        "EQUIFAX_TEST_CLIENT_SECRET",
        "new-fake-secret",
    ],
    [
        "Revocacion del documento",
        "EQUIFAX_TEST_ALLOWED_DOCUMENTS",
        String(SECOND_DOCUMENT),
    ],
    [
        "Cambio de ambiente",
        "EQUIFAX_ENVIRONMENT",
        "sandbox",
    ],
    [
        "Deshabilitacion durante OAuth",
        "EQUIFAX_ENABLED",
        "false",
    ],
    [
        "Cambio de configuracion comercial",
        "EQUIFAX_TEST_MODEL",
        "MODELO-INCORRECTO",
    ],
];

for (
    const [index, entry]
    of configurationChanges.entries()
) {

    const [name, key, value] = entry;

    test(`${index + 28} - ${name}`, async () => {

        const h = createHarness();

        h.setOAuthHandler(async () => {

            h.env[key] = value;

            return oauthResponse();
        });

        await expectApiError(
            h.run(),
            "CONFIG_CHANGED",
            false
        );

        assert.equal(h.oauthCalls().length, 1);

        assert.equal(
            h.executionCalls().length,
            0
        );
    });
}

// ======================================================
// 34-37: ERRORES OAUTH Y TOKEN
// ======================================================

test("34 - Error HTTP OAuth", async () => {

    const h = createHarness();

    h.setOAuthHandler(async () =>
        jsonResponse({}, 401)
    );

    await expectApiError(
        h.run(),
        "OAUTH_ERROR",
        false
    );

    assert.equal(h.executionCalls().length, 0);
});

test("35 - Error de red OAuth", async () => {

    const h = createHarness();

    h.setOAuthHandler(async () => {
        throw new Error("Network error");
    });

    await expectApiError(
        h.run(),
        "OAUTH_ERROR",
        false
    );

    assert.equal(h.executionCalls().length, 0);
});

test("36 - Token vacio inyectado", async () => {

    const h = createHarness();

    await expectApiError(
        h.run(DOCUMENT, {
            getAccessToken: async () => "",
        }),
        "INVALID_ACCESS_TOKEN",
        false
    );

    assert.equal(h.executionCalls().length, 0);
});

test("37 - Token con caracteres invalidos", async () => {

    const h = createHarness();

    await expectApiError(
        h.run(DOCUMENT, {
            getAccessToken: async () => "token\n",
        }),
        "INVALID_ACCESS_TOKEN",
        false
    );

    assert.equal(h.executionCalls().length, 0);
});

// ======================================================
// 38-42: ERRORES HTTP SIN REINTENTOS
// ======================================================

for (const [index, status] of [
    400,
    401,
    403,
    429,
    500,
].entries()) {

    test(
        `${index + 38} - HTTP ${status} sin reintento`,
        async () => {

            const h = createHarness();

            h.setExecutionHandler(async () =>
                jsonResponse({}, status)
            );

            await expectApiError(
                h.run(),
                "HTTP_ERROR",
                true,
                status
            );

            assert.equal(
                h.executionCalls().length,
                1
            );

            assert.equal(
                h.invalidations(),
                status === 401 ? 1 : 0
            );
        }
    );
}

// ======================================================
// 43-45: EJECUCION INCIERTA
// ======================================================

test("43 - Error de red durante ejecucion", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => {
        throw new Error("Network error");
    });

    await expectApiError(
        h.run(),
        "NETWORK_OR_TIMEOUT",
        true
    );

    assert.equal(h.executionCalls().length, 1);
});

test("44 - Timeout simulado", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => {

        const error = new Error("Timeout");

        error.name = "TimeoutError";

        throw error;
    });

    await expectApiError(
        h.run(),
        "NETWORK_OR_TIMEOUT",
        true
    );

    assert.equal(h.executionCalls().length, 1);
});

test("45 - JSON invalido", async () => {

    const h = createHarness();

    h.setExecutionHandler(async () => ({
        ok: true,
        status: 200,

        async json() {
            throw new SyntaxError("Invalid JSON");
        },
    }));

    await expectApiError(
        h.run(),
        "INVALID_JSON",
        true,
        200
    );

    assert.equal(h.executionCalls().length, 1);
});

// ======================================================
// 46-50: NORMALIZACION Y AISLAMIENTO
// ======================================================

test("46 - HTTP 200 con resultado incompleto", async () => {

    const h = createHarness();

    const response = creditResponse();

    delete consumer(response)
        .variablesDeSalida.score_veraz;

    h.setExecutionHandler(async () =>
        jsonResponse(response)
    );

    const result = await h.run();

    assert.equal(result.httpStatus, 200);

    assert.equal(
        result.respuesta.valido,
        false
    );

    assert.equal(
        result.respuesta.estado,
        "requiere_revision"
    );

    assert.equal(
        result.respuesta.codigoError,
        "INVALID_CREDIT_RESULT"
    );
});

test("47 - Rechazo crediticio tecnicamente valido", async () => {

    const h = createHarness();

    const response = creditResponse();

    consumer(response).decision.categoria =
        "RECHAZAR";

    h.setExecutionHandler(async () =>
        jsonResponse(response)
    );

    const result = await h.run();

    assert.equal(result.respuesta.valido, true);

    assert.equal(
        result.respuesta.decisionCrediticia,
        "RECHAZAR"
    );

    assert.equal(
        result.habilitaContratacion,
        false
    );
});

test("48 - Minimizacion de datos y credenciales", async () => {

    const h = createHarness();

    const result = await h.run();

    assert.deepEqual(
        plain(result.respuesta),
        {
            valido: true,
            ambiente: "test",
            estadoProveedor: "completed",
            transactionId: "test-transaction-001",
            originalTransactionId:
                "test-original-001",
            decisionCrediticia: "APROBAR",
            scoreCrediticio: 750,
        }
    );

    const serialized = JSON.stringify(result);

    for (const excluded of [
        "income_predictor",
        "total_deuda_bcra",
        "Domicilios",
        "explicacion",
        "fake-test-secret",
        "fake-test-client",
        "fake-uat-access-token",
    ]) {

        assert.equal(
            serialized.includes(excluded),
            false
        );
    }
});

test("49 - Cache OAuth e invalidacion ante 401", async () => {

    const h = createHarness();

    await h.run();

    await h.run();

    assert.equal(h.oauthCalls().length, 1);
    assert.equal(h.executionCalls().length, 2);

    h.setExecutionHandler(async () =>
        jsonResponse({}, 401)
    );

    await expectApiError(
        h.run(),
        "HTTP_ERROR",
        true,
        401
    );

    assert.equal(h.oauthCalls().length, 1);
    assert.equal(h.executionCalls().length, 3);
    assert.equal(h.invalidations(), 1);

    h.setExecutionHandler(async () =>
        jsonResponse(creditResponse())
    );

    // Nueva invocacion explicita del test.
    // No constituye un reintento automatico.

    await h.run();

    assert.equal(h.oauthCalls().length, 2);
    assert.equal(h.executionCalls().length, 4);
});

test("50 - Ejecucion real TEST permanece bloqueada", async () => {

    const h = createHarness();

    const result = await h.run();

    assert.equal(result.simulado, true);

    assert.throws(
        () => h.config.getEquifaxConfig(),
        error =>
            error.code === "ENVIRONMENT_NOT_ALLOWED"
    );

    assert.deepEqual(
        h.calls.map(call => call.url),
        [TOKEN_URL, EXECUTION_URL]
    );
});
