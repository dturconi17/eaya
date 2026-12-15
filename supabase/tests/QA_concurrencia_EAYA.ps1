# QA local EAYA: concurrencia de cupos comerciales.
# Compatible con Windows PowerShell 5.1.
# No lee .env, no usa Supabase, no conecta a produccion, no modifica el repo.
# Usa un cluster PostgreSQL nuevo, datos ficticios y las dos migraciones exactas.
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
    @{ File='20261214190000_seguridad_operaciones_comerciales.sql'; SHA='bcb9d8a973fc1618af51d3c016252e1fc744ccd1c4102302992333b160154f51' }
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
$procs = New-Object 'System.Collections.Generic.List[System.Diagnostics.Process]'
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

    if (-not $proc.WaitForExit(45000)) {
        throw "Timeout en $($session.Name)."
    }

    $proc.WaitForExit()

    $exitCode = $proc.ExitCode

    $outText = [IO.File]::ReadAllText($session.Out)
    $errText = [IO.File]::ReadAllText($session.Err)

    if ($null -eq $exitCode) {
        throw "No se pudo recuperar ExitCode de $($session.Name). Salida: $outText Error: $errText"
    }

    if ($exitCode -ne 0 -or -not $outText.Contains($marker)) {
        throw "Fallo en $($session.Name). ExitCode=$exitCode. Salida: $outText Error: $errText"
    }

    Write-Host "  OK sesion $($session.Name): ExitCode=$exitCode" -ForegroundColor Green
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

    Write-Host "`n[2/4] Creando datos ficticios e instalando las dos migraciones" -ForegroundColor Cyan
    Invoke-PgFile (Save-Sql 'fixture.sql' $fixture)
    foreach ($m in $migrations) { Invoke-PgFile (Save-Sql $m.File $m.Text) }

    Write-Host "`n[3/4] Ejecutando 3 pruebas con dos conexiones reales" -ForegroundColor Cyan
    $seller = '30000000-0000-4000-8000-000000000001'
    $product = '40000000-0000-4000-8000-000000000001'
    $cases = @(
        @{ N=1; Name='Reserva confirmada'; Finish='COMMIT'; Complete=$false; Allow=$false; Pending=1; Completed=0 },
        @{ N=2; Name='Reserva convertida en contratacion'; Finish='COMMIT'; Complete=$true; Allow=$false; Pending=0; Completed=1 },
        @{ N=3; Name='Reserva revertida'; Finish='ROLLBACK'; Complete=$false; Allow=$true; Pending=1; Completed=0 }
    )
    foreach ($case in $cases) {
        $n = $case.N
        $client = '50000000-0000-4000-8000-00000000000' + $n
        $idA = '60000000-0000-4000-8000-00000000000' + $n
        $idB = '70000000-0000-4000-8000-00000000000' + $n
        $nameA = "eaya_qa_a_$n"
        $nameB = "eaya_qa_b_$n"
        $insertA = "INSERT INTO public.lead_producto(id,cliente_id,producto_id) VALUES ('$idA','$client','$product');"
        $insertB = "INSERT INTO public.lead_producto(id,cliente_id,producto_id) VALUES ('$idB','$client','$product');"
        $complete = ''
        if ($case.Complete) {
            $complete = "UPDATE public.lead_producto SET estado='completado' WHERE id='$idA';"
        }
        $startTx = @"
SET statement_timeout = '45s';
SET lock_timeout = '35s';
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','$seller',true);
"@
        $sqlA = @"
SET application_name = '$nameA';
$startTx
$insertA
$complete
SELECT pg_sleep(15);
$($case.Finish);
SELECT 'OK_A';
"@
        if ($case.Allow) {
            $actionB = $insertB
        } else {
            # Fail on any other error; in particular, a unique-index error is
            # not sufficient proof of correct quota accounting.
            $actionB = @"
DO `$qa`$
BEGIN
    BEGIN
        $insertB
        RAISE EXCEPTION 'FALLO: segunda reserva admitida';
    EXCEPTION WHEN check_violation THEN
        IF SQLERRM <> 'El cliente alcanzo el maximo de contrataciones para este producto.' THEN
            RAISE;
        END IF;
    END;
END;
`$qa`$;
"@
        }
        $sqlB = @"
SET application_name = '$nameB';
$startTx
$actionB
COMMIT;
SELECT 'OK_B';
"@
        Write-Host "`nPrueba ${n}: $($case.Name)" -ForegroundColor Yellow

        $a = Start-QaSession $nameA $sqlA
        Wait-QaCondition "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name='$nameA' AND state='active' AND wait_event='PgSleep')" 25 'A tiene reserva abierta' $a
        $b = Start-QaSession $nameB $sqlB
        Wait-QaCondition "SELECT EXISTS (SELECT 1 FROM pg_stat_activity b CROSS JOIN pg_stat_activity a WHERE b.application_name='$nameB' AND a.application_name='$nameA' AND b.wait_event_type='Lock' AND b.wait_event='advisory' AND a.pid = ANY(pg_blocking_pids(b.pid)))" 20 'B espera el advisory lock de A' $b
        Write-Host '  OK: B espera realmente el bloqueo de A.' -ForegroundColor Green

        Wait-QaSession $a 'OK_A'
        Wait-QaSession $b 'OK_B'
        $counts = Invoke-PgScalar "SELECT count(*) FILTER (WHERE estado='pendiente_datos') || ',' || count(*) FILTER (WHERE estado='completado') || ',' || count(*) FROM public.lead_producto WHERE cliente_id='$client' AND producto_id='$product'"
        $expected = "$($case.Pending),$($case.Completed),1"
        if ($counts -ne $expected) { throw "Conteo incorrecto: $counts, esperado $expected." }
        $winner = $idA
        if ($case.Allow) { $winner = $idB }
        $actualWinner = Invoke-PgScalar "SELECT id FROM public.lead_producto WHERE cliente_id='$client' AND producto_id='$product'"
        if ($actualWinner -ne $winner) { throw 'No coincide la operacion que debia persistir.' }
        Write-Host "  OK: pendientes=$($case.Pending); completadas=$($case.Completed); total=1" -ForegroundColor Green
        $passed++
    }
    $total = Invoke-PgScalar "SELECT count(*) FROM public.lead_producto"
    if ($total -ne '3') { throw "Total final local inesperado: $total" }

} catch {
    $failure = $_
    Write-Host "`nFALLO QA: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    Write-Host "`n[4/4] Cerrando solo los procesos del QA local" -ForegroundColor Cyan
    foreach ($p in $procs) {
        try {
            if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }
            $p.Dispose()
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
if ($null -ne $failure -or $passed -ne 3 -or -not $serverStopped) {
    throw "QA NO APROBADO. Pruebas superadas: $passed/3. Revisar los logs."
}
Write-Host "`nOK - 3/3 PRUEBAS DE CONCURRENCIA SUPERADAS" -ForegroundColor Green
Write-Host 'No se modifico Supabase, Vercel, Git ni la base de produccion.'
