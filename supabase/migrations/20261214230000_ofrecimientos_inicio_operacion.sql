-- EAYA: registro de ofrecimiento e inicio transaccional de operaciones.
-- Requiere las tres migraciones comerciales anteriores.
-- No aplicar en produccion hasta completar RPC de finalizacion, proteccion
-- de escrituras directas, adaptacion del frontend y QA integral.
-- No cambia datos existentes al instalarse.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- Funcion interna: conserva el historial de operaciones completadas
-- como fuente de verdad del unico ofrecimiento vigente por cliente/producto.
-- No se concede EXECUTE a ningun rol de la API.
CREATE OR REPLACE FUNCTION public._eaya_guardar_gestion_ofrecimiento(
    p_cliente_id uuid,
    p_producto_id uuid,
    p_resultado text,
    p_sugerencia_id uuid,
    p_observacion text
)
RETURNS text
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
    v_vendido boolean;
    v_sugerencia_vendida boolean;
    v_resultado text;
    v_observacion text := nullif(btrim(p_observacion), '');
BEGIN
    IF v_usuario IS NULL
       OR public.puede_iniciar_operacion_actual(p_cliente_id,p_producto_id)
           IS DISTINCT FROM TRUE
    THEN
        RAISE EXCEPTION 'No autorizado para gestionar este ofrecimiento.'
            USING ERRCODE = '42501';
    END IF;
    IF p_resultado IS NULL OR p_resultado NOT IN ('interesado','no_interesado') THEN
        RAISE EXCEPTION 'Resultado de ofrecimiento invalido.'
            USING ERRCODE = '22023';
    END IF;
    IF COALESCE(length(v_observacion),0) > 2000 THEN
        RAISE EXCEPTION 'La observacion no puede superar los 2000 caracteres.'
            USING ERRCODE = '22023';
    END IF;

    IF p_sugerencia_id IS NOT NULL THEN
        -- Validar y bloquear antes de actualizar la sugerencia.
        PERFORM 1 FROM public.clientes_productos_sugeridos s
        WHERE s.id = p_sugerencia_id
          AND s.cliente_id = p_cliente_id
          AND s.producto_id = p_producto_id
        FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'La sugerencia no corresponde al cliente y producto.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.lead_producto lp
        WHERE lp.cliente_id = p_cliente_id AND lp.producto_id = p_producto_id
          AND lp.estado = 'completado'
    ) INTO v_vendido;

    -- Nunca pasar una venta real anterior a interesado/no_interesado.
    -- El evento registra el resultado de la nueva gestion.
    INSERT INTO public.ofrecimientos_productos AS o (
        cliente_id, producto_id, sugerencia_id, resultado, observacion,
        vigente, created_by, updated_by, updated_at
    ) VALUES (
        p_cliente_id, p_producto_id,
        CASE WHEN v_vendido THEN NULL ELSE p_sugerencia_id END,
        CASE WHEN v_vendido THEN 'venta' ELSE p_resultado END,
        CASE WHEN v_vendido THEN NULL ELSE v_observacion END,
        true, v_usuario, v_usuario, now()
    )
    ON CONFLICT (cliente_id, producto_id) DO UPDATE SET
        resultado = EXCLUDED.resultado,
        sugerencia_id = CASE WHEN v_vendido THEN o.sugerencia_id
                             ELSE EXCLUDED.sugerencia_id END,
        observacion = CASE WHEN v_vendido THEN o.observacion
                           ELSE EXCLUDED.observacion END,
        vigente = true,
        updated_by = v_usuario,
        updated_at = now()
    RETURNING o.resultado INTO v_resultado;

    IF p_sugerencia_id IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.lead_producto lp
            WHERE lp.cliente_id = p_cliente_id AND lp.producto_id = p_producto_id
              AND lp.sugerencia_id = p_sugerencia_id AND lp.estado = 'completado'
        ) INTO v_sugerencia_vendida;

        IF NOT v_sugerencia_vendida THEN
            UPDATE public.clientes_productos_sugeridos s SET
                estado = p_resultado,
                estado_gestion = CASE WHEN p_resultado = 'interesado'
                    THEN 'ofrecido_interesado' ELSE 'ofrecido_sin_interes' END,
                observacion_gestion = v_observacion,
                gestionado_por = v_usuario,
                gestionado_at = now(),
                updated_at = now()
            WHERE s.id = p_sugerencia_id
              AND s.cliente_id = p_cliente_id
              AND s.producto_id = p_producto_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'No se pudo actualizar la sugerencia.'
                    USING ERRCODE = '23514';
            END IF;
        END IF;
    END IF;
    RETURN v_resultado;
END;
$function$;

ALTER FUNCTION public._eaya_guardar_gestion_ofrecimiento(uuid,uuid,text,uuid,text)
OWNER TO postgres;
REVOKE ALL ON FUNCTION public._eaya_guardar_gestion_ofrecimiento(uuid,uuid,text,uuid,text)
FROM PUBLIC, anon, authenticated, service_role;

-- 1. Registrar interes/rechazo. No reserva cupo ni confirma venta.
CREATE OR REPLACE FUNCTION public.registrar_resultado_ofrecimiento(
    p_cliente_id uuid,
    p_producto_id uuid,
    p_resultado text,
    p_sugerencia_id uuid DEFAULT NULL,
    p_observacion text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
    v_nombre text;
    v_resultado text;
    v_observacion text := nullif(btrim(p_observacion), '');
    v_evento uuid;
BEGIN
    IF v_usuario IS NULL
       OR public.puede_iniciar_operacion_actual(p_cliente_id,p_producto_id)
           IS DISTINCT FROM TRUE
    THEN
        RAISE EXCEPTION 'No autorizado para gestionar este ofrecimiento.'
            USING ERRCODE = '42501';
    END IF;
    IF p_resultado IS NULL OR p_resultado NOT IN ('interesado','no_interesado') THEN
        RAISE EXCEPTION 'Resultado de ofrecimiento invalido.'
            USING ERRCODE = '22023';
    END IF;
    IF COALESCE(length(v_observacion),0)>2000 THEN
        RAISE EXCEPTION 'La observacion no puede superar los 2000 caracteres.'
            USING ERRCODE = '22023';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'La gestion comercial requiere READ COMMITTED'
            USING ERRCODE = '0A000';
    END IF;

    -- Mismo bloqueo que el trigger de cupos y el inicio comercial.
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
        'eaya:cupo:' || p_cliente_id::text || ':' || p_producto_id::text,0::bigint
    ));
    SELECT p.nombre INTO v_nombre FROM public.productos p
    WHERE p.id = p_producto_id FOR SHARE;
    IF NOT FOUND OR public.puede_iniciar_operacion_actual(
        p_cliente_id,p_producto_id
    ) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para gestionar este ofrecimiento.'
            USING ERRCODE = '42501';
    END IF;
    -- El rechazo/interes no se interpreta como cancelacion implicita.
    IF EXISTS (
        SELECT 1 FROM public.lead_producto lp
        WHERE lp.cliente_id=p_cliente_id AND lp.producto_id=p_producto_id
          AND lp.estado='pendiente_datos'
    ) THEN
        RAISE EXCEPTION 'Ya existe una operacion pendiente. Continuar el alta autorizada.'
            USING ERRCODE = '23514';
    END IF;

    v_resultado := public._eaya_guardar_gestion_ofrecimiento(
        p_cliente_id,p_producto_id,p_resultado,p_sugerencia_id,v_observacion
    );

    INSERT INTO public.cliente_eventos (
        cliente_id,tipo_evento,titulo,descripcion,producto_id,usuario_id,datos
    ) VALUES (
        p_cliente_id,
        CASE WHEN p_resultado='interesado' THEN 'producto_interesado'
             ELSE 'producto_rechazado' END,
        CASE WHEN p_resultado='interesado' THEN 'Interes registrado: '
             ELSE 'Producto rechazado: ' END || v_nombre,
        COALESCE(v_observacion,CASE WHEN p_resultado='interesado'
            THEN 'El cliente manifesto interes en el producto.'
            ELSE 'El cliente indico que no esta interesado.' END),
        p_producto_id,v_usuario,
        jsonb_build_object(
            'resultado',p_resultado,
            'origen',CASE WHEN p_sugerencia_id IS NULL THEN 'catalogo' ELSE 'trigger' END,
            'sugerencia_id',p_sugerencia_id
        )
    ) RETURNING id INTO v_evento;

    RETURN jsonb_build_object(
        'ok',true,'resultado_registrado',p_resultado,
        'resultado_vigente',v_resultado,'evento_id',v_evento
    );
END;
$function$;

-- 2. Iniciar venta: la reserva, ofrecimiento, sugerencia y evento
-- se confirman en la misma transaccion. VU se invoca despues, fuera de SQL.
CREATE OR REPLACE FUNCTION public.iniciar_operacion_comercial(
    p_cliente_id uuid,
    p_producto_id uuid,
    p_sugerencia_id uuid DEFAULT NULL,
    p_observacion text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
    v_rol text;
    v_operacion uuid;
    v_sugerencia uuid;
    v_requiere_vu boolean;
    v_nombre text;
    v_observacion text := nullif(btrim(p_observacion), '');
    v_resultado text;
BEGIN
    SELECT lower(trim(p.role)) INTO v_rol
    FROM public.profiles p
    WHERE p.id=v_usuario AND p.activo IS TRUE;
    IF v_usuario IS NULL OR v_rol IS NULL
       OR v_rol NOT IN ('admin','supervisor','vendedor')
       OR p_cliente_id IS NULL OR p_producto_id IS NULL THEN
        RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
            USING ERRCODE = '42501';
    END IF;
    -- Autorizar antes del bloqueo para no revelar reservas arbitrarias.
    IF public.puede_iniciar_operacion_actual(p_cliente_id,p_producto_id)
           IS DISTINCT FROM TRUE AND NOT EXISTS (
        SELECT 1 FROM public.lead_producto lp
        WHERE lp.cliente_id=p_cliente_id AND lp.producto_id=p_producto_id
          AND lp.estado='pendiente_datos'
          AND public.puede_gestionar_operacion_actual(lp.id) IS TRUE
    ) THEN
        RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
            USING ERRCODE = '42501';
    END IF;
    IF COALESCE(length(v_observacion),0)>2000 THEN
        RAISE EXCEPTION 'La observacion no puede superar los 2000 caracteres.'
            USING ERRCODE = '22023';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'La gestion comercial requiere READ COMMITTED'
            USING ERRCODE = '0A000';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
        'eaya:cupo:' || p_cliente_id::text || ':' || p_producto_id::text,0::bigint
    ));

    -- Una solicitud repetida mientras existe la reserva la recupera.
    -- No modifica su sugerencia ni crea eventos duplicados. La reserva
    -- puede continuar incluso si cambio la vigencia/PDV/cliente.
    SELECT lp.id,lp.sugerencia_id
    INTO v_operacion,v_sugerencia
    FROM public.lead_producto lp
    WHERE lp.cliente_id=p_cliente_id AND lp.producto_id=p_producto_id
      AND lp.estado='pendiente_datos'
    FOR UPDATE;

    IF FOUND THEN
        IF public.puede_gestionar_operacion_actual(v_operacion)
               IS DISTINCT FROM TRUE THEN
            RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
                USING ERRCODE = '42501';
        END IF;
        SELECT p.requiere_validacion INTO STRICT v_requiere_vu
        FROM public.productos p WHERE p.id=p_producto_id;
        RETURN jsonb_build_object(
            'ok',true,'operacion_id',v_operacion,'creada',false,
            'requiere_validacion',v_requiere_vu,'sugerencia_id',v_sugerencia
        );
    END IF;

    SELECT p.nombre,p.requiere_validacion INTO v_nombre,v_requiere_vu
    FROM public.productos p WHERE p.id=p_producto_id FOR SHARE;
    IF NOT FOUND OR public.puede_iniciar_operacion_actual(
        p_cliente_id,p_producto_id
    ) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para iniciar esta operacion.'
            USING ERRCODE = '42501';
    END IF;

    -- Los triggers probados vuelven a validar permisos, cupo y sugerencia.
    -- Si cualquier escritura posterior falla, la reserva tambien se revierte.
    INSERT INTO public.lead_producto (
        cliente_id,producto_id,sugerencia_id,estado,datos_alta,
        created_by,updated_by
    ) VALUES (
        p_cliente_id,p_producto_id,p_sugerencia_id,'pendiente_datos','{}'::jsonb,
        v_usuario,v_usuario
    ) RETURNING id INTO v_operacion;

    v_resultado := public._eaya_guardar_gestion_ofrecimiento(
        p_cliente_id,p_producto_id,'interesado',p_sugerencia_id,v_observacion
    );

    INSERT INTO public.cliente_eventos (
        cliente_id,tipo_evento,titulo,descripcion,producto_id,
        lead_producto_id,usuario_id,datos
    ) VALUES (
        p_cliente_id,'venta_iniciada','Venta iniciada: ' || v_nombre,
        COALESCE(v_observacion,'Se inicio el alta del producto.'),
        p_producto_id,v_operacion,v_usuario,
        jsonb_build_object(
            'resultado','interesado','estado','pendiente_datos',
            'origen',CASE WHEN p_sugerencia_id IS NULL THEN 'catalogo' ELSE 'trigger' END,
            'sugerencia_id',p_sugerencia_id
        )
    );

    -- No reabrir un onboarding previamente completado.
    UPDATE public.clientes c
    SET onboarding_etapa='alta_producto',updated_at=now()
    WHERE c.id=p_cliente_id AND c.onboarding_completado IS FALSE;

    RETURN jsonb_build_object(
        'ok',true,'operacion_id',v_operacion,'creada',true,
        'requiere_validacion',v_requiere_vu,'sugerencia_id',p_sugerencia_id,
        'resultado_vigente',v_resultado
    );
END;
$function$;

ALTER FUNCTION public.registrar_resultado_ofrecimiento(uuid,uuid,text,uuid,text) OWNER TO postgres;
ALTER FUNCTION public.iniciar_operacion_comercial(uuid,uuid,uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.registrar_resultado_ofrecimiento(uuid,uuid,text,uuid,text)
FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.iniciar_operacion_comercial(uuid,uuid,uuid,text)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.registrar_resultado_ofrecimiento(uuid,uuid,text,uuid,text)
TO authenticated;
GRANT EXECUTE ON FUNCTION public.iniciar_operacion_comercial(uuid,uuid,uuid,text)
TO authenticated;

DO $postflight$
DECLARE
    f text;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'public.registrar_resultado_ofrecimiento(uuid,uuid,text,uuid,text)',
        'public.iniciar_operacion_comercial(uuid,uuid,uuid,text)'
    ] LOOP
        IF has_function_privilege('anon',f,'EXECUTE')
           OR has_function_privilege('service_role',f,'EXECUTE')
           OR NOT has_function_privilege('authenticated',f,'EXECUTE') THEN
            RAISE EXCEPTION 'Permisos incorrectos: %',f;
        END IF;
    END LOOP;
    FOREACH f IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
        IF has_function_privilege(f,'public._eaya_guardar_gestion_ofrecimiento(uuid,uuid,text,uuid,text)','EXECUTE') THEN
            RAISE EXCEPTION 'Funcion privada expuesta a %',f;
        END IF;
    END LOOP;
    IF to_regprocedure('public.consultar_disponibilidad_comercial(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Falta migracion previa de disponibilidad comercial';
    END IF;
END;
$postflight$;
COMMIT;
