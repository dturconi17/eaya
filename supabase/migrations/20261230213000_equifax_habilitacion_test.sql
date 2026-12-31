-- =====================================================
-- EAYA - Equifax
-- EQ-05 - Habilitacion de persistencia TEST
-- LIVE y contrataciones reales permanecen bloqueados.
-- =====================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.equifax_reservar_consulta(p_usuario_id uuid, p_lead_producto_id uuid, p_ambiente text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_operacion record;
    v_producto record;
    v_verificacion record;
    v_intento_id uuid;
BEGIN

    -- 1. Validar ambiente.
    -- Permitir Sandbox y TEST. LIVE permanece bloqueado.

    IF p_ambiente IS NULL OR p_ambiente NOT IN ('sandbox', 'test') THEN
        RAISE EXCEPTION 'Ambiente Equifax no habilitado';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_usuario_id AND activo IS TRUE AND lower(btrim(role::text)) IN ('admin', 'supervisor', 'vendedor')) THEN
        RAISE EXCEPTION 'Usuario comercial no autorizado' USING ERRCODE = '42501';
    END IF;

    -- 2. Obtener y bloquear la operación comercial.

    SELECT
        lp.id,
        lp.cliente_id,
        lp.producto_id,
        lp.estado
    INTO v_operacion
    FROM public.lead_producto lp
    WHERE lp.id = p_lead_producto_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Operación no encontrada';
    END IF;

    -- 3. Validar permisos sobre el cliente.

    IF public.usuario_puede_gestionar_cliente(
        p_usuario_id,
        v_operacion.cliente_id
    ) IS NOT TRUE THEN
        RAISE EXCEPTION 'Sin permisos sobre el cliente'
            USING ERRCODE = '42501';
    END IF;

    IF public.usuario_puede_gestionar_operacion(p_usuario_id, p_lead_producto_id) IS NOT TRUE THEN
        RAISE EXCEPTION 'Sin permisos sobre la operacion' USING ERRCODE = '42501';
    END IF;

    -- 4. Validar estado de la operación.

    IF v_operacion.estado IS DISTINCT FROM 'pendiente_datos' THEN
        RAISE EXCEPTION 'Operación no habilitada para consultar Equifax';
    END IF;

    -- 5. Validar configuración del producto.

    SELECT
        p.id,
        p.requiere_validacion_crediticia
    INTO v_producto
    FROM public.productos p
    WHERE p.id = v_operacion.producto_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Producto no encontrado';
    END IF;

    IF v_producto.requiere_validacion_crediticia IS NOT TRUE THEN
        RAISE EXCEPTION 'El producto no requiere validación crediticia';
    END IF;

    -- 6. Crear la verificación si todavía no existe.

    INSERT INTO public.cliente_verificaciones_crediticias (
        lead_producto_id,
        cliente_id,
        producto_id,
        ambiente,
        estado,
        created_by
    )
    VALUES (
        v_operacion.id,
        v_operacion.cliente_id,
        v_operacion.producto_id,
        p_ambiente,
        'pendiente',
        p_usuario_id
    )
    ON CONFLICT (lead_producto_id, ambiente)
    DO NOTHING;

    -- 7. Obtener y bloquear la verificación.

    SELECT *
    INTO v_verificacion
    FROM public.cliente_verificaciones_crediticias
    WHERE lead_producto_id = v_operacion.id
      AND ambiente = p_ambiente
    FOR UPDATE;

    -- 8. Validar consistencia de cliente y producto.

    IF v_verificacion.cliente_id IS DISTINCT FROM v_operacion.cliente_id
       OR v_verificacion.producto_id IS DISTINCT FROM v_operacion.producto_id
    THEN
        RAISE EXCEPTION 'La operación no coincide con la verificación registrada';
    END IF;

    -- 9. Si ya fue completada, no consultar nuevamente.

    IF v_verificacion.estado = 'completado' THEN

        RETURN jsonb_build_object(
            'resultado', 'existente',
            'verificacion_id', v_verificacion.id,
            'estado', v_verificacion.estado,
            'ambiente', p_ambiente
        );

    END IF;

    -- 10. Impedir consultas simultáneas o inciertas.

    IF v_verificacion.estado IN (
        'consultando',
        'requiere_revision'
    )
    OR EXISTS (
        SELECT 1
        FROM public.equifax_solicitudes_consulta s
        WHERE s.verificacion_crediticia_id = v_verificacion.id
          AND s.estado IN (
              'consultando',
              'requiere_revision',
              'completado'
          )
    )
    THEN

        RETURN jsonb_build_object(
            'resultado', 'bloqueado',
            'verificacion_id', v_verificacion.id,
            'estado', v_verificacion.estado,
            'ambiente', p_ambiente
        );

    END IF;

    -- 11. Registrar un nuevo intento.

    INSERT INTO public.equifax_solicitudes_consulta (
        verificacion_crediticia_id,
        estado,
        created_by
    )
    VALUES (
        v_verificacion.id,
        'consultando',
        p_usuario_id
    )
    RETURNING id INTO v_intento_id;

    -- 12. Actualizar estado general.

    UPDATE public.cliente_verificaciones_crediticias
    SET
        estado = 'consultando',
        updated_at = now()
    WHERE id = v_verificacion.id;

    -- 13. Devolver la reserva al backend.

    RETURN jsonb_build_object(
        'resultado', 'reservado',
        'verificacion_id', v_verificacion.id,
        'intento_id', v_intento_id,
        'lead_producto_id', v_operacion.id,
        'cliente_id', v_operacion.cliente_id,
        'producto_id', v_operacion.producto_id,
        'estado', 'consultando',
        'ambiente', p_ambiente
    );

END;
$function$
;

CREATE OR REPLACE FUNCTION public.equifax_finalizar_consulta(p_intento_id uuid, p_estado text, p_transaction_id text DEFAULT NULL::text, p_original_transaction_id text DEFAULT NULL::text, p_http_status integer DEFAULT NULL::integer, p_duracion_ms integer DEFAULT NULL::integer, p_codigo_error text DEFAULT NULL::text, p_decision_crediticia text DEFAULT NULL::text, p_score_crediticio numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_verificacion_id uuid;
    v_verificacion record;
    v_intento record;
    v_fecha timestamptz := now();
BEGIN

    -- 1. Validar estado final.

    IF p_estado IS NULL
       OR p_estado NOT IN (
           'completado',
           'error',
           'requiere_revision'
       )
    THEN
        RAISE EXCEPTION 'Estado final Equifax inválido';
    END IF;

    IF p_estado = 'completado' THEN
        IF NULLIF(btrim(p_decision_crediticia), '') IS NULL
           OR length(p_decision_crediticia) > 200
           OR p_score_crediticio IS NULL
           OR p_score_crediticio::text IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Resultado crediticio Equifax incompleto o invalido';
        END IF;
    ELSIF p_decision_crediticia IS NOT NULL OR p_score_crediticio IS NOT NULL THEN
        RAISE EXCEPTION 'Resultado crediticio no permitido para este estado';
    END IF;

    -- 2. Validar datos técnicos.

    IF p_http_status IS NOT NULL
       AND p_http_status NOT BETWEEN 100 AND 599
    THEN
        RAISE EXCEPTION 'Código HTTP inválido';
    END IF;

    IF p_duracion_ms IS NOT NULL
       AND p_duracion_ms < 0
    THEN
        RAISE EXCEPTION 'Duración inválida';
    END IF;

    -- 3. Validar consultas completadas.

    IF p_estado = 'completado' THEN

        IF NULLIF(btrim(p_transaction_id), '') IS NULL
           OR p_http_status IS NULL
           OR p_http_status NOT BETWEEN 200 AND 299
           OR p_codigo_error IS NOT NULL
        THEN
            RAISE EXCEPTION
                'Datos insuficientes para completar la consulta';
        END IF;

    ELSE

        IF NULLIF(btrim(p_codigo_error), '') IS NULL THEN
            RAISE EXCEPTION
                'Debe informar un código de error';
        END IF;

    END IF;

    -- 4. Identificar la verificación asociada.

    SELECT s.verificacion_crediticia_id
    INTO v_verificacion_id
    FROM public.equifax_solicitudes_consulta s
    WHERE s.id = p_intento_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Intento Equifax no encontrado';
    END IF;

    -- 5. Bloquear primero la verificación.
    -- Mantener el mismo orden de bloqueo
    -- utilizado en la reserva.

    SELECT *
    INTO v_verificacion
    FROM public.cliente_verificaciones_crediticias
    WHERE id = v_verificacion_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Verificación crediticia no encontrada';
    END IF;

    -- 6. Bloquear el intento.

    SELECT *
    INTO v_intento
    FROM public.equifax_solicitudes_consulta
    WHERE id = p_intento_id
      AND verificacion_crediticia_id = v_verificacion_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Intento Equifax no encontrado';
    END IF;

    -- 7. Permitir Sandbox y TEST. LIVE permanece bloqueado.

    IF v_verificacion.ambiente IS NULL OR v_verificacion.ambiente NOT IN ('sandbox', 'test') THEN
        RAISE EXCEPTION 'Ambiente Equifax no habilitado';
    END IF;

    -- 8. Evitar modificar intentos finalizados.

    IF v_intento.estado IS DISTINCT FROM 'consultando' THEN

        RETURN jsonb_build_object(
            'resultado', 'ya_finalizado',
            'intento_id', v_intento.id,
            'verificacion_id', v_verificacion.id,
            'estado', v_intento.estado
        );

    END IF;

    -- 9. Validar consistencia del estado general.

    IF v_verificacion.estado IS DISTINCT FROM 'consultando' THEN
        RAISE EXCEPTION
            'Estado inconsistente de la verificación';
    END IF;

    -- 10. Un error reintentable solo puede representar
    -- un fallo confirmado antes de ejecutar la consulta.

    IF p_estado = 'error'
       AND (
           p_transaction_id IS NOT NULL
           OR p_original_transaction_id IS NOT NULL
           OR p_codigo_error NOT IN (
               'CONFIG_ERROR',
               'OAUTH_ERROR',
               'REQUEST_NOT_SENT'
           )
       )
    THEN
        RAISE EXCEPTION
            'El resultado debe quedar pendiente de revisión';
    END IF;

    -- 11. Actualizar el intento individual.

    UPDATE public.equifax_solicitudes_consulta
    SET
        estado = p_estado,
        transaction_id = p_transaction_id,
        original_transaction_id = p_original_transaction_id,
        http_status = p_http_status,
        duracion_ms = p_duracion_ms,
        codigo_error = p_codigo_error,
        decision_crediticia = p_decision_crediticia,
        score_crediticio = p_score_crediticio,
        updated_at = v_fecha,
        finalizado_at = v_fecha
    WHERE id = p_intento_id;

    -- 12. Actualizar la verificación general.

    UPDATE public.cliente_verificaciones_crediticias
    SET
        estado = p_estado,
        updated_at = v_fecha
    WHERE id = v_verificacion_id;

    -- 13. Devolver resultado al backend.

    RETURN jsonb_build_object(
        'resultado', 'finalizado',
        'intento_id', p_intento_id,
        'verificacion_id', v_verificacion_id,
        'estado', p_estado,
        'ambiente', v_verificacion.ambiente,
        'finalizado_at', v_fecha
    );

END;
$function$
;

REVOKE ALL ON FUNCTION public.equifax_reservar_consulta(uuid,uuid,text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.equifax_reservar_consulta(uuid,uuid,text) TO service_role;

REVOKE ALL ON FUNCTION public.equifax_finalizar_consulta(uuid,text,text,text,integer,integer,text,text,numeric) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.equifax_finalizar_consulta(uuid,text,text,text,integer,integer,text,text,numeric) TO service_role;

COMMIT;
