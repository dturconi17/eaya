BEGIN;
SET LOCAL lock_timeout = '5s';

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
    -- Por ahora solamente permitimos Sandbox.

    IF p_ambiente IS DISTINCT FROM 'sandbox' THEN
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
$function$;


REVOKE ALL ON FUNCTION public.equifax_reservar_consulta(uuid,uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.equifax_reservar_consulta(uuid,uuid,text) TO service_role;
COMMIT;
