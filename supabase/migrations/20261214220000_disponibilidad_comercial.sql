-- EAYA: disponibilidad comercial para el onboarding.
-- Depende de 20261214185900 y 20261214190000.
-- Solo instala una RPC de lectura. No modifica operaciones ni otras tablas.
-- No aplicar en produccion hasta aprobar el QA y el despliegue del frontend.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

CREATE OR REPLACE FUNCTION public.consultar_disponibilidad_comercial(
    p_cliente_id uuid
)
RETURNS TABLE (
    producto_id uuid,
    producto_activo boolean,
    producto_vigente boolean,
    requiere_validacion boolean,
    maximo_por_cliente integer,
    contrataciones_completadas bigint,
    reservas_pendientes bigint,
    cupos_disponibles bigint,
    operacion_pendiente_id uuid,
    puede_iniciar boolean,
    puede_continuar boolean,
    motivo text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
    v_rol text;
    v_en_alcance boolean;
    v_hoy date := (now() AT TIME ZONE 'America/Argentina/Buenos_Aires')::date;
BEGIN
    IF v_usuario IS NULL THEN
        RAISE EXCEPTION 'No autorizado para consultar disponibilidad comercial.'
            USING ERRCODE = '42501';
    END IF;

    SELECT lower(trim(p.role))
    INTO v_rol
    FROM public.profiles p
    WHERE p.id = v_usuario AND p.activo IS TRUE;

    IF v_rol IS NULL OR v_rol NOT IN ('admin','gerente','supervisor','vendedor') THEN
        RAISE EXCEPTION 'No autorizado para consultar disponibilidad comercial.'
            USING ERRCODE = '42501';
    END IF;

    v_en_alcance := COALESCE(
        public.puede_gestionar_cliente_actual(p_cliente_id), false
    );

    -- Una reserva propia/equipo puede seguir gestionandose aunque luego
    -- cambie el responsable del cliente. Fuera del alcance de cliente
    -- NO se exponen conteos ni catalogo, solo la reserva gestionable.
    IF NOT v_en_alcance AND NOT EXISTS (
        SELECT 1
        FROM public.lead_producto lp
        WHERE lp.cliente_id = p_cliente_id
          AND lp.estado = 'pendiente_datos'
          AND public.puede_gestionar_operacion_actual(lp.id) IS TRUE
    ) THEN
        RAISE EXCEPTION 'No autorizado para consultar disponibilidad comercial.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH catalogo AS MATERIALIZED (
        SELECT
            p.id AS pid,
            p.activo AS activo,
            (p.fecha_inicio <= v_hoy
             AND (p.fecha_fin IS NULL OR p.fecha_fin >= v_hoy)) AS vigente,
            p.requiere_validacion AS requiere_vu,
            p.maximo_por_cliente AS maximo,
            CASE
                WHEN v_en_alcance AND v_rol <> 'gerente' THEN
                    COALESCE(public.puede_iniciar_operacion_actual(
                        p_cliente_id, p.id
                    ), false)
                ELSE false
            END AS habilitado
        FROM public.productos p
    ),
    historial AS MATERIALIZED (
        SELECT
            lp.producto_id AS pid,
            COUNT(*) FILTER (WHERE lp.estado = 'completado') AS completadas,
            COUNT(*) FILTER (WHERE lp.estado = 'pendiente_datos') AS pendientes,
            bool_or(public.puede_leer_operacion_actual(lp.id)) AS visible,
            -- El indice unico de la migracion anterior garantiza
            -- que existe a lo sumo un pendiente por cliente/producto.
            (max(lp.id::text) FILTER (
                WHERE lp.estado = 'pendiente_datos'
                  AND public.puede_gestionar_operacion_actual(lp.id)
            ))::uuid AS reserva_gestionable
        FROM public.lead_producto lp
        WHERE lp.cliente_id = p_cliente_id
        GROUP BY lp.producto_id
    ),
    filas AS (
        SELECT
            c.*,
            COALESCE(h.completadas, 0::bigint) AS n_completadas,
            COALESCE(h.pendientes, 0::bigint) AS n_pendientes,
            h.reserva_gestionable AS reserva
        FROM catalogo c
        LEFT JOIN historial h ON h.pid = c.pid
        WHERE (
            v_en_alcance AND (c.habilitado OR COALESCE(h.visible, false))
        ) OR h.reserva_gestionable IS NOT NULL
    )
    SELECT
        f.pid,
        f.activo,
        f.vigente,
        f.requiere_vu,
        f.maximo,
        CASE WHEN v_en_alcance THEN f.n_completadas ELSE NULL::bigint END,
        CASE WHEN v_en_alcance THEN f.n_pendientes ELSE NULL::bigint END,
        CASE WHEN v_en_alcance THEN
            greatest(0::bigint, f.maximo::bigint - f.n_completadas - f.n_pendientes)
            ELSE NULL::bigint
        END,
        f.reserva,
        (
            v_en_alcance AND f.habilitado
            AND f.n_pendientes = 0
            AND f.maximo > 0
            AND f.n_completadas < f.maximo
        ),
        (f.reserva IS NOT NULL),
        CASE
            WHEN f.reserva IS NOT NULL THEN 'continuar_alta'
            WHEN v_rol = 'gerente' THEN 'solo_lectura'
            WHEN NOT f.habilitado THEN 'producto_no_habilitado'
            WHEN f.n_pendientes > 0 THEN 'reserva_no_gestionable'
            WHEN f.n_completadas >= f.maximo THEN 'maximo_alcanzado'
            ELSE 'disponible'
        END::text
    FROM filas f
    ORDER BY f.pid;
END;
$function$;

ALTER FUNCTION public.consultar_disponibilidad_comercial(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.consultar_disponibilidad_comercial(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consultar_disponibilidad_comercial(uuid)
    TO authenticated;

DO $postflight$
BEGIN
    IF to_regprocedure('public.puede_iniciar_operacion_actual(uuid,uuid)') IS NULL
       OR to_regprocedure('public.puede_gestionar_operacion_actual(uuid)') IS NULL
       OR to_regprocedure('public.puede_leer_operacion_actual(uuid)') IS NULL
       OR to_regprocedure('public.puede_gestionar_cliente_actual(uuid)') IS NULL
    THEN
        RAISE EXCEPTION 'Faltan migraciones anteriores de autorizacion comercial';
    END IF;

    IF has_function_privilege('anon','public.consultar_disponibilidad_comercial(uuid)','EXECUTE')
       OR has_function_privilege('service_role','public.consultar_disponibilidad_comercial(uuid)','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.consultar_disponibilidad_comercial(uuid)','EXECUTE')
    THEN
        RAISE EXCEPTION 'Permisos incorrectos de la RPC comercial';
    END IF;
END;
$postflight$;

COMMIT;
