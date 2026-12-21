-- EAYA: relevamiento transaccional, autorizacion y cierre de escrituras directas.
-- Requiere las cinco migraciones comerciales anteriores y el frontend adaptado.
-- No aplicar en produccion hasta completar QA y despliegue coordinado.
-- No elimina tablas ni registros al instalarse.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF to_regprocedure('public.finalizar_operacion_comercial(uuid,jsonb)') IS NULL
       OR to_regprocedure('public.iniciar_operacion_comercial(uuid,uuid,uuid,text)') IS NULL
       OR to_regprocedure('public.consultar_disponibilidad_comercial(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Faltan migraciones anteriores de EAYA';
    END IF;
    IF EXISTS (SELECT 1 FROM public.lead_productos) THEN
        RAISE EXCEPTION 'El circuito legado contiene registros; revisar antes de cerrar su acceso';
    END IF;
END;
$preflight$;

-- Autorizacion reutilizada al entrar y despues de adquirir los bloqueos.
-- Gerencia es de lectura comercial; no puede guardar un relevamiento.
CREATE OR REPLACE FUNCTION public._eaya_puede_guardar_intereses(p_cliente_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
    SELECT public.puede_gestionar_cliente_actual(p_cliente_id) IS TRUE
      AND EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id=auth.uid() AND p.activo IS TRUE
          AND lower(trim(p.role)) IN ('admin','supervisor','vendedor')
      );
$function$;

-- Validacion privada de un valor JSON contra la configuracion de la pregunta.
-- El navegador no decide el tipo, las opciones ni los disparadores.
CREATE OR REPLACE FUNCTION public._eaya_validar_respuesta_interes(
    p_tipo text,p_config jsonb,p_valor jsonb
)
RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
    v_texto text;
    v_num numeric;
    v_min numeric;
    v_max numeric;
    v_fecha date;
    v_opciones jsonb := p_config->'opciones';
BEGIN
    IF p_valor IS NULL OR p_valor='null'::jsonb THEN
        RAISE EXCEPTION 'Respuesta obligatoria ausente' USING ERRCODE='23514';
    END IF;
    IF p_tipo IN ('binaria','ternaria') THEN
        IF jsonb_typeof(p_valor)<>'number' OR
           (p_tipo='binaria' AND p_valor NOT IN ('-1'::jsonb,'1'::jsonb)) OR
           (p_tipo='ternaria' AND p_valor NOT IN ('-1'::jsonb,'0'::jsonb,'1'::jsonb))
        THEN RAISE EXCEPTION 'Respuesta binaria o ternaria invalida' USING ERRCODE='23514'; END IF;
        RETURN to_jsonb(((p_valor#>>'{}')::numeric)::integer);
    ELSIF p_tipo IN ('texto','texto_largo') THEN
        IF jsonb_typeof(p_valor)<>'string' OR btrim(p_valor#>>'{}')='' THEN
            RAISE EXCEPTION 'Respuesta de texto invalida' USING ERRCODE='23514';
        END IF;
        RETURN to_jsonb(btrim(p_valor#>>'{}'));
    ELSIF p_tipo='numero' THEN
        IF jsonb_typeof(p_valor)<>'number' THEN
            RAISE EXCEPTION 'Respuesta numerica invalida' USING ERRCODE='23514';
        END IF;
        BEGIN
            v_num := (p_valor#>>'{}')::numeric;
            v_min := (p_config->>'minimo')::numeric;
            v_max := (p_config->>'maximo')::numeric;
        EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
            RAISE EXCEPTION 'Numero o limites invalidos' USING ERRCODE='23514';
        END;
        IF v_min::text IN ('NaN','Infinity','-Infinity')
             OR v_max::text IN ('NaN','Infinity','-Infinity')
             OR (v_min IS NOT NULL AND v_num<v_min)
             OR (v_max IS NOT NULL AND v_num>v_max)
        THEN RAISE EXCEPTION 'Respuesta fuera de limites' USING ERRCODE='23514'; END IF;
        RETURN to_jsonb(v_num);
    ELSIF p_tipo='fecha' THEN
        IF jsonb_typeof(p_valor)<>'string' OR (p_valor#>>'{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
            RAISE EXCEPTION 'Fecha invalida' USING ERRCODE='23514';
        END IF;
        BEGIN v_fecha := (p_valor#>>'{}')::date;
        EXCEPTION WHEN datetime_field_overflow OR invalid_datetime_format THEN
            RAISE EXCEPTION 'Fecha invalida' USING ERRCODE='23514';
        END;
        IF to_char(v_fecha,'YYYY-MM-DD') IS DISTINCT FROM (p_valor#>>'{}') THEN
            RAISE EXCEPTION 'Fecha invalida' USING ERRCODE='23514';
        END IF;
        RETURN p_valor;
    ELSIF p_tipo='seleccion' THEN
        IF jsonb_typeof(p_valor)<>'string' OR btrim(p_valor#>>'{}')=''
           OR jsonb_typeof(v_opciones) IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'Seleccion invalida' USING ERRCODE='23514';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_opciones) x(v) WHERE x.v=p_valor) THEN
            RAISE EXCEPTION 'Opcion no permitida' USING ERRCODE='23514';
        END IF;
        RETURN p_valor;
    ELSIF p_tipo='seleccion_multiple' THEN
        IF jsonb_typeof(p_valor)<>'array' OR jsonb_typeof(v_opciones) IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'Seleccion multiple invalida' USING ERRCODE='23514';
        END IF;
        IF jsonb_array_length(p_valor)=0 OR EXISTS (
            SELECT 1 FROM jsonb_array_elements(p_valor) x(v)
            WHERE jsonb_typeof(x.v)<>'string' OR btrim(x.v#>>'{}')=''
                OR NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_opciones) o(v) WHERE o.v=x.v)
        ) OR (SELECT count(DISTINCT x.v) FROM jsonb_array_elements(p_valor) x(v))<>jsonb_array_length(p_valor)
        THEN RAISE EXCEPTION 'Opciones invalidas o duplicadas' USING ERRCODE='23514'; END IF;
        RETURN p_valor;
    END IF;
    RAISE EXCEPTION 'Tipo de respuesta no soportado' USING ERRCODE='23514';
END;
$function$;

CREATE OR REPLACE FUNCTION public.guardar_relevamiento_intereses(
    p_cliente_id uuid,p_respuestas jsonb
)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
    v_preguntas uuid[];
    v_respuestas jsonb := '{}'::jsonb;
    v_valor jsonb;
    v_motivos jsonb := '[]'::jsonb;
    v_productos uuid[];
    v_producto uuid;
    v_sugerencia uuid;
    v_cantidad integer := 0;
    v_reemplazadas integer := 0;
    q record;
BEGIN
    IF v_usuario IS NULL OR public._eaya_puede_guardar_intereses(p_cliente_id) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para guardar este relevamiento' USING ERRCODE='42501';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'El relevamiento requiere READ COMMITTED' USING ERRCODE='0A000';
    END IF;
    IF jsonb_typeof(p_respuestas) IS DISTINCT FROM 'object' OR octet_length(p_respuestas::text)>262144 THEN
        RAISE EXCEPTION 'Respuesta de relevamiento invalida o demasiado extensa' USING ERRCODE='22023';
    END IF;

    -- Una sola reevaluacion de intereses por cliente. Configuracion estable
    -- durante la evaluacion, sin bloquear otros lectores.
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
        'eaya:intereses:'||p_cliente_id::text,0::bigint));
    LOCK TABLE public.preguntas_interes,public.preguntas_producto_triggers,public.productos IN SHARE MODE;

    -- Misma visibilidad de preguntas que el frontend existente:
    -- perfil activo, o trigger activo asociado a un producto activo.
    SELECT COALESCE(array_agg(p.id ORDER BY p.id),'{}'::uuid[]) INTO v_preguntas
    FROM public.preguntas_interes p
    WHERE p.activo IS TRUE AND (
       p.tipo_pregunta='perfil' OR (
         p.tipo_pregunta='trigger_producto' AND EXISTS (
           SELECT 1 FROM public.preguntas_producto_triggers t
           JOIN public.productos pr ON pr.id=t.producto_id AND pr.activo IS TRUE
           WHERE t.pregunta_id=p.id AND t.activo IS TRUE
         )
       )
    );
    IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_respuestas) k(id)
        WHERE NOT EXISTS (SELECT 1 FROM unnest(v_preguntas) v(id) WHERE v.id::text=k.id))
        OR EXISTS (SELECT 1 FROM unnest(v_preguntas) v(id) WHERE NOT (p_respuestas ? v.id::text))
    THEN RAISE EXCEPTION 'El cuestionario cambio o contiene preguntas faltantes o no habilitadas. Recarga la pantalla.'
        USING ERRCODE='23514'; END IF;

    FOR q IN SELECT p.id,p.tipo_respuesta,p.configuracion
        FROM public.preguntas_interes p WHERE p.id=ANY(v_preguntas)
        ORDER BY p.id
    LOOP
        v_valor := public._eaya_validar_respuesta_interes(q.tipo_respuesta,q.configuracion,p_respuestas->q.id::text);
        v_respuestas := v_respuestas || jsonb_build_object(q.id::text,
            jsonb_build_object('tipo',q.tipo_respuesta,'valor',v_valor));
    END LOOP;

    -- Calcular todos los motivos desde datos y configuracion reales.
    -- Se aceptan disparadores JSON numericos y cadenas equivalentes,
    -- tal como hacia el frontend original.
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'producto_id',t.producto_id,'trigger_id',t.id,'pregunta_id',t.pregunta_id,
        'valor_respuesta',v_respuestas->t.pregunta_id::text->'valor'
    ) ORDER BY t.producto_id,t.id),'[]'::jsonb) INTO v_motivos
    FROM public.preguntas_producto_triggers t
    JOIN public.preguntas_interes p ON p.id=t.pregunta_id
    JOIN public.productos pr ON pr.id=t.producto_id AND pr.activo IS TRUE
    WHERE t.activo IS TRUE AND t.pregunta_id=ANY(v_preguntas)
      AND p.tipo_respuesta IN ('binaria','ternaria')
      AND ((jsonb_typeof(t.valor_disparador)='number'
            AND t.valor_disparador=(v_respuestas->t.pregunta_id::text->'valor'))
        OR (jsonb_typeof(t.valor_disparador)='string'
            AND trim(t.valor_disparador#>>'{}')=(v_respuestas->t.pregunta_id::text->>'valor')));

    -- Adquirir en orden comun los bloqueos de los productos que se van
    -- a recalcular, ANTES de bloquear el cliente. Comparte la llave de
    -- inicio/finalizacion para no eliminar una sugerencia al contratar.
    SELECT COALESCE(array_agg(x.id ORDER BY x.id),'{}'::uuid[]) INTO v_productos
    FROM (
        SELECT DISTINCT (m.v->>'producto_id')::uuid AS id FROM jsonb_array_elements(v_motivos) m(v)
        UNION
        SELECT s.producto_id FROM public.clientes_productos_sugeridos s
        WHERE s.cliente_id=p_cliente_id AND s.estado='pendiente' AND s.origen='trigger'
    ) x;
    FOREACH v_producto IN ARRAY v_productos LOOP
        PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
            'eaya:cupo:'||p_cliente_id::text||':'||v_producto::text,0::bigint));
    END LOOP;

    PERFORM 1 FROM public.clientes c WHERE c.id=p_cliente_id FOR UPDATE;
    IF NOT FOUND OR public._eaya_puede_guardar_intereses(p_cliente_id) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para guardar este relevamiento' USING ERRCODE='42501';
    END IF;

    -- Conservar created_by y la identidad de respuestas previas.
    INSERT INTO public.clientes_respuestas AS r (
        cliente_id,pregunta_id,respuesta,observacion,vigente,created_by,updated_by,updated_at
    ) SELECT p_cliente_id,k.id::uuid,k.val,NULL,true,v_usuario,v_usuario,now()
        FROM jsonb_each(v_respuestas) k(id,val)
    ON CONFLICT(cliente_id,pregunta_id) DO UPDATE SET
        respuesta=EXCLUDED.respuesta,observacion=NULL,vigente=true,
        updated_by=v_usuario,updated_at=now();

    -- Solo regenerar sugerencias trigger pendientes sin gestion ni enlaces.
    -- No eliminar manuales, historicas, gestionadas, reservadas ni vendidas.
    DELETE FROM public.clientes_productos_sugeridos s
    WHERE s.cliente_id=p_cliente_id AND s.producto_id=ANY(v_productos)
      AND s.estado='pendiente' AND s.estado_gestion='pendiente' AND s.origen='trigger'
      AND s.gestionado_por IS NULL AND s.gestionado_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM public.lead_producto lp WHERE lp.sugerencia_id=s.id)
      AND NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos o WHERE o.sugerencia_id=s.id);
    GET DIAGNOSTICS v_reemplazadas=ROW_COUNT;

    FOR q IN SELECT DISTINCT (m.v->>'producto_id')::uuid AS producto_id
        FROM jsonb_array_elements(v_motivos) m(v)
        ORDER BY producto_id
    LOOP
        -- Si ya queda una recomendacion pendiente protegida, conservarla.
        IF EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos s
            WHERE s.cliente_id=p_cliente_id AND s.producto_id=q.producto_id AND s.estado='pendiente')
        THEN CONTINUE; END IF;

        INSERT INTO public.clientes_productos_sugeridos(
            cliente_id,producto_id,estado,estado_gestion,origen,created_by,updated_at
        ) VALUES(p_cliente_id,q.producto_id,'pendiente','pendiente','trigger',v_usuario,now())
        RETURNING id INTO v_sugerencia;

        INSERT INTO public.clientes_productos_sugeridos_motivos(
            sugerencia_id,trigger_id,pregunta_id,valor_respuesta
        ) SELECT v_sugerencia,(m.v->>'trigger_id')::uuid,
            (m.v->>'pregunta_id')::uuid,(m.v->>'valor_respuesta')::numeric
          FROM jsonb_array_elements(v_motivos) m(v)
          WHERE (m.v->>'producto_id')::uuid=q.producto_id;
        v_cantidad:=v_cantidad+1;
    END LOOP;

    -- No reabrir el onboarding ni desplazar una reserva actual.
    UPDATE public.clientes c SET onboarding_etapa='productos',updated_at=now()
    WHERE c.id=p_cliente_id AND c.onboarding_completado IS FALSE
      AND c.onboarding_etapa IN ('datos','intereses','productos');
    -- Una nueva comprobacion impide confirmar si se desactivo o reasigno
    -- al usuario mientras se ejecutaba el guardado.
    IF public._eaya_puede_guardar_intereses(p_cliente_id) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para guardar este relevamiento' USING ERRCODE='42501';
    END IF;
    RETURN jsonb_build_object('ok',true,'respuestas_guardadas',cardinality(v_preguntas),
        'sugerencias_creadas',v_cantidad,'sugerencias_regeneradas',v_reemplazadas);
END;
$function$;

ALTER FUNCTION public._eaya_puede_guardar_intereses(uuid) OWNER TO postgres;
ALTER FUNCTION public._eaya_validar_respuesta_interes(text,jsonb,jsonb) OWNER TO postgres;
ALTER FUNCTION public.guardar_relevamiento_intereses(uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public._eaya_puede_guardar_intereses(uuid),public._eaya_validar_respuesta_interes(text,jsonb,jsonb)
FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.guardar_relevamiento_intereses(uuid,jsonb)
FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.guardar_relevamiento_intereses(uuid,jsonb) TO authenticated;

-- Ningun cliente del API escribe directamente estas tablas, ni siquiera admin.
-- Los SECURITY DEFINER anteriores siguen operando como postgres.
-- service_role conserva sus permisos existentes (integraciones y reportes).
DO $cierre$
DECLARE
    v_tabla text;
    v_cols text;
    v_rol name;
BEGIN
    FOREACH v_tabla IN ARRAY ARRAY['lead_producto','lead_productos',
      'ofrecimientos_productos','clientes_productos_sugeridos',
      'clientes_productos_sugeridos_motivos','cliente_eventos','clientes_respuestas']
    LOOP
        SELECT string_agg(quote_ident(a.attname),', ' ORDER BY a.attnum) INTO v_cols
        FROM pg_attribute a WHERE a.attrelid=format('public.%I',v_tabla)::regclass
            AND a.attnum>0 AND NOT a.attisdropped;
        IF v_cols IS NULL THEN RAISE EXCEPTION 'No se encontro tabla %',v_tabla; END IF;
        EXECUTE format('REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON public.%I FROM PUBLIC,anon,authenticated',v_tabla);
        -- Tambien revocar grants explicitos a nivel columna.
        EXECUTE format('REVOKE INSERT (%s),UPDATE (%s) ON public.%I FROM PUBLIC,anon,authenticated',v_cols,v_cols,v_tabla);
        -- Defensa adicional ante un eventual GRANT futuro por error.
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_tabla);
        EXECUTE format('DROP POLICY IF EXISTS eaya_bloquear_insert_directo ON public.%I',v_tabla);
        EXECUTE format('DROP POLICY IF EXISTS eaya_bloquear_update_directo ON public.%I',v_tabla);
        EXECUTE format('DROP POLICY IF EXISTS eaya_bloquear_delete_directo ON public.%I',v_tabla);
        EXECUTE format('CREATE POLICY eaya_bloquear_insert_directo ON public.%I AS RESTRICTIVE FOR INSERT TO anon,authenticated WITH CHECK (false)',v_tabla);
        EXECUTE format('CREATE POLICY eaya_bloquear_update_directo ON public.%I AS RESTRICTIVE FOR UPDATE TO anon,authenticated USING (false) WITH CHECK (false)',v_tabla);
        EXECUTE format('CREATE POLICY eaya_bloquear_delete_directo ON public.%I AS RESTRICTIVE FOR DELETE TO anon,authenticated USING (false)',v_tabla);
        IF v_tabla='lead_productos' THEN
            EXECUTE format('DROP POLICY IF EXISTS eaya_bloquear_lectura_legada ON public.%I',v_tabla);
            EXECUTE format('CREATE POLICY eaya_bloquear_lectura_legada ON public.%I AS RESTRICTIVE FOR SELECT TO anon,authenticated USING (false)',v_tabla);
            EXECUTE format('REVOKE SELECT ON public.%I FROM PUBLIC,anon,authenticated',v_tabla);
            EXECUTE format('REVOKE SELECT (%s) ON public.%I FROM PUBLIC,anon,authenticated',v_cols,v_tabla);
        END IF;
        FOREACH v_rol IN ARRAY ARRAY['anon'::name,'authenticated'::name] LOOP
            IF has_any_column_privilege(v_rol,format('public.%I',v_tabla)::regclass,'INSERT')
               OR has_any_column_privilege(v_rol,format('public.%I',v_tabla)::regclass,'UPDATE')
               OR has_table_privilege(v_rol,format('public.%I',v_tabla)::regclass,'DELETE')
               OR has_table_privilege(v_rol,format('public.%I',v_tabla)::regclass,'TRUNCATE')
               OR (v_tabla='lead_productos' AND has_any_column_privilege(v_rol,format('public.%I',v_tabla)::regclass,'SELECT'))
            THEN RAISE EXCEPTION 'Quedan privilegios efectivos en %. Rol %',v_tabla,v_rol; END IF;
        END LOOP;
    END LOOP;
END;
$cierre$;

-- Proteger lectura de los registros colaterales al alcance del cliente.
-- No cambiar la consulta de clientes ni el alcance de lead_producto.
-- Las politicas restrictivas evitan bypass por otra politica permisiva.
DO $lectura$
DECLARE v_tabla text;
BEGIN
 FOREACH v_tabla IN ARRAY ARRAY['ofrecimientos_productos','clientes_productos_sugeridos',
     'cliente_eventos','clientes_respuestas','clientes_productos_sugeridos_motivos']
 LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_tabla);
    EXECUTE format('DROP POLICY IF EXISTS eaya_lectura_alcance_cliente ON public.%I',v_tabla);
    IF v_tabla='clientes_productos_sugeridos_motivos' THEN
        EXECUTE 'CREATE POLICY eaya_lectura_alcance_cliente ON public.clientes_productos_sugeridos_motivos AS RESTRICTIVE FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos s WHERE s.id=clientes_productos_sugeridos_motivos.sugerencia_id AND public.puede_gestionar_cliente_actual(s.cliente_id)))';
    ELSE
        EXECUTE format('CREATE POLICY eaya_lectura_alcance_cliente ON public.%I AS RESTRICTIVE FOR SELECT TO authenticated USING (public.puede_gestionar_cliente_actual(cliente_id))',v_tabla);
    END IF;
 END LOOP;
END;
$lectura$;

DO $postflight$
BEGIN
 IF has_function_privilege('anon','public.guardar_relevamiento_intereses(uuid,jsonb)','EXECUTE')
    OR has_function_privilege('service_role','public.guardar_relevamiento_intereses(uuid,jsonb)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.guardar_relevamiento_intereses(uuid,jsonb)','EXECUTE')
    OR has_function_privilege('authenticated','public._eaya_validar_respuesta_interes(text,jsonb,jsonb)','EXECUTE')
    OR has_function_privilege('authenticated','public._eaya_puede_guardar_intereses(uuid)','EXECUTE')
 THEN RAISE EXCEPTION 'Privilegios incorrectos de relevamiento'; END IF;
END;
$postflight$;

COMMIT;
