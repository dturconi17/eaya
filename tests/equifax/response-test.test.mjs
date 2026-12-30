
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";

// ======================================================
// EQ-04.5.6
// Pruebas del adaptador de respuesta Equifax TEST
// ======================================================

const TRANSACTION_ID = "test-transaction-001";
const ORIGINAL_TRANSACTION_ID = "test-original-001";

const source = fs.readFileSync(
    path.resolve("lib/equifax/response-test.ts"),
    "utf8"
);

const compiled = ts.transpileModule(source, {
    compilerOptions: {
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
    },
}).outputText;

// ======================================================
// HARNESS
// ======================================================

function createHarness() {

    const calls = [];

    const responseModule = {
        exports: {},
    };

    vm.runInNewContext(compiled, {
        module: responseModule,
        exports: responseModule.exports,

        fetch(...args) {
            calls.push(args);

            throw new Error(
                "Las pruebas no permiten conexiones HTTP."
            );
        },

        require(name) {
            if (name === "server-only") {
                return {};
            }

            throw new Error(
                `Dependencia inesperada: ${name}`
            );
        },
    });

    return {
        normalize:
            responseModule.exports
                .normalizeEquifaxTestResponse,

        calls,
    };
}

function plain(value) {
    return JSON.parse(JSON.stringify(value));
}

// ======================================================
// RESPUESTA SIMULADA
// ======================================================

function validResponse() {

    return {
        transactionId: TRANSACTION_ID,

        originalTransactionId:
            ORIGINAL_TRANSACTION_ID,

        status: "completed",

        interconnectResponse: {
            applicants: {
                primaryConsumer: {
                    variablesDeEntrada: {
                        documento: 100000001,
                        nombre: "PERSONA SIMULADA",
                    },

                    variablesDeSalida: {
                        score_veraz: 750,
                        income_predictor: 1500000,
                        total_deuda_bcra: 500000,
                        Domicilios: "DOMICILIO SIMULADO",
                        Telefonos: "TELEFONO SIMULADO",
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

function expectReview(result, code) {

    assert.equal(result.valido, false);

    assert.equal(result.ambiente, "test");

    assert.equal(
        result.estado,
        "requiere_revision"
    );

    assert.equal(result.codigoError, code);

    assert.equal(
        Object.hasOwn(result, "scoreCrediticio"),
        false
    );

    assert.equal(
        Object.hasOwn(result, "decisionCrediticia"),
        false
    );
}

// ======================================================
// 01-10: RESPUESTAS VALIDAS
// ======================================================

test("01 - Respuesta TEST normalizada completa", () => {

    const { normalize } = createHarness();

    assert.deepEqual(
        plain(normalize(validResponse())),
        {
            valido: true,
            ambiente: "test",
            estadoProveedor: "completed",
            transactionId: TRANSACTION_ID,
            originalTransactionId:
                ORIGINAL_TRANSACTION_ID,
            decisionCrediticia: "APROBAR",
            scoreCrediticio: 750,
        }
    );
});

test("02 - Decision RECHAZAR conservada", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    consumer(response).decision.categoria =
        "RECHAZAR";

    const result = normalize(response);

    assert.equal(result.valido, true);

    assert.equal(
        result.decisionCrediticia,
        "RECHAZAR"
    );
});

test("03 - Decision no reinterpretada", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    consumer(response).decision.categoria =
        "REVISION_MANUAL";

    const result = normalize(response);

    assert.equal(result.valido, true);

    assert.equal(
        result.decisionCrediticia,
        "REVISION_MANUAL"
    );
});

test("04 - Normalizacion de espacios en decision", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    consumer(response).decision.categoria =
        " APROBAR ";

    assert.equal(
        normalize(response).decisionCrediticia,
        "APROBAR"
    );
});

test("05 - Transaccion original opcional", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    delete response.originalTransactionId;

    const result = normalize(response);

    assert.equal(result.valido, true);

    assert.equal(
        Object.hasOwn(
            result,
            "originalTransactionId"
        ),
        false
    );
});

test("06 - Normalizacion de transactionId", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    response.transactionId =
        ` ${TRANSACTION_ID} `;

    assert.equal(
        normalize(response).transactionId,
        TRANSACTION_ID
    );
});

test("07 - Normalizacion de originalTransactionId", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    response.originalTransactionId =
        ` ${ORIGINAL_TRANSACTION_ID} `;

    assert.equal(
        normalize(response).originalTransactionId,
        ORIGINAL_TRANSACTION_ID
    );
});

test("08 - Score numerico cero sin conversion", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    consumer(response)
        .variablesDeSalida.score_veraz = 0;

    const result = normalize(response);

    assert.equal(result.valido, true);
    assert.equal(result.scoreCrediticio, 0);
});

test("09 - Score decimal sin conversion", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    consumer(response)
        .variablesDeSalida.score_veraz = 750.5;

    const result = normalize(response);

    assert.equal(result.valido, true);
    assert.equal(result.scoreCrediticio, 750.5);
});

test("10 - No modifica la respuesta original", () => {

    const { normalize } = createHarness();

    const response = validResponse();

    const snapshot = structuredClone(response);

    normalize(response);

    assert.deepEqual(response, snapshot);
});

// ======================================================
// 11-15: ESTRUCTURA PRINCIPAL INVALIDA
// ======================================================

const invalidResponses = [
    ["Respuesta nula", null],
    ["Respuesta indefinida", undefined],
    ["Respuesta array", []],
    ["Respuesta texto", "invalid"],
    ["Respuesta numerica", 123],
];

for (const [index, entry] of invalidResponses.entries()) {

    const [name, value] = entry;

    test(`${index + 11} - ${name}`, () => {

        const { normalize } = createHarness();

        expectReview(
            normalize(value),
            "INVALID_RESPONSE"
        );
    });
}

// ======================================================
// 16-22: TRANSACTION ID INVALIDO
// ======================================================

const invalidTransactionIds = [
    ["Transaction ID ausente", undefined],
    ["Transaction ID nulo", null],
    ["Transaction ID vacio", ""],
    ["Transaction ID con espacios", "   "],
    ["Transaction ID numerico", 123],
    ["Transaction ID demasiado largo", "a".repeat(201)],
    ["Transaction ID con caracteres invalidos", "abc/def"],
];

for (
    const [index, entry]
    of invalidTransactionIds.entries()
) {

    const [name, value] = entry;

    test(`${index + 16} - ${name}`, () => {

        const { normalize } = createHarness();

        const response = validResponse();

        response.transactionId = value;

        const result = normalize(response);

        expectReview(
            result,
            "INVALID_TRANSACTION_ID"
        );

        assert.equal(
            Object.hasOwn(result, "transactionId"),
            false
        );
    });
}

// ======================================================
// 23-27: ORIGINAL TRANSACTION ID INVALIDO
// ======================================================

const invalidOriginalIds = [
    ["Original ID nulo", null],
    ["Original ID vacio", ""],
    ["Original ID numerico", 123],
    ["Original ID demasiado largo", "a".repeat(201)],
    ["Original ID con caracteres invalidos", "abc/def"],
];

for (
    const [index, entry]
    of invalidOriginalIds.entries()
) {

    const [name, value] = entry;

    test(`${index + 23} - ${name}`, () => {

        const { normalize } = createHarness();

        const response = validResponse();

        response.originalTransactionId = value;

        const result = normalize(response);

        expectReview(
            result,
            "INVALID_ORIGINAL_TRANSACTION_ID"
        );

        assert.equal(
            result.transactionId,
            TRANSACTION_ID
        );

        assert.equal(
            Object.hasOwn(
                result,
                "originalTransactionId"
            ),
            false
        );
    });
}

// ======================================================
// 28-32: ESTADO TECNICO NO CONFIRMADO
// ======================================================

const invalidStatuses = [
    ["Estado ausente", undefined],
    ["Estado pendiente", "pending"],
    ["Estado fallido", "failed"],
    ["Estado en mayusculas", "COMPLETED"],
    ["Estado desconocido", "unknown"],
];

for (const [index, entry] of invalidStatuses.entries()) {

    const [name, value] = entry;

    test(`${index + 28} - ${name}`, () => {

        const { normalize } = createHarness();

        const response = validResponse();

        response.status = value;

        const result = normalize(response);

        expectReview(
            result,
            "UNCONFIRMED_PROVIDER_STATUS"
        );

        assert.equal(
            result.transactionId,
            TRANSACTION_ID
        );

        assert.equal(
            result.originalTransactionId,
            ORIGINAL_TRANSACTION_ID
        );
    });
}

// ======================================================
// 33-37: ESTRUCTURA INTERCONNECT INCOMPLETA
// ======================================================

const invalidStructures = [
    [
        "InterconnectResponse ausente",
        response => {
            delete response.interconnectResponse;
        },
        "INVALID_RESPONSE",
    ],
    [
        "Applicants ausente",
        response => {
            delete response.interconnectResponse
                .applicants;
        },
        "INVALID_RESPONSE",
    ],
    [
        "PrimaryConsumer ausente",
        response => {
            delete response.interconnectResponse
                .applicants.primaryConsumer;
        },
        "INVALID_RESPONSE",
    ],
    [
        "Variables de salida ausentes",
        response => {
            delete consumer(response)
                .variablesDeSalida;
        },
        "INVALID_CREDIT_RESULT",
    ],
    [
        "Objeto decision ausente",
        response => {
            delete consumer(response).decision;
        },
        "INVALID_CREDIT_RESULT",
    ],
];

for (
    const [index, entry]
    of invalidStructures.entries()
) {

    const [name, mutate, code] = entry;

    test(`${index + 33} - ${name}`, () => {

        const { normalize } = createHarness();

        const response = validResponse();

        mutate(response);

        const result = normalize(response);

        expectReview(result, code);

        assert.equal(
            result.transactionId,
            TRANSACTION_ID
        );
    });
}

// ======================================================
// 38-43: SCORE INVALIDO
// ======================================================

const invalidScores = [
    ["Score ausente", undefined],
    ["Score nulo", null],
    ["Score texto", "750"],
    ["Score NaN", NaN],
    ["Score infinito", Infinity],
    ["Score booleano", true],
];

for (const [index, entry] of invalidScores.entries()) {

    const [name, value] = entry;

    test(`${index + 38} - ${name}`, () => {

        const { normalize } = createHarness();

        const response = validResponse();

        consumer(response)
            .variablesDeSalida.score_veraz = value;

        expectReview(
            normalize(response),
            "INVALID_CREDIT_RESULT"
        );
    });
}

// ======================================================
// 44-47: DECISION INVALIDA
// ======================================================

const invalidDecisions = [
    ["Decision ausente", undefined],
    ["Decision vacia", "   "],
    ["Decision demasiado extensa", "A".repeat(201)],
    ["Decision con caracteres de control", "APROBAR\n"],
];

for (
    const [index, entry]
    of invalidDecisions.entries()
) {

    const [name, value] = entry;

    test(`${index + 44} - ${name}`, () => {

        const { normalize } = createHarness();

        const response = validResponse();

        consumer(response).decision.categoria =
            value;

        expectReview(
            normalize(response),
            "INVALID_CREDIT_RESULT"
        );
    });
}

// ======================================================
// 48-50: AISLAMIENTO Y MINIMIZACION
// ======================================================

test("48 - Formato Sandbox rechazado", () => {

    const { normalize } = createHarness();

    const response = {
        transactionId: TRANSACTION_ID,
        status: "completed",

        rulesEditor: {
            decision: "Pre-aprobado",
            score: 837,
        },
    };

    expectReview(
        normalize(response),
        "INVALID_RESPONSE"
    );
});

test("49 - Resultado sin datos crediticios adicionales", () => {

    const { normalize } = createHarness();

    const result = normalize(validResponse());

    assert.deepEqual(
        Object.keys(result).sort(),
        [
            "valido",
            "ambiente",
            "estadoProveedor",
            "transactionId",
            "originalTransactionId",
            "decisionCrediticia",
            "scoreCrediticio",
        ].sort()
    );

    const serialized = JSON.stringify(result);

    const excluded = [
        "documento",
        "nombre",
        "income_predictor",
        "total_deuda_bcra",
        "Domicilios",
        "Telefonos",
        "explicacion",
        "PERSONA SIMULADA",
        "DOMICILIO SIMULADO",
        "TELEFONO SIMULADO",
        "Explicacion simulada",
    ];

    for (const value of excluded) {

        assert.equal(
            serialized.includes(value),
            false
        );
    }
});

test("50 - Normalizacion sin conexiones HTTP", () => {

    const { normalize, calls } = createHarness();

    normalize(validResponse());

    normalize(null);

    normalize({
        transactionId: TRANSACTION_ID,
        status: "failed",
    });

    assert.equal(calls.length, 0);
});
