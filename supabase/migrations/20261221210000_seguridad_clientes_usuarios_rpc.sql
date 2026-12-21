
-- =====================================================
-- EAYA - Seguridad de clientes y usuarios
-- Migracion 15A
-- =====================================================

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- =====================================================
-- 1. Restringir RPC de edicion de leads.
-- =====================================================

REVOKE ALL PRIVILEGES
ON FUNCTION public.editar_datos_lead(
    uuid, uuid, jsonb, text
)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.editar_datos_lead(
    uuid, uuid, jsonb, text
)
TO service_role;

-- =====================================================
-- 2. Restringir consulta de identidad bloqueada.
-- =====================================================

REVOKE ALL PRIVILEGES
ON FUNCTION public.lead_identidad_bloqueada(uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.lead_identidad_bloqueada(uuid)
TO service_role;

-- =====================================================
-- 3. Proteger funcion de autorizacion administrativa.
-- =====================================================

REVOKE ALL PRIVILEGES
ON FUNCTION public.usuario_es_admin()
FROM PUBLIC, anon;

GRANT EXECUTE
ON FUNCTION public.usuario_es_admin()
TO authenticated, service_role;

-- =====================================================
-- 4. Proteger tabla de importacion de nomina.
-- =====================================================

ALTER TABLE public.importacion_nomina_eaya
ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES
ON TABLE public.importacion_nomina_eaya
FROM PUBLIC, anon, authenticated;

REVOKE SELECT (correo, full_name, role),
       INSERT (correo, full_name, role),
       UPDATE (correo, full_name, role),
       REFERENCES (correo, full_name, role)
ON public.importacion_nomina_eaya
FROM PUBLIC, anon, authenticated;

-- Defensa adicional ante futuros grants accidentales.

DROP POLICY IF EXISTS
    eaya_nomina_sin_acceso_directo
ON public.importacion_nomina_eaya;

CREATE POLICY eaya_nomina_sin_acceso_directo
ON public.importacion_nomina_eaya
AS RESTRICTIVE
FOR ALL
TO anon, authenticated
USING (false)
WITH CHECK (false);

-- =====================================================
-- 5. Verificar funciones protegidas.
-- =====================================================

DO $funciones$
DECLARE
    v_funcion text;
BEGIN

    FOREACH v_funcion IN ARRAY ARRAY[
        'public.editar_datos_lead(uuid,uuid,jsonb,text)',
        'public.lead_identidad_bloqueada(uuid)'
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
                'Permisos incorrectos: %',
                v_funcion;
        END IF;

        RAISE NOTICE
            'RPC exclusiva del backend: %',
            v_funcion;

    END LOOP;

    IF has_function_privilege(
        'anon',
        'public.usuario_es_admin()',
        'EXECUTE'
    )
    OR NOT has_function_privilege(
        'authenticated',
        'public.usuario_es_admin()',
        'EXECUTE'
    )
    OR NOT has_function_privilege(
        'service_role',
        'public.usuario_es_admin()',
        'EXECUTE'
    )
    THEN
        RAISE EXCEPTION
            'Permisos incorrectos en usuario_es_admin';
    END IF;

    RAISE NOTICE
        'Funcion usuario_es_admin protegida';

END;
$funciones$;

-- =====================================================
-- 6. Verificar permisos de nomina.
-- =====================================================

DO $nomina$
DECLARE
    v_rol text;
    v_permiso text;
BEGIN

    FOREACH v_rol IN ARRAY ARRAY[
        'anon', 'authenticated'
    ]
    LOOP

        FOREACH v_permiso IN ARRAY ARRAY[
            'SELECT',
            'INSERT',
            'UPDATE',
            'REFERENCES'
        ]
        LOOP

            IF has_any_column_privilege(
                v_rol,
                'public.importacion_nomina_eaya',
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Nomina expuesta: % - %',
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
                'public.importacion_nomina_eaya',
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Nomina expuesta: % - %',
                    v_rol,
                    v_permiso;

            END IF;

        END LOOP;

    END LOOP;

    FOREACH v_permiso IN ARRAY ARRAY[
        'SELECT',
        'INSERT',
        'UPDATE',
        'DELETE'
    ]
    LOOP

        IF NOT has_table_privilege(
            'service_role',
            'public.importacion_nomina_eaya',
            v_permiso
        ) THEN

            RAISE EXCEPTION
                'Permiso del backend perdido: %',
                v_permiso;

        END IF;

    END LOOP;

    RAISE NOTICE
        'Nomina protegida contra acceso directo';

END;
$nomina$;

DO $final$
BEGIN

    RAISE NOTICE
        'Migracion 15A: seguridad RPC y nomina verificada';

END;
$final$;

COMMIT;
