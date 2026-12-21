-- EAYA: seguridad de operaciones comerciales (public.lead_producto)
-- Migracion incremental sobre el esquema EAYA existente.
-- NO ejecutar en produccion antes de completar las pruebas integrales.
-- Las funciones base de autorizacion y VU ya instaladas son dependencias;
-- deben quedar registradas en una migracion anterior para un entorno nuevo.
-- No modifica las operaciones existentes ni llama a proveedores externos.
-- El control de cupos solo corre en INSERT: la reserva se respeta al completar.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- 1. Precondiciones: no ocultar diferencias del esquema real.
DO $preflight$
DECLARE
    v_funcion text;
BEGIN
    FOREACH v_funcion IN ARRAY ARRAY[
        'public.usuario_esta_activo()',
        'public.puede_gestionar_cliente_actual(uuid)',
        'public.puede_gestionar_operacion_actual(uuid)',
        'public.puede_leer_operacion_actual(uuid)',
        'public.puede_comercializar_producto_actual(uuid)',
        'public.validar_identidad_al_completar_lead_producto()'
    ]
    LOOP
        IF to_regprocedure(v_funcion) IS NULL THEN
            RAISE EXCEPTION 'Falta funcion base: %', v_funcion;
        END IF;
    END LOOP;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_class
        WHERE oid = 'public.lead_producto'::regclass
          AND relrowsecurity
    ) THEN
        RAISE EXCEPTION 'RLS de lead_producto no esta habilitado';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_index i
        WHERE i.indexrelid =
            to_regclass('public.lead_producto_pendiente_unico')
          AND i.indrelid = 'public.lead_producto'::regclass
          AND i.indisunique
          AND i.indisvalid
          AND i.indisready
          AND i.indnkeyatts = 2
          AND i.indnatts = 2
          AND pg_get_indexdef(i.indexrelid, 1, true) = 'cliente_id'
          AND pg_get_indexdef(i.indexrelid, 2, true) = 'producto_id'
          AND pg_get_expr(i.indpred, i.indrelid)
              = '(estado = ''pendiente_datos''::text)'
    ) THEN
        RAISE EXCEPTION
            'El indice parcial unico existente no coincide con lo esperado';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger
        WHERE tgrelid = 'public.lead_producto'::regclass
          AND NOT tgisinternal
          AND tgname = 'trg_validar_identidad_lead_producto'
          AND tgenabled = 'O'
          AND tgfoid = to_regprocedure(
              'public.validar_identidad_al_completar_lead_producto()'
          )
    ) THEN
        RAISE EXCEPTION 'No esta activo el trigger original de VU';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_trigger
        WHERE tgrelid = 'public.lead_producto'::regclass
          AND NOT tgisinternal
          AND tgname NOT IN (
    'trg_validar_identidad_lead_producto',
    'trg_proteger_integridad_lead_producto',
    'trg_validar_cupo_lead_producto',
    'trg_validar_credito_lead_producto'
)
    ) THEN
        RAISE EXCEPTION 'Existen triggers adicionales: revisar antes de migrar';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'lead_producto'
          AND policyname NOT IN (
              'requerir_usuario_activo',
              'Administradores eliminan lead producto',
              'Autenticados crean lead producto',
              'Autenticados leen lead producto',
              'Autenticados actualizan lead producto',
              'lead_producto_lectura_autorizada',
              'lead_producto_creacion_autorizada',
              'lead_producto_actualizacion_autorizada'
          )
    ) THEN
        RAISE EXCEPTION 'Existen politicas adicionales: revisar antes de migrar';
    END IF;
END;
$preflight$;

-- 2. Autorizacion compartida de nuevas operaciones.
-- No se confia en el rol ni el propietario indicado por el cliente HTTP.
-- La identidad sale de auth.uid() y los permisos de las tablas reales.
-- No se consulta cupo ni existencia de sugerencias si falta autorizacion.

CREATE OR REPLACE FUNCTION public.puede_iniciar_operacion_actual(
    p_cliente_id uuid,
    p_producto_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
    SELECT COALESCE(
        p_cliente_id IS NOT NULL
        AND p_producto_id IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.profiles p
            WHERE p.id = (SELECT auth.uid())
              AND p.activo IS TRUE
              AND LOWER(TRIM(p.role)) IN (
                  'admin', 'supervisor', 'vendedor'
              )
        )
        AND public.puede_gestionar_cliente_actual(p_cliente_id)
        AND public.puede_comercializar_producto_actual(p_producto_id),
        false
    );
$function$;

ALTER FUNCTION public.puede_iniciar_operacion_actual(uuid, uuid)
OWNER TO postgres;

REVOKE ALL ON FUNCTION
    public.puede_iniciar_operacion_actual(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION
    public.puede_iniciar_operacion_actual(uuid, uuid)
TO authenticated, service_role;

-- 3. Reemplazar las politicas permisivas antiguas.
-- Mantener la restriccion transversal de usuarios activos.

DROP POLICY IF EXISTS "Administradores eliminan lead producto"
ON public.lead_producto;

DROP POLICY IF EXISTS "Autenticados crean lead producto"
ON public.lead_producto;

DROP POLICY IF EXISTS "Autenticados leen lead producto"
ON public.lead_producto;

DROP POLICY IF EXISTS "Autenticados actualizan lead producto"
ON public.lead_producto;

DROP POLICY IF EXISTS requerir_usuario_activo
ON public.lead_producto;

DROP POLICY IF EXISTS lead_producto_lectura_autorizada
ON public.lead_producto;

DROP POLICY IF EXISTS lead_producto_creacion_autorizada
ON public.lead_producto;

DROP POLICY IF EXISTS lead_producto_actualizacion_autorizada
ON public.lead_producto;

CREATE POLICY requerir_usuario_activo
ON public.lead_producto
AS RESTRICTIVE
FOR ALL
TO authenticated
USING ((SELECT public.usuario_esta_activo()))
WITH CHECK ((SELECT public.usuario_esta_activo()));

CREATE POLICY lead_producto_lectura_autorizada
ON public.lead_producto
FOR SELECT
TO authenticated
USING (
    public.puede_leer_operacion_actual(id)
    OR (
        created_by = (SELECT auth.uid())
        AND EXISTS (
            SELECT 1
            FROM public.profiles p
            WHERE p.id = (SELECT auth.uid())
              AND p.activo IS TRUE
              AND LOWER(TRIM(p.role)) IN (
                  'admin', 'supervisor', 'vendedor'
              )
        )
    )
);

CREATE POLICY lead_producto_creacion_autorizada
ON public.lead_producto
FOR INSERT
TO authenticated
WITH CHECK (
    created_by = (SELECT auth.uid())
    AND updated_by = (SELECT auth.uid())
    AND estado = 'pendiente_datos'
    AND public.puede_iniciar_operacion_actual(cliente_id, producto_id)
);

CREATE POLICY lead_producto_actualizacion_autorizada
ON public.lead_producto
FOR UPDATE
TO authenticated
USING (
    estado = 'pendiente_datos'
    AND public.puede_gestionar_operacion_actual(id)
)
WITH CHECK (
    public.puede_gestionar_operacion_actual(id)
    AND updated_by = (SELECT auth.uid())
);

REVOKE DELETE, TRUNCATE
ON public.lead_producto
FROM PUBLIC, anon, authenticated;

-- 4. Integridad y auditoria.
-- Las validaciones de autorizacion se ejecutan antes de las de datos.
-- Un INSERT sin identidad autenticada no esta autorizado.
-- En UPDATE no puede cambiar la identidad de una operacion, ni reabrirla.

CREATE OR REPLACE FUNCTION public.proteger_integridad_lead_producto()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
BEGIN

    IF TG_OP = 'INSERT' THEN

        IF v_usuario IS NULL
           OR public.puede_iniciar_operacion_actual(
               NEW.cliente_id, NEW.producto_id
           ) IS DISTINCT FROM TRUE
        THEN
            RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
                USING ERRCODE = '42501';
        END IF;

        IF NEW.estado IS DISTINCT FROM 'pendiente_datos' THEN
            RAISE EXCEPTION
                'Una operacion debe iniciarse como pendiente'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.sugerencia_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
            FROM public.clientes_productos_sugeridos s
            WHERE s.id = NEW.sugerencia_id
              AND s.cliente_id = NEW.cliente_id
              AND s.producto_id = NEW.producto_id
        ) THEN
            RAISE EXCEPTION
                'La sugerencia no corresponde al cliente y producto'
                USING ERRCODE = '23514';
        END IF;

        NEW.created_by := v_usuario;
        NEW.updated_by := v_usuario;
        NEW.created_at := now();
        NEW.updated_at := now();

        RETURN NEW;
    END IF;

    -- Las escrituras privilegiadas sin JWT quedan limitadas por
    -- integridad, pero no representan un usuario comercial.
    IF v_usuario IS NOT NULL
       AND public.puede_gestionar_operacion_actual(OLD.id)
           IS DISTINCT FROM TRUE
    THEN
        RAISE EXCEPTION 'No autorizado para modificar esta operacion.'
            USING ERRCODE = '42501';
    END IF;

    IF OLD.estado IS DISTINCT FROM 'pendiente_datos' THEN
        RAISE EXCEPTION
            'No se puede modificar una operacion finalizada'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.cliente_id IS DISTINCT FROM OLD.cliente_id
       OR NEW.producto_id IS DISTINCT FROM OLD.producto_id
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.sugerencia_id IS DISTINCT FROM OLD.sugerencia_id
    THEN
        RAISE EXCEPTION
            'No se pueden modificar los campos de identidad de la operacion'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.estado IS NULL OR NEW.estado NOT IN (
        'pendiente_datos', 'completado', 'cancelado'
    ) THEN
        RAISE EXCEPTION 'Estado de operacion invalido.'
            USING ERRCODE = '23514';
    END IF;

    IF v_usuario IS NOT NULL THEN
        NEW.updated_by := v_usuario;
    END IF;

    NEW.updated_at := now();

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.proteger_integridad_lead_producto()
OWNER TO postgres;

REVOKE ALL ON FUNCTION public.proteger_integridad_lead_producto()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_proteger_integridad_lead_producto
ON public.lead_producto;

CREATE TRIGGER trg_proteger_integridad_lead_producto
BEFORE INSERT OR UPDATE
ON public.lead_producto
FOR EACH ROW
EXECUTE FUNCTION public.proteger_integridad_lead_producto();

-- 5. Cupos comerciales. Solo las nuevas reservas consumen cupo adicional.
-- Un pendiente que pasa a completado mantiene su reserva preexistente.
-- Un pendiente que se cancela libera el cupo.
-- No se modifica ni se reevalua el historial.
-- La cuenta debe incluir TODAS las operaciones del par cliente/producto,
-- aun las que no son visibles al usuario por RLS. Solo tras autorizarlo.

CREATE OR REPLACE FUNCTION public.validar_cupo_lead_producto()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_maximo integer;
    v_completadas bigint;
    v_pendientes bigint;
BEGIN

    -- Defensa independiente, antes de contar o de consultar bloqueos.
    IF auth.uid() IS NULL
       OR public.puede_iniciar_operacion_actual(
           NEW.cliente_id, NEW.producto_id
       ) IS DISTINCT FROM TRUE
    THEN
        RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
            USING ERRCODE = '42501';
    END IF;

    IF NEW.estado IS DISTINCT FROM 'pendiente_datos' THEN
        RAISE EXCEPTION
            'Una operacion debe iniciarse como pendiente'
            USING ERRCODE = '23514';
    END IF;

    -- La lectura posterior al bloqueo necesita una instantanea actual.
    -- No aceptar una transaccion con aislamiento de instantanea fija.
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION
            'El control de cupos requiere READ COMMITTED'
            USING ERRCODE = '0A000';
    END IF;

    -- Serializar nuevas reservas del mismo cliente y producto.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'eaya:cupo:' ||
            NEW.cliente_id::text || ':' ||
            NEW.producto_id::text,
            0::bigint
        )
    );

    -- El maximo no puede cambiar mientras se valida la nueva reserva.
    SELECT p.maximo_por_cliente
    INTO v_maximo
    FROM public.productos p
    WHERE p.id = NEW.producto_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
            USING ERRCODE = '42501';
    END IF;

    -- Revalidar luego de la espera, antes de revelar el resultado del cupo.
    IF public.puede_iniciar_operacion_actual(
        NEW.cliente_id, NEW.producto_id
    ) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
            USING ERRCODE = '42501';
    END IF;

    IF v_maximo IS NULL OR v_maximo < 1 THEN
        RAISE EXCEPTION 'El producto no tiene un maximo comercial valido'
            USING ERRCODE = '23514';
    END IF;

    SELECT
        COUNT(*) FILTER (WHERE lp.estado = 'completado'),
        COUNT(*) FILTER (WHERE lp.estado = 'pendiente_datos')
    INTO v_completadas, v_pendientes
    FROM public.lead_producto lp
    WHERE lp.cliente_id = NEW.cliente_id
      AND lp.producto_id = NEW.producto_id
      AND lp.estado IN ('pendiente_datos', 'completado');

    IF v_completadas + v_pendientes >= v_maximo THEN
        RAISE EXCEPTION
            'El cliente alcanzo el maximo de contrataciones para este producto.'
            USING ERRCODE = '23514';
    END IF;

    -- El indice unico existente sigue siendo la garantia fisica.
    -- El chequeo previo tambien evita esperar a una fila pendiente
    -- mientras se posee el bloqueo transaccional del par.
    IF v_pendientes > 0 THEN
        RAISE EXCEPTION
            'Ya existe una operacion pendiente para este producto.'
            USING ERRCODE = '23505',
                  CONSTRAINT = 'lead_producto_pendiente_unico';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.validar_cupo_lead_producto()
OWNER TO postgres;

REVOKE ALL ON FUNCTION public.validar_cupo_lead_producto()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_validar_cupo_lead_producto
ON public.lead_producto;

CREATE TRIGGER trg_validar_cupo_lead_producto
BEFORE INSERT
ON public.lead_producto
FOR EACH ROW
EXECUTE FUNCTION public.validar_cupo_lead_producto();

-- 6. Proteger la historia comercial de borrados indirectos.
-- No se toca el trigger VU existente ni las FK entrantes de verificaciones.

ALTER TABLE public.lead_producto
DROP CONSTRAINT lead_producto_cliente_id_fkey,
ADD CONSTRAINT lead_producto_cliente_id_fkey
FOREIGN KEY (cliente_id)
REFERENCES public.clientes(id)
ON DELETE RESTRICT;

ALTER TABLE public.lead_producto
DROP CONSTRAINT lead_producto_producto_id_fkey,
ADD CONSTRAINT lead_producto_producto_id_fkey
FOREIGN KEY (producto_id)
REFERENCES public.productos(id)
ON DELETE RESTRICT;

ALTER TABLE public.lead_producto
DROP CONSTRAINT lead_producto_sugerencia_id_fkey,
ADD CONSTRAINT lead_producto_sugerencia_id_fkey
FOREIGN KEY (sugerencia_id)
REFERENCES public.clientes_productos_sugeridos(id)
ON DELETE RESTRICT;

-- 7. Postcondiciones. Si falla alguna, la migracion no puede confirmarse.

DO $postflight$
BEGIN
    IF (
        SELECT COUNT(*)
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'lead_producto'
    ) <> 4 THEN
        RAISE EXCEPTION 'Se esperaban cuatro politicas RLS';
    END IF;

    IF (
        SELECT COUNT(*)
        FROM pg_trigger
        WHERE tgrelid = 'public.lead_producto'::regclass
          AND NOT tgisinternal
          AND tgenabled = 'O'
          AND tgname IN (
              'trg_validar_identidad_lead_producto',
              'trg_proteger_integridad_lead_producto',
              'trg_validar_cupo_lead_producto'
          )
    ) <> 3 THEN
        RAISE EXCEPTION 'Se esperaban los tres triggers activos';
    END IF;

    IF (
        SELECT COUNT(*)
        FROM pg_constraint
        WHERE conrelid = 'public.lead_producto'::regclass
          AND contype = 'f'
          AND confdeltype = 'r'
          AND conname IN (
              'lead_producto_cliente_id_fkey',
              'lead_producto_producto_id_fkey',
              'lead_producto_sugerencia_id_fkey'
          )
    ) <> 3 THEN
        RAISE EXCEPTION 'Se esperaban tres FK con ON DELETE RESTRICT';
    END IF;

    IF has_table_privilege('authenticated', 'public.lead_producto', 'DELETE')
       OR has_table_privilege('authenticated', 'public.lead_producto', 'TRUNCATE')
       OR has_table_privilege('anon', 'public.lead_producto', 'DELETE')
       OR has_table_privilege('anon', 'public.lead_producto', 'TRUNCATE')
    THEN
        RAISE EXCEPTION 'Persisten permisos de eliminacion o truncado';
    END IF;
END;
$postflight$;

-- No ejecutar este archivo con COMMIT hasta finalizar las pruebas integrales.
-- Para QA se utilizara una copia que sustituye COMMIT por pruebas + ROLLBACK.
COMMIT;
