# QA local EAYA: seguridad comercial, VU y Storage de imagenes.
# Compatible con Windows PowerShell 5.1.
# No lee .env, no usa Supabase, no conecta a produccion, no modifica el repo.
# Usa un cluster PostgreSQL nuevo, datos ficticios y las ocho migraciones exactas.
[CmdletBinding()]
param(
    [string]$RepoRoot = 'C:\Users\Diego\Atraer\eaya-hotfix',
    [string]$PgBin = 'C:\Users\Diego\tools\postgresql17\pgsql\bin',
    [ValidateRange(1024,65535)][int]$Port = 55432
)

$ErrorActionPreference = 'Stop'
if ($Port -in @(5432,54321,54322)) { throw 'Usar un puerto exclusivo para QA local.' }
$RepoRoot = [IO.Path]::GetFullPath($RepoRoot)
$PgBin = [IO.Path]::GetFullPath($PgBin)
$initdb = Join-Path $PgBin 'initdb.exe'
$pgctl = Join-Path $PgBin 'pg_ctl.exe'
$psql = Join-Path $PgBin 'psql.exe'
foreach ($exe in @($initdb,$pgctl,$psql,(Join-Path $PgBin 'postgres.exe'))) {
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Falta $exe" }
}

# Check the exact SQL contents, tolerating only normal Windows line endings.
$migrations = @(
    @{ File='20261214185900_funciones_autorizacion_comercial.sql'; SHA='5d3137e63049c0300f0b825f9a7f0f007df8d510fddd405c46eed0731d375643' },
    @{ File='20261214190000_seguridad_operaciones_comerciales.sql'; SHA='bcb9d8a973fc1618af51d3c016252e1fc744ccd1c4102302992333b160154f51' },
    @{ File='20261214220000_disponibilidad_comercial.sql'; SHA='5734cac7d3f2c0df5d21517a0b5c436ca4462bf2095057658c9dd19dc6f5dda3' },
    @{ File='20261214230000_ofrecimientos_inicio_operacion.sql'; SHA='2c1125ed67afd1dc19f6d123dafc1d1edd9b62b8e2343aa378a44978d6cb1c7f' },
    @{ File='20261215000000_finalizacion_comercial_storage.sql'; SHA='6d152f0f772866ef2f3da346d225d3a4e8217aeba7a4c22e78c1dbeffe9fd4c2' },
    @{ File='20261215010000_cierre_escrituras_comerciales.sql'; SHA='53af3f4fc6670529e25678993a59de5945f3ad01d47030c99d3a9ee1c5cb9c0b' },
    @{ File='20261215020000_seguridad_verificaciones_vu.sql'; SHA='0c1c72cecb5e0e83483142c4e69857369e0de2bdc947ffc96c11d77d26172b61' },
    @{ File='20261215030000_seguridad_storage_imagenes.sql'; SHA='13e7ecd418f16204c91ff1e25f6b0c69190a1daa9a3ef5de2257637b4403b808' }
)
$utf8 = New-Object System.Text.UTF8Encoding($false)
$sha = [Security.Cryptography.SHA256]::Create()
try {
    foreach ($m in $migrations) {
        $m.Path = Join-Path (Join-Path $RepoRoot 'supabase\migrations') $m.File
        if (-not (Test-Path -LiteralPath $m.Path -PathType Leaf)) { throw "Falta $($m.Path)" }
        $raw = [IO.File]::ReadAllText($m.Path).Replace("`r`n","`n")
        $digest = ([BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($raw)))).Replace('-','').ToLowerInvariant()
        if ($digest -ne $m.SHA) { throw "Contenido diferente al QA aprobado: $($m.File). No se ejecutara." }
        # Freeze the verified text so changes to the repo cannot affect the run.
        $m.Text = $raw
        Write-Host "OK hash: $($m.File)" -ForegroundColor Green
    }
} finally { $sha.Dispose() }

# Probe loopback only. pg_ctl also refuses to start if the port becomes busy.
$listener = New-Object System.Net.Sockets.TcpListener -ArgumentList @([Net.IPAddress]::Loopback,$Port)
try { $listener.Start() } catch { throw "Puerto local $Port ocupado. Elegir otro con -Port 55433." }
finally { $listener.Stop() }

$work = Join-Path ([IO.Path]::GetTempPath()) ('eaya-pg-qa-' + [Guid]::NewGuid().ToString('N'))
$data = Join-Path $work 'data'
$serverLog = Join-Path $work 'postgres.log'
$pwFile = Join-Path $work 'bootstrap-password.txt'
[void][IO.Directory]::CreateDirectory($work)
$startAttempted = $false
$serverStopped = $false
$passed = 0
$failure = $null
$envBackup = @{}
$envSet = $false
$pgArgs = @('-X','-w','-h','127.0.0.1','-p',"$Port",'-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1')

function Save-Sql([string]$name,[string]$sql) {
    $path = Join-Path $work $name
    [IO.File]::WriteAllText($path,$sql,$utf8)
    return $path
}
function Invoke-PgFile([string]$file) {
    & $psql @pgArgs -f $file
    if ($LASTEXITCODE -ne 0) { throw "psql fallo en $file (codigo $LASTEXITCODE)." }
}
function Invoke-PgScalar([string]$query) {
    $result = & $psql @pgArgs -qAt -c $query
    if ($LASTEXITCODE -ne 0) { throw "No se pudo consultar el PostgreSQL de QA." }
    return (($result -join "`n").Trim())
}
$procs = New-Object System.Collections.Generic.List[System.Diagnostics.Process]
function Start-QaSession([string]$name,[string]$sql) {
    $sqlFile = Save-Sql "$name.sql" $sql
    $outFile = Join-Path $work "$name.out.txt"
    $errFile = Join-Path $work "$name.err.txt"
    $argList = $pgArgs + @('-f', ('"{0}"' -f $sqlFile))
    $proc = Start-Process -FilePath $psql -ArgumentList $argList -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $null = $proc.Handle
    $procs.Add($proc)
    return @{ Process=$proc; Out=$outFile; Err=$errFile; Name=$name }
}
function Wait-QaSession($session,[string]$marker) {
    $proc = $session.Process
    if (-not $proc.WaitForExit(45000)) { throw "Timeout en $($session.Name)." }
    $proc.WaitForExit()
    $proc.Refresh()
    $outText = [IO.File]::ReadAllText($session.Out)
    $errText = [IO.File]::ReadAllText($session.Err)
    $code = $proc.ExitCode
    if ($null -eq $code -or $code -ne 0 -or -not $outText.Contains($marker)) {
        throw "Fallo en $($session.Name). ExitCode=$($proc.ExitCode). Salida: $outText Error: $errText"
    }
}
function Wait-QaCondition([string]$query,[int]$seconds,[string]$label,$session) {
    $until = [DateTime]::UtcNow.AddSeconds($seconds)
    do {
        if ((Invoke-PgScalar $query) -eq 't') { return }
        if ($session.Process.HasExited) {
            throw "$label no observado. La sesion $($session.Name) termino. Ver logs en $work"
        }
        Start-Sleep -Milliseconds 150
    } while ([DateTime]::UtcNow -lt $until)
    throw "Timeout: $label. Ver logs en $work"
}

# Synthetic schema: only the tables/columns used by the approved migrations.
$fixture = @'
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN BYPASSRLS;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
GRANT USAGE ON SCHEMA public,auth TO anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated,service_role,anon;
CREATE TABLE public.canales(id uuid PRIMARY KEY, activo boolean NOT NULL);
CREATE TABLE public.puntos_venta(id uuid PRIMARY KEY, canal_id uuid REFERENCES public.canales, activo boolean NOT NULL);
CREATE TABLE public.profiles(id uuid PRIMARY KEY, role text, activo boolean, supervisor_id uuid, punto_venta_id uuid REFERENCES public.puntos_venta);
CREATE TABLE public.productos(id uuid PRIMARY KEY, activo boolean NOT NULL, maximo_por_cliente integer NOT NULL, requiere_validacion boolean NOT NULL, fecha_inicio date NOT NULL, fecha_fin date);
CREATE TABLE public.producto_puntos_venta(producto_id uuid REFERENCES public.productos, canal_id uuid REFERENCES public.canales, punto_venta_id uuid REFERENCES public.puntos_venta, PRIMARY KEY(producto_id,canal_id,punto_venta_id));
CREATE TABLE public.clientes(id uuid PRIMARY KEY, created_by uuid REFERENCES public.profiles);
CREATE TABLE public.clientes_productos_sugeridos(id uuid PRIMARY KEY, cliente_id uuid REFERENCES public.clientes, producto_id uuid REFERENCES public.productos);
CREATE TABLE public.lead_producto(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    cliente_id uuid NOT NULL REFERENCES public.clientes(id) ON DELETE CASCADE,
    producto_id uuid NOT NULL REFERENCES public.productos(id) ON DELETE CASCADE,
    sugerencia_id uuid REFERENCES public.clientes_productos_sugeridos(id) ON DELETE SET NULL,
    estado text NOT NULL DEFAULT 'pendiente_datos' CHECK (estado IN ('pendiente_datos','completado','cancelado')),
    datos_alta jsonb NOT NULL DEFAULT '{}',
    created_by uuid, updated_by uuid,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.cliente_verificaciones_identidad(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    cliente_id uuid REFERENCES public.clientes,
    lead_producto_id uuid REFERENCES public.lead_producto ON DELETE RESTRICT,
    status text
);
CREATE UNIQUE INDEX lead_producto_pendiente_unico ON public.lead_producto(cliente_id,producto_id) WHERE estado='pendiente_datos';
ALTER TABLE public.lead_producto ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.profiles, public.productos, public.clientes, public.clientes_productos_sugeridos, public.canales, public.puntos_venta, public.producto_puntos_venta TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.lead_producto TO authenticated;
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
CREATE POLICY requerir_usuario_activo ON public.lead_producto AS RESTRICTIVE FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY "Administradores eliminan lead producto" ON public.lead_producto FOR DELETE TO authenticated USING (true);
CREATE POLICY "Autenticados crean lead producto" ON public.lead_producto FOR INSERT TO authenticated WITH CHECK (true);
CREATE POLICY "Autenticados leen lead producto" ON public.lead_producto FOR SELECT TO authenticated USING (true);
CREATE POLICY "Autenticados actualizan lead producto" ON public.lead_producto FOR UPDATE TO authenticated USING (true) WITH CHECK (true);
INSERT INTO public.canales VALUES ('10000000-0000-4000-8000-000000000001',true);
INSERT INTO public.puntos_venta VALUES ('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',true);
INSERT INTO public.profiles VALUES ('30000000-0000-4000-8000-000000000001','vendedor',true,null,'20000000-0000-4000-8000-000000000001');
INSERT INTO public.productos VALUES ('40000000-0000-4000-8000-000000000001',true,1,false,'2020-01-01',null);
INSERT INTO public.producto_puntos_venta VALUES ('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001');
INSERT INTO public.clientes VALUES
('50000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('50000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000001'),
('50000000-0000-4000-8000-000000000003','30000000-0000-4000-8000-000000000001');
-- Datos puramente sinteticos: escenarios legados anteriores a la migracion.
INSERT INTO public.profiles VALUES
('30000000-0000-4000-8000-000000000002','vendedor',true,null,'20000000-0000-4000-8000-000000000001'),
('30000000-0000-4000-8000-000000000003','supervisor',true,null,null),
('30000000-0000-4000-8000-000000000004','gerente',true,null,null),
('30000000-0000-4000-8000-000000000005','admin',true,null,null),
('30000000-0000-4000-8000-000000000006','vendedor',false,null,'20000000-0000-4000-8000-000000000001');
UPDATE public.profiles SET supervisor_id='30000000-0000-4000-8000-000000000003'
WHERE id='30000000-0000-4000-8000-000000000001';
UPDATE public.clientes SET created_by='30000000-0000-4000-8000-000000000002'
WHERE id IN ('50000000-0000-4000-8000-000000000002','50000000-0000-4000-8000-000000000003');
INSERT INTO public.productos VALUES
('40000000-0000-4000-8000-000000000002',true,3,true,'2020-01-01',null),
('40000000-0000-4000-8000-000000000003',false,1,false,'2020-01-01',null),
('40000000-0000-4000-8000-000000000004',false,1,false,'2020-01-01',null),
('40000000-0000-4000-8000-000000000005',true,2,false,'2020-01-01',null),
('40000000-0000-4000-8000-000000000006',true,2,false,'2020-01-01',null),
('40000000-0000-4000-8000-000000000007',true,2,false,'2020-01-01','2020-12-31');
INSERT INTO public.producto_puntos_venta
SELECT p.id,'10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001'
FROM public.productos p WHERE p.id <> '40000000-0000-4000-8000-000000000001';
INSERT INTO public.lead_producto(id,cliente_id,producto_id,estado,created_by,updated_by) VALUES
('60000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','completado','30000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002'),
('60000000-0000-4000-8000-000000000002','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','cancelado','30000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('60000000-0000-4000-8000-000000000003','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000002','pendiente_datos','30000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('60000000-0000-4000-8000-000000000004','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000002','completado','30000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('60000000-0000-4000-8000-000000000005','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000003','pendiente_datos','30000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('60000000-0000-4000-8000-000000000006','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000004','pendiente_datos','30000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002'),
('60000000-0000-4000-8000-000000000007','50000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000001','pendiente_datos','30000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('60000000-0000-4000-8000-000000000008','50000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000002','completado','30000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002'),
('60000000-0000-4000-8000-000000000009','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000006','pendiente_datos','30000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002'),
('60000000-0000-4000-8000-000000000010','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000007','pendiente_datos','30000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001');

-- Extend the known synthetic fixture with only the commercial columns.
ALTER TABLE public.clientes ADD COLUMN onboarding_etapa text NOT NULL DEFAULT 'productos',
ADD COLUMN onboarding_completado boolean NOT NULL DEFAULT false,
ADD COLUMN updated_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE public.productos ADD COLUMN nombre varchar NOT NULL DEFAULT 'Producto QA';
UPDATE public.productos SET nombre='Producto QA '||right(id::text,1);
ALTER TABLE public.clientes_productos_sugeridos
ADD COLUMN estado text NOT NULL DEFAULT 'pendiente' CHECK (estado IN ('pendiente','ofrecido','no_interesado','interesado','venta','descartado')),
ADD COLUMN estado_gestion text NOT NULL DEFAULT 'pendiente',
ADD COLUMN observacion_gestion text,
ADD COLUMN gestionado_por uuid REFERENCES public.profiles,
ADD COLUMN gestionado_at timestamptz,
ADD COLUMN updated_at timestamptz NOT NULL DEFAULT now();
CREATE TABLE public.ofrecimientos_productos (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 cliente_id uuid NOT NULL REFERENCES public.clientes,
 producto_id uuid NOT NULL REFERENCES public.productos,
 sugerencia_id uuid REFERENCES public.clientes_productos_sugeridos,
 resultado text NOT NULL CHECK (resultado IN ('no_ofrecido','no_interesado','interesado','venta')),
 observacion text, vigente boolean NOT NULL DEFAULT true,
 created_by uuid REFERENCES public.profiles, updated_by uuid REFERENCES public.profiles,
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(cliente_id,producto_id)
);
CREATE TABLE public.cliente_eventos (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), cliente_id uuid NOT NULL REFERENCES public.clientes,
 tipo_evento text NOT NULL CHECK (tipo_evento IN ('producto_rechazado','producto_interesado','venta_iniciada','venta_completada')),
 titulo text NOT NULL,descripcion text,producto_id uuid REFERENCES public.productos,
 lead_producto_id uuid REFERENCES public.lead_producto ON DELETE SET NULL,usuario_id uuid REFERENCES public.profiles,
 datos jsonb NOT NULL DEFAULT '{}', fecha_evento timestamptz NOT NULL DEFAULT now(),
 created_at timestamptz NOT NULL DEFAULT now(),
 -- Deliberate failure for rollback tests: does not exist in EAYA.
 CONSTRAINT qa_forzar_error_evento CHECK (producto_id <> '40000000-0000-4000-8000-000000000008')
);
GRANT SELECT ON public.ofrecimientos_productos,public.cliente_eventos TO authenticated;
GRANT ALL ON public.ofrecimientos_productos,public.cliente_eventos TO service_role;
INSERT INTO public.productos(id,activo,maximo_por_cliente,requiere_validacion,fecha_inicio,fecha_fin,nombre) VALUES
('40000000-0000-4000-8000-000000000008',true,1,false,'2020-01-01',null,'Fallo intencional QA'),
('40000000-0000-4000-8000-000000000009',true,1,true,'2020-01-01',null,'Producto VU QA');
INSERT INTO public.producto_puntos_venta
SELECT p.id,'10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001'
FROM public.productos p WHERE p.id IN (
 '40000000-0000-4000-8000-000000000008','40000000-0000-4000-8000-000000000009'
);
INSERT INTO public.clientes_productos_sugeridos(id,cliente_id,producto_id) VALUES
('80000000-0000-4000-8000-000000000005','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000005'),
('80000000-0000-4000-8000-000000000008','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000008');
INSERT INTO public.ofrecimientos_productos(cliente_id,producto_id,resultado,observacion,created_by,updated_by)
VALUES ('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','venta','Historico',
'30000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002');

-- Extra synthetic fixture for dynamic fields and storage policies.
ALTER TABLE public.productos ADD COLUMN requiere_validacion_crediticia boolean NOT NULL DEFAULT false;
INSERT INTO public.productos(id,activo,maximo_por_cliente,requiere_validacion,fecha_inicio,nombre,requiere_validacion_crediticia) VALUES
('40000000-0000-4000-8000-000000000010',true,1,false,'2020-01-01','Fallo final QA',false),
('40000000-0000-4000-8000-000000000011',true,1,false,'2020-01-01','Credito QA',true);
INSERT INTO public.producto_puntos_venta
SELECT p.id,'10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001'
FROM public.productos p WHERE p.id IN ('40000000-0000-4000-8000-000000000010','40000000-0000-4000-8000-000000000011');
ALTER TABLE public.cliente_eventos ADD CONSTRAINT qa_forzar_error_final CHECK
(NOT (producto_id='40000000-0000-4000-8000-000000000010' AND tipo_evento='venta_completada'));
CREATE TABLE public.productos_campos(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),producto_id uuid NOT NULL REFERENCES public.productos,
 nombre text NOT NULL,codigo text NOT NULL,tipo_campo text NOT NULL,obligatorio boolean NOT NULL,
 orden integer NOT NULL DEFAULT 0,activo boolean NOT NULL DEFAULT true,configuracion jsonb NOT NULL DEFAULT '{}',
 UNIQUE(producto_id,codigo));
CREATE TABLE public.productos_campos_opciones(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),campo_id uuid NOT NULL REFERENCES public.productos_campos,
 valor text NOT NULL,activo boolean NOT NULL DEFAULT true);
INSERT INTO public.productos_campos(producto_id,nombre,codigo,tipo_campo,obligatorio,configuracion)
SELECT '40000000-0000-4000-8000-000000000005',codigo,codigo,tipo,obligatorio,cfg::jsonb
FROM (VALUES
 ('txt','texto',true,'{}'),
 ('long','texto_largo',false,'{}'),
 ('num','numero',true,'{"minimo":0,"maximo":0}'),
 ('fecha','fecha',true,'{}'),
 ('sel','seleccion',true,'{}'),
 ('mult','seleccion_multiple',false,'{}'),
 ('sn','si_no',true,'{}'),
 ('dom','domicilio',true,'{"solicitar_piso":true,"solicitar_departamento":true,"validar_direccion_google":false,"permitir_ingreso_manual":true}'),
 ('doc','archivo',true,'{"formatos":["pdf"],"tamano_maximo_mb":5}')
) AS t(codigo,tipo,obligatorio,cfg);
INSERT INTO public.productos_campos_opciones(campo_id,valor,activo)
SELECT c.id,o.valor,o.activo FROM public.productos_campos c
JOIN (VALUES ('sel','ok',true),('sel','inactiva',false),('mult','x',true),('mult','y',true)) o(codigo,valor,activo)
ON c.codigo=o.codigo;

-- Only metadata is simulated. No file bytes or Supabase Storage API.
CREATE SCHEMA storage;
GRANT USAGE ON SCHEMA storage TO anon,authenticated,service_role;
CREATE TABLE storage.buckets(id text PRIMARY KEY,public boolean NOT NULL,file_size_limit bigint,allowed_mime_types text[]);
CREATE TABLE storage.objects(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),bucket_id text REFERENCES storage.buckets,
 name text NOT NULL,metadata jsonb,UNIQUE(bucket_id,name));
INSERT INTO storage.buckets VALUES ('lead-producto-archivos',false,10485760,null),('otros',true,null,null);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
GRANT SELECT,INSERT,UPDATE,DELETE ON storage.objects TO authenticated,anon;
CREATE POLICY "Usuarios autenticados leen archivos de altas" ON storage.objects FOR SELECT TO authenticated USING (bucket_id='lead-producto-archivos');
CREATE POLICY "Usuarios autenticados suben archivos de altas" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='lead-producto-archivos');
-- Broad policies intentionally challenge new restrictive rules.
CREATE POLICY qa_permisiva ON storage.objects FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY qa_anon_permisiva ON storage.objects FOR SELECT TO anon USING (true);
INSERT INTO storage.objects(bucket_id,name,metadata)
SELECT 'lead-producto-archivos',cliente_id::text||'/'||producto_id::text||'/'||id::text||'/doc/123_legado.pdf',
 '{"size":1000,"mimetype":"application/pdf"}'
FROM public.lead_producto WHERE id IN ('60000000-0000-4000-8000-000000000005','60000000-0000-4000-8000-000000000006');
INSERT INTO storage.objects(bucket_id,name) VALUES ('otros','qa.txt');

-- Storage public synthetic catalog and legacy avatars. No real files.
INSERT INTO storage.buckets (id,public,file_size_limit,allowed_mime_types) VALUES
('avatars',true,null,null), ('banderas',true,null,null), ('canales',true,null,null), ('logos-empresas',true,null,null), ('productos',true,5242880,ARRAY['image/jpeg','image/png','image/webp']), ('puntos-venta',true,null,null), ('retails',true,null,null), ('zonas',true,null,null), ('landings-web',true,null,null);
INSERT INTO storage.objects(bucket_id,name,metadata)
SELECT id,'qa/legacy.jpg','{"size":1000,"mimetype":"image/jpeg"}'::jsonb FROM storage.buckets
WHERE id IN ('banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web');
INSERT INTO storage.objects(bucket_id,name,metadata) VALUES
('avatars','30000000-0000-4000-8000-000000000001-1760000000000.jpg','{"size":5316280,"mimetype":"image/jpeg"}'),
('avatars','legado-sin-propietario.jpg','{"size":5000,"mimetype":"image/jpeg"}');
CREATE POLICY "Administradores pueden actualizar fotos de banderas" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='banderas') WITH CHECK (bucket_id='banderas');
CREATE POLICY "Administradores pueden eliminar fotos de banderas" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='banderas') ;
CREATE POLICY "Administradores pueden subir fotos de banderas" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='banderas');
CREATE POLICY "Administradores pueden actualizar fotos de canales" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='canales') WITH CHECK (bucket_id='canales');
CREATE POLICY "Administradores pueden eliminar fotos de canales" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='canales') ;
CREATE POLICY "Administradores pueden subir fotos de canales" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='canales');
CREATE POLICY "Administradores pueden actualizar fotos de productos" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='productos') WITH CHECK (bucket_id='productos');
CREATE POLICY "Administradores pueden eliminar fotos de productos" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='productos') ;
CREATE POLICY "Administradores pueden subir fotos de productos" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='productos');
CREATE POLICY "Administradores pueden actualizar fotos de puntos de venta" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='puntos-venta') WITH CHECK (bucket_id='puntos-venta');
CREATE POLICY "Administradores pueden eliminar fotos de puntos de venta" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='puntos-venta') ;
CREATE POLICY "Administradores pueden subir fotos de puntos de venta" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='puntos-venta');
CREATE POLICY "Administradores pueden actualizar fotos de retails" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='retails') WITH CHECK (bucket_id='retails');
CREATE POLICY "Administradores pueden eliminar fotos de retails" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='retails') ;
CREATE POLICY "Administradores pueden subir fotos de retails" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='retails');
CREATE POLICY "Administradores pueden actualizar fotos de zonas" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='zonas') WITH CHECK (bucket_id='zonas');
CREATE POLICY "Administradores pueden eliminar fotos de zonas" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='zonas') ;
CREATE POLICY "Administradores pueden subir fotos de zonas" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='zonas');

CREATE POLICY "Authenticated users can upload avatars" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='avatars');
CREATE POLICY landings_web_delete ON storage.objects FOR DELETE TO authenticated USING (bucket_id='landings-web');
CREATE POLICY landings_web_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='landings-web');
CREATE POLICY landings_web_select ON storage.objects FOR SELECT TO authenticated USING (bucket_id='landings-web');
CREATE POLICY landings_web_update ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='landings-web') WITH CHECK (bucket_id='landings-web');
CREATE POLICY logos_empresas_authenticated_delete ON storage.objects FOR DELETE TO authenticated USING (bucket_id='logos-empresas');
CREATE POLICY logos_empresas_authenticated_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='logos-empresas');
CREATE POLICY logos_empresas_authenticated_update ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='logos-empresas') WITH CHECK (bucket_id='logos-empresas');
CREATE POLICY logos_empresas_public_read ON storage.objects FOR SELECT TO public USING (bucket_id='logos-empresas');
-- Intentionally simulate a future overly broad anon policy on all commands.
CREATE POLICY qa_anon_amplia_imagenes ON storage.objects FOR ALL TO anon USING (true) WITH CHECK (true);


-- Synthetic questionnaire and legacy table, including accidental grants.
ALTER TABLE public.clientes_productos_sugeridos ALTER COLUMN id SET DEFAULT gen_random_uuid(),
 ADD COLUMN origen text NOT NULL DEFAULT 'trigger', ADD COLUMN created_by uuid;
CREATE TABLE public.preguntas_interes(id uuid PRIMARY KEY, tipo_pregunta text NOT NULL, tipo_respuesta text NOT NULL, configuracion jsonb NOT NULL DEFAULT '{}', activo boolean NOT NULL DEFAULT true);
CREATE TABLE public.preguntas_producto_triggers(id uuid PRIMARY KEY,pregunta_id uuid REFERENCES public.preguntas_interes,producto_id uuid REFERENCES public.productos,valor_disparador jsonb NOT NULL,activo boolean NOT NULL DEFAULT true);
CREATE TABLE public.clientes_respuestas(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),cliente_id uuid REFERENCES public.clientes,pregunta_id uuid REFERENCES public.preguntas_interes,respuesta jsonb,observacion text,vigente boolean NOT NULL DEFAULT true,created_by uuid,updated_by uuid,updated_at timestamptz DEFAULT now(),UNIQUE(cliente_id,pregunta_id));
CREATE TABLE public.clientes_productos_sugeridos_motivos(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),sugerencia_id uuid REFERENCES public.clientes_productos_sugeridos ON DELETE CASCADE,trigger_id uuid REFERENCES public.preguntas_producto_triggers,pregunta_id uuid REFERENCES public.preguntas_interes,valor_respuesta numeric,UNIQUE(sugerencia_id,trigger_id,pregunta_id),CHECK(trigger_id <> '91000000-0000-4000-8000-000000000007'));
CREATE TABLE public.lead_productos(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),lead_id uuid,producto_id uuid,estado text NOT NULL DEFAULT 'iniciado');
DO $f$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['clientes_respuestas','clientes_productos_sugeridos','clientes_productos_sugeridos_motivos','ofrecimientos_productos','cliente_eventos','lead_productos'] LOOP
  EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',t);
  EXECUTE format('CREATE POLICY qa_permisiva ON public.%I TO authenticated USING (true) WITH CHECK (true)',t);
  EXECUTE format('GRANT SELECT,INSERT,UPDATE,DELETE ON public.%I TO authenticated',t);
  EXECUTE format('GRANT ALL ON public.%I TO service_role',t);
 END LOOP;
END;
$f$;
GRANT INSERT(id),UPDATE(id) ON public.ofrecimientos_productos TO authenticated;
GRANT SELECT(id),UPDATE(id) ON public.lead_productos TO authenticated;
INSERT INTO public.preguntas_interes VALUES
('90000000-0000-4000-8000-000000000001','perfil','binaria','{}',true),
('90000000-0000-4000-8000-000000000002','trigger_producto','ternaria','{}',true),
('90000000-0000-4000-8000-000000000003','perfil','texto','{}',true),
('90000000-0000-4000-8000-000000000004','perfil','texto_largo','{}',true),
('90000000-0000-4000-8000-000000000005','perfil','numero','{"minimo":0,"maximo":10}',true),
('90000000-0000-4000-8000-000000000006','perfil','fecha','{}',true),
('90000000-0000-4000-8000-000000000007','perfil','seleccion','{"opciones":["a","b"]}',true),
('90000000-0000-4000-8000-000000000008','perfil','seleccion_multiple','{"opciones":["a","b"]}',true),
('90000000-0000-4000-8000-000000000009','trigger_producto','binaria','{}',true),
('90000000-0000-4000-8000-000000000010','perfil','binaria','{}',false);
INSERT INTO public.preguntas_producto_triggers VALUES
('91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000005','1',true),
('91000000-0000-4000-8000-000000000002','90000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000005','"0"',true),
('91000000-0000-4000-8000-000000000003','90000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000009','0',true),
('91000000-0000-4000-8000-000000000004','90000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000003','0',true),
('91000000-0000-4000-8000-000000000005','90000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000006','1',false),
('91000000-0000-4000-8000-000000000006','90000000-0000-4000-8000-000000000009','40000000-0000-4000-8000-000000000003','1',true),
('91000000-0000-4000-8000-000000000007','90000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000010','-1',true);

-- VU synthetic schema matches current diagnostics. No external API.
ALTER TABLE public.cliente_verificaciones_identidad
 ALTER COLUMN cliente_id SET NOT NULL,
 ALTER COLUMN status SET NOT NULL,
 ALTER COLUMN status SET DEFAULT 'pending',
 ADD COLUMN verification_id uuid NOT NULL UNIQUE,
 ADD COLUMN link_id uuid NOT NULL UNIQUE,
 ADD COLUMN link_url text NOT NULL,
 ADD COLUMN step text,
 ADD COLUMN tipo text DEFAULT 'FULL FLOW',
 ADD COLUMN created_by uuid REFERENCES public.profiles,
 ADD COLUMN vu_created_at timestamptz,
 ADD COLUMN vu_updated_at timestamptz,
 ADD COLUMN expires_at timestamptz,
 ADD COLUMN created_at timestamptz NOT NULL DEFAULT now(),
 ADD COLUMN updated_at timestamptz NOT NULL DEFAULT now(),
 ADD CHECK (status IN ('pending','started','success','rejected'));
CREATE UNIQUE INDEX idx_vu_una_verificacion_por_operacion ON public.cliente_verificaciones_identidad(lead_producto_id) WHERE lead_producto_id IS NOT NULL;
CREATE TABLE public.vu_solicitudes_generacion(
 lead_producto_id uuid PRIMARY KEY REFERENCES public.lead_producto ON DELETE RESTRICT,
 estado text NOT NULL DEFAULT 'generando' CHECK(estado IN ('generando','generado','requiere_revision')),
 created_by uuid REFERENCES public.profiles,
 created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.cliente_verificaciones_identidad ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vu_solicitudes_generacion ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.vu_solicitudes_generacion TO service_role;
-- A historical successful verification, untouched by migration 7.
INSERT INTO public.cliente_verificaciones_identidad(id,cliente_id,lead_producto_id,verification_id,link_id,link_url,status,step,created_by)
VALUES('a0000000-0000-4000-8000-000000000004','50000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000004',
 'b0000000-0000-4000-8000-000000000004','c0000000-0000-4000-8000-000000000004','https://vu.example.invalid/historico','success','fin','30000000-0000-4000-8000-000000000001');
INSERT INTO public.vu_solicitudes_generacion(lead_producto_id,estado,created_by)
VALUES('60000000-0000-4000-8000-000000000004','generado','30000000-0000-4000-8000-000000000001');

'@

$qaSql = @'
BEGIN;
SET LOCAL statement_timeout = '45s';
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE
    c1 uuid := '50000000-0000-4000-8000-000000000001';
    c2 uuid := '50000000-0000-4000-8000-000000000002';
    c3 uuid := '50000000-0000-4000-8000-000000000003';
    a uuid := '30000000-0000-4000-8000-000000000001';
    supervisor uuid := '30000000-0000-4000-8000-000000000003';
    gerente uuid := '30000000-0000-4000-8000-000000000004';
    admin uuid := '30000000-0000-4000-8000-000000000005';
    inactivo uuid := '30000000-0000-4000-8000-000000000006';
    p1 uuid := '40000000-0000-4000-8000-000000000001';
    p2 uuid := '40000000-0000-4000-8000-000000000002';
    p3 uuid := '40000000-0000-4000-8000-000000000003';
    p4 uuid := '40000000-0000-4000-8000-000000000004';
    p5 uuid := '40000000-0000-4000-8000-000000000005';
    p6 uuid := '40000000-0000-4000-8000-000000000006';
    p7 uuid := '40000000-0000-4000-8000-000000000007';
    r record;
    n int := 0;
BEGIN
    PERFORM set_config('request.jwt.claim.sub',a::text,true);

    -- 1. Count all historical completed sales, even those hidden by RLS;
    -- cancelled operations do not count.
    IF EXISTS (SELECT 1 FROM public.lead_producto
        WHERE id='60000000-0000-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'QA invalido: venta ajena visible por RLS';
    END IF;
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p1;
    IF NOT (r.contrataciones_completadas=1 AND r.reservas_pendientes=0
        AND r.cupos_disponibles=0 AND r.puede_iniciar IS FALSE
        AND r.motivo='maximo_alcanzado') IS TRUE THEN
        RAISE EXCEPTION 'FALLO 1 - cupo historico/venta ajena/cancelado: %',r;
    END IF;
    n:=n+1;

    -- 2. Pending reserves capacity even if a separate quota remains.
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p2;
    IF NOT (r.contrataciones_completadas=1 AND r.reservas_pendientes=1
        AND r.cupos_disponibles=1 AND r.puede_iniciar IS FALSE
        AND r.puede_continuar IS TRUE AND r.requiere_validacion IS TRUE
        AND r.operacion_pendiente_id='60000000-0000-4000-8000-000000000003'::uuid) IS TRUE THEN
        RAISE EXCEPTION 'FALLO 2 - recuperacion de reserva: %',r;
    END IF;
    n:=n+1;

    -- 3. Inactive product can continue its existing reservation.
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p3;
    IF NOT (r.producto_activo IS FALSE AND r.cupos_disponibles=0
        AND r.puede_iniciar IS FALSE AND r.puede_continuar IS TRUE) IS TRUE THEN
        RAISE EXCEPTION 'FALLO 3 - reserva producto inactivo: %',r;
    END IF;
    n:=n+1;

    -- 4. Inactive product with no visible operation is not returned.
    IF EXISTS (SELECT 1 FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p4) THEN
        RAISE EXCEPTION 'FALLO 4 - producto inactivo y operacion ajena expuestos';
    END IF;
    n:=n+1;

    -- 5. Authorized assigned product with available quota.
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p5;
    IF NOT (r.contrataciones_completadas=0 AND r.reservas_pendientes=0
        AND r.cupos_disponibles=2 AND r.puede_iniciar IS TRUE
        AND r.puede_continuar IS FALSE AND r.motivo='disponible') IS TRUE THEN
        RAISE EXCEPTION 'FALLO 5 - producto disponible: %',r;
    END IF;
    n:=n+1;

    -- 6. Foreign reservation is counted in client scope but ID is private.
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p6;
    IF NOT (r.reservas_pendientes=1 AND r.cupos_disponibles=1
        AND r.operacion_pendiente_id IS NULL AND r.puede_iniciar IS FALSE
        AND r.puede_continuar IS FALSE AND r.motivo='reserva_no_gestionable') IS TRUE THEN
        RAISE EXCEPTION 'FALLO 6 - reserva ajena: %',r;
    END IF;
    n:=n+1;

    -- 7. An expired product can continue an authorized legacy reservation.
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p7;
    IF NOT (r.producto_vigente IS FALSE AND r.puede_iniciar IS FALSE
        AND r.puede_continuar IS TRUE) IS TRUE THEN
        RAISE EXCEPTION 'FALLO 7 - producto vencido: %',r;
    END IF;
    n:=n+1;

    -- 8. Reassigned client: only the authorized reservation, no counts.
    IF (SELECT count(*) FROM public.consultar_disponibilidad_comercial(c2)) <> 1 THEN
        RAISE EXCEPTION 'FALLO 8 - cliente reasignado: catalogo/historial expuesto';
    END IF;
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c2) WHERE producto_id=p1;
    IF NOT (r.contrataciones_completadas IS NULL AND r.reservas_pendientes IS NULL
        AND r.cupos_disponibles IS NULL AND r.puede_iniciar IS FALSE
        AND r.puede_continuar IS TRUE
        AND r.operacion_pendiente_id='60000000-0000-4000-8000-000000000007'::uuid) IS TRUE THEN
        RAISE EXCEPTION 'FALLO 8 - reserva reasignada: %',r;
    END IF;
    n:=n+1;

    -- 9. Completely foreign client is denied.
    BEGIN
        PERFORM 1 FROM public.consultar_disponibilidad_comercial(c3);
        RAISE EXCEPTION 'FALLO 9 - cliente ajeno permitido';
    EXCEPTION WHEN insufficient_privilege THEN
        IF SQLERRM <> 'No autorizado para consultar disponibilidad comercial.' THEN RAISE; END IF;
    END;
    n:=n+1;

    -- 10. Nonexistent client gives the same denial.
    BEGIN
        PERFORM 1 FROM public.consultar_disponibilidad_comercial('99999999-9999-4999-8999-999999999999');
        RAISE EXCEPTION 'FALLO 10 - cliente inexistente permitido';
    EXCEPTION WHEN insufficient_privilege THEN
        IF SQLERRM <> 'No autorizado para consultar disponibilidad comercial.' THEN RAISE; END IF;
    END;
    n:=n+1;

    -- 11. Current supervisor sees team reservation, cannot initiate without PDV.
    PERFORM set_config('request.jwt.claim.sub',supervisor::text,true);
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p2;
    IF NOT (r.puede_continuar IS TRUE AND r.puede_iniciar IS FALSE
        AND r.operacion_pendiente_id='60000000-0000-4000-8000-000000000003'::uuid) IS TRUE THEN
        RAISE EXCEPTION 'FALLO 11 - supervisor: %',r;
    END IF;
    n:=n+1;

    -- 12. Gerente has historical read access only, no reservation IDs.
    PERFORM set_config('request.jwt.claim.sub',gerente::text,true);
    IF NOT EXISTS (SELECT 1 FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p4)
       OR EXISTS (SELECT 1 FROM public.consultar_disponibilidad_comercial(c1)
          WHERE puede_iniciar OR puede_continuar OR operacion_pendiente_id IS NOT NULL
              OR motivo IS DISTINCT FROM 'solo_lectura') THEN
        RAISE EXCEPTION 'FALLO 12 - gerente';
    END IF;
    n:=n+1;

    -- 13. Admin without PDV can manage an existing reservation, not open new.
    PERFORM set_config('request.jwt.claim.sub',admin::text,true);
    SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c1) WHERE producto_id=p4;
    IF NOT (r.puede_continuar IS TRUE AND r.puede_iniciar IS FALSE) IS TRUE
       OR EXISTS (SELECT 1 FROM public.consultar_disponibilidad_comercial(c1) WHERE puede_iniciar) THEN
        RAISE EXCEPTION 'FALLO 13 - admin sin PDV';
    END IF;
    n:=n+1;

    -- 14. Inactive user (even with real JWT identity) denied.
    PERFORM set_config('request.jwt.claim.sub',inactivo::text,true);
    BEGIN
        PERFORM 1 FROM public.consultar_disponibilidad_comercial(c1);
        RAISE EXCEPTION 'FALLO 14 - usuario inactivo permitido';
    EXCEPTION WHEN insufficient_privilege THEN
        IF SQLERRM <> 'No autorizado para consultar disponibilidad comercial.' THEN RAISE; END IF;
    END;
    n:=n+1;

    -- 15. Missing JWT identity denied even with authenticated SQL role.
    PERFORM set_config('request.jwt.claim.sub','',true);
    BEGIN
        PERFORM 1 FROM public.consultar_disponibilidad_comercial(c1);
        RAISE EXCEPTION 'FALLO 15 - sin identidad permitido';
    EXCEPTION WHEN insufficient_privilege THEN
        IF SQLERRM <> 'No autorizado para consultar disponibilidad comercial.' THEN RAISE; END IF;
    END;
    n:=n+1;

    -- 16. Anonymous and service roles cannot invoke the RPC directly.
    IF has_function_privilege('anon','public.consultar_disponibilidad_comercial(uuid)','EXECUTE')
       OR has_function_privilege('service_role','public.consultar_disponibilidad_comercial(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'FALLO 16 - permisos de ejecucion';
    END IF;
    n:=n+1;

    IF n <> 16 THEN RAISE EXCEPTION 'Pruebas incompletas: %',n; END IF;
END;
$qa$;
RESET ROLE;
DO $integridad$
BEGIN
    IF (SELECT count(*) FROM public.lead_producto) <> 10
       OR (SELECT count(*) FROM public.lead_producto WHERE estado='completado') <> 3
       OR (SELECT count(*) FROM public.lead_producto WHERE estado='pendiente_datos') <> 6
       OR (SELECT count(*) FROM public.lead_producto WHERE estado='cancelado') <> 1
    THEN RAISE EXCEPTION 'FALLO 17 - se modificaron datos'; END IF;
END;
$integridad$;
SELECT 'OK - 17/17 PRUEBAS DE DISPONIBILIDAD SUPERADAS' AS resultado;
ROLLBACK;

'@

$qaTx = @'
BEGIN;
SET LOCAL statement_timeout = '45s';
SET LOCAL ROLE authenticated;

DO $qa$
DECLARE
 c1 uuid := '50000000-0000-4000-8000-000000000001';
 c2 uuid := '50000000-0000-4000-8000-000000000002';
 c3 uuid := '50000000-0000-4000-8000-000000000003';
 a uuid := '30000000-0000-4000-8000-000000000001';
 b uuid := '30000000-0000-4000-8000-000000000002';
 gerente uuid := '30000000-0000-4000-8000-000000000004';
 inactivo uuid := '30000000-0000-4000-8000-000000000006';
 p1 uuid := '40000000-0000-4000-8000-000000000001';
 p2 uuid := '40000000-0000-4000-8000-000000000002';
 p3 uuid := '40000000-0000-4000-8000-000000000003';
 p5 uuid := '40000000-0000-4000-8000-000000000005';
 p6 uuid := '40000000-0000-4000-8000-000000000006';
 p8 uuid := '40000000-0000-4000-8000-000000000008';
 p9 uuid := '40000000-0000-4000-8000-000000000009';
 s5 uuid := '80000000-0000-4000-8000-000000000005';
 s8 uuid := '80000000-0000-4000-8000-000000000008';
 v jsonb;
 op uuid;
 opvu uuid;
 n int := 0;
 actor uuid;
BEGIN
 PERFORM set_config('request.jwt.claim.sub',a::text,true);

 -- 1. Interest: offering + suggestion + event, no operation.
 v := public.registrar_resultado_ofrecimiento(c1,p5,'interesado',s5,' Interes QA ');
 IF NOT ((v->>'resultado_vigente')='interesado') IS TRUE
 OR NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p5 AND resultado='interesado' AND observacion='Interes QA' AND created_by=a AND updated_by=a)
 OR NOT EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s5 AND estado='interesado' AND estado_gestion='ofrecido_interesado' AND gestionado_por=a)
 OR NOT EXISTS (SELECT 1 FROM public.cliente_eventos WHERE cliente_id=c1 AND producto_id=p5 AND tipo_evento='producto_interesado' AND usuario_id=a AND lead_producto_id IS NULL)
 OR EXISTS (SELECT 1 FROM public.lead_producto WHERE cliente_id=c1 AND producto_id=p5)
 THEN RAISE EXCEPTION 'FALLO 1 - interes'; END IF;
 n:=n+1;

 -- 2. Rejection updates current offering and suggestion, without sale.
 v := public.registrar_resultado_ofrecimiento(c1,p5,'no_interesado',s5,'Rechazo QA');
 IF NOT ((v->>'resultado_vigente')='no_interesado') IS TRUE
 OR NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p5 AND resultado='no_interesado' AND created_by=a)
 OR NOT EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s5 AND estado='no_interesado' AND estado_gestion='ofrecido_sin_interes')
 OR (SELECT count(*) FROM public.cliente_eventos WHERE cliente_id=c1 AND producto_id=p5)<>2
 THEN RAISE EXCEPTION 'FALLO 2 - rechazo'; END IF;
 n:=n+1;

 -- 3. A sale result cannot be submitted as an offering.
 BEGIN
  PERFORM public.registrar_resultado_ofrecimiento(c1,p5,'venta',s5);
  RAISE EXCEPTION 'FALLO 3 - venta manual permitida';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 n:=n+1;

 -- 4. Wrong suggestion cannot be used to register an offering.
 BEGIN
  PERFORM public.registrar_resultado_ofrecimiento(c1,p5,'interesado',s8);
  RAISE EXCEPTION 'FALLO 4 - sugerencia ajena';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF (SELECT count(*) FROM public.cliente_eventos WHERE cliente_id=c1 AND producto_id=p5)<>2
 THEN RAISE EXCEPTION 'FALLO 4 - evento residual'; END IF;
 n:=n+1;

 -- 5. Wrong suggestion cannot be used to create a reservation.
 BEGIN
  PERFORM public.iniciar_operacion_comercial(c1,p5,s8);
  RAISE EXCEPTION 'FALLO 5 - reserva con sugerencia ajena';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF EXISTS (SELECT 1 FROM public.lead_producto WHERE cliente_id=c1 AND producto_id=p5)
 THEN RAISE EXCEPTION 'FALLO 5 - reserva residual'; END IF;
 n:=n+1;

 -- 6. Foreign customer: neither offered result nor creation authorized.
 BEGIN
  PERFORM public.registrar_resultado_ofrecimiento(c3,p5,'interesado');
  RAISE EXCEPTION 'FALLO 6 - ofrecimiento cliente ajeno';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.iniciar_operacion_comercial(c3,p5);
  RAISE EXCEPTION 'FALLO 6 - alta cliente ajeno';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 n:=n+1;

 -- 7/8. Read-only manager / inactive seller cannot write.
 FOREACH actor IN ARRAY ARRAY[gerente,inactivo] LOOP
  PERFORM set_config('request.jwt.claim.sub',actor::text,true);
  BEGIN
   PERFORM public.registrar_resultado_ofrecimiento(c1,p5,'interesado');
   RAISE EXCEPTION 'FALLO 7/8 - ofrecimiento no autorizado';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
   PERFORM public.iniciar_operacion_comercial(c1,p5);
   RAISE EXCEPTION 'FALLO 7/8 - alta no autorizada';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  n:=n+1;
 END LOOP;
 PERFORM set_config('request.jwt.claim.sub',a::text,true);

 -- 9. Initiation creates all related rows atomically, never completed.
 v := public.iniciar_operacion_comercial(c1,p5,s5,'Alta QA');
 op := (v->>'operacion_id')::uuid;
 IF NOT ((v->>'creada')::boolean AND (v->>'requiere_validacion')::boolean IS FALSE) IS TRUE
 OR NOT EXISTS (SELECT 1 FROM public.lead_producto WHERE id=op AND estado='pendiente_datos' AND created_by=a AND sugerencia_id=s5)
 OR NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p5 AND resultado='interesado')
 OR NOT EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s5 AND estado='interesado')
 OR NOT EXISTS (SELECT 1 FROM public.cliente_eventos WHERE lead_producto_id=op AND tipo_evento='venta_iniciada' AND usuario_id=a)
 OR NOT EXISTS (SELECT 1 FROM public.clientes WHERE id=c1 AND onboarding_etapa='alta_producto')
 THEN RAISE EXCEPTION 'FALLO 9 - alta atomica'; END IF;
 n:=n+1;

 -- 10. Retry returns same reservation, no duplicated events and no reassociation.
 v := public.iniciar_operacion_comercial(c1,p5,s8,'Reintento QA');
 IF NOT ((v->>'creada')::boolean IS FALSE AND (v->>'operacion_id')::uuid=op AND (v->>'sugerencia_id')::uuid=s5) IS TRUE
 OR (SELECT count(*) FROM public.cliente_eventos WHERE lead_producto_id=op AND tipo_evento='venta_iniciada')<>1
 OR (SELECT count(*) FROM public.lead_producto WHERE cliente_id=c1 AND producto_id=p5 AND estado='pendiente_datos')<>1
 THEN RAISE EXCEPTION 'FALLO 10 - reserva duplicada'; END IF;
 n:=n+1;

 -- 11. Rejecting a pending operation is not cancellation.
 BEGIN
  PERFORM public.registrar_resultado_ofrecimiento(c1,p5,'no_interesado',s5);
  RAISE EXCEPTION 'FALLO 11 - rechazo de pendiente permitido';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF NOT EXISTS (SELECT 1 FROM public.lead_producto WHERE id=op AND estado='pendiente_datos')
 OR NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p5 AND resultado='interesado')
 THEN RAISE EXCEPTION 'FALLO 11 - reserva/ofrecimiento modificado'; END IF;
 n:=n+1;

 -- 12. Foreign existing reservation ID may not be returned.
 BEGIN
  PERFORM public.iniciar_operacion_comercial(c1,p6);
  RAISE EXCEPTION 'FALLO 12 - reserva ajena recuperada';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 n:=n+1;

 -- 13. Inactive product: recover authorized legacy reservation only.
 v := public.iniciar_operacion_comercial(c1,p3);
 IF NOT ((v->>'creada')::boolean IS FALSE AND (v->>'operacion_id')::uuid='60000000-0000-4000-8000-000000000005'::uuid) IS TRUE
 THEN RAISE EXCEPTION 'FALLO 13 - reserva inactiva'; END IF;
 n:=n+1;

 -- 14. Reassigned client: recover reservation, do not modify client data.
 v := public.iniciar_operacion_comercial(c2,p1);
 IF NOT ((v->>'creada')::boolean IS FALSE AND (v->>'operacion_id')::uuid='60000000-0000-4000-8000-000000000007'::uuid) IS TRUE
 OR NOT EXISTS (SELECT 1 FROM public.clientes WHERE id=c2 AND onboarding_etapa='productos')
 OR EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c2 AND producto_id=p1)
 THEN RAISE EXCEPTION 'FALLO 14 - reserva reasignada'; END IF;
 n:=n+1;

 -- 15. Historical sale consumes quota; no side effects when quota exceeded.
 BEGIN
  PERFORM public.iniciar_operacion_comercial(c1,p1);
  RAISE EXCEPTION 'FALLO 15 - cupo excedido';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM<>'El cliente alcanzo el maximo de contrataciones para este producto.' THEN RAISE; END IF;
 END;
 IF NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p1 AND resultado='venta' AND observacion='Historico')
 OR EXISTS (SELECT 1 FROM public.cliente_eventos WHERE cliente_id=c1 AND producto_id=p1)
 THEN RAISE EXCEPTION 'FALLO 15 - efecto residual'; END IF;
 n:=n+1;

 -- 16. Latest rejection is documented without overwriting historical sale.
 v := public.registrar_resultado_ofrecimiento(c1,p1,'no_interesado',NULL,'Nueva gestion QA');
 IF NOT ((v->>'resultado_vigente')='venta' AND (v->>'resultado_registrado')='no_interesado') IS TRUE
 OR NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p1 AND resultado='venta' AND observacion='Historico' AND created_by=b AND updated_by=a)
 OR NOT EXISTS (SELECT 1 FROM public.cliente_eventos WHERE cliente_id=c1 AND producto_id=p1 AND tipo_evento='producto_rechazado' AND descripcion='Nueva gestion QA')
 THEN RAISE EXCEPTION 'FALLO 16 - historia de venta'; END IF;
 n:=n+1;

 -- 17. Intentional last-mile event failure rolls back reservation, offer, suggestion.
 BEGIN
  PERFORM public.iniciar_operacion_comercial(c1,p8,s8);
  RAISE EXCEPTION 'FALLO 17 - error de evento no ocurrido';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM NOT LIKE '%qa_forzar_error_evento%' THEN RAISE; END IF;
 END;
 IF EXISTS (SELECT 1 FROM public.lead_producto WHERE cliente_id=c1 AND producto_id=p8)
 OR EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p8)
 OR NOT EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s8 AND estado='pendiente')
 THEN RAISE EXCEPTION 'FALLO 17 - alta parcial'; END IF;
 n:=n+1;

 -- 18. The same deliberate failure rolls back offering and suggestion.
 BEGIN
  PERFORM public.registrar_resultado_ofrecimiento(c1,p8,'interesado',s8);
  RAISE EXCEPTION 'FALLO 18 - error de evento no ocurrido';
 EXCEPTION WHEN check_violation THEN
  IF SQLERRM NOT LIKE '%qa_forzar_error_evento%' THEN RAISE; END IF;
 END;
 IF EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p8)
 OR NOT EXISTS (SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s8 AND estado='pendiente')
 THEN RAISE EXCEPTION 'FALLO 18 - ofrecimiento parcial'; END IF;
 n:=n+1;

 -- 19. VU product reserves without claiming validation or completing a sale.
 v := public.iniciar_operacion_comercial(c1,p9);
 opvu := (v->>'operacion_id')::uuid;
 IF NOT ((v->>'creada')::boolean AND (v->>'requiere_validacion')::boolean) IS TRUE
 OR NOT EXISTS (SELECT 1 FROM public.lead_producto WHERE id=opvu AND estado='pendiente_datos')
 OR NOT EXISTS (SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1 AND producto_id=p9 AND resultado='interesado')
 OR NOT EXISTS (SELECT 1 FROM public.cliente_eventos WHERE lead_producto_id=opvu AND tipo_evento='venta_iniciada')
 THEN RAISE EXCEPTION 'FALLO 19 - reserva VU'; END IF;
 n:=n+1;

 -- 20. The new functions have no public/anon grant; helper is private.
 IF has_function_privilege('anon','public.iniciar_operacion_comercial(uuid,uuid,uuid,text)','EXECUTE')
 OR has_function_privilege('anon','public.registrar_resultado_ofrecimiento(uuid,uuid,text,uuid,text)','EXECUTE')
 OR has_function_privilege('authenticated','public._eaya_guardar_gestion_ofrecimiento(uuid,uuid,text,uuid,text)','EXECUTE')
 THEN RAISE EXCEPTION 'FALLO 20 - privilegios'; END IF;
 n:=n+1;

 IF n<>20 THEN RAISE EXCEPTION 'QA incompleto: %',n; END IF;
END;
$qa$;
RESET ROLE;

-- 21. Exactly 2 new reservations, 5 events, no new completed sales.
DO $integridad$
BEGIN
 IF (SELECT count(*) FROM public.lead_producto)<>12
 OR (SELECT count(*) FROM public.lead_producto WHERE estado='completado')<>3
 OR (SELECT count(*) FROM public.lead_producto WHERE estado='pendiente_datos')<>8
 OR (SELECT count(*) FROM public.cliente_eventos)<>5
 OR (SELECT count(*) FROM public.cliente_eventos WHERE tipo_evento='venta_completada')<>0
 OR (SELECT count(*) FROM public.ofrecimientos_productos)<>3
 THEN RAISE EXCEPTION 'FALLO 21 - totales finales'; END IF;
END;
$integridad$;
SELECT 'OK - 21/21 PRUEBAS DE OFRECIMIENTO E INICIO SUPERADAS' AS resultado;
ROLLBACK;

'@

$qaFinal = @'
BEGIN;
SET LOCAL statement_timeout='60s';
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE
 c uuid:='50000000-0000-4000-8000-000000000001';
 a uuid:='30000000-0000-4000-8000-000000000001';
 b uuid:='30000000-0000-4000-8000-000000000002';
 gerente uuid:='30000000-0000-4000-8000-000000000004';
 inactivo uuid:='30000000-0000-4000-8000-000000000006';
 p5 uuid:='40000000-0000-4000-8000-000000000005';
 p9 uuid:='40000000-0000-4000-8000-000000000009';
 p10 uuid:='40000000-0000-4000-8000-000000000010';
 p11 uuid:='40000000-0000-4000-8000-000000000011';
 s5 uuid:='80000000-0000-4000-8000-000000000005';
 olda uuid:='60000000-0000-4000-8000-000000000005';
 oldb uuid:='60000000-0000-4000-8000-000000000006';
 op uuid; opvu uuid; opfail uuid; opcredit uuid;
 result jsonb; d jsonb; f jsonb; x record; r record;
 base text; path text; ajeno text; n integer:=0; filas integer;
BEGIN
 PERFORM set_config('request.jwt.claim.sub',a::text,true);
 -- 1-4: Storage RLS for different actors, even with broad permissive policy.
 IF (SELECT count(*) FROM storage.objects WHERE bucket_id='lead-producto-archivos')<>1
 OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE split_part(name,'/',3)=olda::text)
 OR EXISTS(SELECT 1 FROM storage.objects WHERE split_part(name,'/',3)=oldb::text)
 THEN RAISE EXCEPTION 'FALLO 1 - lectura vendedor A'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',b::text,true);
 IF (SELECT count(*) FROM storage.objects WHERE bucket_id='lead-producto-archivos')<>1
 OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE split_part(name,'/',3)=oldb::text)
 THEN RAISE EXCEPTION 'FALLO 2 - lectura vendedor B'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',gerente::text,true);
 IF (SELECT count(*) FROM storage.objects WHERE bucket_id='lead-producto-archivos')<>2
 THEN RAISE EXCEPTION 'FALLO 3 - lectura gerente'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',inactivo::text,true);
 IF EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='lead-producto-archivos')
 OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='otros')
 THEN RAISE EXCEPTION 'FALLO 4 - inactivo/otros buckets'; END IF; n:=n+1;

 PERFORM set_config('request.jwt.claim.sub',a::text,true);
 result:=public.iniciar_operacion_comercial(c,p5,s5,'Reserva QA');
 op:=(result->>'operacion_id')::uuid;
 base:=c::text||'/'||p5::text||'/'||op::text||'/';
 path:=base||'doc/123_prueba.pdf';
 d:='{"txt":"Texto QA","num":"0","fecha":"2026-12-14","sel":"ok","mult":["x","y"],"sn":"no","dom":{"direccion":"Calle QA","piso":"","departamento":""}}';
 f:=jsonb_build_object('bucket','lead-producto-archivos','path',path,'nombre','prueba.pdf','tamano',99999999,'tipo','image/png');
 d:=d||jsonb_build_object('doc',f);
 ajeno:=c::text||'/40000000-0000-4000-8000-000000000004/'||oldb::text||'/doc/123_legado.pdf';

 -- 5. Wrong field, extension or operation cannot upload.
 FOR x IN SELECT v FROM (VALUES(base||'txt/123_a.pdf'),(base||'doc/123_a.exe'),(ajeno||'.pdf')) t(v)
 LOOP
  BEGIN
   INSERT INTO storage.objects(bucket_id,name,metadata) VALUES('lead-producto-archivos',x.v,'{"size":1000,"mimetype":"application/pdf"}');
   RAISE EXCEPTION 'FALLO 5 - subida invalida permitida';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 END LOOP; n:=n+1;
 -- 6. Manager cannot upload or complete.
 PERFORM set_config('request.jwt.claim.sub',gerente::text,true);
 BEGIN
  INSERT INTO storage.objects(bucket_id,name) VALUES('lead-producto-archivos',path);
  RAISE EXCEPTION 'FALLO 6 - gerente subio archivo';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.finalizar_operacion_comercial(op,d);
  RAISE EXCEPTION 'FALLO 6 - gerente completo venta';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 -- 7. Another seller cannot complete or upload to the new reservation.
 PERFORM set_config('request.jwt.claim.sub',b::text,true);
 BEGIN
  PERFORM public.finalizar_operacion_comercial(op,d);
  RAISE EXCEPTION 'FALLO 7 - vendedor ajeno completo venta';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name) VALUES('lead-producto-archivos',path);
  RAISE EXCEPTION 'FALLO 7 - vendedor ajeno subio archivo';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;

 PERFORM set_config('request.jwt.claim.sub',a::text,true);
 -- 8. The object does not exist yet.
 BEGIN
  PERFORM public.finalizar_operacion_comercial(op,d);
  RAISE EXCEPTION 'FALLO 8 - archivo inexistente aceptado';
 EXCEPTION WHEN check_violation THEN NULL; END; n:=n+1;
 -- 9. Valid upload; metadata in the browser is intentionally false.
 INSERT INTO storage.objects(bucket_id,name,metadata) VALUES
 ('lead-producto-archivos',path,'{"size":1000,"mimetype":"application/pdf"}'),
 ('lead-producto-archivos',base||'doc/124_grande.pdf','{"size":6000000,"mimetype":"application/pdf"}'),
 ('lead-producto-archivos',base||'doc/125_mime.pdf','{"size":1000,"mimetype":"image/png"}');
 IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE name=path) THEN RAISE EXCEPTION 'FALLO 9 - archivo propio no visible'; END IF; n:=n+1;

 -- 10. Update/delete of uploaded files forbidden.
 UPDATE storage.objects SET metadata='{}' WHERE name=path;
 GET DIAGNOSTICS filas=ROW_COUNT;
 IF filas<>0 THEN RAISE EXCEPTION 'FALLO 10 - archivo editable'; END IF;
 DELETE FROM storage.objects WHERE name=path;
 GET DIAGNOSTICS filas=ROW_COUNT;
 IF filas<>0 THEN RAISE EXCEPTION 'FALLO 10 - archivo borrable'; END IF; n:=n+1;

 -- 11-21. Reject every invalid data variant independently.
 FOR x IN SELECT * FROM (VALUES
 (11,d-'txt'),
 (12,d||'{"desconocido":"x"}'),
 (13,jsonb_set(d,'{num}','"1"')),
 (14,jsonb_set(d,'{fecha}','"2026-02-31"')),
 (15,jsonb_set(d,'{sel}','"inactiva"')),
 (16,jsonb_set(d,'{mult}','["x","x"]')),
 (17,jsonb_set(d,'{sn}','true')),
 (18,jsonb_set(d,'{dom}','{"direccion":"  "}')),
 (19,jsonb_set(d,'{doc,path}',to_jsonb(ajeno))),
 (20,jsonb_set(d,'{doc,path}',to_jsonb(base||'doc/124_grande.pdf'))),
 (21,jsonb_set(d,'{doc,path}',to_jsonb(base||'doc/125_mime.pdf')))
 ) AS t(caso,datos)
 LOOP
  BEGIN
   PERFORM public.finalizar_operacion_comercial(op,x.datos);
   RAISE EXCEPTION 'FALLO % - datos invalidos aceptados',x.caso;
  EXCEPTION WHEN check_violation THEN NULL; END;
  IF NOT EXISTS(SELECT 1 FROM public.lead_producto WHERE id=op AND estado='pendiente_datos')
   OR EXISTS(SELECT 1 FROM public.cliente_eventos WHERE lead_producto_id=op AND tipo_evento='venta_completada')
  THEN RAISE EXCEPTION 'FALLO % - cambio parcial',x.caso; END IF;
  n:=n+1;
 END LOOP;
 -- 22. Successful completion, canonical file metadata, full atomic updates.
 result:=public.finalizar_operacion_comercial(op,d);
 IF result->>'estado' IS DISTINCT FROM 'completado'
 OR NOT EXISTS(SELECT 1 FROM public.lead_producto WHERE id=op AND estado='completado'
   AND datos_alta->'doc'->>'tipo'='application/pdf' AND datos_alta->'doc'->>'tamano'='1000' AND datos_alta->>'num'='0')
 OR NOT EXISTS(SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c AND producto_id=p5 AND resultado='venta' AND observacion='Reserva QA')
 OR NOT EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s5 AND estado='venta')
 OR (SELECT count(*) FROM public.cliente_eventos WHERE lead_producto_id=op AND tipo_evento='venta_completada')<>1
 OR NOT EXISTS(SELECT 1 FROM public.clientes WHERE id=c AND onboarding_etapa='productos')
 THEN RAISE EXCEPTION 'FALLO 22 - cierre atomico'; END IF; n:=n+1;
 -- 23. Retry does not overwrite, duplicate or consume more capacity.
 result:=public.finalizar_operacion_comercial(op,'{}');
 SELECT * INTO STRICT r FROM public.consultar_disponibilidad_comercial(c) WHERE producto_id=p5;
 IF result->>'ya_completada' IS DISTINCT FROM 'true'
 OR (SELECT count(*) FROM public.cliente_eventos WHERE lead_producto_id=op AND tipo_evento='venta_completada')<>1
 OR NOT EXISTS(SELECT 1 FROM public.lead_producto WHERE id=op AND datos_alta->>'txt'='Texto QA')
 OR NOT (r.contrataciones_completadas=1 AND r.reservas_pendientes=0 AND r.cupos_disponibles=1) IS TRUE
 THEN RAISE EXCEPTION 'FALLO 23 - idempotencia/cupo'; END IF; n:=n+1;
 -- 24. Finalized operation may be read but may not receive another file.
 BEGIN
  INSERT INTO storage.objects(bucket_id,name) VALUES('lead-producto-archivos',base||'doc/126_late.pdf');
  RAISE EXCEPTION 'FALLO 24 - subida posterior al cierre';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE name=path)
 THEN RAISE EXCEPTION 'FALLO 24 - lectura posterior al cierre'; END IF; n:=n+1;
 -- 25. A historical reservation survives product deactivation.
 result:=public.finalizar_operacion_comercial(olda,'{}');
 IF result->>'estado' IS DISTINCT FROM 'completado' THEN RAISE EXCEPTION 'FALLO 25 - reserva anterior'; END IF; n:=n+1;
 -- 26. No reopening of cancelled operations.
 BEGIN
  PERFORM public.finalizar_operacion_comercial('60000000-0000-4000-8000-000000000002','{}');
  RAISE EXCEPTION 'FALLO 26 - cancelada';
 EXCEPTION WHEN check_violation THEN NULL; END; n:=n+1;
 -- 27. VU mandatory; confirmation for a different operation does not suffice.
 result:=public.iniciar_operacion_comercial(c,p9);
 opvu:=(result->>'operacion_id')::uuid;
 BEGIN
  PERFORM public.finalizar_operacion_comercial(opvu,'{}');
  RAISE EXCEPTION 'FALLO 27 - VU sin verificar';
 EXCEPTION WHEN check_violation THEN NULL; END;
 PERFORM set_config('eaya.qa.vu',opvu::text,true); n:=n+1;
 -- 28. Credit flow not integrated: fail closed.
 result:=public.iniciar_operacion_comercial(c,p11);
 opcredit:=(result->>'operacion_id')::uuid;
 BEGIN
  PERFORM public.finalizar_operacion_comercial(opcredit,'{}');
  RAISE EXCEPTION 'FALLO 28 - credito sin aprobar';
 EXCEPTION WHEN check_violation THEN NULL; END; n:=n+1;
 -- 29. Force a failure at final event; the whole RPC must roll back.
 result:=public.iniciar_operacion_comercial(c,p10);
 opfail:=(result->>'operacion_id')::uuid;
 BEGIN
  PERFORM public.finalizar_operacion_comercial(opfail,'{}');
  RAISE EXCEPTION 'FALLO 29 - fallo de evento no propagado';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF NOT EXISTS(SELECT 1 FROM public.lead_producto WHERE id=opfail AND estado='pendiente_datos')
 OR NOT EXISTS(SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c AND producto_id=p10 AND resultado='interesado')
 OR EXISTS(SELECT 1 FROM public.cliente_eventos WHERE lead_producto_id=opfail AND tipo_evento='venta_completada')
 THEN RAISE EXCEPTION 'FALLO 29 - escrituras parciales'; END IF; n:=n+1;
 IF n<>29 THEN RAISE EXCEPTION 'QA incompleto: %',n; END IF;
END;
$qa$;
-- 30. A real matching verification stored by a privileged actor is accepted.
RESET ROLE;
INSERT INTO public.cliente_verificaciones_identidad(cliente_id,lead_producto_id,status,verification_id,link_id,link_url)
VALUES('50000000-0000-4000-8000-000000000001',current_setting('eaya.qa.vu')::uuid,'success',gen_random_uuid(),gen_random_uuid(),'https://vu.example.invalid/finalizacion');
SET LOCAL ROLE authenticated;
DO $vu$
BEGIN
 IF public.finalizar_operacion_comercial(current_setting('eaya.qa.vu')::uuid,'{}')->>'estado'
 IS DISTINCT FROM 'completado' THEN RAISE EXCEPTION 'FALLO 30 - VU exitosa'; END IF;
END;
$vu$;
-- 31. Anonymous cannot read private files, even with broad policy.
RESET ROLE;
SET LOCAL ROLE anon;
DO $anon$
BEGIN
 IF EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='lead-producto-archivos')
 OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='otros')
 THEN RAISE EXCEPTION 'FALLO 31 - anon/otros buckets'; END IF;
END;
$anon$;
RESET ROLE;
-- 32. Privileges remain constrained.
DO $grants$
BEGIN
 IF has_function_privilege('anon','public.finalizar_operacion_comercial(uuid,jsonb)','EXECUTE')
 OR has_function_privilege('authenticated','public._eaya_validar_datos_alta(uuid,jsonb)','EXECUTE')
 OR NOT has_function_privilege('authenticated','public.finalizar_operacion_comercial(uuid,jsonb)','EXECUTE')
 THEN RAISE EXCEPTION 'FALLO 32 - privilegios'; END IF;
END;
$grants$;
SELECT 'OK - 32/32 PRUEBAS DE FINALIZACION Y STORAGE SUPERADAS' AS resultado;
ROLLBACK;

'@

$qaCierre = @'
BEGIN;
SET LOCAL statement_timeout='60s';
INSERT INTO public.clientes_productos_sugeridos(id,cliente_id,producto_id,origen,estado)
VALUES
('80000000-0000-4000-8000-000000000006','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000006','manual','pendiente'),
('80000000-0000-4000-8000-000000000007','50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000007','trigger','venta');
UPDATE public.clientes SET onboarding_etapa='completado',onboarding_completado=true WHERE id='50000000-0000-4000-8000-000000000002';
INSERT INTO public.cliente_eventos(cliente_id,tipo_evento,titulo,producto_id,usuario_id) VALUES ('50000000-0000-4000-8000-000000000001','producto_interesado','Evento ficticio previo','40000000-0000-4000-8000-000000000005','30000000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE
 a uuid:='30000000-0000-4000-8000-000000000001';
 b uuid:='30000000-0000-4000-8000-000000000002';
 supervisor uuid:='30000000-0000-4000-8000-000000000003';
 gerente uuid:='30000000-0000-4000-8000-000000000004';
 admin uuid:='30000000-0000-4000-8000-000000000005';
 inactivo uuid:='30000000-0000-4000-8000-000000000006';
 c1 uuid:='50000000-0000-4000-8000-000000000001';
 c2 uuid:='50000000-0000-4000-8000-000000000002';
 p5 uuid:='40000000-0000-4000-8000-000000000005';
 p9 uuid:='40000000-0000-4000-8000-000000000009';
 p10 uuid:='40000000-0000-4000-8000-000000000010';
 q1 text:='90000000-0000-4000-8000-000000000001';
 q2 text:='90000000-0000-4000-8000-000000000002';
 q3 text:='90000000-0000-4000-8000-000000000003';
 q4 text:='90000000-0000-4000-8000-000000000004';
 q5 text:='90000000-0000-4000-8000-000000000005';
 q6 text:='90000000-0000-4000-8000-000000000006';
 q7 text:='90000000-0000-4000-8000-000000000007';
 q8 text:='90000000-0000-4000-8000-000000000008';
 q9 text:='90000000-0000-4000-8000-000000000009';
 d jsonb; v jsonb; x record; actor uuid; rid uuid; s5 uuid; op uuid; t text; n integer:=0;
BEGIN
 d:=jsonb_build_object(q1,1,q2,0,q3,' texto ',q4,'texto largo',q5,0,q6,'2024-02-29',q7,'a',q8,jsonb_build_array('a','b'));
 PERFORM set_config('request.jwt.claim.sub',a::text,true);
 v:=public.guardar_relevamiento_intereses(c1,d);
 IF v->>'ok' IS DISTINCT FROM 'true' OR (v->>'respuestas_guardadas')::int<>8
 OR (SELECT count(*) FROM public.clientes_respuestas WHERE cliente_id=c1)<>8
 THEN RAISE EXCEPTION 'Cierre 1 - respuestas'; END IF; n:=n+1;
 IF (SELECT count(*) FROM public.clientes_productos_sugeridos WHERE cliente_id=c1 AND estado='pendiente' AND origen='trigger')<>2
 OR (SELECT count(*) FROM public.clientes_productos_sugeridos_motivos m JOIN public.clientes_productos_sugeridos s ON s.id=m.sugerencia_id WHERE s.cliente_id=c1 AND s.producto_id=p5)<>2
 OR (SELECT count(*) FROM public.clientes_productos_sugeridos_motivos m JOIN public.clientes_productos_sugeridos s ON s.id=m.sugerencia_id WHERE s.cliente_id=c1 AND s.producto_id=p9)<>1
 THEN RAISE EXCEPTION 'Cierre 2 - motivos completos'; END IF; n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos WHERE id='80000000-0000-4000-8000-000000000006' AND origen='manual')
 OR NOT EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos WHERE id='80000000-0000-4000-8000-000000000007' AND estado='venta')
 THEN RAISE EXCEPTION 'Cierre 3 - historico y manual'; END IF; n:=n+1;
 SELECT id INTO rid FROM public.clientes_respuestas WHERE cliente_id=c1 AND pregunta_id=q1::uuid;
 PERFORM public.guardar_relevamiento_intereses(c1,d);
 IF (SELECT count(*) FROM public.clientes_respuestas WHERE cliente_id=c1)<>8
 OR (SELECT count(*) FROM public.clientes_productos_sugeridos WHERE cliente_id=c1 AND producto_id=p5 AND estado='pendiente')<>1
 THEN RAISE EXCEPTION 'Cierre 4 - repeticion'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',supervisor::text,true);
 PERFORM public.guardar_relevamiento_intereses(c1,d);
 IF NOT EXISTS(SELECT 1 FROM public.clientes_respuestas WHERE id=rid AND created_by=a AND updated_by=supervisor)
 THEN RAISE EXCEPTION 'Cierre 5 - supervisor y origen'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',a::text,true);
 FOR x IN SELECT * FROM (VALUES
 (6,d-q1),(7,d||jsonb_build_object(q9,1)),(8,d||jsonb_build_object(q1,0)),
 (9,d||jsonb_build_object(q2,2)),(10,d||jsonb_build_object(q3,' ')),
 (11,d||jsonb_build_object(q5,11)),(12,d||jsonb_build_object(q6,'2025-02-29')),
 (13,d||jsonb_build_object(q7,'forzada')),(14,d||jsonb_build_object(q8,jsonb_build_array('a','a')))
 ) v(caso,valores) LOOP
  BEGIN
   PERFORM public.guardar_relevamiento_intereses(c1,x.valores);
   RAISE EXCEPTION 'Cierre % - respuesta invalida aceptada',x.caso;
  EXCEPTION WHEN check_violation THEN NULL; END;
  IF NOT EXISTS(SELECT 1 FROM public.clientes_respuestas WHERE id=rid AND respuesta->>'valor'='1')
  OR (SELECT count(*) FROM public.clientes_respuestas WHERE cliente_id=c1)<>8
  THEN RAISE EXCEPTION 'Cierre % - efecto parcial',x.caso; END IF;
  n:=n+1;
 END LOOP;
 FOREACH actor IN ARRAY ARRAY[b,gerente,inactivo,NULL::uuid] LOOP
  PERFORM set_config('request.jwt.claim.sub',coalesce(actor::text,''),true);
  BEGIN
   PERFORM public.guardar_relevamiento_intereses(c1,d);
   RAISE EXCEPTION 'Cierre 15-18 - actor no autorizado';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  n:=n+1;
 END LOOP;
 -- 19: admin cannot directly write any protected table, including legacy.
 PERFORM set_config('request.jwt.claim.sub',admin::text,true);
 FOREACH t IN ARRAY ARRAY['lead_producto','lead_productos','ofrecimientos_productos','clientes_productos_sugeridos','clientes_productos_sugeridos_motivos','cliente_eventos','clientes_respuestas'] LOOP
  BEGIN EXECUTE format('INSERT INTO public.%I DEFAULT VALUES',t);
   RAISE EXCEPTION 'Cierre 19 - INSERT directo %',t;
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN EXECUTE format('UPDATE public.%I SET id=id WHERE false',t);
   RAISE EXCEPTION 'Cierre 19 - UPDATE directo %',t;
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN EXECUTE format('DELETE FROM public.%I WHERE false',t);
   RAISE EXCEPTION 'Cierre 19 - DELETE directo %',t;
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  IF has_table_privilege('authenticated',format('public.%I',t),'TRUNCATE') THEN RAISE EXCEPTION 'Cierre 19 - TRUNCATE %',t; END IF;
 END LOOP; n:=n+1;
 -- 20: foreign scope, including nested motives and prior offering.
 PERFORM set_config('request.jwt.claim.sub',b::text,true);
 IF EXISTS(SELECT 1 FROM public.clientes_respuestas WHERE cliente_id=c1)
 OR EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos WHERE cliente_id=c1)
 OR EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos_motivos)
 OR EXISTS(SELECT 1 FROM public.ofrecimientos_productos WHERE cliente_id=c1)
 OR EXISTS(SELECT 1 FROM public.cliente_eventos WHERE cliente_id=c1)
 THEN RAISE EXCEPTION 'Cierre 20 - lectura ajena'; END IF; n:=n+1;
 PERFORM public.guardar_relevamiento_intereses(c2,d);
 IF NOT EXISTS(SELECT 1 FROM public.clientes WHERE id=c2 AND onboarding_etapa='completado' AND onboarding_completado)
 THEN RAISE EXCEPTION 'Cierre 21 - reabierto onboarding'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',gerente::text,true);
 IF (SELECT count(*) FROM public.clientes_respuestas WHERE cliente_id IN(c1,c2))<>16
 THEN RAISE EXCEPTION 'Cierre 22 - lectura gerente'; END IF; n:=n+1;
 PERFORM set_config('request.jwt.claim.sub',a::text,true);
 SELECT id INTO STRICT s5 FROM public.clientes_productos_sugeridos WHERE cliente_id=c1 AND producto_id=p5 AND estado='pendiente';
 v:=public.iniciar_operacion_comercial(c1,p5,s5,'Reserva QA cierre');
 op:=(v->>'operacion_id')::uuid;
 PERFORM public.guardar_relevamiento_intereses(c1,d);
 IF NOT EXISTS(SELECT 1 FROM public.lead_producto WHERE id=op AND sugerencia_id=s5 AND estado='pendiente_datos')
 OR NOT EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos WHERE id=s5 AND estado='interesado')
 OR NOT EXISTS(SELECT 1 FROM public.clientes WHERE id=c1 AND onboarding_etapa='alta_producto')
 THEN RAISE EXCEPTION 'Cierre 23 - reserva perjudicada'; END IF; n:=n+1;
 -- Force a late failure during motives insert: all previous writes must undo.
 BEGIN
  PERFORM public.guardar_relevamiento_intereses(c1,d||jsonb_build_object(q1,-1));
  RAISE EXCEPTION 'Cierre 24 - fallo tardio no propagado';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF NOT EXISTS(SELECT 1 FROM public.clientes_respuestas WHERE id=rid AND respuesta->>'valor'='1')
 OR EXISTS(SELECT 1 FROM public.clientes_productos_sugeridos WHERE cliente_id=c1 AND producto_id=p10)
 OR NOT EXISTS(SELECT 1 FROM public.lead_producto WHERE id=op AND estado='pendiente_datos')
 THEN RAISE EXCEPTION 'Cierre 24 - cambios parciales'; END IF; n:=n+1;
 IF n<>24 THEN RAISE EXCEPTION 'QA cierre incompleto: %',n; END IF;
END;
$qa$;
RESET ROLE;
SET LOCAL ROLE anon;
DO $anon$
BEGIN
 IF has_function_privilege('anon','public.guardar_relevamiento_intereses(uuid,jsonb)','EXECUTE')
 OR has_any_column_privilege('anon','public.lead_productos','SELECT')
 THEN RAISE EXCEPTION 'Cierre 25 - privilegios anon'; END IF;
 BEGIN
  PERFORM public.guardar_relevamiento_intereses('50000000-0000-4000-8000-000000000001','{}');
  RAISE EXCEPTION 'Cierre 25 - anon ejecuto RPC';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$anon$;
RESET ROLE;
DO $grants$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['lead_producto','lead_productos','ofrecimientos_productos','clientes_productos_sugeridos','clientes_productos_sugeridos_motivos','cliente_eventos','clientes_respuestas'] LOOP
  IF NOT has_table_privilege('service_role',format('public.%I',t),'SELECT')
  OR NOT has_table_privilege('service_role',format('public.%I',t),'INSERT')
  OR NOT has_table_privilege('service_role',format('public.%I',t),'UPDATE')
  OR has_any_column_privilege('authenticated',format('public.%I',t),'UPDATE')
  OR has_any_column_privilege('authenticated',format('public.%I',t),'INSERT')
  THEN RAISE EXCEPTION 'Cierre 26 - privilegios %',t; END IF;
 END LOOP;
 IF has_any_column_privilege('authenticated','public.lead_productos','SELECT')
 OR has_function_privilege('authenticated','public._eaya_validar_respuesta_interes(text,jsonb,jsonb)','EXECUTE')
 OR has_function_privilege('authenticated','public._eaya_puede_guardar_intereses(uuid)','EXECUTE')
 THEN RAISE EXCEPTION 'Cierre 26 - acceso interno'; END IF;
END;
$grants$;
SELECT 'OK - 26/26 PRUEBAS DE CIERRE COMERCIAL SUPERADAS' AS resultado;
ROLLBACK;

'@

$qaVU = @'
BEGIN;
SET LOCAL statement_timeout='90s';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);
SELECT set_config('eaya.qa.vu1',public.iniciar_operacion_comercial('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000009')->>'operacion_id',true);
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',true);
SELECT set_config('eaya.qa.vu2',public.iniciar_operacion_comercial('50000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000009')->>'operacion_id',true);
SELECT set_config('eaya.qa.vu3',public.iniciar_operacion_comercial('50000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000009')->>'operacion_id',true);
RESET ROLE;
-- Synthetic failure in the SECOND write of confirmation: the verification
-- insert must roll back when the reservation update fails.
DO $f$
BEGIN
 EXECUTE format('ALTER TABLE public.vu_solicitudes_generacion ADD CONSTRAINT qa_fallar_confirmacion CHECK (estado<>%L OR lead_producto_id<>%L::uuid)',
 'generado',current_setting('eaya.qa.vu1'));
END;
$f$;
SET LOCAL ROLE service_role;
DO $qa$
DECLARE
 a uuid:='30000000-0000-4000-8000-000000000001';
 b uuid:='30000000-0000-4000-8000-000000000002';
 supervisor uuid:='30000000-0000-4000-8000-000000000003';
 gerente uuid:='30000000-0000-4000-8000-000000000004';
 admin uuid:='30000000-0000-4000-8000-000000000005';
 inactivo uuid:='30000000-0000-4000-8000-000000000006';
 pendiente uuid:='60000000-0000-4000-8000-000000000003';
 historica uuid:='60000000-0000-4000-8000-000000000004';
 historica_v uuid:='a0000000-0000-4000-8000-000000000004';
 op1 uuid:=current_setting('eaya.qa.vu1')::uuid;
 op2 uuid:=current_setting('eaya.qa.vu2')::uuid;
 op3 uuid:=current_setting('eaya.qa.vu3')::uuid;
 ver1 uuid:='b0000000-0000-4000-8000-000000000003';
 link1 uuid:='c0000000-0000-4000-8000-000000000003';
 ver2 uuid:='b0000000-0000-4000-8000-000000000005';
 link2 uuid:='c0000000-0000-4000-8000-000000000005';
 url1 text:='https://vu.example.invalid/verificacion';
 tok uuid; tv uuid; v_id uuid; tok2 uuid; actor uuid; t text; r jsonb; x record; n integer:=0;
BEGIN
 -- 1. Legacy row remains intact; no attempt token forced into it.
 r:=public.vu_consultar_verificacion(a,historica);
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'success'
 OR r->'verificacion'->>'id' IS DISTINCT FROM historica_v::text
 OR NOT EXISTS(SELECT 1 FROM public.vu_solicitudes_generacion WHERE lead_producto_id=historica AND estado='generado' AND intento_id IS NULL)
 THEN RAISE EXCEPTION 'VU 1 - historico alterado'; END IF; n:=n+1;
 -- 2. No verification for authorized pending operation.
 r:=public.vu_consultar_verificacion(a,pendiente);
 IF r->>'existe' IS DISTINCT FROM 'false' OR r->'verificacion' IS DISTINCT FROM 'null'::jsonb
 THEN RAISE EXCEPTION 'VU 2 - operacion sin verificacion'; END IF; n:=n+1;
 -- 3. Foreign seller denied.
 BEGIN PERFORM public.vu_consultar_verificacion(b,pendiente); RAISE EXCEPTION 'VU 3 - lectura ajena';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 -- 4. Supervisor can consult own team, not other team.
 PERFORM public.vu_consultar_verificacion(supervisor,pendiente);
 BEGIN PERFORM public.vu_consultar_verificacion(supervisor,op2); RAISE EXCEPTION 'VU 4 - supervisor ajeno';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 -- 5. Gerente can read only redacted historical verification.
 r:=public.vu_consultar_verificacion(gerente,historica);
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'success'
 OR r->'verificacion'->>'link_url' IS NOT NULL OR r->'verificacion'->>'verification_id' IS NOT NULL
 OR r->'verificacion'->>'link_id' IS NOT NULL OR r->>'puede_actualizar' IS DISTINCT FROM 'false'
 OR r->>'puedeContinuarAlta' IS DISTINCT FROM 'false'
 THEN RAISE EXCEPTION 'VU 5 - gerente'; END IF; n:=n+1;
 -- 6,7. Inactive and unspecified actor.
 FOREACH actor IN ARRAY ARRAY[inactivo,NULL::uuid] LOOP
   BEGIN PERFORM public.vu_consultar_verificacion(actor,pendiente); RAISE EXCEPTION 'VU 6/7 - lectura no autorizada';
   EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 END LOOP;
 -- 8,9,10. Foreign seller, gerente, inactive cannot generate.
 FOREACH actor IN ARRAY ARRAY[b,gerente,inactivo] LOOP
   BEGIN PERFORM public.vu_reservar_generacion(actor,pendiente); RAISE EXCEPTION 'VU 8/9/10 - generacion no autorizada';
   EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 END LOOP;
 -- 11. Supervisor cannot reserve foreign operation.
 BEGIN PERFORM public.vu_reservar_generacion(supervisor,op2); RAISE EXCEPTION 'VU 11 - supervisor ajeno';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 -- 12,13,14. Non-VU, completed and canceled operations cannot reserve.
 FOREACH tv IN ARRAY ARRAY['60000000-0000-4000-8000-000000000007'::uuid,historica,'60000000-0000-4000-8000-000000000002'::uuid] LOOP
   BEGIN PERFORM public.vu_reservar_generacion(admin,tv); RAISE EXCEPTION 'VU 12/13/14 - reserva improcedente';
   EXCEPTION WHEN check_violation THEN NULL; END; n:=n+1;
 END LOOP;
 -- 15. Reserve and block further requests; token never returned to second request.
 r:=public.vu_reservar_generacion(a,pendiente); tok:=(r->>'intento_id')::uuid;
 IF r->>'resultado' IS DISTINCT FROM 'reservada' OR tok IS NULL
 OR NOT EXISTS(SELECT 1 FROM public.vu_solicitudes_generacion WHERE lead_producto_id=pendiente AND intento_id=tok AND estado='generando' AND created_by=a)
 THEN RAISE EXCEPTION 'VU 15 - reserva'; END IF;
 r:=public.vu_reservar_generacion(supervisor,pendiente);
 IF r->>'resultado' IS DISTINCT FROM 'bloqueada' OR r ? 'intento_id' THEN RAISE EXCEPTION 'VU 15 - reserva duplicada'; END IF; n:=n+1;
 -- 16. Wrong token or actor is not accepted.
 BEGIN PERFORM public.vu_confirmar_generacion(a,pendiente,gen_random_uuid(),ver1,link1,url1); RAISE EXCEPTION 'VU 16 - token incorrecto';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.vu_confirmar_generacion(b,pendiente,tok,ver1,link1,url1); RAISE EXCEPTION 'VU 16 - actor incorrecto';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 -- 17. Insecure/invalid link.
 BEGIN PERFORM public.vu_confirmar_generacion(a,pendiente,tok,ver1,link1,'http://vu.example.invalid'); RAISE EXCEPTION 'VU 17 - enlace invalido';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 IF EXISTS(SELECT 1 FROM public.cliente_verificaciones_identidad WHERE lead_producto_id=pendiente) THEN RAISE EXCEPTION 'VU 17 - insert parcial'; END IF; n:=n+1;
 -- 18. Matching provider response persists in one transaction.
 r:=public.vu_confirmar_generacion(a,pendiente,tok,ver1,link1,url1);
 SELECT id INTO STRICT v_id FROM public.cliente_verificaciones_identidad
 WHERE lead_producto_id=pendiente AND cliente_id='50000000-0000-4000-8000-000000000001' AND status='pending' AND verification_id=ver1 AND link_id=link1;
 IF r->>'ok' IS DISTINCT FROM 'true' OR r->>'existente' IS DISTINCT FROM 'false'
 OR NOT EXISTS(SELECT 1 FROM public.vu_solicitudes_generacion WHERE lead_producto_id=pendiente AND estado='generado')
 THEN RAISE EXCEPTION 'VU 18 - confirmacion atomica'; END IF; n:=n+1;
 -- 19. Same confirmation is idempotent, distinct confirmation rejected; late review not downgrade.
 r:=public.vu_confirmar_generacion(a,pendiente,tok,ver1,link1,url1);
 IF r->>'existente' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'VU 19 - no idempotente'; END IF;
 BEGIN PERFORM public.vu_confirmar_generacion(a,pendiente,tok,ver2,link2,url1); RAISE EXCEPTION 'VU 19 - reemplazo no autorizado';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF public.vu_marcar_revision(a,pendiente,tok)->>'estado' IS DISTINCT FROM 'generado'
 OR public.vu_reservar_generacion(a,pendiente)->>'resultado' IS DISTINCT FROM 'existente'
 THEN RAISE EXCEPTION 'VU 19 - regeneracion'; END IF; n:=n+1;
 -- 20. Authorized seller receives link and can refresh.
 r:=public.vu_consultar_verificacion(a,pendiente);
 IF r->'verificacion'->>'link_url' IS DISTINCT FROM url1 OR r->>'puede_actualizar' IS DISTINCT FROM 'true'
 THEN RAISE EXCEPTION 'VU 20 - enlace propio'; END IF; n:=n+1;
 -- 21. Gerente cannot update pending verification, even with correct IDs.
 r:=public.vu_consultar_verificacion(gerente,pendiente);
 IF r->'verificacion'->>'link_url' IS NOT NULL OR r->>'puede_actualizar' IS DISTINCT FROM 'false'
 THEN RAISE EXCEPTION 'VU 21 - enlace gerente'; END IF;
 BEGIN PERFORM public.vu_actualizar_estado(gerente,pendiente,v_id,'success','fin'); RAISE EXCEPTION 'VU 21 - gerente modifico';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
 -- 22. Verification must match operation and client.
 BEGIN PERFORM public.vu_actualizar_estado(a,pendiente,historica_v,'success',NULL); RAISE EXCEPTION 'VU 22 - otra operacion';
 EXCEPTION WHEN check_violation THEN NULL; END; n:=n+1;
 -- 23. Invalid status and too long step.
 BEGIN PERFORM public.vu_actualizar_estado(a,pendiente,v_id,'invalido',NULL); RAISE EXCEPTION 'VU 23 - estado invalido';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
 BEGIN PERFORM public.vu_actualizar_estado(a,pendiente,v_id,'started',repeat('x',201)); RAISE EXCEPTION 'VU 23 - paso invalido';
 EXCEPTION WHEN invalid_parameter_value THEN NULL; END; n:=n+1;
 -- 24. started does not regress to pending (or step of stale response).
 PERFORM public.vu_actualizar_estado(supervisor,pendiente,v_id,'started','captura');
 r:=public.vu_actualizar_estado(a,pendiente,v_id,'pending','viejo');
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'started' OR r->'verificacion'->>'step' IS DISTINCT FROM 'captura'
 THEN RAISE EXCEPTION 'VU 24 - regresion started'; END IF; n:=n+1;
 -- 25. rejected cannot regress; success can confirm it and is permanent.
 PERFORM public.vu_actualizar_estado(a,pendiente,v_id,'rejected','rechazo');
 r:=public.vu_actualizar_estado(a,pendiente,v_id,'started','viejo');
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'rejected' THEN RAISE EXCEPTION 'VU 25 - regresion rejected'; END IF;
 PERFORM public.vu_actualizar_estado(a,pendiente,v_id,'success','fin');
 FOREACH t IN ARRAY ARRAY['pending','started','rejected','success'] LOOP
   r:=public.vu_actualizar_estado(a,pendiente,v_id,t,'viejo');
   IF r->'verificacion'->>'status' IS DISTINCT FROM 'success' OR r->'verificacion'->>'step' IS DISTINCT FROM 'fin'
      OR r->>'puedeContinuarAlta' IS DISTINCT FROM 'true' OR r->>'puede_actualizar' IS DISTINCT FROM 'false'
   THEN RAISE EXCEPTION 'VU 25 - regresion success'; END IF;
 END LOOP; n:=n+1;
 -- 26. Completed operation remains read-only.
 r:=public.vu_actualizar_estado(a,historica,historica_v,'rejected','viejo');
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'success' OR r->>'puedeContinuarAlta' IS DISTINCT FROM 'false'
 THEN RAISE EXCEPTION 'VU 26 - historica alterada'; END IF; n:=n+1;
 -- 27. Another sale of same customer needs independent verification.
 r:=public.vu_reservar_generacion(a,op1); tok2:=(r->>'intento_id')::uuid;
 IF r->>'resultado' IS DISTINCT FROM 'reservada' THEN RAISE EXCEPTION 'VU 27 - reutilizo otra venta'; END IF;
 -- Deliberately fail the SECOND operation (reservation update); verification must roll back.
 BEGIN PERFORM public.vu_confirmar_generacion(a,op1,tok2,ver2,link2,'https://vu.example.invalid/otra');
   RAISE EXCEPTION 'VU 27 - no fallo la confirmacion';
 EXCEPTION WHEN check_violation THEN NULL; END;
 IF EXISTS(SELECT 1 FROM public.cliente_verificaciones_identidad WHERE lead_producto_id=op1)
 OR NOT EXISTS(SELECT 1 FROM public.vu_solicitudes_generacion WHERE lead_producto_id=op1 AND estado='generando')
 THEN RAISE EXCEPTION 'VU 27 - persistencia parcial'; END IF;
 IF public.vu_marcar_revision(a,op1,tok2)->>'estado' IS DISTINCT FROM 'requiere_revision'
 OR public.vu_reservar_generacion(a,op1)->>'resultado' IS DISTINCT FROM 'bloqueada'
 THEN RAISE EXCEPTION 'VU 27 - bloqueo tras fallo'; END IF; n:=n+1;
 -- 28. Late confirmation from same attempt accepted without second request.
 r:=public.vu_reservar_generacion(b,op2); tok2:=(r->>'intento_id')::uuid;
 BEGIN PERFORM public.vu_confirmar_generacion(b,op2,tok2,ver1,link1,url1); RAISE EXCEPTION 'VU 28 - identificador VU duplicado';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 IF EXISTS(SELECT 1 FROM public.cliente_verificaciones_identidad WHERE lead_producto_id=op2)
 OR NOT EXISTS(SELECT 1 FROM public.vu_solicitudes_generacion WHERE lead_producto_id=op2 AND estado='generando')
 THEN RAISE EXCEPTION 'VU 28 - duplicado con efectos parciales'; END IF;
 BEGIN PERFORM public.vu_marcar_revision(a,op2,tok2); RAISE EXCEPTION 'VU 28 - revision suplantada';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM public.vu_marcar_revision(b,op2,tok2);
 IF public.vu_reservar_generacion(b,op2)->>'resultado' IS DISTINCT FROM 'bloqueada' THEN RAISE EXCEPTION 'VU 28 - reserva reciclada'; END IF;
 r:=public.vu_confirmar_generacion(b,op2,tok2,ver2,link2,'https://vu.example.invalid/tardia');
 IF r->>'ok' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT 1 FROM public.vu_solicitudes_generacion WHERE lead_producto_id=op2 AND estado='generado')
 THEN RAISE EXCEPTION 'VU 28 - confirmacion tardia'; END IF; n:=n+1;
 -- 29. Service role retains SHARE locks for editing identity but cannot DML directly.
 LOCK TABLE public.lead_producto,public.cliente_verificaciones_identidad,public.vu_solicitudes_generacion IN SHARE MODE;
 FOREACH t IN ARRAY ARRAY['cliente_verificaciones_identidad','vu_solicitudes_generacion'] LOOP
    BEGIN EXECUTE format('INSERT INTO public.%I DEFAULT VALUES',t); RAISE EXCEPTION 'VU 29 - INSERT directo';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
       IF t='cliente_verificaciones_identidad' THEN EXECUTE format('UPDATE public.%I SET status=status WHERE false',t);
       ELSE EXECUTE format('UPDATE public.%I SET estado=estado WHERE false',t); END IF;
       RAISE EXCEPTION 'VU 29 - UPDATE directo';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN EXECUTE format('DELETE FROM public.%I WHERE false',t); RAISE EXCEPTION 'VU 29 - DELETE directo';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN EXECUTE format('TRUNCATE TABLE public.%I',t); RAISE EXCEPTION 'VU 29 - TRUNCATE directo';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 END LOOP; n:=n+1;
 -- Prepare a real reservation before simulated deactivation.
 r:=public.vu_reservar_generacion(b,op3);
 IF r->>'resultado' IS DISTINCT FROM 'reservada' THEN RAISE EXCEPTION 'VU - falta reserva para desactivacion'; END IF;
 PERFORM set_config('eaya.qa.vu3_token',r->>'intento_id',true);
 IF n<>29 THEN RAISE EXCEPTION 'QA VU incompleto: %',n; END IF;
END;
$qa$;
RESET ROLE;
UPDATE public.profiles SET activo=false WHERE id='30000000-0000-4000-8000-000000000002';
SET LOCAL ROLE service_role;
DO $qa$
DECLARE b uuid:='30000000-0000-4000-8000-000000000002'; op uuid:=current_setting('eaya.qa.vu3')::uuid; r jsonb;
BEGIN
 -- 30. If actor is deactivated during an already authorized external call,
 -- keep the result (avoid losing the provider response) but do not expose it.
 r:=public.vu_confirmar_generacion(b,op,current_setting('eaya.qa.vu3_token')::uuid,
 'b0000000-0000-4000-8000-000000000006','c0000000-0000-4000-8000-000000000006','https://vu.example.invalid/desactivado');
 IF r->>'ok' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT 1 FROM public.cliente_verificaciones_identidad WHERE lead_producto_id=op)
 THEN RAISE EXCEPTION 'VU 30 - resultado no recuperable'; END IF;
 BEGIN PERFORM public.vu_consultar_verificacion(b,op); RAISE EXCEPTION 'VU 30 - acceso inactivo';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$qa$;
RESET ROLE;
-- 31. Defense in depth: even an owner update cannot roll back success.
DO $qa$
BEGIN
 BEGIN UPDATE public.cliente_verificaciones_identidad SET status='pending' WHERE id='a0000000-0000-4000-8000-000000000004';
  RAISE EXCEPTION 'VU 31 - success modificado';
 EXCEPTION WHEN check_violation THEN NULL; END;
 BEGIN UPDATE public.vu_solicitudes_generacion SET estado='generando' WHERE lead_producto_id='60000000-0000-4000-8000-000000000004';
  RAISE EXCEPTION 'VU 31 - reserva historica reabierta';
 EXCEPTION WHEN check_violation THEN NULL; END;
END;
$qa$;
-- 32. Client roles cannot execute the VU RPCs or access tables.
DO $qa$
DECLARE f text; t text; r name;
BEGIN
 FOREACH f IN ARRAY ARRAY['vu_consultar_verificacion(uuid,uuid)','vu_reservar_generacion(uuid,uuid)','vu_confirmar_generacion(uuid,uuid,uuid,uuid,uuid,text)','vu_marcar_revision(uuid,uuid,uuid)','vu_actualizar_estado(uuid,uuid,uuid,text,text)'] LOOP
   IF has_function_privilege('anon','public.'||f,'EXECUTE') OR has_function_privilege('authenticated','public.'||f,'EXECUTE')
   OR NOT has_function_privilege('service_role','public.'||f,'EXECUTE') THEN RAISE EXCEPTION 'VU 32 - grant RPC %',f; END IF;
 END LOOP;
 FOREACH t IN ARRAY ARRAY['cliente_verificaciones_identidad','vu_solicitudes_generacion'] LOOP
   FOREACH r IN ARRAY ARRAY['anon'::name,'authenticated'::name] LOOP
      IF has_any_column_privilege(r,format('public.%I',t)::regclass,'SELECT')
      OR has_any_column_privilege(r,format('public.%I',t)::regclass,'INSERT')
      OR has_any_column_privilege(r,format('public.%I',t)::regclass,'UPDATE')
      OR has_table_privilege(r,format('public.%I',t)::regclass,'DELETE')
      OR has_table_privilege(r,format('public.%I',t)::regclass,'TRUNCATE') THEN RAISE EXCEPTION 'VU 32 - grants tablas'; END IF;
   END LOOP;
 END LOOP;
END;
$qa$;
SET LOCAL ROLE authenticated;
DO $qa$
BEGIN
 BEGIN PERFORM public.vu_reservar_generacion('30000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000003');
  RAISE EXCEPTION 'VU 32 - RPC desde navegador';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$qa$;
RESET ROLE;
SELECT 'OK - 32/32 PRUEBAS FUNCIONALES VU SUPERADAS' AS resultado;
ROLLBACK;

'@

$qaImagenes = @'

BEGIN;
SET LOCAL statement_timeout='45s';
-- Additional inactive admin/manager and a user of an unrecognized role.
INSERT INTO public.profiles(id,role,activo) VALUES
('30000000-0000-4000-8000-000000000101','admin',false),
('30000000-0000-4000-8000-000000000102','gerente',false),
('30000000-0000-4000-8000-000000000103','rrhh',true);

-- 1 test per actor/bucket: SELECT, INSERT, UPDATE, DELETE are all verified.
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE
    actor record;
    b text;
    ruta text;
    legado text;
    puede_gestionar boolean;
    puede_insertar boolean;
    afectados bigint;
    n integer:=0;
BEGIN
    FOR actor IN SELECT * FROM (VALUES
        ('30000000-0000-4000-8000-000000000001','vendedor',true),
        ('30000000-0000-4000-8000-000000000003','supervisor',true),
        ('30000000-0000-4000-8000-000000000004','gerente',true),
        ('30000000-0000-4000-8000-000000000005','admin',true),
        ('30000000-0000-4000-8000-000000000006','vendedor',false),
        ('30000000-0000-4000-8000-000000000101','admin',false),
        ('30000000-0000-4000-8000-000000000102','gerente',false),
        ('30000000-0000-4000-8000-000000000103','rrhh',true),
        ('30000000-0000-4000-8000-000000000199','sin perfil',false),
        ('','sin uid',false)
    ) AS t(uid,rol,activo) LOOP
        PERFORM set_config('request.jwt.claim.sub',actor.uid,true);
        FOREACH b IN ARRAY ARRAY['avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web'] LOOP
            puede_gestionar := actor.activo AND b<>'avatars'
                AND (actor.rol='admin' OR (actor.rol='gerente' AND b='landings-web'));
            puede_insertar := puede_gestionar OR (b='avatars' AND actor.activo
                AND actor.rol IN ('admin','gerente','supervisor','vendedor'));
            legado := CASE WHEN b='avatars' THEN '30000000-0000-4000-8000-000000000001-1760000000000.jpg' ELSE 'qa/legacy.jpg' END;
            ruta := CASE WHEN b='avatars' THEN
                coalesce(nullif(actor.uid,''),'30000000-0000-4000-8000-000000000199')||'-1760000000001.jpg'
                ELSE 'qa/test-'||coalesce(nullif(actor.uid,''),'sinuid')||'.jpg' END;
            SELECT count(*) INTO afectados FROM storage.objects WHERE bucket_id=b AND name=legado;
            IF afectados <> (CASE WHEN puede_gestionar THEN 1 ELSE 0 END)
            THEN RAISE EXCEPTION 'Storage SELECT: % % %',actor.uid,actor.rol,b; END IF;
            BEGIN
                INSERT INTO storage.objects(bucket_id,name,metadata)
                VALUES (b,ruta,'{"size":100,"mimetype":"image/jpeg"}');
                IF NOT puede_insertar THEN
                    RAISE EXCEPTION 'Storage INSERT permitido indebidamente: % %',actor.rol,b;
                END IF;
            EXCEPTION WHEN insufficient_privilege THEN
                IF puede_insertar THEN RAISE; END IF;
            END;
            UPDATE storage.objects SET metadata='{"qa":true}'
            WHERE bucket_id=b AND name=CASE WHEN puede_insertar THEN ruta ELSE legado END;
            GET DIAGNOSTICS afectados=ROW_COUNT;
            IF afectados <> (CASE WHEN puede_gestionar THEN 1 ELSE 0 END)
            THEN RAISE EXCEPTION 'Storage UPDATE: % %',actor.rol,b; END IF;
            DELETE FROM storage.objects
            WHERE bucket_id=b AND name=CASE WHEN puede_insertar THEN ruta ELSE legado END;
            GET DIAGNOSTICS afectados=ROW_COUNT;
            IF afectados <> (CASE WHEN puede_gestionar THEN 1 ELSE 0 END)
            THEN RAISE EXCEPTION 'Storage DELETE: % %',actor.rol,b; END IF;
            n:=n+1;
        END LOOP;
    END LOOP;
    IF n<>90 THEN RAISE EXCEPTION 'Matriz incompleta: %',n; END IF;
END;
$qa$;

-- 9 negative paths through the real INSERT policy, not only the helper.
DO $qa$
DECLARE a text:='30000000-0000-4000-8000-000000000001'; ruta text; n integer:=0;
BEGIN
    PERFORM set_config('request.jwt.claim.sub',a,true);
    FOREACH ruta IN ARRAY ARRAY[
        '30000000-0000-4000-8000-000000000002-1760000000050.jpg',
        a||'/1760000000050.jpg',
        a||'-1760000000050.pdf',
        a||'-1760000000050.svg',
        a||'-1760000000050.jpg.exe',
        a||'-1760000000050.jpg/otro.jpg',
        a||'-123.jpg',
        'otra-persona-'||a||'-1760000000050.jpg',
        a||'-1760000000050.jpg '
    ] LOOP
        BEGIN
            INSERT INTO storage.objects(bucket_id,name) VALUES('avatars',ruta);
            RAISE EXCEPTION 'Avatar ruta indebida: %',ruta;
        EXCEPTION WHEN insufficient_privilege THEN NULL; END;
        n:=n+1;
    END LOOP;
    IF n<>9 THEN RAISE EXCEPTION 'Matriz de rutas incompleta'; END IF;
END;
$qa$;

-- Test upsert/update and cross-bucket transitions used by Storage.
DO $qa$
DECLARE n integer:=0; afectados bigint;
BEGIN
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000005',true);
    INSERT INTO storage.objects(bucket_id,name,metadata) VALUES('logos-empresas','qa/legacy.jpg','{"upsert":true}')
      ON CONFLICT(bucket_id,name) DO UPDATE SET metadata=excluded.metadata;
    IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='logos-empresas' AND name='qa/legacy.jpg'
      AND metadata->>'upsert'='true') THEN RAISE EXCEPTION 'Admin upsert logo'; END IF;
    n:=n+1;

    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000004',true);
    INSERT INTO storage.objects(bucket_id,name,metadata) VALUES('landings-web','qa/legacy.jpg','{"upsert":true}')
      ON CONFLICT(bucket_id,name) DO UPDATE SET metadata=excluded.metadata;
    IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='landings-web' AND name='qa/legacy.jpg'
      AND metadata->>'upsert'='true') THEN RAISE EXCEPTION 'Gerente upsert landing'; END IF;
    n:=n+1;
    BEGIN
        INSERT INTO storage.objects(bucket_id,name,metadata) VALUES('logos-empresas','qa/legacy.jpg','{"upsert":false}')
          ON CONFLICT(bucket_id,name) DO UPDATE SET metadata=excluded.metadata;
        RAISE EXCEPTION 'Gerente upsert logo ajeno';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    n:=n+1;

    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);
    BEGIN
        INSERT INTO storage.objects(bucket_id,name,metadata)
        VALUES('avatars','30000000-0000-4000-8000-000000000001-1760000000000.jpg','{"upsert":true}')
          ON CONFLICT(bucket_id,name) DO UPDATE SET metadata=excluded.metadata;
        RAISE EXCEPTION 'Avatar existente sobrescrito';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    n:=n+1;
    INSERT INTO storage.objects(bucket_id,name) VALUES('avatars','30000000-0000-4000-8000-000000000001-1760000000051.PNG');
    n:=n+1;

    -- Cannot move from an unrelated permissive bucket into a restricted one.
    BEGIN
        UPDATE storage.objects SET bucket_id='logos-empresas',name='qa/movido.jpg'
          WHERE bucket_id='otros' AND name='qa.txt';
        RAISE EXCEPTION 'Vendedor mueve archivo a logos';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    n:=n+1;

    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000005',true);
    BEGIN
        UPDATE storage.objects SET bucket_id='avatars',
          name='30000000-0000-4000-8000-000000000005-1760000000052.jpg'
          WHERE bucket_id='logos-empresas' AND name='qa/legacy.jpg';
        RAISE EXCEPTION 'Admin mueve logo a avatar por UPDATE';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    n:=n+1;

    -- Existing avatar cannot be moved to another bucket by its own user.
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);
    UPDATE storage.objects SET bucket_id='otros' WHERE bucket_id='avatars'
      AND name='30000000-0000-4000-8000-000000000001-1760000000000.jpg';
    GET DIAGNOSTICS afectados=ROW_COUNT;
    IF afectados<>0 THEN RAISE EXCEPTION 'Avatar movido a otro bucket'; END IF;
    n:=n+1;

    -- Out-of-scope bucket still works under its intentionally permissive policy.
    INSERT INTO storage.objects(bucket_id,name) VALUES('otros','qa-otra.txt');
    UPDATE storage.objects SET metadata='{"ok":true}' WHERE bucket_id='otros' AND name='qa-otra.txt';
    GET DIAGNOSTICS afectados=ROW_COUNT;
    IF afectados<>1 OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='otros'
        AND name='qa-otra.txt' AND metadata->>'ok'='true') THEN RAISE EXCEPTION 'Otro bucket alterado'; END IF;
    DELETE FROM storage.objects WHERE bucket_id='otros' AND name='qa-otra.txt';
    GET DIAGNOSTICS afectados=ROW_COUNT;
    IF afectados<>1 THEN RAISE EXCEPTION 'Otro bucket: DELETE bloqueado'; END IF;
    n:=n+1;
    IF n<>9 THEN RAISE EXCEPTION 'Pruebas especiales incompletas'; END IF;
END;
$qa$;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub','',true);
DO $qa$
DECLARE b text; afectados bigint; n integer:=0;
BEGIN
    FOREACH b IN ARRAY ARRAY['avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web'] LOOP
        IF EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id=b)
        THEN RAISE EXCEPTION 'Anon lista %',b; END IF;
        BEGIN
            INSERT INTO storage.objects(bucket_id,name)
            VALUES(b,CASE WHEN b='avatars' THEN '30000000-0000-4000-8000-000000000001-1760000000053.jpg' ELSE 'qa/anon.jpg' END);
            RAISE EXCEPTION 'Anon inserta %',b;
        EXCEPTION WHEN insufficient_privilege THEN NULL; END;
        UPDATE storage.objects SET metadata='{"anon":true}' WHERE bucket_id=b;
        GET DIAGNOSTICS afectados=ROW_COUNT;
        IF afectados<>0 THEN RAISE EXCEPTION 'Anon UPDATE %',b; END IF;
        DELETE FROM storage.objects WHERE bucket_id=b;
        GET DIAGNOSTICS afectados=ROW_COUNT;
        IF afectados<>0 THEN RAISE EXCEPTION 'Anon DELETE %',b; END IF;
        n:=n+1;
    END LOOP;
    IF n<>9 THEN RAISE EXCEPTION 'Matriz anon incompleta'; END IF;
END;
$qa$;

RESET ROLE;
DO $qa$
BEGIN
    -- The 8 catalog/landing legacy paths plus 2 legacy avatars survive.
    IF (SELECT count(*) FROM storage.objects
       WHERE bucket_id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web')
         AND name IN ('qa/legacy.jpg','30000000-0000-4000-8000-000000000001-1760000000000.jpg','legado-sin-propietario.jpg'))<>10
    OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='avatars'
         AND name='30000000-0000-4000-8000-000000000001-1760000000000.jpg'
         AND metadata->>'size'='5316280')
    THEN RAISE EXCEPTION 'Archivo historico modificado o perdido'; END IF;
    IF (SELECT count(*) FROM storage.buckets WHERE public AND id IN ('avatars','banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web'))<>9
    OR NOT EXISTS(SELECT 1 FROM storage.buckets WHERE id='lead-producto-archivos' AND NOT public AND file_size_limit=10485760)
    THEN RAISE EXCEPTION 'Visibilidad/limite privado alterado'; END IF;
    IF EXISTS(SELECT 1 FROM pg_catalog.pg_policies WHERE schemaname='storage' AND tablename='objects'
          AND (policyname LIKE 'Administradores pueden % fotos de %' OR policyname='Authenticated users can upload avatars'
               OR policyname LIKE 'logos_empresas_%' OR policyname LIKE 'landings_web_%'))
    THEN RAISE EXCEPTION 'Politicas anteriores sobreviven'; END IF;
    IF has_function_privilege('anon','public.puede_subir_avatar_actual(text)','EXECUTE')
    OR has_function_privilege('anon','public.puede_gestionar_imagen_publica_actual(text)','EXECUTE')
    THEN RAISE EXCEPTION 'Helper expuesto a anon'; END IF;
END;
$qa$;
-- Final positive checks with only real production policies on these buckets,
-- to ensure the extra broad policies did not mask a missing permissive grant.
DROP POLICY qa_permisiva ON storage.objects;
DROP POLICY qa_anon_permisiva ON storage.objects;
DROP POLICY qa_anon_amplia_imagenes ON storage.objects;
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE b text; afectados bigint; n integer:=0;
BEGIN
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000005',true);
    FOREACH b IN ARRAY ARRAY['banderas','canales','logos-empresas','productos','puntos-venta','retails','zonas','landings-web'] LOOP
        INSERT INTO storage.objects(bucket_id,name,metadata) VALUES(b,'qa/produccion.jpg','{"size":100,"mimetype":"image/jpeg"}');
        IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id=b AND name='qa/produccion.jpg')
        THEN RAISE EXCEPTION 'Admin produccion SELECT %',b; END IF;
        INSERT INTO storage.objects(bucket_id,name,metadata) VALUES(b,'qa/produccion.jpg','{"upsert":true}')
          ON CONFLICT(bucket_id,name) DO UPDATE SET metadata=excluded.metadata;
        IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id=b AND name='qa/produccion.jpg' AND metadata->>'upsert'='true')
        THEN RAISE EXCEPTION 'Admin produccion UPSERT %',b; END IF;
        DELETE FROM storage.objects WHERE bucket_id=b AND name='qa/produccion.jpg';
        GET DIAGNOSTICS afectados=ROW_COUNT;
        IF afectados<>1 THEN RAISE EXCEPTION 'Admin produccion DELETE %',b; END IF;
        n:=n+1;
    END LOOP;
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000004',true);
    INSERT INTO storage.objects(bucket_id,name) VALUES('landings-web','qa/gerente.jpg');
    UPDATE storage.objects SET metadata='{"ok":true}' WHERE bucket_id='landings-web' AND name='qa/gerente.jpg';
    GET DIAGNOSTICS afectados=ROW_COUNT;
    IF afectados<>1 OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='landings-web' AND name='qa/gerente.jpg' AND metadata->>'ok'='true')
    THEN RAISE EXCEPTION 'Gerente produccion UPDATE'; END IF;
    DELETE FROM storage.objects WHERE bucket_id='landings-web' AND name='qa/gerente.jpg';
    GET DIAGNOSTICS afectados=ROW_COUNT;
    IF afectados<>1 THEN RAISE EXCEPTION 'Gerente produccion DELETE'; END IF;
    n:=n+1;
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);
    INSERT INTO storage.objects(bucket_id,name) VALUES('avatars','30000000-0000-4000-8000-000000000001-1760000000059.jpg');
    n:=n+1;
    IF n<>10 THEN RAISE EXCEPTION 'Positivas de produccion incompletas'; END IF;
END;
$qa$;
RESET ROLE;
SELECT 'OK - 131/131 PRUEBAS STORAGE IMAGENES SUPERADAS (90 matriz + 9 rutas + 9 especiales + 9 anon + 4 integridad + 10 positivas)' AS resultado;
ROLLBACK;

'@

try {
    # Do not inherit connection options, secrets or service definitions.
    foreach ($item in @(Get-ChildItem Env: | Where-Object { $_.Name -match '^PG' })) {
        $envBackup[$item.Name] = $item.Value
    }
    $envSet = $true
    foreach ($name in @($envBackup.Keys)) { [Environment]::SetEnvironmentVariable($name,$null,'Process') }
    $env:PGCLIENTENCODING = 'UTF8'
    $env:PGCONNECT_TIMEOUT = '5'
    $env:PGSSLMODE = 'disable'
    $env:PGPASSWORD = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
    [IO.File]::WriteAllText($pwFile,$env:PGPASSWORD + "`r`n",$utf8)

    Write-Host "`n[1/4] Inicializando PostgreSQL local aislado: $work" -ForegroundColor Cyan
    & $initdb "--pgdata=$data" '--username=postgres' '--auth=scram-sha-256' "--pwfile=$pwFile" '--encoding=UTF8' '--no-locale'
    if ($LASTEXITCODE -ne 0) { throw 'initdb fallo.' }
    Remove-Item -LiteralPath $pwFile -Force
    $startAttempted = $true
    & $pgctl -D $data -l $serverLog -o "-h 127.0.0.1 -p $Port" -w -t 30 start
    if ($LASTEXITCODE -ne 0) { throw 'pg_ctl start fallo. Revisar postgres.log.' }

    $actualData = Invoke-PgScalar "SELECT current_setting('data_directory')"
    $actualPort = Invoke-PgScalar "SELECT inet_server_port()"
    if ([IO.Path]::GetFullPath($actualData) -ine [IO.Path]::GetFullPath($data) -or $actualPort -ne "$Port") {
        throw 'No coincide la identidad de la instancia QA. Se cancela sin aplicar SQL.'
    }
    Write-Host "OK instancia: 127.0.0.1:$Port" -ForegroundColor Green

    Write-Host "`n[2/4] Creando datos ficticios e instalando las ocho migraciones" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'fixture.sql' $fixture)
    foreach ($m in $migrations) { Invoke-PgFile (Save-Sql $m.File $m.Text) }

    Write-Host "`n[3/4] Ejecutando pruebas de disponibilidad comercial" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'qa_disponibilidad.sql' $qaSql)
    $passed = 17
    Write-Host "`n[3/4] Ejecutando pruebas de ofrecimientos e inicio" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'qa_ofrecimientos_inicio.sql' $qaTx)
    $passed = 38
    Write-Host "`n[3/4] Ejecutando pruebas de finalizacion y Storage" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'qa_finalizacion_storage.sql' $qaFinal)
    $passed = 70
    Write-Host "`n[3/4] Ejecutando pruebas de cierre comercial" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'qa_cierre_comercial.sql' $qaCierre)
    $passed = 96
    Write-Host "`n[3/4] Ejecutando pruebas funcionales de VU" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'qa_vu.sql' $qaVU)
    $passed = 128
    Write-Host "`n[3/4] Ejecutando 2 pruebas VU con conexiones simultaneas" -ForegroundColor Cyan
    $actor = '30000000-0000-4000-8000-000000000001'
    $supervisor = '30000000-0000-4000-8000-000000000003'
    $op = '60000000-0000-4000-8000-000000000003'
    $verification = 'd0000000-0000-4000-8000-000000000003'
    $link = 'e0000000-0000-4000-8000-000000000003'
    $sqlA = @"
SET application_name='eaya_vu_a1';
SET statement_timeout='45s';
SET lock_timeout='35s';
BEGIN;
SET LOCAL ROLE service_role;
DO `$qa`$
DECLARE r jsonb;
BEGIN
 r:=public.vu_reservar_generacion('$actor','$op');
 IF r->>'resultado' IS DISTINCT FROM 'reservada' OR r->>'intento_id' IS NULL THEN RAISE EXCEPTION 'VU concurrencia A no reservo'; END IF;
END;
`$qa`$;
SELECT pg_sleep(15);
COMMIT;
SELECT 'VU_A1_OK';
"@
    $sqlB = @"
SET application_name='eaya_vu_b1';
SET statement_timeout='45s';
SET lock_timeout='35s';
BEGIN;
SET LOCAL ROLE service_role;
DO `$qa`$
DECLARE r jsonb;
BEGIN
 r:=public.vu_reservar_generacion('$supervisor','$op');
 IF r->>'resultado' IS DISTINCT FROM 'bloqueada' OR r ? 'intento_id' THEN RAISE EXCEPTION 'VU concurrencia B obtuvo reserva duplicada'; END IF;
END;
`$qa`$;
COMMIT;
SELECT 'VU_B1_OK';
"@
    $a = Start-QaSession 'eaya_vu_a1' $sqlA
    Wait-QaCondition "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name='eaya_vu_a1' AND state='active' AND wait_event='PgSleep')" 25 'A tiene la reserva abierta' $a
    $b = Start-QaSession 'eaya_vu_b1' $sqlB
    Wait-QaCondition "SELECT EXISTS (SELECT 1 FROM pg_stat_activity b CROSS JOIN pg_stat_activity a WHERE b.application_name='eaya_vu_b1' AND a.application_name='eaya_vu_a1' AND b.wait_event_type='Lock' AND a.pid = ANY(pg_blocking_pids(b.pid)))" 20 'B espera realmente a A' $b
    Wait-QaSession $a 'VU_A1_OK'
    Wait-QaSession $b 'VU_B1_OK'
    $counts = Invoke-PgScalar "SELECT count(*)||','||count(*) FILTER(WHERE estado='generando' AND created_by='$actor') FROM public.vu_solicitudes_generacion WHERE lead_producto_id='$op'"
    if ($counts -ne '1,1') { throw "Reserva VU duplicada o incorrecta: $counts" }
    $passed++
    Write-Host 'OK: 1/2 VU concurrencia (una sola reserva).' -ForegroundColor Green

    # Simulate receiving a valid link from VU, without external calls.
    $confirmed = Invoke-PgScalar "SELECT public.vu_confirmar_generacion('$actor','$op',(SELECT intento_id FROM public.vu_solicitudes_generacion WHERE lead_producto_id='$op'),'$verification','$link','https://vu.example.invalid/concurrencia')->>'ok'"
    if ($confirmed -ne 'true') { throw 'No se pudo preparar la confirmacion VU ficticia.' }
    $rowId = Invoke-PgScalar "SELECT id FROM public.cliente_verificaciones_identidad WHERE lead_producto_id='$op'"
    if ($rowId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'ID de verificacion local invalido.' }
    $sqlA = @"
SET application_name='eaya_vu_a2';
SET statement_timeout='45s';
SET lock_timeout='35s';
BEGIN;
SET LOCAL ROLE service_role;
DO `$qa`$
DECLARE r jsonb;
BEGIN
 r:=public.vu_actualizar_estado('$actor','$op','$rowId','success','fin');
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'success' THEN RAISE EXCEPTION 'VU A no confirmo success'; END IF;
END;
`$qa`$;
SELECT pg_sleep(15);
COMMIT;
SELECT 'VU_A2_OK';
"@
    $sqlB = @"
SET application_name='eaya_vu_b2';
SET statement_timeout='45s';
SET lock_timeout='35s';
BEGIN;
SET LOCAL ROLE service_role;
DO `$qa`$
DECLARE r jsonb;
BEGIN
 r:=public.vu_actualizar_estado('$supervisor','$op','$rowId','started','atrasado');
 IF r->'verificacion'->>'status' IS DISTINCT FROM 'success' OR r->'verificacion'->>'step' IS DISTINCT FROM 'fin' THEN
    RAISE EXCEPTION 'VU B hizo retroceder el estado';
 END IF;
END;
`$qa`$;
COMMIT;
SELECT 'VU_B2_OK';
"@
    $a = Start-QaSession 'eaya_vu_a2' $sqlA
    Wait-QaCondition "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name='eaya_vu_a2' AND state='active' AND wait_event='PgSleep')" 25 'A tiene success sin commit' $a
    $b = Start-QaSession 'eaya_vu_b2' $sqlB
    Wait-QaCondition "SELECT EXISTS (SELECT 1 FROM pg_stat_activity b CROSS JOIN pg_stat_activity a WHERE b.application_name='eaya_vu_b2' AND a.application_name='eaya_vu_a2' AND b.wait_event_type='Lock' AND a.pid = ANY(pg_blocking_pids(b.pid)))" 20 'B espera realmente success de A' $b
    Wait-QaSession $a 'VU_A2_OK'
    Wait-QaSession $b 'VU_B2_OK'
    $final = Invoke-PgScalar "SELECT status||','||step FROM public.cliente_verificaciones_identidad WHERE id='$rowId'"
    if ($final -ne 'success,fin') { throw "Estado VU final incorrecto: $final" }
    $passed++
    Write-Host 'OK: 2/2 VU concurrencia (success irreversible).' -ForegroundColor Green
    Write-Host "`n[3/4] Ejecutando matriz de autorizacion Storage de imagenes" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'qa_storage_imagenes.sql' $qaImagenes)
    $passed += 131


} catch {
    $failure = $_
    Write-Host "`nFALLO QA: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    Write-Host "`n[4/4] Cerrando solo los procesos del QA local" -ForegroundColor Cyan
    foreach ($proc in $procs) {
        try {
            if (-not $proc.HasExited) { $proc.Kill(); [void]$proc.WaitForExit(5000) }
            $proc.Dispose()
        } catch { Write-Warning "No se pudo cerrar una conexion QA: $_" }
    }
    try {
        if ($startAttempted) {
            & $pgctl -D $data -m fast -w -t 30 stop
            $stopCode = $LASTEXITCODE
            if ($stopCode -eq 0) { $serverStopped = $true }
            else {
                & $pgctl -D $data status
                # pg_ctl status returns 3 if no server is running.
                if ($LASTEXITCODE -eq 3) { $serverStopped = $true }
            }
        } else { $serverStopped = $true }
        if (-not $serverStopped) {
            Write-Warning "Verificar apagado del cluster QA: $data"
        }
    } catch {
        $serverStopped = $false
        Write-Warning "No se pudo verificar apagado: $_"
    } finally {
        if (Test-Path -LiteralPath $pwFile) {
            Remove-Item -LiteralPath $pwFile -Force -ErrorAction SilentlyContinue
        }
        if ($envSet) {
            foreach ($item in @(Get-ChildItem Env: | Where-Object { $_.Name -match '^PG' })) {
                [Environment]::SetEnvironmentVariable($item.Name,$null,'Process')
            }
            foreach ($name in @($envBackup.Keys)) {
                [Environment]::SetEnvironmentVariable($name,$envBackup[$name],'Process')
            }
        }
    }
    Write-Host "Logs y cluster local (sin datos reales): $work"
    if ($serverStopped) { Write-Host 'OK: cluster local detenido.' -ForegroundColor Green }
}
if ($null -ne $failure -or $passed -ne 261 -or -not $serverStopped) {
    throw "QA NO APROBADO. Pruebas superadas: $passed/261. Revisar los logs."
}
Write-Host "`nOK - 261/261 PRUEBAS SUPERADAS (130 anteriores + 131 Storage imagenes)" -ForegroundColor Green
Write-Host 'No se modifico Supabase, Vercel, Git ni la base de produccion.'
