-- EAYA / migracion 7: VU exclusivamente por RPC desde backend.
-- Requiere las seis migraciones anteriores. No consume API externa.
-- No elimina ni modifica verificaciones o reservas existentes.
-- Aplicar solo con el despliegue coordinado de los endpoints nuevos.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';

DO $preflight$
BEGIN
 IF to_regprocedure('public.usuario_puede_gestionar_operacion(uuid,uuid)') IS NULL
 OR to_regprocedure('public.finalizar_operacion_comercial(uuid,jsonb)') IS NULL
 OR to_regprocedure('public.guardar_relevamiento_intereses(uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION 'Faltan migraciones previas de EAYA';
 END IF;
 IF EXISTS (
    SELECT 1 FROM public.cliente_verificaciones_identidad v
    LEFT JOIN public.lead_producto lp ON lp.id=v.lead_producto_id
    WHERE v.lead_producto_id IS NOT NULL AND (lp.id IS NULL OR v.cliente_id IS DISTINCT FROM lp.cliente_id)
 ) THEN RAISE EXCEPTION 'Hay verificaciones inconsistentes con su operacion; revisar antes de migrar'; END IF;
 IF EXISTS (
    SELECT 1 FROM public.vu_solicitudes_generacion s
    WHERE s.estado='generado' AND NOT EXISTS (
        SELECT 1 FROM public.cliente_verificaciones_identidad v WHERE v.lead_producto_id=s.lead_producto_id
    )
 ) THEN RAISE EXCEPTION 'Hay reservas generadas sin verificacion; revisar antes de migrar'; END IF;
END;
$preflight$;

-- Identidad de la reserva nueva. Las cuatro reservas historicas mantienen NULL.
ALTER TABLE public.vu_solicitudes_generacion ADD COLUMN IF NOT EXISTS intento_id uuid;
COMMENT ON COLUMN public.vu_solicitudes_generacion.intento_id IS
    'Token privado de la generacion reservada. Nunca se envia al navegador. NULL en reservas historicas.';

-- En vez de duplicar reglas de equipos, reutilizar la autorizacion comercial.
-- Gerente puede leer (no generar, actualizar ni recibir el enlace).
CREATE OR REPLACE FUNCTION public._eaya_vu_lectura(p_usuario_id uuid,p_operacion_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $f$
 SELECT public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS TRUE
 OR EXISTS (
    SELECT 1 FROM public.profiles p JOIN public.lead_producto lp ON lp.id=p_operacion_id
    WHERE p.id=p_usuario_id AND p.activo IS TRUE AND lower(trim(p.role))='gerente'
 );
$f$;

CREATE OR REPLACE FUNCTION public._eaya_vu_publica(
    p_v public.cliente_verificaciones_identidad,p_enlace boolean
)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path TO ''
AS $f$
 SELECT jsonb_build_object(
    'id',(p_v).id,'status',(p_v).status,'step',(p_v).step,
    'created_at',(p_v).created_at,'updated_at',(p_v).updated_at,
    'verification_id',CASE WHEN p_enlace IS TRUE THEN (p_v).verification_id ELSE NULL END,
    'link_id',CASE WHEN p_enlace IS TRUE THEN (p_v).link_id ELSE NULL END,
    'link_url',CASE WHEN p_enlace IS TRUE THEN (p_v).link_url ELSE NULL END
 );
$f$;

-- Solo RPC de lectura. En caso de multiples intentos historicos, prevalece
-- un success (la misma regla que valida la finalizacion comercial).
CREATE OR REPLACE FUNCTION public.vu_consultar_verificacion(p_usuario_id uuid,p_operacion_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $f$
DECLARE
 v_op public.lead_producto%ROWTYPE;
 v_v public.cliente_verificaciones_identidad%ROWTYPE;
 v_gestion boolean;
 v_estado text;
BEGIN
 IF public._eaya_vu_lectura(p_usuario_id,p_operacion_id) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'No autorizado para consultar esta operacion' USING ERRCODE='42501';
 END IF;
 SELECT * INTO STRICT v_op FROM public.lead_producto WHERE id=p_operacion_id;
 v_gestion:=public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS TRUE;
 SELECT s.estado INTO v_estado FROM public.vu_solicitudes_generacion s WHERE s.lead_producto_id=p_operacion_id;
 SELECT * INTO v_v FROM public.cliente_verificaciones_identidad v
 WHERE v.lead_producto_id=p_operacion_id AND v.cliente_id=v_op.cliente_id
 ORDER BY (v.status='success') DESC,v.created_at DESC,v.id DESC LIMIT 1;
 IF NOT FOUND THEN
    RETURN jsonb_build_object('existe',false,'verificacion',NULL,
       'puedeContinuarAlta',false,'puede_actualizar',false,'estado_generacion',v_estado);
 END IF;
 RETURN jsonb_build_object('existe',true,'verificacion',public._eaya_vu_publica(v_v,v_gestion),
    'puedeContinuarAlta',v_gestion AND v_op.estado='pendiente_datos' AND v_v.status='success',
    'puede_actualizar',v_gestion AND v_op.estado='pendiente_datos' AND v_v.status<>'success',
    'estado_generacion',v_estado);
END;
$f$;

-- Reservar antes de llamar a VU. Bloquear la operacion, no toda la duracion
-- de la llamada HTTP, y mantener el orden de las tablas que bloquea editar_datos_lead.
CREATE OR REPLACE FUNCTION public.vu_reservar_generacion(p_usuario_id uuid,p_operacion_id uuid)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $f$
DECLARE
 v_op public.lead_producto%ROWTYPE;
 v_v public.cliente_verificaciones_identidad%ROWTYPE;
 v_s public.vu_solicitudes_generacion%ROWTYPE;
 v_requiere boolean;
 v_intento uuid;
BEGIN
 IF public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'No autorizado para gestionar esta operacion' USING ERRCODE='42501';
 END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
    RAISE EXCEPTION 'VU requiere READ COMMITTED' USING ERRCODE='0A000';
 END IF;
 LOCK TABLE public.lead_producto,public.cliente_verificaciones_identidad,public.vu_solicitudes_generacion IN ROW EXCLUSIVE MODE;
 SELECT * INTO v_op FROM public.lead_producto WHERE id=p_operacion_id FOR UPDATE;
 IF NOT FOUND OR public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'No autorizado para gestionar esta operacion' USING ERRCODE='42501';
 END IF;
 IF v_op.estado<>'pendiente_datos' THEN
    RAISE EXCEPTION 'Operacion no habilitada para generar VU' USING ERRCODE='23514';
 END IF;
 SELECT p.requiere_validacion INTO v_requiere FROM public.productos p WHERE p.id=v_op.producto_id FOR SHARE;
 IF v_requiere IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'Este producto no requiere VU' USING ERRCODE='23514';
 END IF;
 IF public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'No autorizado para gestionar esta operacion' USING ERRCODE='42501';
 END IF;
 SELECT * INTO v_v FROM public.cliente_verificaciones_identidad v
 WHERE v.lead_producto_id=p_operacion_id AND v.cliente_id=v_op.cliente_id
 ORDER BY (v.status='success') DESC,v.created_at DESC,v.id DESC LIMIT 1;
 IF FOUND THEN
    RETURN jsonb_build_object('resultado','existente','verificacion',public._eaya_vu_publica(v_v,true));
 END IF;
 SELECT * INTO v_s FROM public.vu_solicitudes_generacion WHERE lead_producto_id=p_operacion_id FOR UPDATE;
 IF FOUND THEN
    -- Nunca reciclar una reserva, ni siquiera si es antigua o requiere revision.
    RETURN jsonb_build_object('resultado','bloqueada','estado_generacion',v_s.estado);
 END IF;
 v_intento:=gen_random_uuid();
 INSERT INTO public.vu_solicitudes_generacion(lead_producto_id,estado,created_by,intento_id)
 VALUES(p_operacion_id,'generando',p_usuario_id,v_intento);
 RETURN jsonb_build_object('resultado','reservada','intento_id',v_intento);
END;
$f$;

-- Confirmacion atomica y vinculada a la reserva. No se vuelve a pedir a VU.
-- Si el usuario fue desactivado/reasignado durante la llamada HTTP, guardar
-- igualmente la respuesta de una solicitud YA autorizada, sin devolverle el
-- enlace. El endpoint revalida cercania a la entrega del resultado.
CREATE OR REPLACE FUNCTION public.vu_confirmar_generacion(
 p_usuario_id uuid,p_operacion_id uuid,p_intento_id uuid,
 p_verification_id uuid,p_link_id uuid,p_link_url text
)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $f$
DECLARE
 v_op public.lead_producto%ROWTYPE;
 v_s public.vu_solicitudes_generacion%ROWTYPE;
 v_v public.cliente_verificaciones_identidad%ROWTYPE;
BEGIN
 IF p_usuario_id IS NULL OR p_intento_id IS NULL OR p_verification_id IS NULL OR p_link_id IS NULL
    OR p_link_url IS NULL OR length(p_link_url)>8192 OR position(chr(92) in p_link_url)>0
    OR p_link_url !~ '^https://[^/?#@[:space:][:cntrl:]]+([/?#][^[:space:][:cntrl:]]*)?$'
 THEN RAISE EXCEPTION 'Datos del enlace VU invalidos' USING ERRCODE='22023'; END IF;
 LOCK TABLE public.lead_producto,public.cliente_verificaciones_identidad,public.vu_solicitudes_generacion IN ROW EXCLUSIVE MODE;
 SELECT * INTO v_op FROM public.lead_producto WHERE id=p_operacion_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Operacion no disponible' USING ERRCODE='42501'; END IF;
 SELECT * INTO v_s FROM public.vu_solicitudes_generacion WHERE lead_producto_id=p_operacion_id FOR UPDATE;
 IF NOT FOUND OR v_s.intento_id IS DISTINCT FROM p_intento_id OR v_s.created_by IS DISTINCT FROM p_usuario_id THEN
    RAISE EXCEPTION 'Reserva VU no autorizada' USING ERRCODE='42501';
 END IF;
 SELECT * INTO v_v FROM public.cliente_verificaciones_identidad v WHERE v.lead_producto_id=p_operacion_id
    AND v.cliente_id=v_op.cliente_id ORDER BY (v.status='success') DESC,v.created_at DESC,v.id DESC LIMIT 1;
 IF FOUND THEN
    IF v_s.estado='generado' AND v_v.verification_id=p_verification_id AND v_v.link_id=p_link_id
       AND v_v.link_url=p_link_url THEN RETURN jsonb_build_object('ok',true,'existente',true); END IF;
    RAISE EXCEPTION 'Ya existe una verificacion diferente; requiere revision' USING ERRCODE='23514';
 END IF;
 IF v_s.estado NOT IN ('generando','requiere_revision') THEN
    RAISE EXCEPTION 'Reserva VU no confirmable' USING ERRCODE='23514';
 END IF;
 INSERT INTO public.cliente_verificaciones_identidad(
    cliente_id,lead_producto_id,verification_id,link_id,link_url,status,tipo,created_by
 ) VALUES(v_op.cliente_id,p_operacion_id,p_verification_id,p_link_id,p_link_url,'pending','FULL FLOW',p_usuario_id);
 UPDATE public.vu_solicitudes_generacion SET estado='generado',updated_at=clock_timestamp()
 WHERE lead_producto_id=p_operacion_id;
 RETURN jsonb_build_object('ok',true,'existente',false);
END;
$f$;

CREATE OR REPLACE FUNCTION public.vu_marcar_revision(p_usuario_id uuid,p_operacion_id uuid,p_intento_id uuid)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $f$
DECLARE v_s public.vu_solicitudes_generacion%ROWTYPE;
BEGIN
 IF p_usuario_id IS NULL OR p_intento_id IS NULL THEN
    RAISE EXCEPTION 'Reserva VU no autorizada' USING ERRCODE='42501';
 END IF;
 LOCK TABLE public.lead_producto,public.cliente_verificaciones_identidad,public.vu_solicitudes_generacion IN ROW EXCLUSIVE MODE;
 PERFORM 1 FROM public.lead_producto WHERE id=p_operacion_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Operacion no disponible' USING ERRCODE='42501'; END IF;
 SELECT * INTO v_s FROM public.vu_solicitudes_generacion WHERE lead_producto_id=p_operacion_id FOR UPDATE;
 IF NOT FOUND OR v_s.intento_id IS DISTINCT FROM p_intento_id OR v_s.created_by IS DISTINCT FROM p_usuario_id THEN
    RAISE EXCEPTION 'Reserva VU no autorizada' USING ERRCODE='42501';
 END IF;
 IF v_s.estado='generando' THEN
    UPDATE public.vu_solicitudes_generacion SET estado='requiere_revision',updated_at=clock_timestamp()
    WHERE lead_producto_id=p_operacion_id;
    RETURN jsonb_build_object('ok',true,'estado','requiere_revision');
 END IF;
 -- Una confirmacion exitosa o una revision anterior no se sobrescriben.
 RETURN jsonb_build_object('ok',true,'estado',v_s.estado);
END;
$f$;

-- La transicion usa el ESTADO BLOQUEADO, no una lectura previa en Next.js.
-- pending -> started/rejected/success; started -> rejected/success;
-- rejected -> success si VU posteriormente lo confirma. success es absorbente.
CREATE OR REPLACE FUNCTION public.vu_actualizar_estado(
    p_usuario_id uuid,p_operacion_id uuid,p_verificacion_id uuid,p_estado text,p_paso text
)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $f$
DECLARE
 v_op public.lead_producto%ROWTYPE;
 v_v public.cliente_verificaciones_identidad%ROWTYPE;
 v_cambia boolean;
BEGIN
 IF public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'No autorizado para actualizar esta operacion' USING ERRCODE='42501';
 END IF;
 IF p_estado IS NULL OR p_estado NOT IN ('pending','started','success','rejected')
 OR p_verificacion_id IS NULL OR length(p_paso)>200 THEN
    RAISE EXCEPTION 'Estado VU invalido' USING ERRCODE='22023';
 END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN
    RAISE EXCEPTION 'VU requiere READ COMMITTED' USING ERRCODE='0A000';
 END IF;
 LOCK TABLE public.lead_producto,public.cliente_verificaciones_identidad,public.vu_solicitudes_generacion IN ROW EXCLUSIVE MODE;
 SELECT * INTO v_op FROM public.lead_producto WHERE id=p_operacion_id FOR UPDATE;
 IF NOT FOUND OR public.usuario_puede_gestionar_operacion(p_usuario_id,p_operacion_id) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'No autorizado para actualizar esta operacion' USING ERRCODE='42501';
 END IF;
 SELECT * INTO v_v FROM public.cliente_verificaciones_identidad v WHERE v.id=p_verificacion_id
    AND v.lead_producto_id=p_operacion_id AND v.cliente_id=v_op.cliente_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Verificacion no corresponde a esta operacion' USING ERRCODE='23514'; END IF;
 -- Finalizadas/canceladas son solo lectura; una consulta en vuelo no reabre nada.
 IF v_op.estado<>'pendiente_datos' OR v_v.status='success' THEN
    RETURN public.vu_consultar_verificacion(p_usuario_id,p_operacion_id);
 END IF;
 v_cambia:=p_estado='success'
    OR (v_v.status='pending' AND p_estado IN ('started','rejected'))
    OR (v_v.status='started' AND p_estado='rejected');
 IF v_cambia OR (p_estado=v_v.status AND p_paso IS NOT NULL AND p_paso IS DISTINCT FROM v_v.step) THEN
    UPDATE public.cliente_verificaciones_identidad SET
        status=p_estado,step=coalesce(p_paso,step),updated_at=clock_timestamp()
    WHERE id=v_v.id;
 END IF;
 RETURN public.vu_consultar_verificacion(p_usuario_id,p_operacion_id);
END;
$f$;

-- Evitar DML directo aun con el cliente service_role. Se conservan los grants
-- porque editar_datos_lead (SECURITY INVOKER) toma LOCK TABLE ... IN SHARE MODE.
-- Las RPC SECURITY DEFINER escriben como postgres. Sin borrar datos existentes.
CREATE OR REPLACE FUNCTION public._eaya_vu_bloquear_dml_directo()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $f$
BEGIN
 IF current_user<>'postgres' THEN
    RAISE EXCEPTION 'Escritura directa VU bloqueada; usar RPC autorizada' USING ERRCODE='42501';
 END IF;
 RETURN NULL;
END;
$f$;

CREATE OR REPLACE FUNCTION public._eaya_vu_proteger_verificacion()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $f$
BEGIN
 IF TG_OP='UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.cliente_id IS DISTINCT FROM OLD.cliente_id
    OR NEW.lead_producto_id IS DISTINCT FROM OLD.lead_producto_id
    OR NEW.verification_id IS DISTINCT FROM OLD.verification_id OR NEW.link_id IS DISTINCT FROM OLD.link_id
    OR NEW.link_url IS DISTINCT FROM OLD.link_url OR NEW.created_by IS DISTINCT FROM OLD.created_by
    OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
       RAISE EXCEPTION 'Identidad de la verificacion VU inmutable' USING ERRCODE='23514';
    END IF;
    IF OLD.status='success' AND (NEW.status IS DISTINCT FROM OLD.status OR NEW.step IS DISTINCT FROM OLD.step) THEN
       RAISE EXCEPTION 'Verificacion VU exitosa inmutable' USING ERRCODE='23514';
    END IF;
    IF (OLD.status='started' AND NEW.status='pending')
       OR (OLD.status='rejected' AND NEW.status IN ('pending','started')) THEN
       RAISE EXCEPTION 'No se permite retroceder el estado VU' USING ERRCODE='23514';
    END IF;
 ELSE
    IF NEW.lead_producto_id IS NULL OR NOT EXISTS (
       SELECT 1 FROM public.lead_producto lp WHERE lp.id=NEW.lead_producto_id AND lp.cliente_id=NEW.cliente_id
    ) THEN RAISE EXCEPTION 'Verificacion VU sin operacion y cliente validos' USING ERRCODE='23514'; END IF;
 END IF;
 RETURN NEW;
END;
$f$;

CREATE OR REPLACE FUNCTION public._eaya_vu_proteger_reserva()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path TO ''
AS $f$
BEGIN
 IF NEW.lead_producto_id IS DISTINCT FROM OLD.lead_producto_id
 OR NEW.created_by IS DISTINCT FROM OLD.created_by OR NEW.created_at IS DISTINCT FROM OLD.created_at
 OR NEW.intento_id IS DISTINCT FROM OLD.intento_id
 OR (OLD.estado='generado' AND NEW.estado<>'generado')
 OR (OLD.estado='requiere_revision' AND NEW.estado='generando') THEN
    RAISE EXCEPTION 'Reserva VU inmutable o transicion invalida' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END;
$f$;

DO $acl$
DECLARE f text; t text; cols text; r name;
BEGIN
 FOREACH f IN ARRAY ARRAY[
    '_eaya_vu_lectura(uuid,uuid)','_eaya_vu_publica(public.cliente_verificaciones_identidad,boolean)',
    'vu_consultar_verificacion(uuid,uuid)','vu_reservar_generacion(uuid,uuid)',
    'vu_confirmar_generacion(uuid,uuid,uuid,uuid,uuid,text)','vu_marcar_revision(uuid,uuid,uuid)',
    'vu_actualizar_estado(uuid,uuid,uuid,text,text)','_eaya_vu_bloquear_dml_directo()',
    '_eaya_vu_proteger_verificacion()','_eaya_vu_proteger_reserva()'
 ] LOOP
    EXECUTE format('ALTER FUNCTION public.%s OWNER TO postgres',f);
    EXECUTE format('REVOKE ALL ON FUNCTION public.%s FROM PUBLIC,anon,authenticated,service_role',f);
    IF f LIKE 'vu_%' THEN
       EXECUTE format('GRANT EXECUTE ON FUNCTION public.%s TO service_role',f);
    END IF;
    IF has_function_privilege('anon','public.'||f,'EXECUTE') OR has_function_privilege('authenticated','public.'||f,'EXECUTE')
       OR (has_function_privilege('service_role','public.'||f,'EXECUTE') IS DISTINCT FROM (f LIKE 'vu_%'))
    THEN RAISE EXCEPTION 'Privilegios incorrectos en %',f; END IF;
 END LOOP;
 FOREACH t IN ARRAY ARRAY['cliente_verificaciones_identidad','vu_solicitudes_generacion'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',t);
    EXECUTE format('REVOKE SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON public.%I FROM PUBLIC,anon,authenticated',t);
    SELECT string_agg(quote_ident(attname),', ' ORDER BY attnum) INTO cols FROM pg_attribute
       WHERE attrelid=format('public.%I',t)::regclass AND attnum>0 AND NOT attisdropped;
    EXECUTE format('REVOKE SELECT (%s),INSERT (%s),UPDATE (%s) ON public.%I FROM PUBLIC,anon,authenticated',cols,cols,cols,t);
    FOREACH r IN ARRAY ARRAY['anon'::name,'authenticated'::name] LOOP
       IF has_any_column_privilege(r,format('public.%I',t)::regclass,'SELECT')
       OR has_any_column_privilege(r,format('public.%I',t)::regclass,'INSERT')
       OR has_any_column_privilege(r,format('public.%I',t)::regclass,'UPDATE')
       OR has_table_privilege(r,format('public.%I',t)::regclass,'DELETE')
       OR has_table_privilege(r,format('public.%I',t)::regclass,'TRUNCATE')
       THEN RAISE EXCEPTION 'Acceso directo VU no revocado: %, %',r,t; END IF;
    END LOOP;
    EXECUTE format('DROP TRIGGER IF EXISTS trg_eaya_vu_bloquear_dml_directo ON public.%I',t);
    EXECUTE format('CREATE TRIGGER trg_eaya_vu_bloquear_dml_directo BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION public._eaya_vu_bloquear_dml_directo()',t);
 END LOOP;
END;
$acl$;
DROP TRIGGER IF EXISTS trg_eaya_vu_proteger_verificacion ON public.cliente_verificaciones_identidad;
CREATE TRIGGER trg_eaya_vu_proteger_verificacion BEFORE INSERT OR UPDATE ON public.cliente_verificaciones_identidad
FOR EACH ROW EXECUTE FUNCTION public._eaya_vu_proteger_verificacion();
DROP TRIGGER IF EXISTS trg_eaya_vu_proteger_reserva ON public.vu_solicitudes_generacion;
CREATE TRIGGER trg_eaya_vu_proteger_reserva BEFORE UPDATE ON public.vu_solicitudes_generacion
FOR EACH ROW EXECUTE FUNCTION public._eaya_vu_proteger_reserva();

COMMIT;
