BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

CREATE OR REPLACE FUNCTION public.proteger_vinculo_operacion_gestion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO '' SET row_security TO 'off' AS $$
DECLARE g public.clientes_gestiones%ROWTYPE;
BEGIN
 IF TG_OP = 'UPDATE' THEN
   IF OLD.gestion_id IS NOT NULL AND (
      NEW.gestion_id IS DISTINCT FROM OLD.gestion_id OR
      NEW.cliente_id IS DISTINCT FROM OLD.cliente_id OR
      NEW.created_by IS DISTINCT FROM OLD.created_by) THEN
      RAISE EXCEPTION 'Vinculo comercial inmutable';
   END IF;
 END IF;
 IF NEW.gestion_id IS NULL THEN RETURN NEW; END IF;
 IF current_setting('transaction_isolation') <> 'read committed' THEN
   RAISE EXCEPTION 'Se requiere READ COMMITTED';
 END IF;
 SELECT * INTO g FROM public.clientes_gestiones WHERE id=NEW.gestion_id FOR UPDATE;
 IF NOT FOUND OR g.cliente_id IS DISTINCT FROM NEW.cliente_id OR g.vendedor_id IS DISTINCT FROM NEW.created_by THEN
   RAISE EXCEPTION 'Gestion incompatible con cliente o responsable';
 END IF;
 IF g.estado <> 'abierta' THEN RAISE EXCEPTION 'Gestion cerrada'; END IF;
 RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.proteger_integridad_gestion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO '' SET row_security TO 'off' AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'No se permite eliminar gestiones'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.estado IS DISTINCT FROM 'abierta' OR NEW.etapa IS DISTINCT FROM 'datos' OR NEW.finalizado_at IS NOT NULL THEN
     RAISE EXCEPTION 'La gestion debe nacer abierta en datos';
   END IF;
   RETURN NEW;
 END IF;
 IF ROW(NEW.id,NEW.cliente_id,NEW.vendedor_id,NEW.supervisor_id,NEW.punto_venta_id,NEW.origen,NEW.created_at)
 IS DISTINCT FROM ROW(OLD.id,OLD.cliente_id,OLD.vendedor_id,OLD.supervisor_id,OLD.punto_venta_id,OLD.origen,OLD.created_at) THEN
   RAISE EXCEPTION 'Atribucion historica inmutable';
 END IF;
 IF OLD.estado <> 'abierta' THEN RAISE EXCEPTION 'Gestion cerrada'; END IF;
 IF NEW.estado='abierta' AND NEW.etapa='completado' THEN RAISE EXCEPTION 'Etapa incompatible'; END IF;
 IF NEW.estado IN ('finalizada','cancelada') THEN
   IF current_setting('transaction_isolation') <> 'read committed' THEN RAISE EXCEPTION 'Se requiere READ COMMITTED'; END IF;
   IF EXISTS (SELECT 1 FROM public.lead_producto WHERE gestion_id=OLD.id AND estado='pendiente_datos') THEN
     RAISE EXCEPTION 'Gestion con operaciones pendientes';
   END IF;
   IF NEW.estado='cancelada' AND EXISTS (SELECT 1 FROM public.lead_producto WHERE gestion_id=OLD.id AND estado='completado') THEN
     RAISE EXCEPTION 'No se puede cancelar una gestion con ventas';
   END IF;
   IF NEW.estado='finalizada' THEN NEW.etapa:='completado'; ELSE NEW.etapa:=OLD.etapa; END IF;
   NEW.finalizado_at:=greatest(clock_timestamp(),OLD.created_at,OLD.updated_at);
 END IF;
 NEW.updated_at:=greatest(clock_timestamp(),OLD.updated_at);
 RETURN NEW;
END;
$$;
DROP TRIGGER trg_proteger_integridad_gestion ON public.clientes_gestiones;
CREATE TRIGGER trg_proteger_integridad_gestion BEFORE INSERT OR UPDATE OR DELETE ON public.clientes_gestiones FOR EACH ROW EXECUTE FUNCTION public.proteger_integridad_gestion();

CREATE OR REPLACE FUNCTION public._eaya_cerrar_gestion(p_gestion_id uuid,p_estado text)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO '' SET row_security TO 'off' AS $$
DECLARE g public.clientes_gestiones%ROWTYPE;
BEGIN
 IF p_estado IS NULL OR p_estado NOT IN ('finalizada','cancelada') THEN RAISE EXCEPTION 'Estado invalido'; END IF;
 IF current_setting('transaction_isolation') <> 'read committed' THEN RAISE EXCEPTION 'Se requiere READ COMMITTED'; END IF;
 IF NOT public.usuario_puede_gestionar_atencion(p_gestion_id,true) THEN RAISE EXCEPTION 'Gestion no disponible' USING ERRCODE='42501'; END IF;
 -- Bloquear perfiles antes de la gestion, en orden determinista.
 PERFORM p.id FROM public.profiles p WHERE p.id=auth.uid() OR p.id=(SELECT vendedor_id FROM public.clientes_gestiones WHERE id=p_gestion_id) ORDER BY p.id FOR SHARE;
 SELECT * INTO g FROM public.clientes_gestiones WHERE id=p_gestion_id FOR UPDATE;
 IF NOT FOUND OR NOT public.usuario_puede_gestionar_atencion(p_gestion_id,true) THEN RAISE EXCEPTION 'Gestion no disponible' USING ERRCODE='42501'; END IF;
 IF g.estado=p_estado THEN RETURN g; END IF;
 IF g.estado <> 'abierta' THEN RAISE EXCEPTION 'Gestion cerrada'; END IF;
 UPDATE public.clientes_gestiones SET estado=p_estado WHERE id=g.id RETURNING * INTO g;
 RETURN g;
END;
$$;

-- Auditoria atomica incluso ante actualizaciones privilegiadas directas.
CREATE OR REPLACE FUNCTION public._eaya_registrar_cierre_gestion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET row_security TO 'off' AS $$
BEGIN
 INSERT INTO public.cliente_eventos(cliente_id,gestion_id,usuario_id,tipo_evento,titulo,datos)
 VALUES(NEW.cliente_id,NEW.id,auth.uid(),CASE WHEN NEW.estado='finalizada' THEN 'gestion_finalizada' ELSE 'gestion_cancelada' END,
 CASE WHEN NEW.estado='finalizada' THEN 'Gestion finalizada' ELSE 'Gestion cancelada' END,
 jsonb_build_object('estado_anterior',OLD.estado,'estado',NEW.estado,'vendedor_id',NEW.vendedor_id));
 RETURN NEW;
END;
$$;
CREATE TRIGGER trg_registrar_cierre_gestion AFTER UPDATE OF estado ON public.clientes_gestiones FOR EACH ROW WHEN (OLD.estado IS DISTINCT FROM NEW.estado AND NEW.estado IN ('finalizada','cancelada')) EXECUTE FUNCTION public._eaya_registrar_cierre_gestion();

CREATE OR REPLACE FUNCTION public.finalizar_gestion_comercial(p_gestion_id uuid)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN RETURN public._eaya_cerrar_gestion(p_gestion_id,'finalizada'); END;
$$;
CREATE OR REPLACE FUNCTION public.cancelar_gestion_comercial(p_gestion_id uuid)
RETURNS public.clientes_gestiones LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN RETURN public._eaya_cerrar_gestion(p_gestion_id,'cancelada'); END;
$$;
DO $$
DECLARE f regprocedure; r text;
BEGIN
 FOREACH f IN ARRAY ARRAY['public.proteger_vinculo_operacion_gestion()'::regprocedure,'public.proteger_integridad_gestion()'::regprocedure,'public._eaya_cerrar_gestion(uuid,text)'::regprocedure,'public._eaya_registrar_cierre_gestion()'::regprocedure,'public.finalizar_gestion_comercial(uuid)'::regprocedure,'public.cancelar_gestion_comercial(uuid)'::regprocedure] LOOP
   EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role',f);
   FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
     IF has_function_privilege(r,f::oid,'EXECUTE') THEN RAISE EXCEPTION 'Permiso indebido % %',r,f; END IF;
   END LOOP;
 END LOOP;
 IF (SELECT count(*) FROM pg_trigger WHERE tgenabled='O' AND ((tgrelid='public.clientes_gestiones'::regclass AND tgname IN ('trg_proteger_integridad_gestion','trg_registrar_cierre_gestion')) OR (tgrelid='public.lead_producto'::regclass AND tgname='trg_proteger_vinculo_operacion_gestion'))) <> 3 THEN RAISE EXCEPTION 'Triggers incompletos'; END IF;
 IF EXISTS (SELECT 1 FROM public.clientes_gestiones g JOIN public.lead_producto lp ON lp.gestion_id=g.id WHERE g.estado<>'abierta' AND lp.estado='pendiente_datos') THEN RAISE EXCEPTION 'Gestiones cerradas con pendientes'; END IF;
 RAISE NOTICE '15C.3E: funciones privadas y triggers de cierre verificados';
END;
$$;
COMMIT;
