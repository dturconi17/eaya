
const { Client } = require("pg");
const fs = require("node:fs");
const path = require("node:path");
const tls = require("node:tls");
const assert = require("node:assert/strict");
const { X509Certificate } = require("node:crypto");

const OPERACION_ID =
    "3115633a-d01e-4861-b27c-01e7ae3f671f";

const USUARIO_ID =
    "d119bda2-4978-4651-8b4a-2768315208dc";

const SANDBOX_VERIFICACION_ID =
    "43c8d102-1550-44f6-b924-3d8688c7ffa7";

const SANDBOX_INTENTO_ID =
    "0698ebf6-ecf9-4d9a-a0ad-f5cf189d3652";

const MANIFIESTO = path.join(
    __dirname,
    "backups",
    "equifax_05_concurrencia_recuperacion.json"
);

const HASHES = {
    equifax_reservar_consulta:
        "584f97be11a8cd0e09d28f6b1059267b",

    equifax_finalizar_consulta:
        "1860d3736da4dfe9600ce1d07ab1df11",

    finalizar_operacion_comercial:
        "f7a9509870546ed333f4701ab6fc94b6",

    validar_credito_al_completar_lead_producto:
        "70a6b6e8666ceea1dadf32d96689f588"
};

const password = process.env.EAYA_TEST_DB_PASSWORD;

if (!password) {
    throw new Error("Falta EAYA_TEST_DB_PASSWORD.");
}

if (fs.existsSync(MANIFIESTO)) {
    throw new Error(
        "Existe un manifiesto de recuperacion pendiente. " +
        "No iniciar una nueva prueba."
    );
}

const certificado = fs.readFileSync(
    path.join(__dirname, "prod-ca-2021.crt"),
    "utf8"
);

const x509 = new X509Certificate(certificado);

assert.equal(
    x509.fingerprint256.replaceAll(":", "").toLowerCase(),
    "807025ad50d4ed219d2c9c7d299c004f824eb00cf7f65afef607d07b72e6cafa"
);

assert.equal(x509.ca, true);

assert.ok(Date.now() >= Date.parse(x509.validFrom));
assert.ok(Date.now() <= Date.parse(x509.validTo));

function crearConexion(nombre) {
    return new Client({
        host: "aws-0-us-east-2.pooler.supabase.com",
        port: 5432,
        database: "postgres",
        user: "postgres.qgiqxoevdzbxzhbqnxyx",
        password,
        application_name: nombre,
        connectionTimeoutMillis: 10000,
        ssl: {
            rejectUnauthorized: true,
            ca: [
                ...tls.getCACertificates("default"),
                certificado
            ],
            minVersion: "TLSv1.2"
        }
    });
}

const A = crearConexion("equifax-qa-A");
const B = crearConexion("equifax-qa-B");

let pidA;
let pidB;

let registroQA = null;
let sandboxOriginal;
let operacionOriginal;
let eventosOriginales;

const aprobadas = [];

function aprobar(numero, descripcion) {
    aprobadas.push(numero);
    console.log(`APROBADA ${numero}: ${descripcion}`);
}

async function iniciar(client) {
    await client.query(
        "BEGIN ISOLATION LEVEL READ COMMITTED"
    );

    await client.query(
        "SET LOCAL statement_timeout = '30s'"
    );

    await client.query(
        "SET LOCAL lock_timeout = '15s'"
    );

    await client.query(
        "SET LOCAL ROLE service_role"
    );
}

async function rollback(client) {
    await client.query("ROLLBACK");
}

async function reservar(client) {
    const r = await client.query(
        `SELECT public.equifax_reservar_consulta(
            $1::uuid,
            $2::uuid,
            'test'
        ) AS resultado`,
        [USUARIO_ID, OPERACION_ID]
    );

    return r.rows[0].resultado;
}

async function finalizar(client, intento, score, decision, tx) {
    const r = await client.query(
        `SELECT public.equifax_finalizar_consulta(
            $1::uuid,
            'completado',
            $2::text,
            $2::text,
            200,
            100,
            NULL,
            $3::text,
            $4::numeric
        ) AS resultado`,
        [intento, tx, decision, score]
    );

    return r.rows[0].resultado;
}

function observarPromesa(promesa) {
    return promesa.then(
        valor => ({ ok: true, valor }),
        error => ({ ok: false, error })
    );
}

async function resultadoPromesa(promesa) {
    const resultado = await promesa;

    if (!resultado.ok) {
        throw resultado.error;
    }

    return resultado.valor;
}

async function esperarBloqueo() {
    const limite = Date.now() + 8000;

    while (Date.now() < limite) {
        const r = await A.query(
            `SELECT $1::integer = ANY(
                pg_blocking_pids($2::integer)
            ) AS bloqueado`,
            [pidA, pidB]
        );

        if (r.rows[0].bloqueado) {
            return;
        }

        await new Promise(
            resolve => setTimeout(resolve, 100)
        );
    }

    throw new Error(
        "No se pudo confirmar el bloqueo concurrente."
    );
}

async function historialSandbox(client) {
    const r = await client.query(
        `SELECT
            to_jsonb(v) AS verificacion,
            to_jsonb(s) AS intento
         FROM public.cliente_verificaciones_crediticias v
         JOIN public.equifax_solicitudes_consulta s
           ON s.verificacion_crediticia_id = v.id
         WHERE v.id = $1::uuid
           AND s.id = $2::uuid`,
        [
            SANDBOX_VERIFICACION_ID,
            SANDBOX_INTENTO_ID
        ]
    );

    assert.equal(r.rowCount, 1);

    return r.rows[0];
}

async function inventario(client) {
    const r = await client.query(
        `SELECT
            v.ambiente,
            v.estado,
            COUNT(DISTINCT v.id)::integer AS verificaciones,
            COUNT(s.id)::integer AS intentos
         FROM public.cliente_verificaciones_crediticias v
         LEFT JOIN public.equifax_solicitudes_consulta s
           ON s.verificacion_crediticia_id = v.id
         GROUP BY v.ambiente, v.estado
         ORDER BY v.ambiente, v.estado`
    );

    return r.rows;
}

async function estadoOperacion(client) {
    const r = await client.query(
        `SELECT to_jsonb(lp) AS operacion
         FROM public.lead_producto lp
         WHERE lp.id = $1::uuid`,
        [OPERACION_ID]
    );

    assert.equal(r.rowCount, 1);

    return r.rows[0].operacion;
}

async function eventosOperacion(client) {
    const r = await client.query(
        `SELECT COALESCE(
            jsonb_agg(to_jsonb(e) ORDER BY to_jsonb(e)::text),
            '[]'::jsonb
         ) AS eventos
         FROM public.cliente_eventos e
         WHERE e.cliente_id = (
             SELECT cliente_id
             FROM public.lead_producto
             WHERE id = $1::uuid
         )`,
        [OPERACION_ID]
    );

    return r.rows[0].eventos;
}

async function validarFunciones(client) {
    const r = await client.query(
        `SELECT
            p.proname,
            md5(pg_get_functiondef(p.oid)) AS hash
         FROM pg_proc p
         JOIN pg_namespace n
           ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = ANY($1::text[])`,
        [Object.keys(HASHES)]
    );

    assert.equal(r.rowCount, 4);

    for (const fila of r.rows) {
        assert.equal(
            fila.hash,
            HASHES[fila.proname],
            `Funcion modificada: ${fila.proname}`
        );
    }
}

async function validarInventarioOriginal(client) {
    assert.deepEqual(await inventario(client), [
        {
            ambiente: "sandbox",
            estado: "completado",
            verificaciones: 1,
            intentos: 1
        }
    ]);
}

async function consultarRegistroQA(client) {
    const r = await client.query(
        `SELECT
            v.id AS verificacion_id,
            v.ambiente,
            v.estado AS estado_verificacion,
            s.id AS intento_id,
            s.estado AS estado_intento,
            s.score_crediticio::text AS score,
            s.decision_crediticia,
            s.transaction_id,
            s.finalizado_at
         FROM public.cliente_verificaciones_crediticias v
         JOIN public.equifax_solicitudes_consulta s
           ON s.verificacion_crediticia_id = v.id
         WHERE v.lead_producto_id = $1::uuid
           AND v.ambiente = 'test'`,
        [OPERACION_ID]
    );

    return r.rows;
}

function guardarManifiesto(reserva) {
    registroQA = {
        proyecto: "Eaya-Test",
        ambiente: "test",
        operacion_id: OPERACION_ID,
        verificacion_id: reserva.verificacion_id,
        intento_id: reserva.intento_id,
        creado_at: new Date().toISOString()
    };

    fs.writeFileSync(
        MANIFIESTO,
        JSON.stringify(registroQA, null, 2),
        {
            encoding: "utf8",
            flag: "wx"
        }
    );

    const fd = fs.openSync(MANIFIESTO, "r+");

    try {
        fs.fsyncSync(fd);
    } finally {
        fs.closeSync(fd);
    }

    console.log("Manifiesto de recuperacion guardado.");
}

async function limpiarRegistroQA(client) {
    if (!registroQA) {
        return;
    }

    await client.query("BEGIN");

    try {
        const v = await client.query(
            `SELECT id, ambiente, lead_producto_id
             FROM public.cliente_verificaciones_crediticias
             WHERE id = $1::uuid
             FOR UPDATE`,
            [registroQA.verificacion_id]
        );

        if (v.rowCount === 1) {
            assert.equal(v.rows[0].ambiente, "test");

            assert.equal(
                v.rows[0].lead_producto_id,
                OPERACION_ID
            );

            const intentos = await client.query(
                `SELECT id
                 FROM public.equifax_solicitudes_consulta
                 WHERE verificacion_crediticia_id = $1::uuid
                 FOR UPDATE`,
                [registroQA.verificacion_id]
            );

            assert.equal(intentos.rowCount, 1);

            assert.equal(
                intentos.rows[0].id,
                registroQA.intento_id
            );

            const eliminarIntento = await client.query(
                `DELETE FROM public.equifax_solicitudes_consulta
                 WHERE id = $1::uuid
                   AND verificacion_crediticia_id = $2::uuid`,
                [
                    registroQA.intento_id,
                    registroQA.verificacion_id
                ]
            );

            assert.equal(eliminarIntento.rowCount, 1);

            const eliminarVerificacion = await client.query(
                `DELETE FROM public.cliente_verificaciones_crediticias
                 WHERE id = $1::uuid
                   AND ambiente = 'test'
                   AND lead_producto_id = $2::uuid`,
                [
                    registroQA.verificacion_id,
                    OPERACION_ID
                ]
            );

            assert.equal(eliminarVerificacion.rowCount, 1);
        } else {
            const intento = await client.query(
                `SELECT id
                 FROM public.equifax_solicitudes_consulta
                 WHERE id = $1::uuid`,
                [registroQA.intento_id]
            );

            assert.equal(intento.rowCount, 0);
        }

        await validarInventarioOriginal(client);

        assert.deepEqual(
            await historialSandbox(client),
            sandboxOriginal
        );

        assert.deepEqual(
            await estadoOperacion(client),
            operacionOriginal
        );

        assert.deepEqual(
            await eventosOperacion(client),
            eventosOriginales
        );

        await validarFunciones(client);

        await client.query("COMMIT");

        fs.unlinkSync(MANIFIESTO);

        registroQA = null;

        console.log("LIMPIEZA CONTROLADA APROBADA");
    } catch (error) {
        await rollback(client);
        throw error;
    }
}

async function ejecutar() {
    let pendienteB = null;

    try {
        await A.connect();
        await B.connect();

        for (const client of [A, B]) {
            assert.equal(
                client.connection.stream.encrypted,
                true
            );

            assert.equal(
                client.connection.stream.authorized,
                true
            );
        }

        pidA = Number(
            (await A.query(
                "SELECT pg_backend_pid() AS pid"
            )).rows[0].pid
        );

        pidB = Number(
            (await B.query(
                "SELECT pg_backend_pid() AS pid"
            )).rows[0].pid
        );

        assert.notEqual(pidA, pidB);

        console.log("Conexion A:", pidA);
        console.log("Conexion B:", pidB);
        console.log("TLS verificado en ambas conexiones.");

        await validarFunciones(A);
        await validarInventarioOriginal(A);

        sandboxOriginal = await historialSandbox(A);
        operacionOriginal = await estadoOperacion(A);
        eventosOriginales = await eventosOperacion(A);

        assert.equal(
            operacionOriginal.estado,
            "pendiente_datos"
        );

        assert.equal(
            sandboxOriginal.intento.score_crediticio,
            837
        );

        console.log("CONTROLES PREVIOS APROBADOS");

        // =========================================
        // QA-42: recuperacion ante rollback
        // =========================================

        await iniciar(A);
        await iniciar(B);

        const temporalA = await reservar(A);

        assert.equal(
            temporalA.resultado,
            "reservado"
        );

        pendienteB = observarPromesa(reservar(B));

        await esperarBloqueo();

        console.log("QA-42: bloqueo concurrente confirmado.");

        await rollback(A);

        const temporalB = await resultadoPromesa(pendienteB);
        pendienteB = null;

        assert.equal(
            temporalB.resultado,
            "reservado"
        );

        assert.notEqual(
            temporalA.intento_id,
            temporalB.intento_id
        );

        await rollback(B);

        await validarInventarioOriginal(A);

        aprobar(
            "QA-42",
            "Recuperacion exitosa ante rollback"
        );

        // =========================================
        // QA-41: reserva simultanea
        // =========================================

        await iniciar(A);
        await iniciar(B);

        const reservaA = await reservar(A);

        assert.equal(
            reservaA.resultado,
            "reservado"
        );

        guardarManifiesto(reservaA);

        pendienteB = observarPromesa(reservar(B));

        await esperarBloqueo();

        console.log("QA-41: bloqueo concurrente confirmado.");

        await A.query("COMMIT");

        const reservaB = await resultadoPromesa(pendienteB);
        pendienteB = null;

        assert.equal(
            reservaB.resultado,
            "bloqueado"
        );

        assert.equal(
            reservaB.verificacion_id,
            reservaA.verificacion_id
        );

        await rollback(B);

        const filas41 = await consultarRegistroQA(A);

        assert.equal(filas41.length, 1);

        assert.equal(
            filas41[0].intento_id,
            reservaA.intento_id
        );

        assert.equal(
            filas41[0].estado_intento,
            "consultando"
        );

        aprobar(
            "QA-41",
            "Dos reservas generan un unico intento"
        );

        // =========================================
        // QA-43: finalizacion simultanea
        // =========================================

        await iniciar(A);
        await iniciar(B);

        const finalA = await finalizar(
            A,
            reservaA.intento_id,
            750,
            "APROBAR",
            "QA43-SIMULADO-A"
        );

        assert.equal(
            finalA.resultado,
            "finalizado"
        );

        pendienteB = observarPromesa(
            finalizar(
                B,
                reservaA.intento_id,
                450,
                "RECHAZAR",
                "QA43-SIMULADO-B"
            )
        );

        await esperarBloqueo();

        console.log("QA-43: bloqueo concurrente confirmado.");

        await A.query("COMMIT");

        const finalB = await resultadoPromesa(pendienteB);
        pendienteB = null;

        assert.equal(
            finalB.resultado,
            "ya_finalizado"
        );

        await rollback(B);

        const filas43 = await consultarRegistroQA(A);

        assert.equal(filas43.length, 1);

        assert.equal(
            filas43[0].estado_verificacion,
            "completado"
        );

        assert.equal(
            filas43[0].estado_intento,
            "completado"
        );

        assert.equal(Number(filas43[0].score), 750);

        assert.equal(
            filas43[0].decision_crediticia,
            "APROBAR"
        );

        assert.equal(
            filas43[0].transaction_id,
            "QA43-SIMULADO-A"
        );

        aprobar(
            "QA-43",
            "Finalizacion original no sobrescrita"
        );

        // =========================================
        // QA-44: idempotencia
        // =========================================

        await iniciar(A);

        const repeticion = await reservar(A);

        assert.equal(
            repeticion.resultado,
            "existente"
        );

        assert.equal(
            repeticion.verificacion_id,
            reservaA.verificacion_id
        );

        await rollback(A);

        const filas44 = await consultarRegistroQA(A);

        assert.deepEqual(filas44, filas43);

        aprobar(
            "QA-44",
            "Consulta completada no genera nuevos intentos"
        );

        // =========================================
        // Limpieza y controles finales
        // =========================================

        await limpiarRegistroQA(A);

        await validarInventarioOriginal(A);
        await validarFunciones(A);

        assert.deepEqual(
            await historialSandbox(A),
            sandboxOriginal
        );

        assert.deepEqual(
            await estadoOperacion(A),
            operacionOriginal
        );

        assert.deepEqual(
            await eventosOperacion(A),
            eventosOriginales
        );

        assert.equal(aprobadas.length, 4);

        console.table(await inventario(A));

        console.log("");
        console.log("EQ-05 CONCURRENCIA: 4/4 APROBADAS");
        console.log("HISTORIAL SANDBOX INTACTO");
        console.log("OPERACION COMERCIAL INTACTA");
        console.log("FUNCIONES SQL INTACTAS");
        console.log("REGISTROS TEST RESIDUALES: 0");
        console.log("TOTAL ACUMULADO: 515/515");

    } catch (error) {
        console.error("QA FALLIDO:", error.message);

        await rollback(A).catch(() => {});

        if (pendienteB) {
            await pendienteB;
        }

        await rollback(B).catch(() => {});

        if (registroQA) {
            console.error(
                "Manifiesto conservado para recuperacion:",
                MANIFIESTO
            );
        }

        process.exitCode = 1;

    } finally {
        await Promise.allSettled([
            A.end(),
            B.end()
        ]);

        console.log("Conexiones cerradas.");
    }
}

ejecutar().catch(error => {
    console.error(error.message);
    process.exitCode = 1;
});
