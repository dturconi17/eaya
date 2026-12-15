-- EAYA: respaldo versionado de las funciones base de autorizacion comercial.
-- Fuente: pg_get_functiondef, propietario y ACL de EAYA (produccion).
-- Migracion incremental sobre el esquema EAYA existente.
-- No contiene datos de clientes ni modifica registros.
-- Ejecutar antes de seguridad_operaciones_comerciales.
-- No aplicar en produccion hasta aprobar el plan de despliegue.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- 1. Funciones comunes de estado y rol.

CREATE OR REPLACE FUNCTION public.usuario_es_admin()
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = (SELECT auth.uid())
          AND p.role = 'admin'
          AND p.activo = true
    );
$function$;

CREATE OR REPLACE FUNCTION public.usuario_esta_activo()
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = (SELECT auth.uid())
          AND p.activo IS TRUE
    );
$function$;

-- 2. Alcance sobre clientes.
-- La funcion con usuario explicito se reserva al servicio y propietario.

CREATE OR REPLACE FUNCTION public.usuario_puede_gestionar_cliente(
    p_usuario_id uuid,
    p_cliente_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        INNER JOIN public.clientes c
            ON c.id = p_cliente_id
        WHERE p.id = p_usuario_id
          AND p.activo IS TRUE
          AND (
              LOWER(TRIM(p.role)) IN ('admin', 'gerente')
              OR (
                  LOWER(TRIM(p.role)) = 'vendedor'
                  AND c.created_by = p.id
              )
              OR (
                  LOWER(TRIM(p.role)) = 'supervisor'
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles vendedor
                      WHERE vendedor.id = c.created_by
                        AND vendedor.supervisor_id = p.id
                        AND LOWER(TRIM(vendedor.role)) = 'vendedor'
                  )
              )
          )
    );
$function$;

CREATE OR REPLACE FUNCTION public.puede_gestionar_cliente_actual(
    p_cliente_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT public.usuario_puede_gestionar_cliente(
        auth.uid(),
        p_cliente_id
    );
$function$;

-- 3. Alcance sobre operaciones.
-- Gerente consulta pero no gestiona; supervisor gestiona propias y equipo.

CREATE OR REPLACE FUNCTION public.usuario_puede_gestionar_operacion(
    p_usuario_id uuid,
    p_operacion_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        INNER JOIN public.lead_producto lp
            ON lp.id = p_operacion_id
        WHERE p.id = p_usuario_id
          AND p.activo IS TRUE
          AND (
              LOWER(TRIM(p.role)) = 'admin'
              OR (
                  LOWER(TRIM(p.role)) = 'vendedor'
                  AND lp.created_by = p.id
              )
              OR (
                  LOWER(TRIM(p.role)) = 'supervisor'
                  AND (
                      lp.created_by = p.id
                      OR EXISTS (
                          SELECT 1
                          FROM public.profiles vendedor
                          WHERE vendedor.id = lp.created_by
                            AND vendedor.supervisor_id = p.id
                            AND LOWER(TRIM(vendedor.role)) = 'vendedor'
                      )
                  )
              )
          )
    );
$function$;

CREATE OR REPLACE FUNCTION public.puede_gestionar_operacion_actual(
    p_operacion_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT public.usuario_puede_gestionar_operacion(
        auth.uid(),
        p_operacion_id
    );
$function$;

CREATE OR REPLACE FUNCTION public.puede_leer_operacion_actual(
    p_operacion_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        public.usuario_puede_gestionar_operacion(
            auth.uid(),
            p_operacion_id
        )
        OR EXISTS (
            SELECT 1
            FROM public.profiles p
            INNER JOIN public.lead_producto lp
                ON lp.id = p_operacion_id
            WHERE p.id = auth.uid()
              AND p.activo IS TRUE
              AND LOWER(TRIM(p.role)) = 'gerente'
        );
$function$;

-- 4. Producto habilitado para el PDV y canal del usuario.
-- Las fechas de vigencia se evaluan en hora de Argentina.

CREATE OR REPLACE FUNCTION public.puede_comercializar_producto_actual(
    p_producto_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles u
        INNER JOIN public.puntos_venta pv
            ON pv.id = u.punto_venta_id
        INNER JOIN public.canales c
            ON c.id = pv.canal_id
        INNER JOIN public.producto_puntos_venta ppv
            ON ppv.punto_venta_id = pv.id
            AND ppv.canal_id = c.id
        INNER JOIN public.productos p
            ON p.id = ppv.producto_id
        WHERE u.id = auth.uid()
          AND u.activo IS TRUE
          AND LOWER(TRIM(u.role)) IN (
              'admin',
              'supervisor',
              'vendedor'
          )
          AND pv.activo IS TRUE
          AND c.activo IS TRUE
          AND p.activo IS TRUE
          AND p.id = p_producto_id
          AND p.fecha_inicio <=
              (now() AT TIME ZONE
                  'America/Argentina/Buenos_Aires')::date
          AND (
              p.fecha_fin IS NULL
              OR p.fecha_fin >=
                  (now() AT TIME ZONE
                      'America/Argentina/Buenos_Aires')::date
          )
    );
$function$;

-- 5. Validacion de identidad VU existente.

CREATE OR REPLACE FUNCTION public.validar_identidad_al_completar_lead_producto()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_requiere_validacion BOOLEAN;
BEGIN
    -- Solo controlar operaciones que intentan quedar completadas.
    IF NEW.estado IS DISTINCT FROM 'completado' THEN
        RETURN NEW;
    END IF;

    -- Consultar la configuración real del producto.
    SELECT p.requiere_validacion
    INTO v_requiere_validacion
    FROM public.productos p
    WHERE p.id = NEW.producto_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto asociado a la operación no existe.';
    END IF;

    -- Los productos sin VU conservan su funcionamiento habitual.
    IF v_requiere_validacion IS NOT TRUE THEN
        RETURN NEW;
    END IF;

    -- La verificación debe corresponder a esta operación,
    -- a este cliente y tener estado success.
    IF NOT EXISTS (
        SELECT 1
        FROM public.cliente_verificaciones_identidad v
        WHERE v.lead_producto_id = NEW.id
          AND v.cliente_id = NEW.cliente_id
          AND v.status = 'success'
    ) THEN
        RAISE EXCEPTION
            'No se puede completar la operación: requiere una verificación de identidad VU exitosa asociada a esta venta.'
            USING ERRCODE = 'P0001';
    END IF;

    RETURN NEW;
END;
$function$;

-- 6. Propietarios y permisos exactos observados en produccion.
-- Se eliminan primero permisos por defecto de PUBLIC y roles Supabase,
-- y se restauran solo los permisos observados en el relevamiento.
-- No se agrega permiso a anon ni authenticated en las funciones con
-- usuario explicito. El EXECUTE PUBLIC de la funcion trigger de VU
-- se conserva tal como estaba (no es una RPC normal).

ALTER FUNCTION public.usuario_es_admin() OWNER TO postgres;
ALTER FUNCTION public.usuario_esta_activo() OWNER TO postgres;
ALTER FUNCTION public.usuario_puede_gestionar_cliente(uuid, uuid) OWNER TO postgres;
ALTER FUNCTION public.puede_gestionar_cliente_actual(uuid) OWNER TO postgres;
ALTER FUNCTION public.usuario_puede_gestionar_operacion(uuid, uuid) OWNER TO postgres;
ALTER FUNCTION public.puede_gestionar_operacion_actual(uuid) OWNER TO postgres;
ALTER FUNCTION public.puede_leer_operacion_actual(uuid) OWNER TO postgres;
ALTER FUNCTION public.puede_comercializar_producto_actual(uuid) OWNER TO postgres;
ALTER FUNCTION public.validar_identidad_al_completar_lead_producto() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.usuario_es_admin()
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.usuario_es_admin()
TO postgres, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.usuario_esta_activo()
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.usuario_esta_activo()
TO postgres, authenticated, service_role;

REVOKE ALL ON FUNCTION public.usuario_puede_gestionar_cliente(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.usuario_puede_gestionar_cliente(uuid, uuid)
TO postgres, service_role;

REVOKE ALL ON FUNCTION public.puede_gestionar_cliente_actual(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.puede_gestionar_cliente_actual(uuid)
TO postgres, authenticated, service_role;

REVOKE ALL ON FUNCTION public.usuario_puede_gestionar_operacion(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.usuario_puede_gestionar_operacion(uuid, uuid)
TO postgres, service_role;

REVOKE ALL ON FUNCTION public.puede_gestionar_operacion_actual(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.puede_gestionar_operacion_actual(uuid)
TO postgres, authenticated, service_role;

REVOKE ALL ON FUNCTION public.puede_leer_operacion_actual(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.puede_leer_operacion_actual(uuid)
TO postgres, authenticated, service_role;

REVOKE ALL ON FUNCTION public.puede_comercializar_producto_actual(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.puede_comercializar_producto_actual(uuid)
TO postgres, authenticated, service_role;

REVOKE ALL ON FUNCTION public.validar_identidad_al_completar_lead_producto()
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.validar_identidad_al_completar_lead_producto()
TO PUBLIC, postgres, anon, authenticated, service_role;

-- 7. Reproducir el trigger original observado en EAYA.
DROP TRIGGER IF EXISTS trg_validar_identidad_lead_producto
ON public.lead_producto;

CREATE TRIGGER trg_validar_identidad_lead_producto
BEFORE INSERT OR UPDATE OF estado, producto_id, cliente_id
ON public.lead_producto
FOR EACH ROW
EXECUTE FUNCTION public.validar_identidad_al_completar_lead_producto();

-- 8. Comprobar permisos efectivos de las funciones sensibles.
DO $postflight$
BEGIN
    IF has_function_privilege(
        'authenticated',
        'public.usuario_puede_gestionar_cliente(uuid, uuid)',
        'EXECUTE'
    ) OR has_function_privilege(
        'authenticated',
        'public.usuario_puede_gestionar_operacion(uuid, uuid)',
        'EXECUTE'
    ) OR has_function_privilege(
        'anon',
        'public.usuario_puede_gestionar_cliente(uuid, uuid)',
        'EXECUTE'
    ) OR has_function_privilege(
        'anon',
        'public.usuario_puede_gestionar_operacion(uuid, uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'Persisten permisos indebidos en funciones de usuario explicito';
    END IF;

    IF NOT has_function_privilege(
        'service_role',
        'public.usuario_puede_gestionar_cliente(uuid, uuid)',
        'EXECUTE'
    ) OR NOT has_function_privilege(
        'service_role',
        'public.usuario_puede_gestionar_operacion(uuid, uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'Faltan permisos requeridos por las APIs de servidor';
    END IF;
END;
$postflight$;

COMMIT;
