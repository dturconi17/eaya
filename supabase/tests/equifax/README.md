
# Equifax - EQ-05: Persistencia, seguridad y concurrencia

## 1. Objetivo

Habilitar la persistencia de verificaciones crediticias Equifax
en ambiente TEST, conservando la compatibilidad con Sandbox
y las protecciones del circuito comercial del CRM EAYA.

## 2. Ambientes autorizados

- Rama Git: develop.
- Base de datos: Supabase Eaya-Test.
- Aplicacion: Vercel Preview.
- Ambiente Equifax: sandbox y test.
- Ambiente live: no habilitado.

Produccion queda expresamente fuera del alcance de EQ-05.

## 3. Migracion

Archivo:

supabase/migrations/20261230213000_equifax_habilitacion_test.sql

SHA256:

117C5B5061F7FF685B438890BC3FD226FADFAD44338FC349B33C40F3FB903813

Estado:

- Aplicada manualmente en Supabase Eaya-Test.
- Validada mediante pruebas funcionales y de seguridad.
- Validada mediante pruebas reales de concurrencia.
- Procedimiento de reversion validado transaccionalmente.
- No aplicada en produccion.

La migracion modifica exclusivamente las funciones:

- equifax_reservar_consulta
- equifax_finalizar_consulta

No modifica tablas, indices ni restricciones existentes.

## 4. Integridad de funciones SQL

Huellas MD5 posteriores a la migracion:

| Funcion | MD5 |
|---|---|
| equifax_reservar_consulta | 584f97be11a8cd0e09d28f6b1059267b |
| equifax_finalizar_consulta | 1860d3736da4dfe9600ce1d07ab1df11 |
| finalizar_operacion_comercial | f7a9509870546ed333f4701ab6fc94b6 |
| validar_credito_al_completar_lead_producto | 70a6b6e8666ceea1dadf32d96689f588 |

Las dos funciones comerciales conservan sus definiciones
originales.

## 5. Seguridad

Las funciones Equifax:

- Utilizan SECURITY INVOKER.
- Conservan search_path vacio.
- No permiten ejecucion por anon.
- No permiten ejecucion por authenticated.
- Permiten ejecucion por service_role.

Se conservan las politicas RLS existentes y las restricciones
de acceso directo a las tablas crediticias.

No se habilitan contrataciones reales mediante resultados
crediticios Sandbox o TEST.

## 6. Resultados de QA

| Grupo | Aprobadas | Total |
|---|---:|---:|
| JavaScript | 471 | 471 |
| SQL funcional | 25 | 25 |
| SQL seguridad y regresion | 15 | 15 |
| Concurrencia PostgreSQL | 4 | 4 |
| Total | 515 | 515 |

Resultado acumulado: 100% de las pruebas previstas aprobadas.

## 7. Pruebas SQL

Archivos:

- supabase/tests/equifax_05_habilitacion_test.sql
- supabase/tests/equifax_05_seguridad_regresion.sql

Las pruebas fueron ejecutadas dentro de transacciones
controladas con ROLLBACK.

No ejecutar directamente contra produccion.

## 8. Pruebas de concurrencia

Archivos:

- concurrencia-equifax.cjs
- recuperacion-equifax.cjs

Pruebas aprobadas:

- QA-41: reserva simultanea sin duplicados.
- QA-42: recuperacion ante rollback.
- QA-43: finalizacion simultanea sin sobrescritura.
- QA-44: idempotencia de consultas completadas.

Se utilizaron dos conexiones independientes de PostgreSQL,
con TLS verificado y confirmacion efectiva de bloqueos
mediante pg_blocking_pids.

Los resultados crediticios utilizados fueron simulados.

No se realizaron consultas al proveedor Equifax durante
estas pruebas.

## 9. Entorno de ejecucion

Los scripts operativos deben ejecutarse desde un directorio
externo al repositorio principal.

Entorno utilizado:

- Node.js 24.19.0.
- npm 11.17.0.
- pg 8.23.1.
- Certificado CA obtenido desde Supabase Eaya-Test.
- Carpeta backups para manifiestos de recuperacion.
- PostgreSQL Session Pooler de Eaya-Test.

Los scripts contienen referencias a fixtures especificos
del ambiente Eaya-Test.

Antes de reproducir las pruebas se debe verificar:

- Existencia de los fixtures originales.
- Integridad de las funciones SQL.
- Inventario crediticio esperado.
- Disponibilidad del certificado TLS.
- Ausencia de manifiestos pendientes.
- Autorizacion para ejecutar pruebas persistentes.

La credencial se proporciona temporalmente mediante:

EAYA_TEST_DB_PASSWORD

No almacenar credenciales en archivos ni incorporarlas
al repositorio.

## 10. Recuperacion

Antes de confirmar una reserva persistente, el script
genera un manifiesto con los identificadores exactos
de los registros ficticios.

Ante una interrupcion:

1. No repetir las pruebas de concurrencia.
2. Conservar el manifiesto.
3. Revisar los registros identificados.
4. Utilizar el script de recuperacion controlada.
5. Verificar el inventario final.

El mecanismo independiente de recuperacion fue validado
sintacticamente y comprobado sin manifiesto pendiente.

No fue ejercitado sobre registros persistentes derivados
de una interrupcion real.

La limpieza normal de las pruebas si fue ejecutada
y aprobada.

## 11. Estado final de Eaya-Test

- Verificaciones Sandbox: 1.
- Intentos Sandbox: 1.
- Verificaciones TEST residuales: 0.
- Verificaciones LIVE: 0.
- Historial Sandbox: intacto.
- Operacion comercial: intacta.
- Funciones SQL: intactas.
- Conexiones PostgreSQL: cerradas.
- Credencial temporal: retirada del entorno.

## 12. Gestion de migraciones

La tabla supabase_migrations.schema_migrations no existe
en Eaya-Test al momento de la auditoria.

La migracion EQ-05 fue aplicada manualmente mediante
SQL Editor y se conserva versionada en Git.

No se ejecuto supabase db push ni migration repair.

Queda pendiente implementar una estrategia centralizada
de seguimiento de migraciones y reconciliacion de ambientes.

Esta deuda tecnica no bloquea EQ-06.

## 13. Exclusiones

EQ-05 no incluye:

- Consultas reales Equifax UAT.
- Habilitacion del cliente TEST desde el CRM.
- Habilitacion de contrataciones reales.
- Modificaciones de CASH.
- Cambios en produccion.
- Promocion a main.

## 14. Proxima etapa

EQ-06: primera consulta real controlada contra Equifax UAT.

La habilitacion debera incluir documentos de prueba
autorizados por el proveedor, configuracion segura,
validacion de respuesta y persistencia controlada.
