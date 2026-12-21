
-- =====================================================
-- EAYA - Seguridad de funciones internas
-- Migracion 14
-- =====================================================
-- Restringe la ejecucion directa de funciones de trigger.
-- No elimina ni desactiva triggers.
-- No modifica funciones comerciales ni RPC publicas.
-- =====================================================

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- =====================================================
-- 1. Registrar estado inicial de los triggers.
-- =====================================================

CREATE TEMP TABLE eaya_qa_triggers_14
ON COMMIT DROP
AS
SELECT
    t.oid AS trigger_oid,
    t.tgrelid AS tabla_oid,
    t.tgname AS trigger_nombre,
    t.tgenabled AS estado,
    t.tgfoid AS funcion_oid,
    pg_get_triggerdef(t.oid) AS definicion
FROM pg_trigger t
JOIN pg_proc p
    ON p.oid = t.tgfoid
JOIN pg_namespace n
    ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
AND NOT t.tgisinternal;

-- =====================================================
-- 2. Revocar ejecucion directa de funciones de trigger.
-- =====================================================

DO $permisos$
DECLARE
    v_funcion record;
    v_total integer := 0;
BEGIN

    FOR v_funcion IN
        SELECT
            p.oid,
            n.nspname AS esquema,
            p.proname AS nombre,
            pg_get_function_identity_arguments(
                p.oid
            ) AS argumentos
        FROM pg_proc p
        JOIN pg_namespace n
            ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
        AND p.prokind = 'f'
        AND p.prorettype =
            'pg_catalog.trigger'::regtype
        ORDER BY p.proname
    LOOP

        EXECUTE format(
            'REVOKE ALL PRIVILEGES
             ON FUNCTION %I.%I(%s)
             FROM PUBLIC, anon,
                  authenticated, service_role',
            v_funcion.esquema,
            v_funcion.nombre,
            v_funcion.argumentos
        );

        v_total := v_total + 1;

        RAISE NOTICE
            'Funcion interna protegida: %',
            v_funcion.nombre;

    END LOOP;

    IF v_total <> 21 THEN
        RAISE EXCEPTION
            'Cantidad inesperada de funciones: %',
            v_total;
    END IF;

    RAISE NOTICE
        'Funciones de trigger procesadas: %',
        v_total;

END;
$permisos$;

-- =====================================================
-- 3. Verificar permisos efectivos.
-- =====================================================

DO $postflight$
DECLARE
    v_funcion record;
    v_total integer := 0;
BEGIN

    FOR v_funcion IN
        SELECT
            p.oid,
            p.proname AS nombre
        FROM pg_proc p
        JOIN pg_namespace n
            ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
        AND p.prokind = 'f'
        AND p.prorettype =
            'pg_catalog.trigger'::regtype
    LOOP

        IF has_function_privilege(
            'anon', v_funcion.oid, 'EXECUTE'
        )
        OR has_function_privilege(
            'authenticated',
            v_funcion.oid,
            'EXECUTE'
        )
        OR has_function_privilege(
            'service_role',
            v_funcion.oid,
            'EXECUTE'
        )
        THEN
            RAISE EXCEPTION
                'Funcion interna expuesta: %',
                v_funcion.nombre;
        END IF;

        v_total := v_total + 1;

    END LOOP;

    RAISE NOTICE
        'Funciones internas verificadas: %',
        v_total;

END;
$postflight$;

-- =====================================================
-- 4. Verificar que los triggers no fueron modificados.
-- =====================================================

DO $triggers$
DECLARE
    v_antes integer;
    v_despues integer;
BEGIN

    SELECT COUNT(*)
    INTO v_antes
    FROM pg_temp.eaya_qa_triggers_14;

    SELECT COUNT(*)
    INTO v_despues
    FROM pg_trigger t
    JOIN pg_proc p
        ON p.oid = t.tgfoid
    JOIN pg_namespace n
        ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
    AND NOT t.tgisinternal;

    IF v_antes <> v_despues THEN
        RAISE EXCEPTION
            'Cambio inesperado en cantidad de triggers';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_temp.eaya_qa_triggers_14 a
        LEFT JOIN pg_trigger t
            ON t.oid = a.trigger_oid
        WHERE t.oid IS NULL
        OR t.tgrelid IS DISTINCT FROM a.tabla_oid
        OR t.tgname IS DISTINCT FROM a.trigger_nombre
        OR t.tgenabled IS DISTINCT FROM a.estado
        OR t.tgfoid IS DISTINCT FROM a.funcion_oid
        OR pg_get_triggerdef(t.oid)
            IS DISTINCT FROM a.definicion
    ) THEN
        RAISE EXCEPTION
            'Se detectaron modificaciones en triggers';
    END IF;

    RAISE NOTICE
        'Triggers existentes conservados: %',
        v_antes;

END;
$triggers$;

-- =====================================================
-- 5. Verificar trigger de creacion de usuarios.
-- =====================================================

DO $auth$
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger t
        WHERE t.tgrelid = 'auth.users'::regclass
        AND t.tgname = 'on_auth_user_created'
        AND t.tgfoid =
            'public.handle_new_user()'::regprocedure
        AND t.tgenabled IN ('O', 'A')
        AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION
            'Trigger de creacion de usuarios no activo';
    END IF;

    RAISE NOTICE
        'Trigger de creacion de usuarios conservado';

END;
$auth$;

DO $final$
BEGIN

    RAISE NOTICE
        'Migracion 14: funciones internas protegidas';

END;
$final$;

COMMIT;
