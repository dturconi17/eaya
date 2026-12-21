
-- =====================================================
-- EAYA - Seguridad de perfiles de usuarios
-- Migracion 15B
-- =====================================================

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- =====================================================
-- 1. Verificaciones previas
-- =====================================================

DO $preflight$
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM pg_class c
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'profiles'
          AND c.relrowsecurity = true
    ) THEN
        RAISE EXCEPTION
            'La tabla profiles no tiene RLS habilitado';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger t
        JOIN pg_class c
            ON c.oid = t.tgrelid
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'profiles'
          AND t.tgfoid =
              'public.proteger_campos_criticos_profile()'::regprocedure
          AND t.tgenabled IN ('O', 'A')
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION
            'No se encontro el trigger de proteccion de perfiles';
    END IF;

    RAISE NOTICE
        'Preflight profiles correcto';

END;
$preflight$;

-- =====================================================
-- 2. Eliminar permisos directos de escritura
-- =====================================================

REVOKE INSERT, UPDATE, DELETE,
       TRUNCATE, TRIGGER, REFERENCES, MAINTAIN
ON TABLE public.profiles
FROM PUBLIC, anon, authenticated;

-- Eliminar posibles permisos individuales por columna.

DO $columnas$
DECLARE
    v_columnas text;
BEGIN

    SELECT string_agg(
        quote_ident(attname),
        ', ' ORDER BY attnum
    )
    INTO v_columnas
    FROM pg_attribute
    WHERE attrelid = 'public.profiles'::regclass
      AND attnum > 0
      AND NOT attisdropped;

    EXECUTE format(
        'REVOKE INSERT (%s),
                UPDATE (%s),
                REFERENCES (%s)
         ON public.profiles
         FROM PUBLIC, anon, authenticated',
        v_columnas,
        v_columnas,
        v_columnas
    );

END;
$columnas$;

-- =====================================================
-- 3. Habilitar exclusivamente campos personales
-- =====================================================

GRANT UPDATE (
    full_name,
    sexo,
    fecha_nacimiento,
    avatar_url
)
ON public.profiles
TO authenticated;

-- =====================================================
-- 4. Restringir actualizacion al perfil propio
-- =====================================================

DROP POLICY IF EXISTS
    eaya_profiles_actualizacion_propia
ON public.profiles;

CREATE POLICY eaya_profiles_actualizacion_propia
ON public.profiles
AS RESTRICTIVE
FOR UPDATE
TO authenticated
USING (
    id = (SELECT auth.uid())
    AND public.usuario_esta_activo()
)
WITH CHECK (
    id = (SELECT auth.uid())
    AND public.usuario_esta_activo()
);

-- =====================================================
-- 5. Bloquear insercion directa
-- =====================================================

DROP POLICY IF EXISTS
    eaya_profiles_sin_insercion_directa
ON public.profiles;

CREATE POLICY eaya_profiles_sin_insercion_directa
ON public.profiles
AS RESTRICTIVE
FOR INSERT
TO anon, authenticated
WITH CHECK (false);

-- =====================================================
-- 6. Bloquear eliminacion directa
-- =====================================================

DROP POLICY IF EXISTS
    eaya_profiles_sin_eliminacion_directa
ON public.profiles;

CREATE POLICY eaya_profiles_sin_eliminacion_directa
ON public.profiles
AS RESTRICTIVE
FOR DELETE
TO anon, authenticated
USING (false);

-- =====================================================
-- 7. Verificar permisos por columna
-- =====================================================

DO $verificar_columnas$
DECLARE
    v_columna record;
    v_esperado boolean;
    v_actual boolean;
BEGIN

    FOR v_columna IN
        SELECT attname
        FROM pg_attribute
        WHERE attrelid = 'public.profiles'::regclass
          AND attnum > 0
          AND NOT attisdropped
        ORDER BY attnum
    LOOP

        v_esperado := v_columna.attname IN (
            'full_name',
            'sexo',
            'fecha_nacimiento',
            'avatar_url'
        );

        v_actual := has_column_privilege(
            'authenticated',
            'public.profiles',
            v_columna.attname,
            'UPDATE'
        );

        IF v_actual IS DISTINCT FROM v_esperado THEN

            RAISE EXCEPTION
                'Permiso incorrecto en columna %',
                v_columna.attname;

        END IF;

        IF has_column_privilege(
            'anon',
            'public.profiles',
            v_columna.attname,
            'UPDATE'
        ) THEN

            RAISE EXCEPTION
                'Columna expuesta a anon: %',
                v_columna.attname;

        END IF;

        RAISE NOTICE
            'Columna % - UPDATE authenticated: %',
            v_columna.attname,
            v_actual;

    END LOOP;

END;
$verificar_columnas$;

-- =====================================================
-- 8. Verificar restricciones generales
-- =====================================================

DO $verificar_tabla$
DECLARE
    v_rol text;
    v_permiso text;
BEGIN

    FOREACH v_rol IN ARRAY ARRAY[
        'anon',
        'authenticated'
    ]
    LOOP

        FOREACH v_permiso IN ARRAY ARRAY[
            'INSERT',
            'REFERENCES'
        ]
        LOOP

            IF has_any_column_privilege(
                v_rol,
                'public.profiles',
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Permiso indebido: % - %',
                    v_rol,
                    v_permiso;

            END IF;

        END LOOP;

        FOREACH v_permiso IN ARRAY ARRAY[
            'DELETE',
            'TRUNCATE',
            'TRIGGER',
            'MAINTAIN'
        ]
        LOOP

            IF has_table_privilege(
                v_rol,
                'public.profiles',
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Permiso indebido: % - %',
                    v_rol,
                    v_permiso;

            END IF;

        END LOOP;

    END LOOP;

    IF has_any_column_privilege(
        'anon',
        'public.profiles',
        'SELECT'
    ) THEN
        RAISE EXCEPTION
            'anon conserva permisos de lectura';
    END IF;

    IF has_table_privilege(
        'authenticated',
        'public.profiles',
        'UPDATE'
    ) THEN
        RAISE EXCEPTION
            'authenticated conserva UPDATE a nivel tabla';
    END IF;

    IF NOT has_table_privilege(
        'authenticated',
        'public.profiles',
        'SELECT'
    ) THEN
        RAISE EXCEPTION
            'Se perdio el permiso de lectura autenticada';
    END IF;

    FOREACH v_permiso IN ARRAY ARRAY[
        'SELECT',
        'INSERT',
        'UPDATE',
        'DELETE'
    ]
    LOOP

        IF NOT has_table_privilege(
            'service_role',
            'public.profiles',
            v_permiso
        ) THEN

            RAISE EXCEPTION
                'Permiso del backend perdido: %',
                v_permiso;

        END IF;

    END LOOP;

    RAISE NOTICE
        'Permisos generales de profiles correctos';

END;
$verificar_tabla$;

-- =====================================================
-- 9. Verificar trigger de creacion de usuarios
-- =====================================================

DO $verificar_auth$
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger t
        JOIN pg_class c
            ON c.oid = t.tgrelid
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'auth'
          AND c.relname = 'users'
          AND t.tgname = 'on_auth_user_created'
          AND t.tgfoid =
              'public.handle_new_user()'::regprocedure
          AND t.tgenabled IN ('O', 'A')
          AND NOT t.tgisinternal
    ) THEN

        RAISE EXCEPTION
            'No se encontro el trigger de creacion de perfiles';

    END IF;

    RAISE NOTICE
        'Trigger de creacion de perfiles conservado';

END;
$verificar_auth$;

DO $final$
BEGIN

    RAISE NOTICE
        'Migracion 15B: seguridad de profiles verificada';

END;
$final$;

COMMIT;
