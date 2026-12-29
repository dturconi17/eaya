
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { fileURLToPath } from "node:url";

// ======================================================
// 1. Identificadores ficticios
// ======================================================

const USER_ID =
    "11111111-1111-4111-8111-111111111111";

const CLIENT_ID =
    "22222222-2222-4222-8222-222222222222";

const OPERATION_ID =
    "33333333-3333-4333-8333-333333333333";

const PRODUCT_ID =
    "44444444-4444-4444-8444-444444444444";

const VERIFICATION_ID =
    "55555555-5555-4555-8555-555555555555";

const ATTEMPT_ID =
    "66666666-6666-4666-8666-666666666666";

const OTHER_ID =
    "77777777-7777-4777-8777-777777777777";

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";

const PARAMS = {
    usuarioId: USER_ID,
    leadProductoId: OPERATION_ID,
};

// ======================================================
// 2. Compilar los módulos reales
// ======================================================

const currentFile = fileURLToPath(import.meta.url);
const currentDir = path.dirname(currentFile);

function compile(relativePath) {

    const sourcePath = path.resolve(
        currentDir,
        relativePath
    );

    return ts.transpileModule(
        fs.readFileSync(sourcePath, "utf8"),
        {
            compilerOptions: {
                module: ts.ModuleKind.CommonJS,
                target: ts.ScriptTarget.ES2022,
            },
        }
    ).outputText;
}

const compiledConfig = compile(
    "../../lib/equifax/config.ts"
);

const compiledService = compile(
    "../../lib/equifax/consultar-riesgo.ts"
);

// ======================================================
// 3. Configuración ficticia
// ======================================================

const BASE_ENV = {

    EQUIFAX_ENABLED: "true",
    EQUIFAX_ENVIRONMENT: "sandbox",

    VERCEL_ENV: "preview",

    NEXT_PUBLIC_SUPABASE_URL:
        `https://${TEST_REF}.supabase.co`,

    EQUIFAX_ALLOWED_TEST_SUPABASE_REF:
        TEST_REF,

    EQUIFAX_BASE_URL:
        "https://api.sandbox.latam.equifax.com",

    EQUIFAX_CLIENT_ID: "fake-client-id",
    EQUIFAX_CLIENT_SECRET: "fake-secret",
    EQUIFAX_SCOPE: "fake-scope",

    EQUIFAX_PRODUCT_NAME: "fake-product",
    EQUIFAX_PRODUCT_ORCH: "fake-orch",
    EQUIFAX_CONFIGURATION: "fake-config",
    EQUIFAX_CUSTOMER: "fake-customer",
    EQUIFAX_MODEL: "fake-model",

    EQUIFAX_SANDBOX_CLIENT_ID: CLIENT_ID,
    EQUIFAX_SANDBOX_OPERATION_ID: OPERATION_ID,
    EQUIFAX_SANDBOX_ENTITY_KEY: "987654321",
};

// ======================================================
// 4. Respuestas simuladas
// ======================================================

function defaultReservation() {

    return {
        resultado: "reservado",
        verificacion_id: VERIFICATION_ID,
        intento_id: ATTEMPT_ID,
        lead_producto_id: OPERATION_ID,
        cliente_id: CLIENT_ID,
        producto_id: PRODUCT_ID,
        estado: "consultando",
        ambiente: "sandbox",
    };
}

function defaultProviderResponse() {

    return {
        ambiente: "sandbox",
        httpStatus: 200,
        duracionMs: 120,

        respuesta: {
            transactionId: "fake-transaction",
            originalTransactionId:
                "fake-original-transaction",

            status: "completed",

            rulesEditor: {
                decision: "Pre-aprobado",
                score: 837,
            },
        },
    };
}

// ======================================================
// 5. Error simulado del cliente HTTP
// ======================================================

class MockEquifaxApiError extends Error {

    constructor(
        codigo = "NETWORK_ERROR",
        httpStatus = null,
        duracionMs = 120
    ) {
        super("Error simulado Equifax");

        this.codigo = codigo;
        this.httpStatus = httpStatus;
        this.duracionMs = duracionMs;
        this.requiereRevision = true;
    }
}

// ======================================================
// 6. Entorno aislado de pruebas
// ======================================================

function setup(options = {}) {

    const env = {
        ...BASE_ENV,
        ...options.env,
    };

    const calls = [];

    const profile = {
        id: USER_ID,
        role: "vendedor",
        activo: true,
        ...options.profile,
    };

    const operation = {
        id: OPERATION_ID,
        cliente_id: CLIENT_ID,
        producto_id: PRODUCT_ID,
        ...options.operation,
    };

    const reservation = {
        ...defaultReservation(),
        ...options.reservation,
    };

    const providerResponse =
        options.providerResponse ??
        defaultProviderResponse();

    const supabaseAdmin = {

        from(table) {

            calls.push({
                type: "from",
                table,
            });

            return {

                select(columns) {

                    calls.push({
                        type: "select",
                        table,
                        columns,
                    });

                    return this;
                },

                eq(column, value) {

                    calls.push({
                        type: "eq",
                        table,
                        column,
                        value,
                    });

                    return this;
                },

                async single() {

                    if (table === "profiles") {

                        options.onProfile?.(env);

                        return {
                            data: profile,
                            error:
                                options.profileError ??
                                null,
                        };
                    }

                    if (table === "lead_producto") {

                        options.onOperation?.(env);

                        return {
                            data: operation,
                            error:
                                options.operationError ??
                                null,
                        };
                    }

                    throw new Error(
                        `Tabla inesperada: ${table}`
                    );
                },
            };
        },

        async rpc(name, args) {

            calls.push({
                type: "rpc",
                name,
                args,
            });

            if (name === "equifax_reservar_consulta") {

                options.onReserve?.(env);

                return {
                    data: reservation,
                    error:
                        options.reservationError ??
                        null,
                };
            }

            if (name === "equifax_finalizar_consulta") {

                return {
                    data: {
                        resultado: "finalizado",
                        estado: args.p_estado,
                        intento_id: args.p_intento_id,
                        ...options.finalization,
                    },
                    error:
                        options.finalizationError ??
                        null,
                };
            }

            throw new Error(
                `RPC inesperada: ${name}`
            );
        },
    };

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
                `Dependencia inesperada: ${name}`
            );
        },
    });

    vm.runInContext(
        compiledConfig,
        configContext
    );

    const config = configModule.exports;

    let buildCount = 0;

    const auth = {

        async getEquifaxAccessToken() {

            calls.push({
                type: "oauth",
            });

            options.onOAuth?.(env);

            if (options.oauthError) {
                throw options.oauthError;
            }

            return "fake-access-token";
        },
    };

    const client = {

        EquifaxApiError: MockEquifaxApiError,

        buildEquifaxRequest(entityKey) {

            buildCount += 1;

            calls.push({
                type: "build",
                entityKey,
            });

            if (
                options.buildErrorAt === buildCount
            ) {
                throw new Error(
                    "Error de payload simulado"
                );
            }

            return {};
        },

        async executeEquifaxTransaction(entityKey) {

            calls.push({
                type: "execute",
                entityKey,
            });

            if (options.executionError) {
                throw options.executionError;
            }

            return providerResponse;
        },
    };

    const serviceModule = {
        exports: {},
    };

    const serviceContext = vm.createContext({

        module: serviceModule,
        exports: serviceModule.exports,

        console: {
            error() {},
        },

        require(name) {

            switch (name) {

                case "server-only":
                    return {};

                case "@/lib/supabaseAdmin":
                    return { supabaseAdmin };

                case "./config":
                    return config;

                case "./auth":
                    return auth;

                case "./client":
                    return client;

                default:
                    throw new Error(
                        `Dependencia inesperada: ${name}`
                    );
            }
        },
    });

    vm.runInContext(
        compiledService,
        serviceContext
    );

    return {

        calls,
        env,

        run(params = PARAMS) {

            return serviceModule.exports
                .consultarRiesgoCrediticio(params);
        },
    };
}

// ======================================================
// 7. Funciones auxiliares
// ======================================================

function count(context, type) {

    return context.calls.filter(
        call => call.type === type
    ).length;
}

function reservations(context) {

    return context.calls.filter(
        call =>
            call.type === "rpc" &&
            call.name === "equifax_reservar_consulta"
    );
}

function finalizations(context) {

    return context.calls.filter(
        call =>
            call.type === "rpc" &&
            call.name === "equifax_finalizar_consulta"
    );
}

async function expectError(
    context,
    codigo,
    httpStatus,
    params = PARAMS
) {

    await assert.rejects(

        () => context.run(params),

        error =>
            error.name === "EquifaxServiceError" &&
            error.codigo === codigo &&
            error.httpStatus === httpStatus
    );
}

function assertNoDatabase(context) {

    assert.equal(count(context, "from"), 0);
    assert.equal(count(context, "rpc"), 0);
}

function assertNoProvider(context) {

    assert.equal(count(context, "oauth"), 0);
    assert.equal(count(context, "execute"), 0);
}

function assertFinalState(
    context,
    estado,
    codigoError = null
) {

    const records = finalizations(context);

    assert.equal(records.length, 1);

    assert.equal(
        records[0].args.p_intento_id,
        ATTEMPT_ID
    );

    assert.equal(
        records[0].args.p_estado,
        estado
    );

    assert.equal(
        records[0].args.p_codigo_error,
        codigoError
    );

    return records[0].args;
}

// ======================================================
// 8. Pruebas de configuración y seguridad
// ======================================================

const blockedConfigurations = [

    [
        "01 - Integración deshabilitada",
        { EQUIFAX_ENABLED: "false" },
        "DISABLED",
    ],

    [
        "02 - Ambiente TEST bloqueado",
        { EQUIFAX_ENVIRONMENT: "test" },
        "ENVIRONMENT_NOT_ALLOWED",
    ],

    [
        "03 - Ambiente LIVE bloqueado",
        { EQUIFAX_ENVIRONMENT: "live" },
        "ENVIRONMENT_NOT_ALLOWED",
    ],

    [
        "04 - Vercel Production bloqueado",
        { VERCEL_ENV: "production" },
        "DATABASE_ENVIRONMENT_MISMATCH",
    ],

    [
        "05 - Supabase no autorizado",
        {
            NEXT_PUBLIC_SUPABASE_URL:
                "https://abcdefghijklmnopqrst.supabase.co",
        },
        "DATABASE_ENVIRONMENT_MISMATCH",
    ],

    [
        "06 - Credencial OAuth ausente",
        { EQUIFAX_CLIENT_SECRET: undefined },
        "CONFIG_ERROR",
    ],

    [
        "07 - Identificador ficticio inválido",
        { EQUIFAX_SANDBOX_ENTITY_KEY: "invalid" },
        "CONFIG_ERROR",
    ],

    [
        "08 - URL Equifax no autorizada",
        {
            EQUIFAX_BASE_URL:
                "https://example.com",
        },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
];

for (
    const [name, env, codigo]
    of blockedConfigurations
) {

    test(name, async () => {

        const context = setup({ env });

        await expectError(context, codigo, 503);

        assertNoDatabase(context);
        assertNoProvider(context);
    });
}

test("09 - Usuario con UUID inválido", async () => {

    const context = setup();

    await expectError(
        context,
        "INVALID_IDS",
        400,
        {
            ...PARAMS,
            usuarioId: "invalid",
        }
    );

    assertNoDatabase(context);
    assertNoProvider(context);
});

test("10 - Operación con UUID inválido", async () => {

    const context = setup();

    await expectError(
        context,
        "INVALID_IDS",
        400,
        {
            ...PARAMS,
            leadProductoId: "invalid",
        }
    );

    assertNoDatabase(context);
    assertNoProvider(context);
});

test("11 - Operación ficticia no autorizada", async () => {

    const context = setup();

    await expectError(
        context,
        "SANDBOX_RESTRICTED",
        403,
        {
            ...PARAMS,
            leadProductoId: OTHER_ID,
        }
    );

    assertNoDatabase(context);
    assertNoProvider(context);
});

test("12 - Payload inválido antes de reservar", async () => {

    const context = setup({
        buildErrorAt: 1,
    });

    await expectError(
        context,
        "CONFIG_ERROR",
        503
    );

    assertNoDatabase(context);
    assertNoProvider(context);
});

// ======================================================
// 9. Pruebas de permisos comerciales
// ======================================================

for (
    const [number, role]
    of [
        ["13", "admin"],
        ["14", "supervisor"],
        ["15", "vendedor"],
    ]
) {

    test(
        `${number} - Rol ${role} autorizado`,
        async () => {

            const context = setup({
                profile: { role },
            });

            const result = await context.run();

            assert.equal(result.success, true);

            assert.equal(
                reservations(context).length,
                1
            );

            assert.equal(
                count(context, "execute"),
                1
            );
        }
    );
}

test("16 - Gerente no autorizado", async () => {

    const context = setup({
        profile: { role: "gerente" },
    });

    await expectError(
        context,
        "FORBIDDEN",
        403
    );

    assert.equal(reservations(context).length, 0);
    assertNoProvider(context);
});

test("17 - Usuario inactivo", async () => {

    const context = setup({
        profile: { activo: false },
    });

    await expectError(
        context,
        "FORBIDDEN",
        403
    );

    assert.equal(reservations(context).length, 0);
    assertNoProvider(context);
});

test("18 - Error al recuperar perfil", async () => {

    const context = setup({
        profileError: {
            code: "PGRST116",
        },
    });

    await expectError(
        context,
        "FORBIDDEN",
        403
    );

    assert.equal(reservations(context).length, 0);
    assertNoProvider(context);
});

test("19 - Operación de otro cliente", async () => {

    const context = setup({
        operation: {
            cliente_id: OTHER_ID,
        },
    });

    await expectError(
        context,
        "INVALID_SANDBOX_OPERATION",
        403
    );

    assert.equal(reservations(context).length, 0);
    assertNoProvider(context);
});

test("20 - Error al recuperar operación", async () => {

    const context = setup({
        operationError: {
            code: "PGRST116",
        },
    });

    await expectError(
        context,
        "INVALID_SANDBOX_OPERATION",
        403
    );

    assert.equal(reservations(context).length, 0);
    assertNoProvider(context);
});

// ======================================================
// 10. Reservas y prevención de duplicados
// ======================================================

test("21 - Parámetros correctos de reserva", async () => {

    const context = setup();

    await context.run();

    const records = reservations(context);

    assert.equal(records.length, 1);

    assert.equal(
        records[0].args.p_usuario_id,
        USER_ID
    );

    assert.equal(
        records[0].args.p_lead_producto_id,
        OPERATION_ID
    );

    assert.equal(
        records[0].args.p_ambiente,
        "sandbox"
    );
});

test("22 - Recuperar consulta existente", async () => {

    const context = setup({
        reservation: {
            resultado: "existente",
            estado: "completado",
        },
    });

    const result = await context.run();

    assert.equal(result.success, true);
    assert.equal(result.existente, true);

    assert.equal(
        result.verificacionId,
        VERIFICATION_ID
    );

    assertNoProvider(context);

    assert.equal(
        finalizations(context).length,
        0
    );
});

test("23 - Consulta en curso bloqueada", async () => {

    const context = setup({
        reservation: {
            resultado: "bloqueado",
            estado: "consultando",
        },
    });

    await expectError(
        context,
        "CONSULTATION_BLOCKED",
        409
    );

    assertNoProvider(context);
});

test("24 - Consulta pendiente de revisión bloqueada", async () => {

    const context = setup({
        reservation: {
            resultado: "bloqueado",
            estado: "requiere_revision",
        },
    });

    await expectError(
        context,
        "CONSULTATION_BLOCKED",
        409
    );

    assertNoProvider(context);
});

test("25 - Reserva rechazada por permisos SQL", async () => {

    const context = setup({
        reservationError: {
            code: "42501",
        },
    });

    await expectError(
        context,
        "RESERVATION_ERROR",
        403
    );

    assertNoProvider(context);
});

test("26 - Error general de reserva", async () => {

    const context = setup({
        reservationError: {
            code: "XX000",
        },
    });

    await expectError(
        context,
        "RESERVATION_ERROR",
        409
    );

    assertNoProvider(context);
});

const invalidReservations = [

    ["27", "Intento inválido", {
        intento_id: "invalid",
    }],

    ["28", "Ambiente incorrecto", {
        ambiente: "test",
    }],

    ["29", "Cliente incorrecto", {
        cliente_id: OTHER_ID,
    }],

    ["30", "Operación incorrecta", {
        lead_producto_id: OTHER_ID,
    }],

    ["31", "Producto incorrecto", {
        producto_id: OTHER_ID,
    }],
];

for (
    const [number, description, reservation]
    of invalidReservations
) {

    test(
        `${number} - Reserva: ${description}`,
        async () => {

            const context = setup({
                reservation,
            });

            await expectError(
                context,
                "INVALID_RESERVATION",
                500
            );

            assertNoProvider(context);

            assert.equal(
                finalizations(context).length,
                0
            );
        }
    );
}

// ======================================================
// 11. Cambios de configuración durante el proceso
// ======================================================

test("32 - Configuración modificada antes de reservar", async () => {

    const context = setup({

        onOperation(env) {
            env.EQUIFAX_CLIENT_SECRET =
                "rotated-secret";
        },
    });

    await expectError(
        context,
        "CONFIG_CHANGED",
        503
    );

    assert.equal(reservations(context).length, 0);
    assertNoProvider(context);
});

test("33 - Configuración modificada después de reservar", async () => {

    const context = setup({

        onReserve(env) {
            env.EQUIFAX_CLIENT_SECRET =
                "rotated-secret";
        },
    });

    await expectError(
        context,
        "CONFIG_ERROR",
        503
    );

    assertFinalState(
        context,
        "error",
        "CONFIG_ERROR"
    );

    assertNoProvider(context);
});

test("34 - Payload inválido después de reservar", async () => {

    const context = setup({
        buildErrorAt: 2,
    });

    await expectError(
        context,
        "CONFIG_ERROR",
        503
    );

    assertFinalState(
        context,
        "error",
        "CONFIG_ERROR"
    );

    assertNoProvider(context);
});

test("35 - Credenciales modificadas durante OAuth", async () => {

    const context = setup({

        onOAuth(env) {
            env.EQUIFAX_CLIENT_SECRET =
                "rotated-secret";
        },
    });

    await expectError(
        context,
        "CONFIG_CHANGED",
        503
    );

    assertFinalState(
        context,
        "error",
        "CONFIG_CHANGED"
    );

    assert.equal(count(context, "execute"), 0);
});

test("36 - Integración deshabilitada durante OAuth", async () => {

    const context = setup({

        onOAuth(env) {
            env.EQUIFAX_ENABLED = "false";
        },
    });

    await expectError(
        context,
        "CONFIG_CHANGED",
        503
    );

    assertFinalState(
        context,
        "error",
        "CONFIG_CHANGED"
    );

    assert.equal(count(context, "execute"), 0);
});

// ======================================================
// 12. OAuth y ejecución crediticia
// ======================================================

test("37 - Error OAuth sin consulta crediticia", async () => {

    const context = setup({
        oauthError: new Error("OAuth failed"),
    });

    await expectError(
        context,
        "OAUTH_ERROR",
        502
    );

    assertFinalState(
        context,
        "error",
        "OAUTH_ERROR"
    );

    assert.equal(count(context, "execute"), 0);
});

test("38 - Error de ejecución requiere revisión", async () => {

    const context = setup({

        executionError:
            new MockEquifaxApiError(
                "NETWORK_ERROR",
                null,
                120
            ),
    });

    await expectError(
        context,
        "REQUIRES_REVIEW",
        502
    );

    const record = assertFinalState(
        context,
        "requiere_revision",
        "NETWORK_ERROR"
    );

    assert.equal(record.p_duracion_ms, 120);
    assert.equal(count(context, "execute"), 1);
});

test("39 - Error HTTP 500 sin reintento", async () => {

    const context = setup({

        executionError:
            new MockEquifaxApiError(
                "HTTP_ERROR",
                500,
                150
            ),
    });

    await expectError(
        context,
        "REQUIRES_REVIEW",
        502
    );

    const record = assertFinalState(
        context,
        "requiere_revision",
        "HTTP_ERROR"
    );

    assert.equal(record.p_http_status, 500);
    assert.equal(count(context, "execute"), 1);
});

test("40 - Error inesperado durante ejecución", async () => {

    const context = setup({
        executionError:
            new Error("Unexpected error"),
    });

    await expectError(
        context,
        "REQUIRES_REVIEW",
        502
    );

    assertFinalState(
        context,
        "requiere_revision",
        "EXECUTION_UNCERTAIN"
    );
});

test("41 - Estado del proveedor no confirmado", async () => {

    const response = defaultProviderResponse();

    response.respuesta.status = "pending";

    const context = setup({
        providerResponse: response,
    });

    await expectError(
        context,
        "UNCONFIRMED_PROVIDER_STATUS",
        502
    );

    assertFinalState(
        context,
        "requiere_revision",
        "UNCONFIRMED_PROVIDER_STATUS"
    );
});

// ======================================================
// 13. Validación del resultado crediticio
// ======================================================

const invalidCreditResults = [

    ["42", "Decisión vacía", {
        decision: "",
    }],

    ["43", "Decisión demasiado extensa", {
        decision: "x".repeat(201),
    }],

    ["44", "Score ausente", {
        score: undefined,
    }],

    ["45", "Score no numérico", {
        score: "837",
    }],

    ["46", "Score no finito", {
        score: Infinity,
    }],
];

for (
    const [number, description, fields]
    of invalidCreditResults
) {

    test(
        `${number} - ${description}`,
        async () => {

            const response =
                defaultProviderResponse();

            Object.assign(
                response.respuesta.rulesEditor,
                fields
            );

            const context = setup({
                providerResponse: response,
            });

            await expectError(
                context,
                "INVALID_CREDIT_RESULT",
                502
            );

            assertFinalState(
                context,
                "requiere_revision",
                "INVALID_CREDIT_RESULT"
            );
        }
    );
}

test("47 - Consulta completada y persistida", async () => {

    const context = setup();

    const result = await context.run();

    assert.equal(result.success, true);
    assert.equal(result.existente, false);
    assert.equal(result.estado, "completado");
    assert.equal(result.ambiente, "sandbox");

    assert.equal(
        result.verificacionId,
        VERIFICATION_ID
    );

    assert.equal(
        result.intentoId,
        ATTEMPT_ID
    );

    const record = assertFinalState(
        context,
        "completado"
    );

    assert.equal(
        record.p_decision_crediticia,
        "Pre-aprobado"
    );

    assert.equal(
        record.p_score_crediticio,
        837
    );

    assert.equal(
        record.p_transaction_id,
        "fake-transaction"
    );

    assert.equal(
        record.p_original_transaction_id,
        "fake-original-transaction"
    );

    assert.equal(record.p_http_status, 200);
    assert.equal(record.p_duracion_ms, 120);
});

test("48 - Respuesta sin datos crediticios sensibles", async () => {

    const context = setup();

    const result = await context.run();

    assert.deepEqual(
        Object.keys(result).sort(),
        [
            "success",
            "existente",
            "verificacionId",
            "intentoId",
            "estado",
            "ambiente",
        ].sort()
    );
});

// ======================================================
// 14. Persistencia y recuperación
// ======================================================

test("49 - Error de persistencia sin reintento", async () => {

    const context = setup({
        finalizationError: {
            code: "XX000",
        },
    });

    await expectError(
        context,
        "PERSISTENCE_ERROR",
        500
    );

    assert.equal(count(context, "execute"), 1);

    assert.equal(
        finalizations(context).length,
        1
    );
});

test("50 - Estado de finalización incorrecto", async () => {

    const context = setup({
        finalization: {
            estado: "error",
        },
    });

    await expectError(
        context,
        "PERSISTENCE_ERROR",
        500
    );

    assert.equal(count(context, "execute"), 1);
});

test("51 - Intento de finalización incorrecto", async () => {

    const context = setup({
        finalization: {
            intento_id: OTHER_ID,
        },
    });

    await expectError(
        context,
        "PERSISTENCE_ERROR",
        500
    );

    assert.equal(count(context, "execute"), 1);
});

test("52 - Finalización idempotente", async () => {

    const context = setup({
        finalization: {
            resultado: "ya_finalizado",
        },
    });

    const result = await context.run();

    assert.equal(result.success, true);

    assert.equal(count(context, "execute"), 1);

    assert.equal(
        finalizations(context).length,
        1
    );
});

test("53 - Orden correcto de ejecución comercial", async () => {

    const context = setup();

    await context.run();

    const sequence = context.calls

        .filter(call =>
            [
                "build",
                "rpc",
                "oauth",
                "execute",
            ].includes(call.type)
        )

        .map(call =>
            call.type === "rpc"
                ? call.name
                : call.type
        );

    assert.deepEqual(sequence, [
        "build",
        "equifax_reservar_consulta",
        "build",
        "oauth",
        "execute",
        "equifax_finalizar_consulta",
    ]);
});
