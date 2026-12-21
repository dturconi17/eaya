BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

ALTER TABLE public.cliente_eventos ADD COLUMN gestion_id uuid;
ALTER TABLE public.cliente_eventos
 ADD CONSTRAINT cliente_eventos_gestion_cliente_fk
 FOREIGN KEY (gestion_id, cliente_id)
 REFERENCES public.clientes_gestiones(id, cliente_id)
 ON UPDATE RESTRICT ON DELETE RESTRICT;
CREATE INDEX cliente_eventos_gestion_fecha_idx
 ON public.cliente_eventos(gestion_id, fecha_evento DESC)
 WHERE gestion_id IS NOT NULL;
COMMENT ON COLUMN public.cliente_eventos.gestion_id IS
 'Gestion comercial asociada; nullable durante la transicion historica.';

CREATE FUNCTION public.proteger_vinculo_evento_gestion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO '' SET row_security TO 'off'
AS $$
DECLARE
 v_cliente uuid;
 v_gestion uuid;
BEGIN
 IF TG_OP = 'UPDATE' THEN
   IF OLD.gestion_id IS NOT NULL AND (
      NEW.gestion_id IS DISTINCT FROM OLD.gestion_id OR
      NEW.cliente_id IS DISTINCT FROM OLD.cliente_id OR
      NEW.lead_producto_id IS DISTINCT FROM OLD.lead_producto_id
   ) THEN
     RAISE EXCEPTION 'No se puede modificar la atribucion de un evento vinculado';
   END IF;
 END IF;
 IF NEW.lead_producto_id IS NOT NULL THEN
   SELECT lp.cliente_id, lp.gestion_id INTO v_cliente, v_gestion
   FROM public.lead_producto lp WHERE lp.id = NEW.lead_producto_id
   FOR SHARE;
   IF NOT FOUND OR v_cliente IS DISTINCT FROM NEW.cliente_id THEN
     RAISE EXCEPTION 'Operacion inexistente o de otro cliente';
   END IF;
   IF NEW.gestion_id IS NOT NULL AND NEW.gestion_id IS DISTINCT FROM v_gestion THEN
     RAISE EXCEPTION 'La gestion del evento no coincide con la operacion';
   END IF;
   NEW.gestion_id := v_gestion;
 END IF;
 RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.proteger_vinculo_evento_gestion()
 FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER trg_proteger_vinculo_evento_gestion
 BEFORE INSERT OR UPDATE OF gestion_id, cliente_id, lead_producto_id
 ON public.cliente_eventos FOR EACH ROW
 EXECUTE FUNCTION public.proteger_vinculo_evento_gestion();

DO $$
DECLARE r text;
BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='cliente_eventos' AND column_name='gestion_id' AND data_type='uuid' AND is_nullable='YES') THEN
   RAISE EXCEPTION 'Columna gestion_id incorrecta';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.cliente_eventos'::regclass AND conname='cliente_eventos_gestion_cliente_fk' AND contype='f' AND convalidated) THEN
   RAISE EXCEPTION 'FK no validada';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.cliente_eventos'::regclass AND tgname='trg_proteger_vinculo_evento_gestion' AND tgenabled='O') THEN
   RAISE EXCEPTION 'Trigger no habilitado';
 END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.cliente_eventos'::regclass) THEN
   RAISE EXCEPTION 'RLS deshabilitado';
 END IF;
 FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
   IF has_function_privilege(r,'public.proteger_vinculo_evento_gestion()','EXECUTE') THEN
     RAISE EXCEPTION 'Permiso indebido: %',r;
   END IF;
 END LOOP;
 IF EXISTS (SELECT 1 FROM public.cliente_eventos WHERE gestion_id IS NOT NULL) THEN
   RAISE EXCEPTION 'No se esperaba modificar eventos historicos';
 END IF;
 RAISE NOTICE '15C.3D: columna nullable, FK compuesta y trigger verificados';
END;
$$;
COMMIT;
