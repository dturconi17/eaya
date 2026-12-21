BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- =====================================================
-- 1. PREFLIGHT
-- =====================================================

DO $$
BEGIN

    IF to_regclass('public.clientes') IS NULL THEN
        RAISE EXCEPTION 'No existe la tabla clientes';
    END IF;

    IF to_regclass('public.profiles') IS NULL THEN
        RAISE EXCEPTION 'No existe la tabla profiles';
    END IF;

    IF to_regclass('public.puntos_venta') IS NULL THEN
        RAISE EXCEPTION 'No existe la tabla puntos_venta';
    END IF;

    IF to_regclass('public.clientes_gestiones') IS NOT NULL THEN
        RAISE EXCEPTION 'La tabla clientes_gestiones ya existe';
    END IF;

    RAISE NOTICE 'Preflight clientes_gestiones correcto';

END;
$$;


-- =====================================================
-- 2. CREAR TABLA DE GESTIONES COMERCIALES
-- =====================================================

CREATE TABLE public.clientes_gestiones (

    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    cliente_id uuid NOT NULL,

    vendedor_id uuid NOT NULL,

    supervisor_id uuid,

    punto_venta_id uuid,

    estado text NOT NULL DEFAULT 'abierta',

    etapa text NOT NULL DEFAULT 'datos',

    origen text NOT NULL DEFAULT 'crm',

    created_at timestamptz NOT NULL DEFAULT now(),

    updated_at timestamptz NOT NULL DEFAULT now(),

    finalizado_at timestamptz,

    CONSTRAINT clientes_gestiones_cliente_fk
        FOREIGN KEY (cliente_id)
        REFERENCES public.clientes(id)
        ON DELETE RESTRICT,

    CONSTRAINT clientes_gestiones_vendedor_fk
        FOREIGN KEY (vendedor_id)
        REFERENCES public.profiles(id)
        ON DELETE RESTRICT,

    CONSTRAINT clientes_gestiones_supervisor_fk
        FOREIGN KEY (supervisor_id)
        REFERENCES public.profiles(id)
        ON DELETE RESTRICT,

    CONSTRAINT clientes_gestiones_punto_venta_fk
        FOREIGN KEY (punto_venta_id)
        REFERENCES public.puntos_venta(id)
        ON DELETE RESTRICT,

    CONSTRAINT clientes_gestiones_estado_check
        CHECK (
            estado IN (
                'abierta',
                'finalizada',
                'cancelada'
            )
        ),

    CONSTRAINT clientes_gestiones_etapa_check
        CHECK (
            etapa IN (
                'datos',
                'intereses',
                'productos',
                'alta_producto',
                'completado'
            )
        ),

    CONSTRAINT clientes_gestiones_origen_check
        CHECK (
            char_length(btrim(origen))
            BETWEEN 1 AND 50
        ),

    CONSTRAINT clientes_gestiones_fechas_check
        CHECK (
            updated_at >= created_at
            AND (
                finalizado_at IS NULL
                OR finalizado_at >= created_at
            )
        ),

    CONSTRAINT clientes_gestiones_cierre_check
        CHECK (
            (
                estado = 'abierta'
                AND finalizado_at IS NULL
            )
            OR
            (
                estado IN ('finalizada', 'cancelada')
                AND finalizado_at IS NOT NULL
            )
        ),

    CONSTRAINT clientes_gestiones_finalizada_check
        CHECK (
            estado <> 'finalizada'
            OR etapa = 'completado'
        )

);


-- =====================================================
-- 3. INDICES
-- =====================================================

-- Una sola gestion abierta por vendedor y cliente.
-- Distintos vendedores pueden atender al mismo cliente.

CREATE UNIQUE INDEX clientes_gestiones_abierta_unica
ON public.clientes_gestiones (
    cliente_id,
    vendedor_id
)
WHERE estado = 'abierta';


CREATE INDEX clientes_gestiones_cliente_fecha_idx
ON public.clientes_gestiones (
    cliente_id,
    created_at DESC
);


CREATE INDEX clientes_gestiones_vendedor_fecha_idx
ON public.clientes_gestiones (
    vendedor_id,
    created_at DESC
);


CREATE INDEX clientes_gestiones_supervisor_fecha_idx
ON public.clientes_gestiones (
    supervisor_id,
    created_at DESC
);


CREATE INDEX clientes_gestiones_punto_venta_fecha_idx
ON public.clientes_gestiones (
    punto_venta_id,
    created_at DESC
);


-- =====================================================
-- 4. COMENTARIOS
-- =====================================================

COMMENT ON TABLE public.clientes_gestiones IS
'Gestiones comerciales independientes sobre clientes compartidos.';

COMMENT ON COLUMN public.clientes_gestiones.cliente_id IS
'Identidad unica del cliente atendido.';

COMMENT ON COLUMN public.clientes_gestiones.vendedor_id IS
'Usuario responsable de la gestion comercial.';

COMMENT ON COLUMN public.clientes_gestiones.supervisor_id IS
'Supervisor registrado al inicio de la gestion.';

COMMENT ON COLUMN public.clientes_gestiones.punto_venta_id IS
'Punto de venta registrado al inicio de la gestion.';

COMMENT ON COLUMN public.clientes_gestiones.etapa IS
'Etapa independiente del onboarding comercial.';

COMMENT ON COLUMN public.clientes_gestiones.origen IS
'Canal u origen de creacion de la gestion.';


-- =====================================================
-- 5. SEGURIDAD INICIAL
-- =====================================================

ALTER TABLE public.clientes_gestiones
ENABLE ROW LEVEL SECURITY;


REVOKE ALL PRIVILEGES
ON TABLE public.clientes_gestiones
FROM PUBLIC, anon, authenticated, service_role;


GRANT SELECT, INSERT, UPDATE
ON TABLE public.clientes_gestiones
TO service_role;


CREATE POLICY eaya_gestiones_sin_acceso_directo
ON public.clientes_gestiones
AS RESTRICTIVE
FOR ALL
TO anon, authenticated
USING (false)
WITH CHECK (false);


-- =====================================================
-- 6. POSTFLIGHT
-- =====================================================

DO $$
DECLARE
    v_rls boolean;
    v_total_columnas integer;
    v_total_fk integer;
    v_total_registros bigint;
    v_rol text;
    v_permiso text;
BEGIN

    SELECT relrowsecurity
    INTO v_rls
    FROM pg_class
    WHERE oid =
        'public.clientes_gestiones'::regclass;

    IF v_rls IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'RLS no habilitado';
    END IF;


    SELECT count(*)
    INTO v_total_columnas
    FROM information_schema.columns
    WHERE table_schema = 'public'
    AND table_name = 'clientes_gestiones';

    IF v_total_columnas <> 11 THEN
        RAISE EXCEPTION
            'Cantidad inesperada de columnas: %',
            v_total_columnas;
    END IF;


    SELECT count(*)
    INTO v_total_fk
    FROM pg_constraint
    WHERE conrelid =
        'public.clientes_gestiones'::regclass
    AND contype = 'f'
    AND convalidated;

    IF v_total_fk <> 4 THEN
        RAISE EXCEPTION
            'Cantidad inesperada de claves foraneas: %',
            v_total_fk;
    END IF;


    IF NOT EXISTS (
        SELECT 1
        FROM pg_index i
        JOIN pg_class c
            ON c.oid = i.indexrelid
        WHERE i.indrelid =
            'public.clientes_gestiones'::regclass
        AND c.relname =
            'clientes_gestiones_abierta_unica'
        AND i.indisunique
        AND i.indisvalid
        AND i.indpred IS NOT NULL
    ) THEN
        RAISE EXCEPTION
            'No existe el indice unico de gestion abierta';
    END IF;


    FOREACH v_rol IN ARRAY
        ARRAY['anon', 'authenticated']
    LOOP

        FOREACH v_permiso IN ARRAY
            ARRAY[
                'SELECT',
                'INSERT',
                'UPDATE',
                'DELETE',
                'TRUNCATE',
                'REFERENCES',
                'TRIGGER',
                'MAINTAIN'
            ]
        LOOP

            IF has_table_privilege(
                v_rol,
                'public.clientes_gestiones',
                v_permiso
            ) THEN
                RAISE EXCEPTION
                    'Permiso indebido: % - %',
                    v_rol,
                    v_permiso;
            END IF;

        END LOOP;


        FOREACH v_permiso IN ARRAY
            ARRAY[
                'SELECT',
                'INSERT',
                'UPDATE',
                'REFERENCES'
            ]
        LOOP

            IF has_any_column_privilege(
                v_rol,
                'public.clientes_gestiones',
                v_permiso
            ) THEN
                RAISE EXCEPTION
                    'Permiso por columna indebido: % - %',
                    v_rol,
                    v_permiso;
            END IF;

        END LOOP;

    END LOOP;


    FOREACH v_permiso IN ARRAY
        ARRAY['SELECT', 'INSERT', 'UPDATE']
    LOOP

        IF NOT has_table_privilege(
            'service_role',
            'public.clientes_gestiones',
            v_permiso
        ) THEN
            RAISE EXCEPTION
                'Falta permiso backend: %',
                v_permiso;
        END IF;

    END LOOP;


    -- Verificar que el backend no conserve privilegios excesivos.
    FOREACH v_permiso IN ARRAY
        ARRAY['DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']
    LOOP
        IF has_table_privilege(
            'service_role',
            'public.clientes_gestiones',
            v_permiso
        ) THEN
            RAISE EXCEPTION 'Permiso backend indebido: %', v_permiso;
        END IF;
    END LOOP;

    IF has_any_column_privilege(
        'service_role', 'public.clientes_gestiones', 'REFERENCES'
    ) THEN
        RAISE EXCEPTION 'Permiso backend REFERENCES por columna indebido';
    END IF;


    IF NOT EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
        AND tablename = 'clientes_gestiones'
        AND policyname =
            'eaya_gestiones_sin_acceso_directo'
        AND permissive = 'RESTRICTIVE'
        AND cmd = 'ALL'
        AND qual = 'false'
        AND with_check = 'false'
    ) THEN
        RAISE EXCEPTION
            'Politica restrictiva no encontrada';
    END IF;


    SELECT count(*)
    INTO v_total_registros
    FROM public.clientes_gestiones;

    IF v_total_registros <> 0 THEN
        RAISE EXCEPTION
            'La nueva tabla debe estar vacia';
    END IF;


    RAISE NOTICE 'RLS habilitado: %', v_rls;

    RAISE NOTICE 'Columnas verificadas: %',
        v_total_columnas;

    RAISE NOTICE 'Claves foraneas verificadas: %',
        v_total_fk;

    RAISE NOTICE 'Indice de gestion abierta verificado';

    RAISE NOTICE 'Acceso directo anon/auth bloqueado';

    RAISE NOTICE 'Permisos backend verificados';

    RAISE NOTICE 'Registros iniciales: %',
        v_total_registros;

    RAISE NOTICE
        'Migracion 15C.3: clientes_gestiones verificada';

END;
$$;

COMMIT;
