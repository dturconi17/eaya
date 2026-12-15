-- EAYA: seguridad de Storage de imagenes publicas.
-- Requiere migraciones 1-7. No mueve, borra ni modifica archivos o buckets.
-- Las restricciones MIME/tamano se configuran por la API/Dashboard de Storage,
-- no por DML sobre el esquema storage. Ver plan de despliegue.
-- No aplicar en produccion antes de completar QA y plan de despliegue.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_class
        WHERE oid = 'storage.objects'::regclass AND relrowsecurity
    ) THEN RAISE EXCEPTION 'RLS no habilitado en storage.objects'; END IF;
    IF (SELECT count(*) FROM storage.buckets
        WHERE id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web') AND public IS TRUE) <> 9
    THEN RAISE EXCEPTION 'Revisar los nueve buckets publicos antes de migrar'; END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.buckets
        WHERE id='lead-producto-archivos' AND public IS FALSE
          AND file_size_limit=10485760)
    THEN RAISE EXCEPTION 'Revisar bucket privado de altas'; END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_policies
        WHERE schemaname='storage' AND tablename='objects'
          AND policyname='eaya_altas_restringir_lectura' AND permissive='RESTRICTIVE'
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_policies
        WHERE schemaname='storage' AND tablename='objects'
          AND policyname='eaya_altas_restringir_subida' AND permissive='RESTRICTIVE'
    ) THEN RAISE EXCEPTION 'Falta migracion previa de Storage privado'; END IF;
END;
$preflight$;

-- Consultar siempre el perfil real, no claims de rol ni datos del navegador.
CREATE OR REPLACE FUNCTION public.puede_gestionar_imagen_publica_actual(p_bucket_id text)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.activo IS TRUE
          AND (
            (p_bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas')
             AND lower(btrim(p.role)) = 'admin')
            OR (p_bucket_id = 'landings-web'
                AND lower(btrim(p.role)) IN ('admin','gerente'))
          )
    );
$function$;

-- Mantener exactamente el formato existente de lib/uploadAvatar.js:
-- <UUID de auth.uid()>-<Date.now() en ms>.<extension de imagen>.
-- No autorizar por owner_id solamente: no impide ocupar el nombre de otro.
CREATE OR REPLACE FUNCTION public.puede_subir_avatar_actual(p_name text)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.activo IS TRUE
          AND lower(btrim(p.role)) IN ('admin','gerente','supervisor','vendedor')
          AND left(p_name,37) = p.id::text || '-'
          AND substring(p_name FROM 38) ~* '^[0-9]{13}[.](jpg|jpeg|png|webp)$'
          AND p_name !~ '[[:space:]/]'
    );
$function$;

ALTER FUNCTION public.puede_gestionar_imagen_publica_actual(text) OWNER TO postgres;
ALTER FUNCTION public.puede_subir_avatar_actual(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.puede_gestionar_imagen_publica_actual(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.puede_subir_avatar_actual(text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.puede_gestionar_imagen_publica_actual(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.puede_subir_avatar_actual(text) TO authenticated, service_role;

-- Retirar solamente las politicas antiguas identificadas en EAYA.
DROP POLICY IF EXISTS "Administradores pueden actualizar fotos de banderas" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden eliminar fotos de banderas" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden subir fotos de banderas" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden actualizar fotos de canales" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden eliminar fotos de canales" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden subir fotos de canales" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden actualizar fotos de productos" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden eliminar fotos de productos" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden subir fotos de productos" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden actualizar fotos de puntos de venta" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden eliminar fotos de puntos de venta" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden subir fotos de puntos de venta" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden actualizar fotos de retails" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden eliminar fotos de retails" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden subir fotos de retails" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden actualizar fotos de zonas" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden eliminar fotos de zonas" ON storage.objects;
DROP POLICY IF EXISTS "Administradores pueden subir fotos de zonas" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated users can upload avatars" ON storage.objects;
DROP POLICY IF EXISTS "landings_web_delete" ON storage.objects;
DROP POLICY IF EXISTS "landings_web_insert" ON storage.objects;
DROP POLICY IF EXISTS "landings_web_select" ON storage.objects;
DROP POLICY IF EXISTS "landings_web_update" ON storage.objects;
DROP POLICY IF EXISTS "logos_empresas_authenticated_delete" ON storage.objects;
DROP POLICY IF EXISTS "logos_empresas_authenticated_insert" ON storage.objects;
DROP POLICY IF EXISTS "logos_empresas_authenticated_update" ON storage.objects;
DROP POLICY IF EXISTS "logos_empresas_public_read" ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_lectura ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_subida ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_edicion ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_borrado ON storage.objects;
DROP POLICY IF EXISTS eaya_avatar_subida ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_restringir_lectura ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_restringir_subida ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_restringir_edicion ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_restringir_borrado ON storage.objects;
DROP POLICY IF EXISTS eaya_imagenes_sin_anon ON storage.objects;

-- SELECT de metadata solo para quienes gestionan imagenes (upsert/remove).
-- Una URL publica conocida sigue siendo accesible sin SELECT.
-- Avatars no necesita SELECT: upload sin upsert + getPublicUrl.
CREATE POLICY eaya_imagenes_lectura ON storage.objects
FOR SELECT TO authenticated
USING (bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
       AND public.puede_gestionar_imagen_publica_actual(bucket_id));
CREATE POLICY eaya_imagenes_subida ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
       AND public.puede_gestionar_imagen_publica_actual(bucket_id));
CREATE POLICY eaya_imagenes_edicion ON storage.objects
FOR UPDATE TO authenticated
USING (bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
       AND public.puede_gestionar_imagen_publica_actual(bucket_id))
WITH CHECK (bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
       AND public.puede_gestionar_imagen_publica_actual(bucket_id));
CREATE POLICY eaya_imagenes_borrado ON storage.objects
FOR DELETE TO authenticated
USING (bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
       AND public.puede_gestionar_imagen_publica_actual(bucket_id));
CREATE POLICY eaya_avatar_subida ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (bucket_id='avatars' AND public.puede_subir_avatar_actual(name));

-- Restrictivas: una politica permisiva adicional no abre estos buckets.
-- CASE deja intactos los buckets fuera de este alcance (incluido altas).
CREATE POLICY eaya_imagenes_restringir_lectura ON storage.objects AS RESTRICTIVE
FOR SELECT TO authenticated USING (
    CASE WHEN bucket_id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
         THEN public.puede_gestionar_imagen_publica_actual(bucket_id)
         ELSE true END);
CREATE POLICY eaya_imagenes_restringir_subida ON storage.objects AS RESTRICTIVE
FOR INSERT TO authenticated WITH CHECK (
    CASE WHEN bucket_id='avatars' THEN public.puede_subir_avatar_actual(name)
         WHEN bucket_id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
         THEN public.puede_gestionar_imagen_publica_actual(bucket_id)
         ELSE true END);
CREATE POLICY eaya_imagenes_restringir_edicion ON storage.objects AS RESTRICTIVE
FOR UPDATE TO authenticated
USING (
    CASE WHEN bucket_id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
         THEN public.puede_gestionar_imagen_publica_actual(bucket_id)
         ELSE true END)
WITH CHECK (
    CASE WHEN bucket_id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
         THEN public.puede_gestionar_imagen_publica_actual(bucket_id)
         ELSE true END);
CREATE POLICY eaya_imagenes_restringir_borrado ON storage.objects AS RESTRICTIVE
FOR DELETE TO authenticated USING (
    CASE WHEN bucket_id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
         THEN public.puede_gestionar_imagen_publica_actual(bucket_id)
         ELSE true END);
CREATE POLICY eaya_imagenes_sin_anon ON storage.objects AS RESTRICTIVE
FOR ALL TO anon
USING (bucket_id NOT IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web'))
WITH CHECK (bucket_id NOT IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web'));

DO $postflight$
BEGIN
    IF (SELECT count(*) FROM pg_catalog.pg_policies
        WHERE schemaname='storage' AND tablename='objects'
          AND policyname IN ('eaya_imagenes_lectura','eaya_imagenes_subida','eaya_imagenes_edicion','eaya_imagenes_borrado','eaya_avatar_subida','eaya_imagenes_restringir_lectura','eaya_imagenes_restringir_subida','eaya_imagenes_restringir_edicion','eaya_imagenes_restringir_borrado','eaya_imagenes_sin_anon')) <> 10
    THEN RAISE EXCEPTION 'Faltan politicas de imagenes'; END IF;
    IF (SELECT count(*) FROM pg_catalog.pg_policies
        WHERE schemaname='storage' AND tablename='objects'
          AND policyname IN ('eaya_imagenes_restringir_lectura','eaya_imagenes_restringir_subida','eaya_imagenes_restringir_edicion','eaya_imagenes_restringir_borrado','eaya_imagenes_sin_anon')
          AND permissive='RESTRICTIVE') <> 5
    THEN RAISE EXCEPTION 'Faltan politicas restrictivas de imagenes'; END IF;
    IF has_function_privilege('anon','public.puede_gestionar_imagen_publica_actual(text)','EXECUTE')
       OR has_function_privilege('anon','public.puede_subir_avatar_actual(text)','EXECUTE')
    THEN RAISE EXCEPTION 'Funciones de imagenes expuestas a anon'; END IF;
END;
$postflight$;
COMMIT;
