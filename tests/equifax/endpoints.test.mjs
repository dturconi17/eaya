
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { fileURLToPath } from "node:url";

// ======================================================
// 1. Datos ficticios
// ======================================================

const TEST_REF = "qgiqxoevdzbxzhbqnxyx";

const USER_ID = "11111111-1111-4111-8111-111111111111";
const CLIENT_ID = "22222222-2222-4222-8222-222222222222";
const OPERATION_ID = "33333333-3333-4333-8333-333333333333";
const PRODUCT_ID = "44444444-4444-4444-8444-444444444444";
const VERIFICATION_ID = "55555555-5555-4555-8555-555555555555";
const ATTEMPT_ID = "66666666-6666-4666-8666-666666666666";
const OTHER_ID = "77777777-7777-4777-8777-777777777777";

const BASE_ENV = {
    EQUIFAX_ENABLED: "true",
    EQUIFAX_ENVIRONMENT: "sandbox",

    VERCEL_ENV: "preview",

    NEXT_PUBLIC_SUPABASE_URL:
        `https://${TEST_REF}.supabase.co`,

    NEXT_PUBLIC_SUPABASE_ANON_KEY:
        "fake-anon-key",

    EQUIFAX_ALLOWED_TEST_SUPABASE_REF:
        TEST_REF,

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

    EQUIFAX_SANDBOX_CLIENT_ID: CLIENT_ID,
    EQUIFAX_SANDBOX_OPERATION_ID: OPERATION_ID,
    EQUIFAX_SANDBOX_ENTITY_KEY: "987654321",
};

const DEFAULT_PROFILE = {
    id: USER_ID,
    role: "admin",
    activo: true,
};

const DEFAULT_OPERATION = {
    id: OPERATION_ID,
    cliente_id: CLIENT_ID,
    producto_id: PRODUCT_ID,
    estado: "pendiente_datos",
};

const DEFAULT_PRODUCT = {
    id: PRODUCT_ID,
    requiere_validacion_crediticia: true,
};

const DEFAULT_VERIFICATION = {
    id: VERIFICATION_ID,
    cliente_id: CLIENT_ID,
    producto_id: PRODUCT_ID,
    estado: "completado",
    ambiente: "sandbox",
    updated_at: "2026-12-29T12:00:00Z",
};

const DEFAULT_ATTEMPT = {
    id: ATTEMPT_ID,
    estado: "completado",
    decision_crediticia: "Pre-aprobado",
    score_crediticio: 837,
    codigo_error: null,
    finalizado_at: "2026-12-29T12:00:00Z",
};

const DEFAULT_SERVICE_RESULT = {
    success: true,
    existente: false,
    verificacionId: VERIFICATION_ID,
    intentoId: ATTEMPT_ID,
    estado: "completado",
    ambiente: "sandbox",
};

// ======================================================
// 2. Compilar los módulos reales
// ======================================================

const currentFile = fileURLToPath(import.meta.url);
const currentDir = path.dirname(currentFile);
const projectDir = path.resolve(currentDir, "../..");

function compileModule(filename) {
    const source = fs.readFileSync(
        path.join(projectDir, filename),
        "utf8"
    );

    return ts.transpileModule(source, {
        compilerOptions: {
            module: ts.ModuleKind.CommonJS,
            target: ts.ScriptTarget.ES2022,
        },
    }).outputText;
}

const COMPILED = {
    config: compileModule("lib/equifax/config.ts"),

    consultar: compileModule(
        "app/api/equifax/consultar/route.ts"
    ),

    estado: compileModule(
        "app/api/equifax/estado/route.ts"
    ),

    principal: compileModule(
        "app/api/equifax/route.ts"
    ),
};

const ROUTES = [
    "consultar",
    "estado",
    "principal",
];

// ======================================================
// 3. Simulación del error del servicio comercial
// ======================================================

class MockEquifaxServiceError extends Error {
    constructor(message, codigo, httpStatus) {
        super(message);

        this.name = "EquifaxServiceError";
        this.codigo = codigo;
        this.httpStatus = httpStatus;
    }
}

// ======================================================
// 4. Infraestructura de pruebas
// ======================================================

function setup(options = {}) {
    const env = {
        ...BASE_ENV,
        ...options.env,
    };

    const calls = [];
    const modules = new Map();

    function record(type, details = {}) {
        calls.push({ type, ...details });
    }

    // --------------------------------------------------
    // NextResponse
    // --------------------------------------------------

    const nextServer = {
        NextResponse: {
            json(body, init = {}) {
                return new Response(
                    JSON.stringify(body),
                    {
                        status: init.status ?? 200,
                        headers: {
                            "Content-Type": "application/json",
                            ...init.headers,
                        },
                    }
                );
            },
        },
    };

    // --------------------------------------------------
    // Supabase Auth
    // --------------------------------------------------

    function createClient(url, key, config) {
        record("createClient", {
            url,
            key,
            config,
        });

        return {
            auth: {
                async getUser(token) {
                    record("getUser", { token });

                    if (options.authThrows) {
                        throw new Error(
                            "fake-auth-internal-error"
                        );
                    }

                    if (options.authError) {
                        return {
                            data: { user: null },
                            error: {
                                message: "Invalid session",
                            },
                        };
                    }

                    return {
                        data: {
                            user: options.noUser
                                ? null
                                : { id: USER_ID },
                        },
                        error: null,
                    };
                },
            },
        };
    }

    // --------------------------------------------------
    // Datos simulados de Supabase
    // --------------------------------------------------

    const tables = {
        profiles: {
            ...DEFAULT_PROFILE,
            ...options.profile,
        },

        lead_producto: {
            ...DEFAULT_OPERATION,
            ...options.operation,
        },

        productos: {
            ...DEFAULT_PRODUCT,
            ...options.product,
        },

        cliente_verificaciones_crediticias:
            options.verification === null
                ? null
                : {
                    ...DEFAULT_VERIFICATION,
                    ...options.verification,
                },

        equifax_solicitudes_consulta:
            options.attempt === null
                ? null
                : {
                    ...DEFAULT_ATTEMPT,
                    ...options.attempt,
                },
    };

    function getTableResult(table) {
        if (!Object.hasOwn(tables, table)) {
            throw new Error(
                `Tabla no autorizada: ${table}`
            );
        }

        if (options.tableErrors?.includes(table)) {
            return {
                data: null,
                error: {
                    code: "XX000",
                    message: "fake-database-error",
                },
            };
        }

        return {
            data: tables[table],
            error: null,
        };
    }

    // --------------------------------------------------
    // Supabase Admin
    // --------------------------------------------------

    const supabaseAdmin = {
        from(table) {
            record("from", { table });

            const query = {
                select(columns) {
                    record("select", {
                        table,
                        columns,
                    });

                    return query;
                },

                eq(column, value) {
                    record("eq", {
                        table,
                        column,
                        value,
                    });

                    return query;
                },

                order(column, config) {
                    record("order", {
                        table,
                        column,
                        config,
                    });

                    return query;
                },

                limit(value) {
                    record("limit", {
                        table,
                        value,
                    });

                    return query;
                },

                async single() {
                    record("single", { table });
                    return getTableResult(table);
                },

                async maybeSingle() {
                    record("maybeSingle", { table });
                    return getTableResult(table);
                },
            };

            return query;
        },

        async rpc(name, args) {
            record("rpc", {
                name,
                args,
            });

            if (options.rpcErrors?.includes(name)) {
                return {
                    data: null,
                    error: {
                        code: "42501",
                    },
                };
            }

            if (
                name ===
                "usuario_puede_gestionar_cliente"
            ) {
                return {
                    data:
                        options.clientPermission ?? true,
                    error: null,
                };
            }

            if (
                name ===
                "usuario_puede_gestionar_operacion"
            ) {
                return {
                    data:
                        options.operationPermission ?? true,
                    error: null,
                };
            }

            throw new Error(
                `RPC no autorizada: ${name}`
            );
        },
    };

    // --------------------------------------------------
    // Servicio comercial
    // --------------------------------------------------

    const service = {
        EquifaxServiceError: MockEquifaxServiceError,

        async consultarRiesgoCrediticio(params) {
            record("service", { params });

            if (options.serviceError) {
                throw options.serviceError;
            }

            return {
                ...DEFAULT_SERVICE_RESULT,
                ...options.serviceResult,
            };
        },
    };

    // --------------------------------------------------
    // Carga aislada de módulos reales
    // --------------------------------------------------

    function loadModule(name) {
        if (modules.has(name)) {
            return modules.get(name).exports;
        }

        if (!Object.hasOwn(COMPILED, name)) {
            throw new Error(
                `Módulo no autorizado: ${name}`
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

            console: {
    error(...args) {
        record("log", { args });
    },
    warn(...args) {
        record("log", { args });
    },
},

            fetch() {
                record("unexpectedFetch");

                throw new Error(
                    "Las conexiones externas están prohibidas"
                );
            },

            require(dependency) {
                switch (dependency) {
                    case "server-only":
                        return {};

                    case "next/server":
                        return nextServer;

                    case "@supabase/supabase-js":
                        return { createClient };

                    case "@/lib/supabaseAdmin":
                        return { supabaseAdmin };

                    case "@/lib/equifax/config":
                        return loadModule("config");

                    case "@/lib/equifax/consultar-riesgo":
                        return service;

                    default:
                        throw new Error(
                            `Dependencia no autorizada: ${dependency}`
                        );
                }
            },
        });

        vm.runInContext(
            COMPILED[name],
            context
        );

        return isolatedModule.exports;
    }

    // --------------------------------------------------
    // Ejecutar una solicitud HTTP simulada
    // --------------------------------------------------

    async function run(route, requestOptions = {}) {
        const routeModule = loadModule(route);

        const operationId = Object.hasOwn(
            requestOptions,
            "operationId"
        )
            ? requestOptions.operationId
            : OPERATION_ID;

        const url = new URL(
            "https://crm.example.test/api/equifax"
        );

        if (operationId !== null) {
            url.searchParams.set(
                "leadProductoId",
                operationId
            );
        }

        const authorization = Object.hasOwn(
            requestOptions,
            "authorization"
        )
            ? requestOptions.authorization
            : "Bearer fake-session-token";

        const headers = new Headers();

        if (authorization !== null) {
            headers.set(
                "authorization",
                authorization
            );
        }

        const req = {
            headers,
            nextUrl: url,

            async json() {
                record("requestJson");

                if (requestOptions.invalidJson) {
                    throw new SyntaxError(
                        "Invalid JSON"
                    );
                }

                return Object.hasOwn(
                    requestOptions,
                    "body"
                )
                    ? requestOptions.body
                    : {
                        leadProductoId: operationId,
                    };
            },
        };

const response =
    route === "consultar"
        ? await routeModule.POST(req)
        : await routeModule.GET(req);

        return {
            status: response.status,
            headers: response.headers,
            body: await response.json(),
        };
    }

    return {
        calls,
        env,
        run,
    };
}

// ======================================================
// 5. Funciones auxiliares
// ======================================================

function count(context, type) {
    return context.calls.filter(
        call => call.type === type
    ).length;
}

function assertNoExternalCalls(context) {
    for (const type of [
        "createClient",
        "getUser",
        "from",
        "rpc",
        "service",
        "unexpectedFetch",
    ]) {
        assert.equal(
            count(context, type),
            0,
            `No debería ejecutarse: ${type}`
        );
    }
}

function assertNoCommercialCalls(context) {
    for (const type of [
        "from",
        "rpc",
        "service",
        "unexpectedFetch",
    ]) {
        assert.equal(
            count(context, type),
            0
        );
    }
}

function assertNoExecution(context) {
    assert.equal(count(context, "service"), 0);
    assert.equal(count(context, "unexpectedFetch"), 0);
}

function assertResponse(response, status, codigo) {
    assert.equal(response.status, status);

    assert.equal(
        response.headers.get("cache-control"),
        "no-store"
    );

    assert.equal(
        response.body.success,
        status < 400
    );

    if (codigo !== undefined) {
        assert.equal(
            response.body.codigo,
            codigo
        );
    }
}

function assertNoSecrets(response) {
    const serialized = JSON.stringify(
        response.body
    );

    for (const value of [
        BASE_ENV.EQUIFAX_CLIENT_SECRET,
        BASE_ENV.EQUIFAX_CLIENT_ID,
        BASE_ENV.NEXT_PUBLIC_SUPABASE_ANON_KEY,
        "fake-session-token",
        "fake-database-error",
        "fake-auth-internal-error",
    ]) {
        assert.equal(
            serialized.includes(value),
            false,
            "La respuesta contiene información interna"
        );
    }
}

function assertNoTable(context, table) {
    assert.equal(
        context.calls.some(
            call =>
                call.type === "from" &&
                call.table === table
        ),
        false
    );
}

// ======================================================
// 6. Seguridad de ambientes: 24 pruebas
// ======================================================

const BLOCKED_CONFIGURATIONS = [
    [
        "Integración deshabilitada",
        { EQUIFAX_ENABLED: "false" },
        "DISABLED",
    ],
    [
        "TEST bloqueado",
        { EQUIFAX_ENVIRONMENT: "test" },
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
                "https://abcdefghijklmnopqrst.supabase.co",
        },
        "DATABASE_ENVIRONMENT_MISMATCH",
    ],
    [
        "Credencial OAuth ausente",
        { EQUIFAX_CLIENT_SECRET: undefined },
        "CONFIG_ERROR",
    ],
    [
        "Identificador ficticio inválido",
        { EQUIFAX_SANDBOX_ENTITY_KEY: "invalid" },
        "CONFIG_ERROR",
    ],
    [
        "URL Equifax incorrecta",
        {
            EQUIFAX_BASE_URL:
                "https://example.com",
        },
        "ENVIRONMENT_NOT_ALLOWED",
    ],
];

for (const route of ROUTES) {
    for (
        const [description, env, codigo]
        of BLOCKED_CONFIGURATIONS
    ) {
        test(
            `${route} - ${description}`,
            async () => {
                const context = setup({ env });

                const response = await context.run(
                    route,
                    { authorization: null }
                );

                assertResponse(
                    response,
                    503,
                    codigo
                );

                assertNoExternalCalls(context);
                assertNoSecrets(response);

                assert.equal(
                    count(context, "requestJson"),
                    0
                );
            }
        );
    }
}

// ======================================================
// 7. Autenticación: 18 pruebas
// ======================================================

for (const route of ROUTES) {
    const unauthorizedCode =
        route === "principal"
            ? undefined
            : "UNAUTHORIZED";

    test(`${route} - Token ausente`, async () => {
        const context = setup();

        const response = await context.run(
            route,
            { authorization: null }
        );

        assertResponse(
            response,
            401,
            unauthorizedCode
        );

        assertNoExternalCalls(context);
    });

    test(`${route} - Cabecera inválida`, async () => {
        const context = setup();

        const response = await context.run(
            route,
            { authorization: "Basic fake-token" }
        );

        assertResponse(
            response,
            401,
            unauthorizedCode
        );

        assertNoExternalCalls(context);
    });

    test(`${route} - Sesión rechazada`, async () => {
        const context = setup({
            authError: true,
        });

        const response = await context.run(route);

        assertResponse(
            response,
            401,
            unauthorizedCode
        );

        assert.equal(count(context, "getUser"), 1);

        assertNoCommercialCalls(context);
    });

    test(`${route} - Usuario ausente`, async () => {
        const context = setup({
            noUser: true,
        });

        const response = await context.run(route);

        assertResponse(
            response,
            401,
            unauthorizedCode
        );

        assertNoCommercialCalls(context);
    });

    test(`${route} - Error interno Auth`, async () => {
        const context = setup({
            authThrows: true,
        });

        const response = await context.run(route);

        assertResponse(
            response,
            500,
            "INTERNAL_ERROR"
        );

        assertNoCommercialCalls(context);
        assertNoSecrets(response);
    });

    test(`${route} - Configuración Auth`, async () => {
        const context = setup();

        const response = await context.run(route);

        assertResponse(
            response,
            route === "consultar" ? 201 : 200
        );

        const call = context.calls.find(
            item => item.type === "createClient"
        );

        assert.equal(
            call.url,
            BASE_ENV.NEXT_PUBLIC_SUPABASE_URL
        );

        assert.equal(
            call.key,
            BASE_ENV.NEXT_PUBLIC_SUPABASE_ANON_KEY
        );

        assert.equal(
            call.config.auth.persistSession,
            false
        );

        assert.equal(
            call.config.auth.autoRefreshToken,
            false
        );

        assert.equal(
            call.config.auth.detectSessionInUrl,
            false
        );

        assert.equal(
            context.calls.find(
                item => item.type === "getUser"
            ).token,
            "fake-session-token"
        );

        assertNoSecrets(response);
    });
}

// ======================================================
// 8. POST consultar: 16 pruebas
// ======================================================

test("consultar - JSON inválido", async () => {
    const context = setup();

    const response = await context.run(
        "consultar",
        { invalidJson: true }
    );

    assertResponse(response, 400, "INVALID_JSON");
    assertNoExecution(context);
});

for (const body of [null, [], "invalid"]) {
    test(
        `consultar - Cuerpo inválido: ${JSON.stringify(body)}`,
        async () => {
            const context = setup();

            const response = await context.run(
                "consultar",
                { body }
            );

            assertResponse(
                response,
                400,
                "INVALID_REQUEST"
            );

            assertNoExecution(context);
        }
    );
}

for (const body of [
    {},
    { leadProductoId: 123 },
    { leadProductoId: "invalid" },
]) {
    test(
        `consultar - ID inválido: ${JSON.stringify(body)}`,
        async () => {
            const context = setup();

            const response = await context.run(
                "consultar",
                { body }
            );

            assertResponse(
                response,
                400,
                "INVALID_OPERATION_ID"
            );

            assertNoExecution(context);
        }
    );
}

test("consultar - Campos adicionales", async () => {
    const context = setup();

    const response = await context.run(
        "consultar",
        {
            body: {
                leadProductoId: OPERATION_ID,
                entityKey: "123456789",
                ambiente: "live",
                usuarioId: OTHER_ID,
            },
        }
    );

    assertResponse(
        response,
        400,
        "UNEXPECTED_FIELDS"
    );

    assertNoExecution(context);
});

test("consultar - Otra operación", async () => {
    const context = setup();

    const response = await context.run(
        "consultar",
        { operationId: OTHER_ID }
    );

    assertResponse(
        response,
        403,
        "SANDBOX_RESTRICTED"
    );

    assertNoExecution(context);
});

test("consultar - Nueva consulta HTTP 201", async () => {
    const context = setup();

    const response = await context.run("consultar");

    assertResponse(response, 201);

    assert.deepEqual(
        response.body,
        DEFAULT_SERVICE_RESULT
    );

    const serviceCalls = context.calls.filter(
        call => call.type === "service"
    );

    assert.equal(serviceCalls.length, 1);

    assert.equal(
        serviceCalls[0].params.usuarioId,
        USER_ID
    );

    assert.equal(
        serviceCalls[0].params.leadProductoId,
        OPERATION_ID
    );

    assertNoSecrets(response);
});

test("consultar - Consulta existente HTTP 200", async () => {
    const context = setup({
        serviceResult: {
            existente: true,
        },
    });

    const response = await context.run("consultar");

    assertResponse(response, 200);
    assert.equal(response.body.existente, true);
    assert.equal(count(context, "service"), 1);
});

const SERVICE_ERRORS = [
    ["FORBIDDEN", 403],
    ["CONSULTATION_BLOCKED", 409],
    ["OAUTH_ERROR", 502],
    ["REQUIRES_REVIEW", 502],
];

for (const [codigo, status] of SERVICE_ERRORS) {
    test(
        `consultar - Error comercial ${codigo}`,
        async () => {
            const context = setup({
                serviceError:
                    new MockEquifaxServiceError(
                        "Error comercial controlado",
                        codigo,
                        status
                    ),
            });

            const response =
                await context.run("consultar");

            assertResponse(
                response,
                status,
                codigo
            );

            assert.equal(
                count(context, "service"),
                1
            );

            assertNoSecrets(response);
        }
    );
}

test("consultar - Error inesperado del servicio", async () => {
    const context = setup({
        serviceError: new Error(
            "fake-client-secret"
        ),
    });

    const response = await context.run("consultar");

    assertResponse(
        response,
        500,
        "INTERNAL_ERROR"
    );

    assert.equal(count(context, "service"), 1);
    assertNoSecrets(response);
});

// ======================================================
// 9. GET estado: roles y permisos
// ======================================================

for (const role of [
    "admin",
    "supervisor",
    "vendedor",
    "gerente",
]) {
    test(
        `estado - Rol ${role}`,
        async () => {
            const context = setup({
                profile: { role },
                verification: null,
            });

            const response =
                await context.run("estado");

            assertResponse(response, 200);

            assert.equal(
                response.body.puedeConsultar,
                role !== "gerente"
            );

            assert.equal(
                response.body.habilitaContratacion,
                false
            );

            assert.equal(
                response.body.simulado,
                true
            );

            assertNoExecution(context);
        }
    );
}

test("estado - Rol desconocido", async () => {
    const context = setup({
        profile: { role: "unknown" },
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");

    assertNoTable(context, "lead_producto");
});

test("estado - Usuario inactivo", async () => {
    const context = setup({
        profile: { activo: false },
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");

    assertNoTable(context, "lead_producto");
});

test("estado - Error de perfil", async () => {
    const context = setup({
        tableErrors: ["profiles"],
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");

    assertNoTable(context, "lead_producto");
});

test("estado - Sin permiso sobre cliente", async () => {
    const context = setup({
        clientPermission: false,
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");

    assertNoTable(context, "productos");
});

test("estado - Vendedor sin permiso de operación", async () => {
    const context = setup({
        profile: { role: "vendedor" },
        operationPermission: false,
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");

    assertNoTable(context, "productos");
});

test("estado - Gerente con permiso de lectura", async () => {
    const context = setup({
        profile: { role: "gerente" },
        operationPermission: false,
        verification: null,
    });

    const response = await context.run("estado");

    assertResponse(response, 200);

    assert.equal(
        response.body.puedeConsultar,
        false
    );

    assertNoExecution(context);
});

test("estado - Gerente sin permiso sobre cliente", async () => {
    const context = setup({
        profile: { role: "gerente" },
        clientPermission: false,
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");
});

test("estado - Error RPC de permisos", async () => {
    const context = setup({
        rpcErrors: [
            "usuario_puede_gestionar_operacion",
        ],
    });

    const response = await context.run("estado");

    assertResponse(response, 403, "FORBIDDEN");
});

test("estado - Parámetros de permisos comerciales", async () => {
    const context = setup();

    const response = await context.run("estado");

    assertResponse(response, 200);

    const clientCall = context.calls.find(
        call =>
            call.type === "rpc" &&
            call.name ===
            "usuario_puede_gestionar_cliente"
    );

    const operationCall = context.calls.find(
        call =>
            call.type === "rpc" &&
            call.name ===
            "usuario_puede_gestionar_operacion"
    );

    assert.equal(
        clientCall.args.p_usuario_id,
        USER_ID
    );

    assert.equal(
        clientCall.args.p_cliente_id,
        CLIENT_ID
    );

    assert.equal(
        operationCall.args.p_usuario_id,
        USER_ID
    );

    assert.equal(
        operationCall.args.p_operacion_id,
        OPERATION_ID
    );
});

// ======================================================
// 10. GET estado: operación y producto
// ======================================================

for (const operationId of [null, "invalid"]) {
    test(
        `estado - ID inválido: ${operationId}`,
        async () => {
            const context = setup();

            const response = await context.run(
                "estado",
                { operationId }
            );

            assertResponse(
                response,
                400,
                "INVALID_OPERATION_ID"
            );

            assertNoTable(
                context,
                "lead_producto"
            );
        }
    );
}

test("estado - Otra operación", async () => {
    const context = setup();

    const response = await context.run(
        "estado",
        { operationId: OTHER_ID }
    );

    assertResponse(
        response,
        403,
        "SANDBOX_RESTRICTED"
    );

    assertNoTable(context, "lead_producto");
});

test("estado - Cliente incorrecto", async () => {
    const context = setup({
        operation: {
            cliente_id: OTHER_ID,
        },
    });

    const response = await context.run("estado");

    assertResponse(
        response,
        403,
        "INVALID_SANDBOX_OPERATION"
    );

    assert.equal(count(context, "rpc"), 0);
});

test("estado - Producto sin validación", async () => {
    const context = setup({
        product: {
            requiere_validacion_crediticia: false,
        },
    });

    const response = await context.run("estado");

    assertResponse(
        response,
        409,
        "VALIDATION_NOT_REQUIRED"
    );

    assertNoTable(
        context,
        "cliente_verificaciones_crediticias"
    );
});

test("estado - Operación no pendiente", async () => {
    const context = setup({
        operation: {
            estado: "completado",
        },
        verification: null,
    });

    const response = await context.run("estado");

    assertResponse(response, 200);

    assert.equal(
        response.body.puedeConsultar,
        false
    );

    assert.equal(
        response.body.habilitaContratacion,
        false
    );
});

// ======================================================
// 11. GET estado: estados crediticios
// ======================================================

test("estado - Sin verificación previa", async () => {
    const context = setup({
        verification: null,
    });

    const response = await context.run("estado");

    assertResponse(response, 200);

    assert.equal(response.body.estado, "pendiente");
    assert.equal(response.body.verificacionId, null);
    assert.equal(response.body.puedeConsultar, true);
    assert.equal(response.body.decisionCrediticia, null);
    assert.equal(response.body.scoreCrediticio, null);

    assertNoTable(
        context,
        "equifax_solicitudes_consulta"
    );
});

test("estado - Pendiente sin intento", async () => {
    const context = setup({
        verification: {
            estado: "pendiente",
        },
        attempt: null,
    });

    const response = await context.run("estado");

    assertResponse(response, 200);

    assert.equal(response.body.puedeConsultar, true);
    assert.equal(response.body.intentoId, null);
});

for (const estado of [
    "consultando",
    "requiere_revision",
]) {
    test(
        `estado - ${estado} bloquea consulta`,
        async () => {
            const context = setup({
                verification: { estado },
                attempt: { estado },
            });

            const response =
                await context.run("estado");

            assertResponse(response, 200);

            assert.equal(
                response.body.estado,
                estado
            );

            assert.equal(
                response.body.puedeConsultar,
                false
            );

            assert.equal(
                response.body.decisionCrediticia,
                null
            );

            assert.equal(
                response.body.scoreCrediticio,
                null
            );

            assert.equal(
                response.body.habilitaContratacion,
                false
            );

            assertNoExecution(context);
        }
    );
}

test("estado - Resultado completado", async () => {
    const context = setup();

    const response = await context.run("estado");

    assertResponse(response, 200);

    assert.equal(response.body.estado, "completado");
    assert.equal(response.body.ambiente, "sandbox");

    assert.equal(
        response.body.decisionCrediticia,
        "Pre-aprobado"
    );

    assert.equal(response.body.scoreCrediticio, 837);
    assert.equal(response.body.puedeConsultar, false);

    assert.equal(
        response.body.habilitaContratacion,
        false
    );

    assert.equal(response.body.simulado, true);

    assertNoExecution(context);
    assertNoSecrets(response);
});

for (const codigoError of [
    "CONFIG_ERROR",
    "OAUTH_ERROR",
    "REQUEST_NOT_SENT",
    "CONFIG_CHANGED",
    "EXECUTION_UNCERTAIN",
    "HTTP_500",
]) {
    test(
        `estado - Reintento ${codigoError}`,
        async () => {
            const context = setup({
                verification: {
                    estado: "error",
                },
                attempt: {
                    estado: "error",
                    codigo_error: codigoError,
                },
            });

            const response =
                await context.run("estado");

            assertResponse(response, 200);

            const expected = [
                "CONFIG_ERROR",
                "OAUTH_ERROR",
                "REQUEST_NOT_SENT",
            ].includes(codigoError);

            assert.equal(
                response.body.puedeConsultar,
                expected
            );

            assert.equal(
                response.body.habilitaContratacion,
                false
            );

            assert.equal(
                response.body.scoreCrediticio,
                null
            );

            assertNoExecution(context);
        }
    );
}

test("estado - Gerente no puede reintentar", async () => {
    const context = setup({
        profile: { role: "gerente" },

        verification: {
            estado: "error",
        },

        attempt: {
            estado: "error",
            codigo_error: "OAUTH_ERROR",
        },
    });

    const response = await context.run("estado");

    assertResponse(response, 200);

    assert.equal(
        response.body.puedeConsultar,
        false
    );
});

// ======================================================
// 12. GET estado: consistencia
// ======================================================

for (const verification of [
    { cliente_id: OTHER_ID },
    { producto_id: OTHER_ID },
]) {
    test(
        `estado - Verificación inconsistente ${Object.keys(verification)[0]}`,
        async () => {
            const context = setup({
                verification,
            });

            const response =
                await context.run("estado");

            assertResponse(
                response,
                409,
                "INCONSISTENT_VERIFICATION"
            );

            assertNoTable(
                context,
                "equifax_solicitudes_consulta"
            );
        }
    );
}

for (const [description, options] of [
    [
        "Estados diferentes",
        {
            attempt: { estado: "error" },
        },
    ],
    [
        "Estado desconocido",
        {
            verification: {
                estado: "unknown",
            },
            attempt: {
                estado: "unknown",
            },
        },
    ],
    [
        "Completado sin intento",
        {
            attempt: null,
        },
    ],
]) {
    test(
        `estado - ${description}`,
        async () => {
            const context = setup(options);

            const response =
                await context.run("estado");

            assertResponse(
                response,
                409,
                "INCONSISTENT_STATUS"
            );
        }
    );
}

for (const [description, attempt] of [
    ["Decisión vacía", {
        decision_crediticia: "",
    }],
    ["Score ausente", {
        score_crediticio: null,
    }],
    ["Score no numérico", {
        score_crediticio: "837",
    }],
    ["Score no finito", {
        score_crediticio: Infinity,
    }],
]) {
    test(
        `estado - ${description}`,
        async () => {
            const context = setup({
                attempt,
            });

            const response =
                await context.run("estado");

            assertResponse(
                response,
                409,
                "INVALID_CREDIT_RESULT"
            );
        }
    );
}

// ======================================================
// 13. GET principal: permisos
// ======================================================

for (const role of [
    "supervisor",
    "vendedor",
    "gerente",
    "unknown",
]) {
    test(
        `principal - Rol ${role} rechazado`,
        async () => {
            const context = setup({
                profile: { role },
            });

            const response =
                await context.run("principal");

            assertResponse(response, 403);

            assertNoTable(
                context,
                "lead_producto"
            );

            assertNoExecution(context);
        }
    );
}

test("principal - Admin inactivo", async () => {
    const context = setup({
        profile: { activo: false },
    });

    const response = await context.run("principal");

    assertResponse(response, 403);

    assertNoTable(context, "lead_producto");
});

test("principal - Error de perfil", async () => {
    const context = setup({
        tableErrors: ["profiles"],
    });

    const response = await context.run("principal");

    assertResponse(response, 403);
});

test("principal - Operación inválida", async () => {
    const context = setup();

    const response = await context.run(
        "principal",
        { operationId: "invalid" }
    );

    assertResponse(response, 400);

    assertNoTable(context, "lead_producto");
});

test("principal - Otra operación", async () => {
    const context = setup();

    const response = await context.run(
        "principal",
        { operationId: OTHER_ID }
    );

    assertResponse(response, 403);

    assertNoTable(context, "lead_producto");
});

test("principal - Cliente incorrecto", async () => {
    const context = setup({
        operation: {
            cliente_id: OTHER_ID,
        },
    });

    const response = await context.run("principal");

    assertResponse(response, 403);
    assert.equal(count(context, "rpc"), 0);
});

test("principal - Sin permiso de operación", async () => {
    const context = setup({
        operationPermission: false,
    });

    const response = await context.run("principal");

    assertResponse(response, 403);

    assertNoTable(
        context,
        "cliente_verificaciones_crediticias"
    );
});

test("principal - Error RPC", async () => {
    const context = setup({
        rpcErrors: [
            "usuario_puede_gestionar_operacion",
        ],
    });

    const response = await context.run("principal");

    assertResponse(response, 403);
});

// ======================================================
// 14. GET principal: resultados
// ======================================================

test("principal - Sin verificación previa", async () => {
    const context = setup({
        verification: null,
    });

    const response = await context.run("principal");

    assertResponse(response, 200);

    assert.equal(response.body.estado, "pendiente");
    assert.equal(response.body.verificacion, null);
    assert.equal(response.body.habilitaAlta, false);

    assertNoExecution(context);
});

test("principal - Resultado completado", async () => {
    const context = setup();

    const response = await context.run("principal");

    assertResponse(response, 200);

    assert.equal(response.body.estado, "completado");
    assert.equal(response.body.ambiente, "sandbox");
    assert.equal(response.body.habilitaAlta, false);

    assert.equal(
        response.body.verificacion.decisionCrediticia,
        "Pre-aprobado"
    );

    assert.equal(
        response.body.verificacion.scoreCrediticio,
        837
    );

    assertNoExecution(context);
    assertNoSecrets(response);
});

for (const [description, attempt] of [
    ["Sin intento", null],
    ["Intento inconsistente", {
        estado: "error",
    }],
    ["Decisión vacía", {
        decision_crediticia: "",
    }],
    ["Score inválido", {
        score_crediticio: "837",
    }],
]) {
    test(
        `principal - Requiere revisión: ${description}`,
        async () => {
            const context = setup({
                attempt,
            });

            const response =
                await context.run("principal");

            assertResponse(response, 200);

            assert.equal(
                response.body.estado,
                "requiere_revision"
            );

            assert.equal(
                response.body.verificacion.decisionCrediticia,
                null
            );

            assert.equal(
                response.body.verificacion.scoreCrediticio,
                null
            );

            assert.equal(
                response.body.habilitaAlta,
                false
            );

            assertNoExecution(context);
        }
    );
}

// ======================================================
// 15. Errores de lectura y filtros SQL
// ======================================================

for (const route of ["estado", "principal"]) {
    for (const table of [
        "cliente_verificaciones_crediticias",
        "equifax_solicitudes_consulta",
    ]) {
        test(
            `${route} - Error de lectura ${table}`,
            async () => {
                const context = setup({
                    tableErrors: [table],
                });

                const response =
                    await context.run(route);

                assertResponse(
                    response,
                    500,
                    "INTERNAL_ERROR"
                );

                assertNoExecution(context);
                assertNoSecrets(response);
            }
        );
    }

    test(
        `${route} - Filtros de verificación`,
        async () => {
            const context = setup();

            const response =
                await context.run(route);

            assertResponse(response, 200);

            const filters = context.calls.filter(
                call =>
                    call.type === "eq" &&
                    call.table ===
                    "cliente_verificaciones_crediticias"
            );

            const expected = {
                lead_producto_id: OPERATION_ID,
                ambiente: "sandbox",
            };

            if (route === "principal") {
                expected.cliente_id = CLIENT_ID;
                expected.producto_id = PRODUCT_ID;
            }

            for (
                const [column, value]
                of Object.entries(expected)
            ) {
                assert.ok(
                    filters.some(
                        filter =>
                            filter.column === column &&
                            filter.value === value
                    )
                );
            }

            assertNoExecution(context);
        }
    );

    test(
        `${route} - Recuperar último intento`,
        async () => {
            const context = setup();

            const response =
                await context.run(route);

            assertResponse(response, 200);

            const table =
                "equifax_solicitudes_consulta";

            const filters = context.calls.filter(
                call =>
                    call.type === "eq" &&
                    call.table === table
            );

            assert.ok(
                filters.some(
                    filter =>
                        filter.column ===
                        "verificacion_crediticia_id" &&
                        filter.value === VERIFICATION_ID
                )
            );

            const orders = context.calls.filter(
                call =>
                    call.type === "order" &&
                    call.table === table
            );

            assert.deepEqual(
                orders.map(call => call.column),
                ["created_at", "id"]
            );

            for (const order of orders) {
                assert.equal(
                    order.config.ascending,
                    false
                );
            }

            assert.ok(
                context.calls.some(
                    call =>
                        call.type === "limit" &&
                        call.table === table &&
                        call.value === 1
                )
            );

            assertNoExecution(context);
        }
    );
}
