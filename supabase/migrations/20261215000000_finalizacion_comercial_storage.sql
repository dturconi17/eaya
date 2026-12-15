-- EAYA: finalizar comercialmente una reserva y proteger documentos privados.
-- Solo aplicar despues de QA, junto con las demas migraciones y el frontend.
-- No reescribe historial, no elimina objetos ni modifica configuracion de buckets.
-- El bloqueo del acceso directo a las tablas comerciales se coordinara con el frontend.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

-- Resolucion estricta del path real generado por AltaProductoPage:
-- cliente_id/producto_id/operacion_id/codigo_campo/nombre_archivo
CREATE OR REPLACE FUNCTION public._eaya_operacion_de_archivo(p_nombre text)
RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    a text[];
    v_id uuid;
    patron text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
BEGIN
    IF p_nombre IS NULL OR length(p_nombre)>1024 THEN RETURN NULL; END IF;
    a := string_to_array(p_nombre,'/');
    IF cardinality(a)<>5
       OR a[1] !~ patron OR a[2] !~ patron OR a[3] !~ patron
       OR a[4] IN ('','.','..') OR a[5] IN ('','.','..')
    THEN RETURN NULL; END IF;
    SELECT lp.id INTO v_id FROM public.lead_producto lp
    WHERE lp.id=a[3]::uuid AND lp.cliente_id=a[1]::uuid
      AND lp.producto_id=a[2]::uuid;
    RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public._eaya_formato_archivo_permitido(
    p_nombre text,p_config jsonb
)
RETURNS boolean
LANGUAGE plpgsql IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
    v_ext text := lower(substring(p_nombre from '[.]([^.]+)$'));
    v_formatos jsonb := COALESCE(p_config->'formatos','["pdf","jpg","jpeg","png"]'::jsonb);
BEGIN
    IF v_ext IS NULL OR v_ext NOT IN ('pdf','jpg','jpeg','png')
       OR jsonb_typeof(v_formatos) IS DISTINCT FROM 'array'
    THEN RETURN false; END IF;
    RETURN EXISTS (
        SELECT 1 FROM jsonb_array_elements_text(v_formatos) AS f(valor)
        WHERE ltrim(lower(btrim(f.valor)),'.')=v_ext
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.puede_leer_archivo_alta_actual(p_nombre text)
RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE v_id uuid;
BEGIN
    IF auth.uid() IS NULL OR public.usuario_esta_activo() IS DISTINCT FROM TRUE
    THEN RETURN false; END IF;
    v_id := public._eaya_operacion_de_archivo(p_nombre);
    RETURN v_id IS NOT NULL AND public.puede_leer_operacion_actual(v_id) IS TRUE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.puede_subir_archivo_alta_actual(p_nombre text)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_id uuid;
    v_cliente uuid;
    v_producto uuid;
BEGIN
    IF auth.uid() IS NULL OR public.usuario_esta_activo() IS DISTINCT FROM TRUE
       OR current_setting('transaction_isolation') <> 'read committed'
    THEN RETURN false; END IF;
    v_id := public._eaya_operacion_de_archivo(p_nombre);
    IF v_id IS NULL OR public.puede_gestionar_operacion_actual(v_id) IS DISTINCT FROM TRUE
    THEN RETURN false; END IF;
    SELECT lp.cliente_id,lp.producto_id INTO v_cliente,v_producto
    FROM public.lead_producto lp WHERE lp.id=v_id AND lp.estado='pendiente_datos';
    IF NOT FOUND THEN RETURN false; END IF;
    -- Misma llave que reserva y finalizacion. Revalidar despues de esperar.
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
        'eaya:cupo:' || v_cliente::text || ':' || v_producto::text,0::bigint
    ));
    RETURN EXISTS (
        SELECT 1 FROM public.lead_producto lp
        JOIN public.productos_campos c ON c.producto_id=lp.producto_id
        WHERE lp.id=v_id AND lp.estado='pendiente_datos'
          AND public.puede_gestionar_operacion_actual(lp.id) IS TRUE
          AND c.activo IS TRUE AND c.tipo_campo='archivo'
          AND c.codigo=split_part(p_nombre,'/',4)
          AND split_part(p_nombre,'/',5) ~ '^[0-9]+_[A-Za-z0-9._-]+$'
          AND public._eaya_formato_archivo_permitido(p_nombre,c.configuracion)
    );
END;
$function$;

ALTER FUNCTION public._eaya_operacion_de_archivo(text) OWNER TO postgres;
ALTER FUNCTION public._eaya_formato_archivo_permitido(text,jsonb) OWNER TO postgres;
ALTER FUNCTION public.puede_leer_archivo_alta_actual(text) OWNER TO postgres;
ALTER FUNCTION public.puede_subir_archivo_alta_actual(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public._eaya_operacion_de_archivo(text),
    public._eaya_formato_archivo_permitido(text,jsonb)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.puede_leer_archivo_alta_actual(text),
    public.puede_subir_archivo_alta_actual(text)
    FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.puede_leer_archivo_alta_actual(text),
    public.puede_subir_archivo_alta_actual(text) TO authenticated;

-- Proteger documentos existentes: si hay objetos con una ruta incompatible,
-- detener la migracion para revisarlos sin eliminar ni renombrar nada.
DO $preflight$
DECLARE v_invalidos bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM storage.buckets b
        WHERE b.id='lead-producto-archivos' AND b.public IS FALSE
          AND b.file_size_limit=10485760)
    THEN RAISE EXCEPTION 'Revisar configuracion del bucket privado de altas'; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_class
        WHERE oid='storage.objects'::regclass AND relrowsecurity)
    THEN RAISE EXCEPTION 'RLS no habilitado en storage.objects'; END IF;
    SELECT count(*) INTO v_invalidos FROM storage.objects o
    WHERE o.bucket_id='lead-producto-archivos'
      AND public._eaya_operacion_de_archivo(o.name) IS NULL;
    IF v_invalidos>0 THEN
        RAISE EXCEPTION 'Hay % archivos antiguos con ruta/operacion no reconocida. Revisar antes de migrar.',v_invalidos;
    END IF;
END;
$preflight$;

DROP POLICY IF EXISTS "Usuarios autenticados leen archivos de altas" ON storage.objects;
DROP POLICY IF EXISTS "Usuarios autenticados suben archivos de altas" ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_lectura ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_subida ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_restringir_lectura ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_restringir_subida ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_sin_edicion ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_sin_borrado ON storage.objects;
DROP POLICY IF EXISTS eaya_altas_sin_anon ON storage.objects;

CREATE POLICY eaya_altas_lectura ON storage.objects FOR SELECT TO authenticated
USING (bucket_id='lead-producto-archivos');
CREATE POLICY eaya_altas_subida ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id='lead-producto-archivos');

-- Restrictivas para evitar que otra politica permisiva eluda el control;
-- no cambian los permisos de otros buckets.
CREATE POLICY eaya_altas_restringir_lectura ON storage.objects AS RESTRICTIVE
FOR SELECT TO authenticated USING (
    CASE WHEN bucket_id='lead-producto-archivos'
         THEN public.puede_leer_archivo_alta_actual(name) ELSE true END
);
CREATE POLICY eaya_altas_restringir_subida ON storage.objects AS RESTRICTIVE
FOR INSERT TO authenticated WITH CHECK (
    CASE WHEN bucket_id='lead-producto-archivos'
         THEN public.puede_subir_archivo_alta_actual(name) ELSE true END
);
CREATE POLICY eaya_altas_sin_edicion ON storage.objects AS RESTRICTIVE
FOR UPDATE TO authenticated
USING (bucket_id IS DISTINCT FROM 'lead-producto-archivos')
WITH CHECK (bucket_id IS DISTINCT FROM 'lead-producto-archivos');
CREATE POLICY eaya_altas_sin_borrado ON storage.objects AS RESTRICTIVE
FOR DELETE TO authenticated USING (bucket_id IS DISTINCT FROM 'lead-producto-archivos');
CREATE POLICY eaya_altas_sin_anon ON storage.objects AS RESTRICTIVE
FOR ALL TO anon
USING (bucket_id IS DISTINCT FROM 'lead-producto-archivos')
WITH CHECK (bucket_id IS DISTINCT FROM 'lead-producto-archivos');

-- Validar datos contra configuracion vigente. Nunca confiar en los metadatos
-- de archivo del navegador: consultar storage.objects y reconstruirlos.
CREATE OR REPLACE FUNCTION public._eaya_validar_datos_alta(
    p_operacion_id uuid,p_datos jsonb
)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_op record;
    c record;
    v jsonb;
    t text;
    n numeric;
    v_fecha date;
    v_min numeric;
    v_max numeric;
    v_direccion text;
    v_piso text;
    v_depto text;
    v_path text;
    v_ext text;
    v_mime text;
    v_tamano numeric;
    v_meta jsonb;
    v_nombre text;
    v_limit numeric;
    v_ausente boolean;
    v_resultado jsonb := '{}'::jsonb;
BEGIN
    IF public.puede_gestionar_operacion_actual(p_operacion_id) IS DISTINCT FROM TRUE
    THEN RAISE EXCEPTION 'No autorizado para completar esta operacion.' USING ERRCODE='42501'; END IF;
    SELECT lp.cliente_id,lp.producto_id INTO STRICT v_op FROM public.lead_producto lp
    WHERE lp.id=p_operacion_id;
    IF jsonb_typeof(p_datos) IS DISTINCT FROM 'object'
       OR octet_length(p_datos::text)>262144
    THEN RAISE EXCEPTION 'Datos de alta invalidos o demasiado extensos.' USING ERRCODE='22023'; END IF;

    -- Evita que la administracion cambie el conjunto de campos/opciones
    -- mientras se valida. Los lectores concurrentes son compatibles.
    LOCK TABLE public.productos_campos, public.productos_campos_opciones IN SHARE MODE;

    IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_datos) AS k(codigo)
        WHERE NOT EXISTS (SELECT 1 FROM public.productos_campos f
            WHERE f.producto_id=v_op.producto_id AND f.activo AND f.codigo=k.codigo))
    THEN RAISE EXCEPTION 'El alta contiene campos desconocidos o inactivos.' USING ERRCODE='23514'; END IF;

    FOR c IN SELECT f.id,f.codigo,f.nombre,f.tipo_campo,f.obligatorio,f.configuracion
        FROM public.productos_campos f WHERE f.producto_id=v_op.producto_id AND f.activo
        ORDER BY f.orden,f.id
    LOOP
        IF c.tipo_campo NOT IN ('texto','texto_largo','numero','fecha','seleccion',
            'seleccion_multiple','si_no','domicilio','archivo') THEN
            RAISE EXCEPTION 'Tipo de campo no soportado: %.',c.nombre USING ERRCODE='23514';
        END IF;
        v := p_datos->c.codigo;
        v_ausente := v IS NULL OR v='null'::jsonb OR v='""'::jsonb;
        IF c.tipo_campo IN ('texto','texto_largo','numero','fecha','seleccion','si_no')
           AND jsonb_typeof(v)='string' AND btrim(v#>>'{}')=''
        THEN v_ausente := true; END IF;
        IF c.tipo_campo='seleccion_multiple' AND v='[]'::jsonb
        THEN v_ausente := true; END IF;
        IF c.tipo_campo='domicilio' AND jsonb_typeof(v)='object'
           AND NOT EXISTS (SELECT 1 FROM jsonb_object_keys(v) AS k(codigo)
                           WHERE k.codigo NOT IN ('direccion','piso','departamento'))
           AND COALESCE(btrim(v->>'direccion'),'')=''
           AND COALESCE(btrim(v->>'piso'),'')=''
           AND COALESCE(btrim(v->>'departamento'),'')=''
        THEN v_ausente := true; END IF;
        IF v_ausente THEN
            IF c.obligatorio THEN
                RAISE EXCEPTION 'Completa el campo obligatorio: %.',c.nombre USING ERRCODE='23514';
            END IF;
            CONTINUE;
        END IF;

        IF c.tipo_campo IN ('texto','texto_largo') THEN
            IF jsonb_typeof(v)<>'string' THEN
                RAISE EXCEPTION 'Texto invalido: %.',c.nombre USING ERRCODE='23514';
            END IF;
            v := to_jsonb(btrim(v#>>'{}'));

        ELSIF c.tipo_campo='numero' THEN
            IF jsonb_typeof(v) NOT IN ('number','string') THEN
                RAISE EXCEPTION 'Numero invalido: %.',c.nombre USING ERRCODE='23514';
            END IF;
            t := btrim(v#>>'{}');
            IF t !~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$'
               OR length(t)>128 THEN
                RAISE EXCEPTION 'Numero invalido: %.',c.nombre USING ERRCODE='23514';
            END IF;
            BEGIN
                n:=t::numeric;
                v_min:=(c.configuracion->>'minimo')::numeric;
                v_max:=(c.configuracion->>'maximo')::numeric;
            EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
                RAISE EXCEPTION 'Numero o limites invalidos: %.',c.nombre USING ERRCODE='23514';
            END;
            IF v_min::text IN ('NaN','Infinity','-Infinity')
               OR v_max::text IN ('NaN','Infinity','-Infinity')
               OR (v_min IS NOT NULL AND n<v_min) OR (v_max IS NOT NULL AND n>v_max) THEN
                RAISE EXCEPTION 'Numero fuera de los limites configurados: %.',c.nombre USING ERRCODE='23514';
            END IF;
            -- Conservar representacion textual, sin perder precision en JS.
            v := to_jsonb(t);

        ELSIF c.tipo_campo='fecha' THEN
            IF jsonb_typeof(v)<>'string' OR (v#>>'{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN
                RAISE EXCEPTION 'Fecha invalida: %.',c.nombre USING ERRCODE='23514';
            END IF;
            BEGIN
                v_fecha := (v#>>'{}')::date;
            EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN
                RAISE EXCEPTION 'Fecha invalida: %.',c.nombre USING ERRCODE='23514';
            END;
            IF to_char(v_fecha,'YYYY-MM-DD') <> (v#>>'{}') THEN
                RAISE EXCEPTION 'Fecha invalida: %.',c.nombre USING ERRCODE='23514';
            END IF;

        ELSIF c.tipo_campo='seleccion' THEN
            IF jsonb_typeof(v)<>'string' OR NOT EXISTS (
                SELECT 1 FROM public.productos_campos_opciones o
                WHERE o.campo_id=c.id AND o.activo AND o.valor=(v#>>'{}')
            ) THEN RAISE EXCEPTION 'Opcion no permitida: %.',c.nombre USING ERRCODE='23514'; END IF;

        ELSIF c.tipo_campo='seleccion_multiple' THEN
            IF jsonb_typeof(v)<>'array' THEN
                RAISE EXCEPTION 'Seleccion multiple invalida: %.',c.nombre USING ERRCODE='23514';
            END IF;
            IF EXISTS (SELECT 1 FROM jsonb_array_elements(v) AS x(valor)
                WHERE jsonb_typeof(x.valor)<>'string' OR NOT EXISTS (
                    SELECT 1 FROM public.productos_campos_opciones o
                    WHERE o.campo_id=c.id AND o.activo AND o.valor=(x.valor#>>'{}')
                ))
                OR (SELECT count(DISTINCT x.valor) FROM jsonb_array_elements(v) AS x(valor))
                    <> jsonb_array_length(v)
            THEN RAISE EXCEPTION 'Opciones no permitidas o duplicadas: %.',c.nombre USING ERRCODE='23514'; END IF;

        ELSIF c.tipo_campo='si_no' THEN
            IF jsonb_typeof(v)<>'string' OR (v#>>'{}') NOT IN ('si','no') THEN
                RAISE EXCEPTION 'Respuesta si/no invalida: %.',c.nombre USING ERRCODE='23514';
            END IF;

        ELSIF c.tipo_campo='domicilio' THEN
            IF jsonb_typeof(v)<>'object' THEN
                RAISE EXCEPTION 'Domicilio invalido: %.',c.nombre USING ERRCODE='23514';
            END IF;
            IF EXISTS (SELECT 1 FROM jsonb_each(v) x(clave,valor)
                WHERE x.clave NOT IN ('direccion','piso','departamento')
                  OR jsonb_typeof(x.valor) NOT IN ('string','null'))
            THEN RAISE EXCEPTION 'Domicilio invalido: %.',c.nombre USING ERRCODE='23514'; END IF;
            v_direccion:=nullif(btrim(v->>'direccion'),'');
            v_piso:=COALESCE(btrim(v->>'piso'),'');
            v_depto:=COALESCE(btrim(v->>'departamento'),'');
            IF v_direccion IS NULL THEN
                RAISE EXCEPTION 'Completa la direccion: %.',c.nombre USING ERRCODE='23514';
            END IF;
            IF COALESCE(c.configuracion->>'validar_direccion_google','false')='true'
               OR COALESCE(c.configuracion->>'permitir_ingreso_manual','true')='false'
            THEN RAISE EXCEPTION 'El campo % requiere validacion de direccion externa aun no disponible.',c.nombre USING ERRCODE='23514'; END IF;
            -- Piso y departamento se solicitan segun configuracion; no son
            -- obligatorios por separado (puede ser una casa).
            v:=jsonb_build_object('direccion',v_direccion,'piso',
                CASE WHEN c.configuracion->>'solicitar_piso'='true' THEN v_piso ELSE '' END,
                'departamento',CASE WHEN c.configuracion->>'solicitar_departamento'='true'
                    THEN v_depto ELSE '' END);

        ELSIF c.tipo_campo='archivo' THEN
            IF jsonb_typeof(v)<>'object' OR jsonb_typeof(v->'path') IS DISTINCT FROM 'string'
               OR v->>'bucket' IS DISTINCT FROM 'lead-producto-archivos'
            THEN RAISE EXCEPTION 'Archivo invalido: %.',c.nombre USING ERRCODE='23514'; END IF;
            v_path := v->>'path';
            IF public._eaya_operacion_de_archivo(v_path) IS DISTINCT FROM p_operacion_id
               OR split_part(v_path,'/',4)<>c.codigo
               OR NOT public._eaya_formato_archivo_permitido(v_path,c.configuracion)
            THEN RAISE EXCEPTION 'Archivo no autorizado o formato invalido: %.',c.nombre USING ERRCODE='23514'; END IF;
            SELECT o.metadata INTO v_meta FROM storage.objects o
            WHERE o.bucket_id='lead-producto-archivos' AND o.name=v_path;
            IF NOT FOUND OR COALESCE(v_meta->>'size','') !~ '^[0-9]{1,20}$' THEN
                RAISE EXCEPTION 'Archivo inexistente o sin metadatos validos: %.',c.nombre USING ERRCODE='23514';
            END IF;
            v_tamano := (v_meta->>'size')::numeric;
            v_mime := lower(COALESCE(v_meta->>'mimetype',''));
            v_ext := lower(substring(v_path from '[.]([^.]+)$'));
            BEGIN
                v_limit := COALESCE((c.configuracion->>'tamano_maximo_mb')::numeric,10)*1048576;
            EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
                RAISE EXCEPTION 'Limite de archivo invalido: %.',c.nombre USING ERRCODE='23514';
            END;
            IF v_limit::text IN ('NaN','Infinity','-Infinity') OR v_limit<=0
               OR v_tamano<=0 OR v_tamano>least(10485760::numeric,v_limit) OR
               v_mime IS DISTINCT FROM (CASE v_ext WHEN 'pdf' THEN 'application/pdf'
                 WHEN 'png' THEN 'image/png' WHEN 'jpg' THEN 'image/jpeg'
                 WHEN 'jpeg' THEN 'image/jpeg' ELSE NULL END)
            THEN RAISE EXCEPTION 'Tamano o tipo de archivo no permitido: %.',c.nombre USING ERRCODE='23514'; END IF;
            -- Nombre original es descriptivo, nunca se usa para autorizar.
            v_nombre := CASE WHEN jsonb_typeof(v->'nombre')='string'
                THEN nullif(btrim(v->>'nombre'),'') ELSE NULL END;
            v_nombre := left(COALESCE(v_nombre,split_part(v_path,'/',5)),255);
            v := jsonb_build_object('bucket','lead-producto-archivos','path',v_path,
                'nombre',v_nombre,'tipo',v_mime,'tamano',v_tamano);
        ELSE
            RAISE EXCEPTION 'Tipo de campo no soportado: %.',c.nombre USING ERRCODE='23514';
        END IF;
        v_resultado := v_resultado || jsonb_build_object(c.codigo,v);
    END LOOP;
    RETURN v_resultado;
END;
$function$;
ALTER FUNCTION public._eaya_validar_datos_alta(uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public._eaya_validar_datos_alta(uuid,jsonb)
FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.finalizar_operacion_comercial(
    p_operacion_id uuid,p_datos_alta jsonb
)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
SET row_security TO off
AS $function$
DECLARE
    v_usuario uuid := auth.uid();
    v_op record;
    v_prod record;
    v_datos jsonb;
    v_evento uuid;
BEGIN
    IF v_usuario IS NULL OR public.puede_gestionar_operacion_actual(p_operacion_id) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para completar esta operacion.' USING ERRCODE='42501';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'La gestion comercial requiere READ COMMITTED' USING ERRCODE='0A000';
    END IF;
    SELECT lp.cliente_id,lp.producto_id INTO STRICT v_op
    FROM public.lead_producto lp WHERE lp.id=p_operacion_id;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
        'eaya:cupo:' || v_op.cliente_id::text || ':' || v_op.producto_id::text,0::bigint
    ));
    SELECT lp.id,lp.cliente_id,lp.producto_id,lp.sugerencia_id,lp.estado INTO v_op
    FROM public.lead_producto lp WHERE lp.id=p_operacion_id FOR UPDATE;
    IF NOT FOUND OR public.puede_gestionar_operacion_actual(p_operacion_id) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'No autorizado para completar esta operacion.' USING ERRCODE='42501';
    END IF;
    -- Reintento posterior al commit: no reescribe datos ni duplica eventos.
    IF v_op.estado='completado' THEN
        RETURN jsonb_build_object('ok',true,'operacion_id',p_operacion_id,
            'estado','completado','ya_completada',true);
    END IF;
    IF v_op.estado<>'pendiente_datos' THEN
        RAISE EXCEPTION 'La operacion no esta pendiente.' USING ERRCODE='23514';
    END IF;

    SELECT p.nombre,p.requiere_validacion,p.requiere_validacion_crediticia INTO STRICT v_prod
    FROM public.productos p WHERE p.id=v_op.producto_id FOR SHARE;
    -- No asumir una aprobacion crediticia. El hotfix no integra Equifax.
    IF v_prod.requiere_validacion_crediticia IS TRUE THEN
        RAISE EXCEPTION 'La validacion crediticia de esta operacion requiere un circuito de aprobacion aun no habilitado.' USING ERRCODE='23514';
    END IF;
    IF v_prod.requiere_validacion IS TRUE AND NOT EXISTS (
        SELECT 1 FROM public.cliente_verificaciones_identidad vi
        WHERE vi.lead_producto_id=v_op.id AND vi.cliente_id=v_op.cliente_id
          AND vi.status='success'
    ) THEN RAISE EXCEPTION 'Falta verificacion de identidad VU exitosa para esta operacion.' USING ERRCODE='23514'; END IF;

    -- No recalcular cupo comercial: la reserva existente ya lo consumio.
    -- No revalidar asignacion/actividad del producto para una reserva anterior.
    v_datos := public._eaya_validar_datos_alta(p_operacion_id,p_datos_alta);
    IF v_op.sugerencia_id IS NOT NULL THEN
        PERFORM 1 FROM public.clientes_productos_sugeridos s
        WHERE s.id=v_op.sugerencia_id AND s.cliente_id=v_op.cliente_id
          AND s.producto_id=v_op.producto_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'La sugerencia de la operacion no coincide con el cliente y producto.' USING ERRCODE='23514';
        END IF;
    END IF;

    UPDATE public.lead_producto lp SET estado='completado',datos_alta=v_datos,
        updated_by=v_usuario,updated_at=now()
    WHERE lp.id=p_operacion_id AND lp.estado='pendiente_datos';
    IF NOT FOUND THEN RAISE EXCEPTION 'No se pudo confirmar la operacion.' USING ERRCODE='23514'; END IF;
    -- El trigger original de identidad VU sigue validando el UPDATE.
    INSERT INTO public.ofrecimientos_productos AS o(
        cliente_id,producto_id,sugerencia_id,resultado,vigente,created_by,updated_by,updated_at
    ) VALUES(v_op.cliente_id,v_op.producto_id,v_op.sugerencia_id,'venta',true,v_usuario,v_usuario,now())
    ON CONFLICT(cliente_id,producto_id) DO UPDATE SET
        resultado='venta',vigente=true,
        sugerencia_id=COALESCE(EXCLUDED.sugerencia_id,o.sugerencia_id),
        updated_by=v_usuario,updated_at=now();

    IF v_op.sugerencia_id IS NOT NULL THEN
        UPDATE public.clientes_productos_sugeridos s SET estado='venta',
            estado_gestion='ofrecido_interesado',gestionado_por=v_usuario,
            gestionado_at=now(),updated_at=now()
        WHERE s.id=v_op.sugerencia_id AND s.cliente_id=v_op.cliente_id
          AND s.producto_id=v_op.producto_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'No se pudo confirmar la sugerencia.' USING ERRCODE='23514'; END IF;
    END IF;

    INSERT INTO public.cliente_eventos(cliente_id,tipo_evento,titulo,descripcion,
        producto_id,lead_producto_id,usuario_id,datos)
    VALUES(v_op.cliente_id,'venta_completada','Venta completada: '||v_prod.nombre,
        'Se confirmo el alta del producto.',v_op.producto_id,v_op.id,v_usuario,
        jsonb_build_object('resultado','venta','estado','completado','sugerencia_id',v_op.sugerencia_id))
    RETURNING id INTO v_evento;

    IF public.puede_gestionar_cliente_actual(v_op.cliente_id) IS TRUE THEN
        UPDATE public.clientes c SET onboarding_etapa='productos',updated_at=now()
        WHERE c.id=v_op.cliente_id AND c.onboarding_completado IS FALSE;
    END IF;
    RETURN jsonb_build_object('ok',true,'operacion_id',p_operacion_id,
        'estado','completado','ya_completada',false,'evento_id',v_evento);
END;
$function$;
ALTER FUNCTION public.finalizar_operacion_comercial(uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.finalizar_operacion_comercial(uuid,jsonb)
FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.finalizar_operacion_comercial(uuid,jsonb) TO authenticated;

DO $postflight$
DECLARE f text;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'public.finalizar_operacion_comercial(uuid,jsonb)',
        'public.puede_leer_archivo_alta_actual(text)',
        'public.puede_subir_archivo_alta_actual(text)'
    ] LOOP
        IF has_function_privilege('anon',f,'EXECUTE') OR
           has_function_privilege('service_role',f,'EXECUTE') OR
           NOT has_function_privilege('authenticated',f,'EXECUTE') THEN
            RAISE EXCEPTION 'Permisos incorrectos: %',f;
        END IF;
    END LOOP;
    FOREACH f IN ARRAY ARRAY[
        'public._eaya_validar_datos_alta(uuid,jsonb)',
        'public._eaya_operacion_de_archivo(text)',
        'public._eaya_formato_archivo_permitido(text,jsonb)'
    ] LOOP
        IF has_function_privilege('anon',f,'EXECUTE') OR
           has_function_privilege('authenticated',f,'EXECUTE') OR
           has_function_privilege('service_role',f,'EXECUTE') THEN
            RAISE EXCEPTION 'Funcion privada expuesta: %',f;
        END IF;
    END LOOP;
END;
$postflight$;
COMMIT;
