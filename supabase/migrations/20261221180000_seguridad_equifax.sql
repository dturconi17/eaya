
-- =====================================================
-- EAYA - Seguridad de verificaciones crediticias Equifax
-- Migracion 12
-- =====================================================
-- No modifica registros ni resultados crediticios.
-- Conserva la logica de las funciones existentes.
-- Restringe el acceso al backend autorizado.
-- =====================================================

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- 1. Habilitar RLS.

ALTER TABLE public.cliente_verificaciones_crediticias
ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.equifax_solicitudes_consulta
ENABLE ROW LEVEL SECURITY;

-- 2. Revocar permisos directos de tablas y columnas.

DO $seguridad$
DECLARE
    v_tabla text;
    v_columnas text;
BEGIN
    FOREACH v_tabla IN ARRAY ARRAY[
        'cliente_verificaciones_crediticias',
        'equifax_solicitudes_consulta'
    ]
    LOOP
        EXECUTE format(
            'REVOKE ALL PRIVILEGES ON TABLE public.%I
             FROM PUBLIC, anon, authenticated',
            v_tabla
        );

        SELECT string_agg(
            quote_ident(attname),
            ', ' ORDER BY attnum
        )
        INTO v_columnas
        FROM pg_attribute
        WHERE attrelid = format(
            'public.%I', v_tabla
        )::regclass
        AND attnum > 0
        AND NOT attisdropped;

        EXECUTE format(
            'REVOKE SELECT (%s),
                    INSERT (%s),
                    UPDATE (%s),
                    REFERENCES (%s)
             ON public.%I
             FROM PUBLIC, anon, authenticated',
            v_columnas,
            v_columnas,
            v_columnas,
            v_columnas,
            v_tabla
        );
    END LOOP;
END;
$seguridad$;

-- 3. Restringir RPC de reserva.

REVOKE ALL ON FUNCTION
    public.equifax_reservar_consulta(uuid, uuid, text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.equifax_reservar_consulta(uuid, uuid, text)
TO service_role;

-- 4. Restringir RPC de finalizacion.

REVOKE ALL ON FUNCTION
    public.equifax_finalizar_consulta(
        uuid, text, text, text,
        integer, integer, text, text, numeric
    )
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.equifax_finalizar_consulta(
        uuid, text, text, text,
        integer, integer, text, text, numeric
    )
TO service_role;

-- 5. Proteger la funcion interna del trigger.

REVOKE ALL ON FUNCTION
    public.validar_credito_al_completar_lead_producto()
FROM PUBLIC, anon, authenticated, service_role;

-- 6. Defensa adicional mediante politicas restrictivas.

DO $politicas$
DECLARE
    v_tabla text;
BEGIN
    FOREACH v_tabla IN ARRAY ARRAY[
        'cliente_verificaciones_crediticias',
        'equifax_solicitudes_consulta'
    ]
    LOOP
        EXECUTE format(
            'DROP POLICY IF EXISTS
             eaya_equifax_sin_acceso_directo
             ON public.%I',
            v_tabla
        );

        EXECUTE format(
            'CREATE POLICY eaya_equifax_sin_acceso_directo
             ON public.%I
             AS RESTRICTIVE
             FOR ALL
             TO anon, authenticated
             USING (false)
             WITH CHECK (false)',
            v_tabla
        );
    END LOOP;
END;
$politicas$;

-- 7. Verificaciones automaticas de seguridad.

DO $postflight$
DECLARE
    v_tabla text;
    v_rol name;
    v_funcion text;
    v_relacion regclass;
BEGIN
    FOREACH v_tabla IN ARRAY ARRAY[
        'cliente_verificaciones_crediticias',
        'equifax_solicitudes_consulta'
    ]
    LOOP
        v_relacion := format(
            'public.%I', v_tabla
        )::regclass;

        IF NOT EXISTS (
            SELECT 1
            FROM pg_class
            WHERE oid = v_relacion
            AND relrowsecurity
        ) THEN
            RAISE EXCEPTION
                'RLS no habilitado: %', v_tabla;
        END IF;

        FOREACH v_rol IN ARRAY ARRAY[
            'anon'::name,
            'authenticated'::name
        ]
        LOOP
            IF has_any_column_privilege(
                v_rol, v_relacion, 'SELECT'
            )
            OR has_any_column_privilege(
                v_rol, v_relacion, 'INSERT'
            )
            OR has_any_column_privilege(
                v_rol, v_relacion, 'UPDATE'
            )
            OR has_any_column_privilege(
                v_rol, v_relacion, 'REFERENCES'
            )
            OR has_table_privilege(
                v_rol, v_relacion, 'DELETE'
            )
            OR has_table_privilege(
                v_rol, v_relacion, 'TRUNCATE'
            )
            OR has_table_privilege(
                v_rol, v_relacion, 'TRIGGER'
            )
            THEN
                RAISE EXCEPTION
                    'Acceso directo no revocado: %, %',
                    v_rol, v_tabla;
            END IF;
        END LOOP;

        IF NOT has_table_privilege(
            'service_role', v_relacion, 'SELECT'
        )
        OR NOT has_table_privilege(
            'service_role', v_relacion, 'INSERT'
        )
        OR NOT has_table_privilege(
            'service_role', v_relacion, 'UPDATE'
        )
        THEN
            RAISE EXCEPTION
                'Permisos insuficientes del backend: %',
                v_tabla;
        END IF;
    END LOOP;

    FOREACH v_funcion IN ARRAY ARRAY[
        'public.equifax_reservar_consulta(uuid,uuid,text)',
        'public.equifax_finalizar_consulta(uuid,text,text,text,integer,integer,text,text,numeric)'
    ]
    LOOP
        IF has_function_privilege(
            'anon', v_funcion, 'EXECUTE'
        )
        OR has_function_privilege(
            'authenticated', v_funcion, 'EXECUTE'
        )
        OR NOT has_function_privilege(
            'service_role', v_funcion, 'EXECUTE'
        )
        THEN
            RAISE EXCEPTION
                'Permisos incorrectos en %', v_funcion;
        END IF;
    END LOOP;

    FOREACH v_rol IN ARRAY ARRAY[
        'anon'::name,
        'authenticated'::name,
        'service_role'::name
    ]
    LOOP
        IF has_function_privilege(
            v_rol,
            'public.validar_credito_al_completar_lead_producto()',
            'EXECUTE'
        )
        THEN
            RAISE EXCEPTION
                'Funcion interna expuesta a %', v_rol;
        END IF;
    END LOOP;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger
        WHERE tgrelid = 'public.lead_producto'::regclass
        AND tgname = 'trg_validar_credito_lead_producto'
        AND tgfoid =
            'public.validar_credito_al_completar_lead_producto()'::regprocedure
        AND tgenabled IN ('O', 'A')
    )
    THEN
        RAISE EXCEPTION
            'Trigger de proteccion crediticia no activo';
    END IF;

    RAISE NOTICE
        'Verificaciones de seguridad Equifax correctas';
END;
$postflight$;

COMMIT;
