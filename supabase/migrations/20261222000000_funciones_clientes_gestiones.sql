BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- 15C.3B: funciones de gestion. Sin cambios en autorizaciones existentes.
CREATE FUNCTION public.usuario_puede_gestionar_atencion(p_gestion_id uuid, p_escritura boolean DEFAULT false)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
 SELECT EXISTS (
   SELECT 1 FROM public.clientes_gestiones g
   JOIN public.profiles u ON u.id = auth.uid()
   JOIN public.profiles responsable ON responsable.id = g.vendedor_id
   WHERE g.id = p_gestion_id AND u.activo IS TRUE AND (
     lower(trim(u.role)) = 'admin'
     OR (lower(trim(u.role)) = 'gerente' AND p_escritura IS FALSE)
     OR (lower(trim(u.role)) = 'vendedor' AND g.vendedor_id = u.id)
     OR (lower(trim(u.role)) = 'supervisor' AND (g.vendedor_id = u.id OR
       (responsable.supervisor_id = u.id AND lower(trim(responsable.role)) = 'vendedor')))
   )
 );
$$;

CREATE FUNCTION public.proteger_integridad_gestion()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
 IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'No se permite eliminar gestiones'; END IF;
 IF ROW(NEW.id, NEW.cliente_id, NEW.vendedor_id, NEW.supervisor_id, NEW.punto_venta_id, NEW.origen, NEW.created_at)
 IS DISTINCT FROM ROW(OLD.id, OLD.cliente_id, OLD.vendedor_id, OLD.supervisor_id, OLD.punto_venta_id, OLD.origen, OLD.created_at) THEN
   RAISE EXCEPTION 'Atribucion historica inmutable';
 END IF;
 IF OLD.estado <> 'abierta' THEN RAISE EXCEPTION 'Gestion cerrada'; END IF;
 IF NEW.estado = 'abierta' AND NEW.etapa = 'completado' THEN RAISE EXCEPTION 'Etapa incompatible'; END IF;
 NEW.updated_at := greatest(clock_timestamp(), OLD.updated_at);
 RETURN NEW;
END;
$$;
CREATE TRIGGER trg_proteger_integridad_gestion BEFORE UPDATE OR DELETE ON public.clientes_gestiones
FOR EACH ROW EXECUTE FUNCTION public.proteger_integridad_gestion();

CREATE FUNCTION public.iniciar_gestion_comercial(p_cliente_id uuid)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE u public.profiles%ROWTYPE; g public.clientes_gestiones%ROWTYPE;
BEGIN
 SELECT * INTO u FROM public.profiles WHERE id = auth.uid() AND activo IS TRUE FOR SHARE;
 IF NOT FOUND OR lower(trim(u.role)) NOT IN ('admin','supervisor','vendedor') OR u.role IS NULL THEN
   RAISE EXCEPTION 'Acceso denegado' USING ERRCODE='42501';
 END IF;
 PERFORM 1 FROM public.puntos_venta pv JOIN public.canales c ON c.id=pv.canal_id
 WHERE pv.id=u.punto_venta_id AND pv.activo IS TRUE AND c.activo IS TRUE FOR SHARE OF pv,c;
 IF NOT FOUND THEN RAISE EXCEPTION 'Punto de venta o canal no habilitado'; END IF;
 PERFORM 1 FROM public.clientes WHERE id=p_cliente_id FOR KEY SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Cliente no disponible'; END IF;
 -- Serializa aperturas del mismo par; el indice unico sigue siendo la garantia final.
 PERFORM pg_advisory_xact_lock(hashtextextended(p_cliente_id::text || ':' || u.id::text, 0));
 SELECT * INTO g FROM public.clientes_gestiones WHERE cliente_id=p_cliente_id AND vendedor_id=u.id AND estado='abierta' FOR UPDATE;
 IF FOUND THEN RETURN g; END IF;
 INSERT INTO public.clientes_gestiones(cliente_id,vendedor_id,supervisor_id,punto_venta_id,etapa)
 VALUES(p_cliente_id,u.id,u.supervisor_id,u.punto_venta_id,'datos') RETURNING * INTO g;
 RETURN g;
END;
$$;

CREATE FUNCTION public.consultar_gestion_comercial(p_gestion_id uuid)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g public.clientes_gestiones%ROWTYPE;
BEGIN
 IF NOT public.usuario_puede_gestionar_atencion(p_gestion_id,false) THEN RAISE EXCEPTION 'Gestion no disponible' USING ERRCODE='42501'; END IF;
 SELECT * INTO g FROM public.clientes_gestiones WHERE id=p_gestion_id;
 RETURN g;
END;
$$;

CREATE FUNCTION public.actualizar_etapa_gestion(p_gestion_id uuid,p_etapa text)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g public.clientes_gestiones%ROWTYPE;
BEGIN
 IF NOT public.usuario_puede_gestionar_atencion(p_gestion_id,true) THEN RAISE EXCEPTION 'Gestion no disponible' USING ERRCODE='42501'; END IF;
 SELECT * INTO g FROM public.clientes_gestiones WHERE id=p_gestion_id FOR UPDATE;
 IF NOT public.usuario_puede_gestionar_atencion(p_gestion_id,true) THEN RAISE EXCEPTION 'Acceso denegado' USING ERRCODE='42501'; END IF;
 IF g.estado <> 'abierta' THEN RAISE EXCEPTION 'Gestion cerrada'; END IF;
 IF p_etapa IS NULL OR p_etapa NOT IN ('datos','intereses','productos','alta_producto') THEN RAISE EXCEPTION 'Etapa invalida'; END IF;
 IF g.etapa=p_etapa THEN RETURN g; END IF;
 IF NOT ((g.etapa='datos' AND p_etapa='intereses') OR (g.etapa='intereses' AND p_etapa IN ('datos','productos')) OR (g.etapa='productos' AND p_etapa IN ('intereses','alta_producto')) OR (g.etapa='alta_producto' AND p_etapa='productos')) THEN
 RAISE EXCEPTION 'Transicion de etapa no permitida'; END IF;
 UPDATE public.clientes_gestiones SET etapa=p_etapa WHERE id=p_gestion_id RETURNING * INTO g;
 RETURN g;
END;
$$;

-- Cierre reservado hasta vincular operaciones: falla de forma segura.
CREATE FUNCTION public.finalizar_gestion_comercial(p_gestion_id uuid)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT public.usuario_puede_gestionar_atencion(p_gestion_id,true) THEN RAISE EXCEPTION 'Gestion no disponible' USING ERRCODE='42501'; END IF;
 RAISE EXCEPTION 'Cierre pendiente de vinculacion de operaciones' USING ERRCODE='0A000';
END;
$$;
CREATE FUNCTION public.cancelar_gestion_comercial(p_gestion_id uuid)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF NOT public.usuario_puede_gestionar_atencion(p_gestion_id,true) THEN RAISE EXCEPTION 'Gestion no disponible' USING ERRCODE='42501'; END IF;
 RAISE EXCEPTION 'Cancelacion pendiente de vinculacion de operaciones' USING ERRCODE='0A000';
END;
$$;

-- No publicar RPCs hasta integrar busqueda segura y autorizaciones.
DO $$
DECLARE f regprocedure; r text;
BEGIN
 FOREACH f IN ARRAY ARRAY[
 'public.usuario_puede_gestionar_atencion(uuid,boolean)'::regprocedure,
 'public.proteger_integridad_gestion()'::regprocedure,
 'public.iniciar_gestion_comercial(uuid)'::regprocedure,
 'public.consultar_gestion_comercial(uuid)'::regprocedure,
 'public.actualizar_etapa_gestion(uuid,text)'::regprocedure,
 'public.finalizar_gestion_comercial(uuid)'::regprocedure,
 'public.cancelar_gestion_comercial(uuid)'::regprocedure]
 LOOP
 EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role',f);
 FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
 IF has_function_privilege(r,f::oid,'EXECUTE') THEN RAISE EXCEPTION 'Permiso indebido % %',r,f; END IF;
 END LOOP;
 END LOOP;
 IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.clientes_gestiones'::regclass AND tgname='trg_proteger_integridad_gestion' AND tgenabled='O') THEN RAISE EXCEPTION 'Trigger no habilitado'; END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.clientes_gestiones'::regclass) THEN RAISE EXCEPTION 'RLS deshabilitado'; END IF;
 RAISE NOTICE '15C.3B: siete funciones privadas y trigger verificados';
END;
$$;
COMMIT;
