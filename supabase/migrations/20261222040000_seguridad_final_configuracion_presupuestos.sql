BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

ALTER POLICY producto_pdv_insert_admin ON public.producto_puntos_venta
WITH CHECK (
    public.usuario_es_admin()
    AND EXISTS (SELECT 1 FROM public.canales c
        WHERE c.id = producto_puntos_venta.canal_id AND c.activo IS TRUE)
    AND EXISTS (SELECT 1 FROM public.puntos_venta pv
        WHERE pv.id = producto_puntos_venta.punto_venta_id
          AND pv.canal_id = producto_puntos_venta.canal_id
          AND pv.activo IS TRUE)
);

DO $$
DECLARE f regprocedure;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'public.cerrar_presupuesto(uuid)'::regprocedure,
        'public.disponibilizar_presupuesto(uuid)'::regprocedure,
        'public.finalizar_distribucion_presupuesto(uuid)'::regprocedure,
        'public.distribucion_destinatarios_completa(uuid)'::regprocedure,
        'public.distribucion_presupuesto_completa(uuid)'::regprocedure,
        'public.objetivo_total_distribuido(uuid)'::regprocedure,
        'public.presupuesto_esta_completo(uuid)'::regprocedure,
        'public.presupuesto_ponderacion_total(uuid)'::regprocedure
    ] LOOP
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', f);
        IF has_function_privilege('anon', f::oid, 'EXECUTE')
           OR NOT has_function_privilege('authenticated', f::oid, 'EXECUTE')
           OR NOT has_function_privilege('service_role', f::oid, 'EXECUTE')
           OR EXISTS (SELECT 1 FROM pg_proc WHERE oid=f::oid AND prosecdef) THEN
            RAISE EXCEPTION 'Permisos o modalidad inesperados: %', f;
        END IF;
    END LOOP;
    RAISE NOTICE '16/17: permisos RPC verificados y politica comercial actualizada';
END;
$$;
COMMIT;
