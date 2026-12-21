
-- =====================================================
-- EAYA - Seguridad de permisos generales
-- Migracion 13
-- =====================================================
-- No modifica registros.
-- No modifica la logica comercial.
-- Conserva las RPC publicas del marketplace.
-- =====================================================

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- =====================================================
-- 1. Verificar que todas las tablas tengan RLS.
-- =====================================================

DO $preflight$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_class c
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
        AND c.relkind IN ('r', 'p')
        AND NOT c.relrowsecurity
    ) THEN
        RAISE EXCEPTION
            'Existen tablas publicas sin RLS habilitado';
    END IF;
END;
$preflight$;

-- =====================================================
-- 2. Revocar permisos directos de anon y PUBLIC.
-- =====================================================

DO $permisos$
DECLARE
    v_tabla record;
    v_columnas text;
BEGIN
    FOR v_tabla IN
        SELECT
            c.oid,
            n.nspname AS esquema,
            c.relname AS tabla
        FROM pg_class c
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
        AND c.relkind IN ('r', 'p')
        ORDER BY c.relname
    LOOP

        EXECUTE format(
            'REVOKE ALL PRIVILEGES
             ON TABLE %I.%I
             FROM PUBLIC, anon',
            v_tabla.esquema,
            v_tabla.tabla
        );

        SELECT string_agg(
            quote_ident(attname),
            ', ' ORDER BY attnum
        )
        INTO v_columnas
        FROM pg_attribute
        WHERE attrelid = v_tabla.oid
        AND attnum > 0
        AND NOT attisdropped;

        IF v_columnas IS NOT NULL THEN
            EXECUTE format(
                'REVOKE SELECT (%s),
                        INSERT (%s),
                        UPDATE (%s),
                        REFERENCES (%s)
                 ON %I.%I
                 FROM PUBLIC, anon',
                v_columnas,
                v_columnas,
                v_columnas,
                v_columnas,
                v_tabla.esquema,
                v_tabla.tabla
            );
        END IF;

        -- Impedir operaciones administrativas
        -- desde usuarios autenticados.

        EXECUTE format(
            'REVOKE TRUNCATE, TRIGGER
             ON TABLE %I.%I
             FROM authenticated',
            v_tabla.esquema,
            v_tabla.tabla
        );

        RAISE NOTICE
            'Permisos revisados: %.%',
            v_tabla.esquema,
            v_tabla.tabla;

    END LOOP;
END;
$permisos$;

-- =====================================================
-- 3. Verificar permisos efectivos de todas las tablas.
-- =====================================================

DO $postflight$
DECLARE
    v_tabla record;
    v_total integer := 0;
BEGIN
    FOR v_tabla IN
        SELECT
            c.oid,
            c.relname AS tabla
        FROM pg_class c
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
        AND c.relkind IN ('r', 'p')
    LOOP

        IF has_any_column_privilege(
            'anon', v_tabla.oid, 'SELECT'
        )
        OR has_any_column_privilege(
            'anon', v_tabla.oid, 'INSERT'
        )
        OR has_any_column_privilege(
            'anon', v_tabla.oid, 'UPDATE'
        )
        OR has_any_column_privilege(
            'anon', v_tabla.oid, 'REFERENCES'
        )
        OR has_table_privilege(
            'anon', v_tabla.oid, 'DELETE'
        )
        OR has_table_privilege(
            'anon', v_tabla.oid, 'TRUNCATE'
        )
        OR has_table_privilege(
            'anon', v_tabla.oid, 'TRIGGER'
        )
        OR has_table_privilege(
            'anon', v_tabla.oid, 'MAINTAIN'
        )
        THEN
            RAISE EXCEPTION
                'Permisos anon no revocados: %',
                v_tabla.tabla;
        END IF;

        IF has_table_privilege(
            'authenticated', v_tabla.oid, 'TRUNCATE'
        )
        OR has_table_privilege(
            'authenticated', v_tabla.oid, 'TRIGGER'
        )
        THEN
            RAISE EXCEPTION
                'Permisos administrativos expuestos: %',
                v_tabla.tabla;
        END IF;

        v_total := v_total + 1;

    END LOOP;

    RAISE NOTICE
        'Tablas verificadas correctamente: %',
        v_total;
END;
$postflight$;

-- =====================================================
-- 4. Verificar las RPC publicas del marketplace.
-- =====================================================

DO $marketplace$
DECLARE
    v_funcion text;
BEGIN
    FOREACH v_funcion IN ARRAY ARRAY[
        'public.catalogo_marketplace()',
        'public.marketplace_landing_rubro(text)',
        'public.marketplace_landing_subrubro(text,text)',
        'public.marketplace_menu_landings()',
        'public.marketplace_producto_por_slug(text)',
        'public.marketplace_productos_por_subrubro(text,text)',
        'public.marketplace_subrubros_por_rubro(text)'
    ]
    LOOP

        IF NOT has_function_privilege(
            'anon', v_funcion, 'EXECUTE'
        ) THEN
            RAISE EXCEPTION
                'RPC publica sin permiso: %',
                v_funcion;
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM pg_proc
            WHERE oid = v_funcion::regprocedure
            AND prosecdef
        ) THEN
            RAISE EXCEPTION
                'RPC sin SECURITY DEFINER: %',
                v_funcion;
        END IF;

        RAISE NOTICE
            'RPC marketplace conservada: %',
            v_funcion;

    END LOOP;
END;
$marketplace$;

DO $final$
BEGIN
    RAISE NOTICE
        'Migracion 13: seguridad general verificada';
END;
$final$;

COMMIT;
