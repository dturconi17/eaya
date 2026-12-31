
const { Client } = require("pg");
const fs = require("node:fs");
const path = require("node:path");
const tls = require("node:tls");
const assert = require("node:assert/strict");
const { X509Certificate } = require("node:crypto");

const archivo = path.join(
    __dirname,
    "backups",
    "equifax_05_concurrencia_recuperacion.json"
);

const OPERACION_ID =
    "3115633a-d01e-4861-b27c-01e7ae3f671f";

const SANDBOX_ID =
    "43c8d102-1550-44f6-b924-3d8688c7ffa7";

const SANDBOX_INTENTO_ID =
    "0698ebf6-ecf9-4d9a-a0ad-f5cf189d3652";

async function ejecutar() {
    if (!fs.existsSync(archivo)) {
        console.log("No existe recuperacion pendiente.");
        return;
    }

    const registro = JSON.parse(
        fs.readFileSync(archivo, "utf8")
    );

    assert.equal(registro.proyecto, "Eaya-Test");
    assert.equal(registro.ambiente, "test");
    assert.equal(registro.operacion_id, OPERACION_ID);

    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

    assert.match(registro.verificacion_id, uuid);
    assert.match(registro.intento_id, uuid);

    assert.notEqual(registro.verificacion_id, SANDBOX_ID);
    assert.notEqual(registro.intento_id, SANDBOX_INTENTO_ID);

    const password = process.env.EAYA_TEST_DB_PASSWORD;

    if (!password) {
        throw new Error("Falta la credencial de Eaya-Test.");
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

    const client = new Client({
        host: "aws-0-us-east-2.pooler.supabase.com",
        port: 5432,
        database: "postgres",
        user: "postgres.qgiqxoevdzbxzhbqnxyx",
        password,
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

    try {
        await client.connect();

        assert.equal(
            client.connection.stream.encrypted,
            true
        );

        assert.equal(
            client.connection.stream.authorized,
            true
        );

        await client.query("BEGIN");

        await client.query(
            "SET LOCAL lock_timeout = '5s'"
        );

        await client.query(
            "SET LOCAL statement_timeout = '30s'"
        );

        const sandbox = await client.query(
            `SELECT
                v.id,
                v.ambiente,
                v.estado,
                s.id AS intento_id,
                s.estado AS estado_intento,
                s.score_crediticio::text AS score,
                s.decision_crediticia
             FROM public.cliente_verificaciones_crediticias v
             JOIN public.equifax_solicitudes_consulta s
               ON s.verificacion_crediticia_id = v.id
             WHERE v.id = $1::uuid
               AND s.id = $2::uuid
             FOR SHARE OF v, s`,
            [SANDBOX_ID, SANDBOX_INTENTO_ID]
        );

        assert.equal(sandbox.rowCount, 1);
        assert.equal(sandbox.rows[0].ambiente, "sandbox");
        assert.equal(sandbox.rows[0].estado, "completado");
        assert.equal(sandbox.rows[0].estado_intento, "completado");
        assert.equal(Number(sandbox.rows[0].score), 837);

        assert.equal(
            sandbox.rows[0].decision_crediticia,
            "Pre-aprobado"
        );

        const operacion = await client.query(
            `SELECT estado
             FROM public.lead_producto
             WHERE id = $1::uuid
             FOR UPDATE`,
            [OPERACION_ID]
        );

        assert.equal(operacion.rowCount, 1);
        assert.equal(
            operacion.rows[0].estado,
            "pendiente_datos"
        );

        const verificacion = await client.query(
            `SELECT id, ambiente, lead_producto_id
             FROM public.cliente_verificaciones_crediticias
             WHERE id = $1::uuid
             FOR UPDATE`,
            [registro.verificacion_id]
        );

        if (verificacion.rowCount === 1) {
            const fila = verificacion.rows[0];

            assert.equal(fila.ambiente, "test");
            assert.equal(fila.lead_producto_id, OPERACION_ID);

            const intentos = await client.query(
                `SELECT id, transaction_id, estado
                 FROM public.equifax_solicitudes_consulta
                 WHERE verificacion_crediticia_id = $1::uuid
                 FOR UPDATE`,
                [registro.verificacion_id]
            );

            assert.equal(intentos.rowCount, 1);

            assert.equal(
                intentos.rows[0].id,
                registro.intento_id
            );

            const intento = intentos.rows[0];

            const esReservaSimulada =
                intento.estado === "consultando" &&
                intento.transaction_id === null;

            const esFinalizacionSimulada =
                intento.estado === "completado" &&
                intento.transaction_id === "QA43-SIMULADO-A";

            assert.ok(
                esReservaSimulada || esFinalizacionSimulada,
                "El intento no coincide con los estados previstos de QA."
            );

            const eliminarIntento = await client.query(
                `DELETE FROM public.equifax_solicitudes_consulta
                 WHERE id = $1::uuid
                   AND verificacion_crediticia_id = $2::uuid`,
                [
                    registro.intento_id,
                    registro.verificacion_id
                ]
            );

            assert.equal(eliminarIntento.rowCount, 1);

            const eliminarVerificacion = await client.query(
                `DELETE FROM public.cliente_verificaciones_crediticias
                 WHERE id = $1::uuid
                   AND ambiente = 'test'
                   AND lead_producto_id = $2::uuid`,
                [
                    registro.verificacion_id,
                    OPERACION_ID
                ]
            );

            assert.equal(eliminarVerificacion.rowCount, 1);

        } else {
            const intento = await client.query(
                `SELECT id
                 FROM public.equifax_solicitudes_consulta
                 WHERE id = $1::uuid`,
                [registro.intento_id]
            );

            assert.equal(intento.rowCount, 0);
        }

        const inventario = await client.query(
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

        assert.deepEqual(inventario.rows, [
            {
                ambiente: "sandbox",
                estado: "completado",
                verificaciones: 1,
                intentos: 1
            }
        ]);

        await client.query("COMMIT");

        fs.unlinkSync(archivo);

        console.table(inventario.rows);

        console.log("RECUPERACION CONTROLADA APROBADA");
        console.log("SANDBOX CONSERVADO");
        console.log("REGISTROS TEST RESIDUALES: 0");

    } catch (error) {
        await client.query("ROLLBACK").catch(() => {});

        throw error;

    } finally {
        await client.end().catch(() => {});
    }
}

ejecutar().catch(error => {
    console.error("RECUPERACION FALLIDA:", error.message);
    console.error("No eliminar manualmente el manifiesto.");
    process.exitCode = 1;
});
