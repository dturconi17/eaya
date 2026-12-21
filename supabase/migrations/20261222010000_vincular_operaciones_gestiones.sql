BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- 15C.3C: relacion aditiva; no cambia autorizaciones ni datos historicos.
ALTER TABLE public.clientes_gestiones
    ADD CONSTRAINT clientes_gestiones_id_cliente_unique UNIQUE (id, cliente_id);

ALTER TABLE public.lead_producto
    ADD COLUMN gestion_id uuid,
    ADD CONSTRAINT lead_producto_gestion_cliente_fk
        FOREIGN KEY (gestion_id, cliente_id)
        REFERENCES public.clientes_gestiones (id, cliente_id)
        ON DELETE RESTRICT ON UPDATE RESTRICT;

CREATE INDEX lead_producto_gestion_estado_idx
    ON public.lead_producto (gestion_id, estado)
    WHERE gestion_id IS NOT NULL;

COMMENT ON COLUMN public.lead_producto.gestion_id IS
    'Gestion comercial asociada. NULL durante la transicion y para operaciones historicas sin atribucion verificable.';

-- Proteccion de la relacion. El cierre sigue bloqueado hasta integrar
-- las funciones comerciales y su protocolo de bloqueo concurrente.
CREATE FUNCTION public.proteger_vinculo_operacion_gestion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    g public.clientes_gestiones%ROWTYPE;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF OLD.gestion_id IS NOT NULL THEN
            IF NEW.gestion_id IS DISTINCT FROM OLD.gestion_id
               OR NEW.cliente_id IS DISTINCT FROM OLD.cliente_id
               OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
                RAISE EXCEPTION 'Vinculo comercial inmutable';
            END IF;
            RETURN NEW;
        END IF;
    END IF;
    IF NEW.gestion_id IS NULL THEN RETURN NEW; END IF;
    SELECT * INTO g FROM public.clientes_gestiones
    WHERE id = NEW.gestion_id FOR UPDATE;
    IF NOT FOUND OR g.cliente_id IS DISTINCT FROM NEW.cliente_id THEN
        RAISE EXCEPTION 'Gestion incompatible con el cliente';
    END IF;
    IF g.vendedor_id IS DISTINCT FROM NEW.created_by THEN
        RAISE EXCEPTION 'Gestion incompatible con el responsable';
    END IF;
    IF g.estado <> 'abierta' THEN
        RAISE EXCEPTION 'Gestion cerrada';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.proteger_vinculo_operacion_gestion() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER trg_proteger_vinculo_operacion_gestion
BEFORE INSERT OR UPDATE ON public.lead_producto
FOR EACH ROW EXECUTE FUNCTION public.proteger_vinculo_operacion_gestion();

DO $$
DECLARE r text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.lead_producto'::regclass AND conname='lead_producto_gestion_cliente_fk' AND contype='f' AND convalidated) THEN
        RAISE EXCEPTION 'FK no validada';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid='public.lead_producto'::regclass AND attname='gestion_id' AND NOT attnotnull AND NOT attisdropped) THEN
        RAISE EXCEPTION 'Columna de transicion incorrecta';
    END IF;
    IF EXISTS (SELECT 1 FROM public.lead_producto WHERE gestion_id IS NOT NULL) THEN
        RAISE EXCEPTION 'Se modificaron operaciones historicas';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.lead_producto'::regclass AND tgname='trg_proteger_vinculo_operacion_gestion' AND tgenabled='O') THEN
        RAISE EXCEPTION 'Trigger no habilitado';
    END IF;
    FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
        IF has_function_privilege(r,'public.proteger_vinculo_operacion_gestion()','EXECUTE') THEN
            RAISE EXCEPTION 'Permiso indebido: %',r;
        END IF;
    END LOOP;
    RAISE NOTICE '15C.3C: columna nullable, FK compuesta y trigger verificados';
END;
$$;
COMMIT;
