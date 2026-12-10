# One-command setup for the VocaDB Airflow pipeline (Windows PowerShell 5.1+ / PowerShell 7).
# Usage: powershell -ExecutionPolicy Bypass -File scripts\setup.ps1 [-Reset] [-NoWait]

param(
    [switch]$Reset,
    [switch]$NoWait,
    [switch]$Help
)

$ErrorActionPreference = 'Continue'
$DagId = 'vocadb_albums_pipeline'
$RunTimeoutSec = 1500
$script:StepName = 'starting'
$OnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

function Test-StartedFromExplorer {
    if (-not $OnWindows) { return $false }
    try {
        $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
        return ((Get-Process -Id $parentId -ErrorAction Stop).Name -eq 'explorer')
    } catch { return $false }
}
$PauseAtEnd = Test-StartedFromExplorer

function Stop-Script([int]$Code) {
    if ($PauseAtEnd) { Read-Host 'Press Enter to close this window' | Out-Null }
    exit $Code
}

function Write-Step([string]$Text) { $script:StepName = $Text; Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text) { Write-Host '  [OK] ' -ForegroundColor Green -NoNewline; Write-Host $Text }
function Write-Warn([string]$Text) { Write-Host '  [WARNING] ' -ForegroundColor Yellow -NoNewline; Write-Host $Text }
function Write-Info([string]$Text) { Write-Host "  $Text" }

function Fail([string]$Problem, [string]$Fix = '') {
    $bar = '################################################################'
    Write-Host ''
    Write-Host $bar -ForegroundColor Red
    Write-Host '#                                                              #' -ForegroundColor Red
    Write-Host '#                  SETUP FAILED - NOT RUNNING                  #' -ForegroundColor Red
    Write-Host '#                                                              #' -ForegroundColor Red
    Write-Host $bar -ForegroundColor Red
    Write-Host ''
    Write-Host 'Step:     ' -ForegroundColor Red -NoNewline; Write-Host $script:StepName
    Write-Host 'Problem:  ' -ForegroundColor Red -NoNewline; Write-Host $Problem
    if ($Fix) { Write-Host 'Fix:      ' -ForegroundColor Red -NoNewline; Write-Host $Fix }
    Write-Host ''
    Write-Host 'After fixing the problem, run the script again: powershell -ExecutionPolicy Bypass -File scripts\setup.ps1'
    Write-Host ''
    Stop-Script 1
}

if ($Help) {
    Write-Host 'Usage: powershell -ExecutionPolicy Bypass -File scripts\setup.ps1 [-Reset] [-NoWait]'
    Write-Host ''
    Write-Host 'Sets up and starts the whole pipeline (PostgreSQL + Airflow) with Docker,'
    Write-Host "then waits until the DAG $DagId has finished successfully."
    Write-Host ''
    Write-Host '  -Reset    delete the containers and the database volume first (fresh start)'
    Write-Host '  -NoWait   do not wait for the first DAG run to finish'
    exit 0
}

$Root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $Root
$EnvFile = Join-Path $Root '.env'
$EnvExample = Join-Path $Root '.env.example'

# ---------------------------------------------------------------- helpers
$script:ComposeStandalone = $false
function DC {
    if ($script:ComposeStandalone) { & docker-compose @args } else { & docker compose @args }
}

function Test-DockerRunning {
    & docker info *> $null
    return ($LASTEXITCODE -eq 0)
}

function Read-EnvLines { return @(Get-Content -LiteralPath $EnvFile) }

function Write-EnvLines([string[]]$Lines) {
    $text = ($Lines -join "`n") + "`n"
    [IO.File]::WriteAllText($EnvFile, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-EnvValue([string]$Key) {
    $value = ''
    foreach ($line in (Read-EnvLines)) {
        if ($line.StartsWith("$Key=")) { $value = $line.Substring($Key.Length + 1) }
    }
    return $value
}

function Set-EnvValue([string]$Key, [string]$Value) {
    $lines = Read-EnvLines
    $found = $false
    $out = foreach ($line in $lines) {
        if ($line.StartsWith("$Key=")) { $found = $true; "$Key=$Value" } else { $line }
    }
    if (-not $found) { $out = @($out) + "$Key=$Value" }
    Write-EnvLines @($out)
}

function Test-PortBusy([int]$Port) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne(500) -and $client.Connected) { return $true }
    } catch { } finally { $client.Close() }
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
    try { $listener.Start(); $listener.Stop(); return $false } catch { return $true }
}

function Test-Url([string]$Url, [bool]$NoProxy) {
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Timeout = 10000
        if ($NoProxy) { $req.Proxy = $null }
        $resp = $req.GetResponse()
        $code = [int]$resp.StatusCode
        $resp.Close()
        return ($code -ge 200 -and $code -lt 400)
    } catch { return $false }
}

# ---------------------------------------------------------------- tools
Write-Step '1/9 Checking required tools'

if (-not (Test-Path -LiteralPath (Join-Path $Root 'docker-compose.yml'))) {
    Fail "docker-compose.yml not found in $Root." 'Run the script from inside the cloned project: powershell -ExecutionPolicy Bypass -File scripts\setup.ps1'
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Fail 'Docker is not installed.' 'Install Docker Desktop for Windows from https://docs.docker.com/desktop/setup/install/windows-install/ (with the WSL 2 backend), start it once, then run this script again.'
}
$dockerVersion = (& docker --version) 2>$null
if ($dockerVersion -match 'podman') { Fail "'docker' is Podman, which is not supported." 'Install Docker Desktop: https://docs.docker.com/get-docker/' }
Write-Ok "Docker found: $dockerVersion"

if (-not (Test-DockerRunning)) {
    Write-Warn 'Docker is installed but not running. Trying to start Docker Desktop...'
    if ($OnWindows) {
        $candidates = @(
            (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'),
            (Join-Path $env:LOCALAPPDATA 'Docker\Docker Desktop.exe')
        )
        foreach ($exe in $candidates) {
            if ($exe -and (Test-Path -LiteralPath $exe)) { Start-Process -FilePath $exe | Out-Null; break }
        }
    } elseif ($IsMacOS) {
        & open -a Docker 2>$null
    }
    Write-Info 'Waiting for the Docker engine (up to 3 minutes)...'
    for ($i = 0; $i -lt 60; $i++) {
        if (Test-DockerRunning) { break }
        Start-Sleep -Seconds 3
    }
    if (-not (Test-DockerRunning)) {
        Fail 'Docker is installed but the Docker engine is not running.' 'Start Docker Desktop, wait until it says "Engine running", then run this script again. If it does not start, install WSL 2: wsl --install'
    }
}
Write-Ok 'Docker engine is running'

& docker compose version *> $null
if ($LASTEXITCODE -eq 0) {
    $script:ComposeStandalone = $false
} elseif ((Get-Command docker-compose -ErrorAction SilentlyContinue) -and ((& docker-compose version --short 2>$null) -match '^v?[2-9]')) {
    $script:ComposeStandalone = $true
} else {
    Fail 'Docker Compose v2 is not installed.' 'Update Docker Desktop (Docker Compose is included): https://docs.docker.com/desktop/'
}
Write-Ok ("Docker Compose found: " + ((DC version --short) 2>$null))

$osType = (& docker info --format '{{.OSType}}') 2>$null
if ($osType -and $osType -ne 'linux') {
    Fail "Docker is running in '$osType' container mode." 'Right-click the Docker icon in the taskbar and choose "Switch to Linux containers...", then run this script again.'
}

$memBytes = 0
[void][long]::TryParse(((& docker info --format '{{.MemTotal}}') 2>$null), [ref]$memBytes)
if ($memBytes -gt 0 -and $memBytes -lt 3500000000) {
    Write-Warn ("Docker has only {0} MB of memory. Airflow needs about 4 GB - increase it in Docker Desktop > Settings > Resources (or .wslconfig) if containers crash." -f [int]($memBytes / 1000000))
}

if (Test-Url 'https://vocadb.net' $false) { Write-Ok 'Internet connection to vocadb.net works' }
else { Write-Warn 'Could not reach https://vocadb.net - the image build and the scraper need internet access.' }

# ---------------------------------------------------------------- .env
Write-Step '2/9 Preparing the .env file'

if (-not (Test-Path -LiteralPath $EnvExample)) { Fail '.env.example is missing.' 'Restore it from the repository: git checkout -- .env.example' }

if (-not (Test-Path -LiteralPath $EnvFile)) {
    Write-EnvLines @(Get-Content -LiteralPath $EnvExample)
    Write-Ok 'Created .env from .env.example (default logins: Airflow admin / admin)'
} else {
    Write-EnvLines (Read-EnvLines)
    Write-Ok 'Using the existing .env'
}

foreach ($line in (Get-Content -LiteralPath $EnvExample)) {
    if ($line -eq '' -or $line.StartsWith('#') -or -not $line.Contains('=')) { continue }
    $key = $line.Substring(0, $line.IndexOf('='))
    $present = @(Read-EnvLines | Where-Object { $_.StartsWith("$key=") }).Count -gt 0
    if (-not $present) { Write-EnvLines (@(Read-EnvLines) + $line); Write-Info "added missing setting $key" }
}

$required = @('POSTGRES_USER', 'POSTGRES_PASSWORD', 'POSTGRES_DB', 'VOCADB_DB_HOST', 'VOCADB_DB_NAME', 'VOCADB_DB_USER',
              'VOCADB_DB_PASSWORD', 'AIRFLOW__DATABASE__SQL_ALCHEMY_CONN', 'AIRFLOW__WEBSERVER__SECRET_KEY',
              '_AIRFLOW_WWW_USER_USERNAME', '_AIRFLOW_WWW_USER_PASSWORD')
foreach ($key in $required) {
    if (-not (Get-EnvValue $key)) { Fail "$key is empty in .env." 'Set it in .env (see .env.example), or delete .env and run the script again.' }
}

$PgUser = Get-EnvValue 'POSTGRES_USER'
$PgDb = Get-EnvValue 'POSTGRES_DB'
$DataDb = Get-EnvValue 'VOCADB_DB_NAME'
if ((Get-EnvValue 'VOCADB_DB_USER') -cne $PgUser) { Fail 'VOCADB_DB_USER and POSTGRES_USER in .env are different.' 'Make them the same, or delete .env and run the script again.' }
if ((Get-EnvValue 'VOCADB_DB_PASSWORD') -cne (Get-EnvValue 'POSTGRES_PASSWORD')) { Fail 'VOCADB_DB_PASSWORD and POSTGRES_PASSWORD in .env are different.' 'Make them the same, or delete .env and run the script again.' }
if ((Get-EnvValue 'VOCADB_DB_HOST') -ne 'postgres') { Fail "VOCADB_DB_HOST in .env must be 'postgres' for Docker." 'Set VOCADB_DB_HOST=postgres in .env.' }
if ($DataDb -ne 'vocadb_albums') { Fail "VOCADB_DB_NAME in .env must be 'vocadb_albums' (it is created by docker/init-db.sql)." 'Set VOCADB_DB_NAME=vocadb_albums in .env.' }
$conn = Get-EnvValue 'AIRFLOW__DATABASE__SQL_ALCHEMY_CONN'
if (-not ($conn.StartsWith("postgresql+psycopg2://${PgUser}:") -and $conn.EndsWith("@postgres:5432/$PgDb"))) {
    Fail 'AIRFLOW__DATABASE__SQL_ALCHEMY_CONN in .env does not match POSTGRES_USER / POSTGRES_DB.' "It must look like postgresql+psycopg2://${PgUser}:<password>@postgres:5432/$PgDb"
}
Write-Ok '.env settings are consistent'

# ---------------------------------------------------------------- user id
Write-Step '3/9 Setting the user id for Airflow'

if ($OnWindows) {
    $AirflowUid = '50000'
} else {
    $AirflowUid = (& id -u).Trim()
    if ($AirflowUid -eq '0') { $AirflowUid = '50000' }
}
if ((Get-EnvValue 'AIRFLOW_UID') -ne $AirflowUid) {
    Set-EnvValue 'AIRFLOW_UID' $AirflowUid
    Write-Ok "AIRFLOW_UID set to $AirflowUid"
} else {
    Write-Ok "AIRFLOW_UID is already $AirflowUid"
}

# ---------------------------------------------------------------- folders
Write-Step '4/9 Preparing the logs/ and data/ folders'

foreach ($dir in @('logs', 'data')) {
    $path = Join-Path $Root $dir
    if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Path $path | Out-Null }
    if (-not (Test-Path -LiteralPath $path)) { Fail "Could not create the $dir folder." "Check that you have write access to $Root." }
}
if (-not $OnWindows) {
    & docker run --rm -v "${Root}/logs:/fix/logs:z" -v "${Root}/data:/fix/data:z" alpine:3.20 chown -R "${AirflowUid}:$((& id -g).Trim())" /fix/logs /fix/data *> $null
}
Write-Ok 'logs/ and data/ are ready'

# ---------------------------------------------------------------- ports
Write-Step '5/9 Checking ports'

if ($Reset) {
    Write-Warn '-Reset: removing the containers and the database volume'
    DC down -v --remove-orphans
    if ($LASTEXITCODE -ne 0) { Fail 'docker compose down failed.' 'Check the messages above.' }
}

$running = (DC ps -q --status running) 2>$null
if ($running) {
    Write-Info 'Containers of this project are already running - keeping their ports.'
} else {
    foreach ($pair in @(@('AIRFLOW_WEB_PORT', 8080), @('POSTGRES_HOST_PORT', 5432))) {
        $key = $pair[0]
        $port = 0
        if (-not [int]::TryParse((Get-EnvValue $key), [ref]$port)) { $port = $pair[1] }
        $original = $port
        $tries = 0
        while (Test-PortBusy $port) {
            $tries++
            if ($tries -gt 50) { Fail "No free port found for $key near $original." "Stop the programs using ports $original-$port, then run the script again." }
            $port++
        }
        Set-EnvValue $key "$port"
        if ($port -ne $original) { Write-Warn "Port $original is already in use, using $port for $key instead." }
        else { Write-Ok "Port $port is free ($key)" }
    }
}
$WebPort = Get-EnvValue 'AIRFLOW_WEB_PORT'

# ---------------------------------------------------------------- start
Write-Step '6/9 Building the image and starting the containers (first run: 5-10 minutes)'

DC config -q
if ($LASTEXITCODE -ne 0) { Fail 'docker-compose.yml or .env is invalid.' 'Check the error above.' }

DC up -d --build
if ($LASTEXITCODE -ne 0) {
    Write-Host ''
    Write-Host '---- last log lines of postgres and airflow-init ----'
    $initLogs = (DC logs --tail 60 postgres airflow-init) 2>&1 | Out-String
    Write-Host $initLogs
    $hint = 'Read the log lines above.'
    if ($initLogs -match 'password authentication failed') {
        $hint = 'The database volume was created with a different password. Run: powershell -ExecutionPolicy Bypass -File scripts\setup.ps1 -Reset'
    } elseif ($initLogs -match 'PermissionError') {
        $hint = 'Folder permissions are wrong. Delete the logs folder and run the script again.'
    } elseif ($initLogs -match 'forbidden by its access permissions|port is already allocated') {
        $hint = 'A port is blocked. Run the script again, it will pick a different port.'
    }
    Fail 'docker compose could not start the containers.' $hint
}
Write-Ok 'Containers started'

# ---------------------------------------------------------------- database
Write-Step '7/9 Checking the databases'

for ($i = 0; $i -lt 30; $i++) {
    DC exec -T postgres pg_isready -U $PgUser -d $PgDb *> $null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 2
}
DC exec -T postgres pg_isready -U $PgUser -d $PgDb *> $null
if ($LASTEXITCODE -ne 0) { Fail 'PostgreSQL is not ready.' 'Run: docker compose logs postgres' }

$exists = (DC exec -T postgres psql -U $PgUser -d $PgDb -tAc "SELECT 1 FROM pg_database WHERE datname = '$DataDb'") 2>$null
if (-not ("$exists" -match '1')) {
    Write-Warn "Database $DataDb is missing (old database volume) - creating it."
    DC exec -T postgres psql -U $PgUser -d $PgDb -c "CREATE DATABASE $DataDb" *> $null
    if ($LASTEXITCODE -ne 0) { Fail "Could not create the database $DataDb." 'Run: powershell -ExecutionPolicy Bypass -File scripts\setup.ps1 -Reset' }
}
Write-Ok "Databases $PgDb and $DataDb exist"

# ---------------------------------------------------------------- airflow
Write-Step '8/9 Waiting for Airflow'

$ready = $false
for ($i = 0; $i -lt 60; $i++) {
    DC exec -T airflow-webserver curl -fsS http://localhost:8080/health *> $null
    if ($LASTEXITCODE -eq 0) { $ready = $true; break }
    Start-Sleep -Seconds 5
}
if (-not $ready) {
    DC logs --tail 40 airflow-webserver
    Fail 'The Airflow webserver did not start within 5 minutes.' 'Read the log lines above, or run: docker compose logs airflow-webserver'
}
Write-Ok 'Airflow webserver is up'

$hostOk = $false
for ($i = 0; $i -lt 12; $i++) {
    if (Test-Url "http://localhost:$WebPort/health" $true) { $hostOk = $true; break }
    Start-Sleep -Seconds 5
}
if (-not $hostOk) { Fail "Airflow runs, but http://localhost:$WebPort is not reachable from this computer." "Check that no firewall or VPN blocks localhost:$WebPort." }
Write-Ok "http://localhost:$WebPort is reachable"

$scheduler = (DC ps -q --status running airflow-scheduler) 2>$null
if (-not $scheduler) {
    DC logs --tail 40 airflow-scheduler
    Fail 'The Airflow scheduler is not running.' 'Read the log lines above, or run: docker compose logs airflow-scheduler'
}
Write-Ok 'Airflow scheduler is running'

$found = $false
for ($i = 0; $i -lt 24; $i++) {
    $dags = (DC exec -T airflow-scheduler airflow dags list -o plain) 2>$null | Out-String
    if ($dags -match $DagId) { $found = $true; break }
    Start-Sleep -Seconds 5
}
if (-not $found) {
    DC exec -T airflow-scheduler airflow dags list-import-errors
    Fail "The DAG $DagId was not loaded by Airflow." 'Read the import errors above.'
}
DC exec -T airflow-scheduler airflow dags unpause $DagId *> $null
Write-Ok "DAG $DagId is loaded and active"

# ---------------------------------------------------------------- first run
function Get-RunLines {
    $out = (DC exec -T airflow-scheduler airflow dags list-runs -d $DagId -o plain) 2>$null
    return @($out | Where-Object { $_ -match "^\s*$DagId\s" })
}
function Get-RunCount([object[]]$Lines, [string]$State) {
    $pattern = '\s' + $State + '(\s|$)'
    return @($Lines | Where-Object { $_ -match $pattern }).Count
}

if (-not $NoWait) {
    Write-Step '9/9 Waiting for the pipeline run (scrape -> clean -> load, usually 1-3 minutes)'
    $baseFailed = Get-RunCount (Get-RunLines) 'failed'
    $start = Get-Date
    $triggered = $false
    while ($true) {
        $runs = Get-RunLines
        if ((Get-RunCount $runs 'success') -ge 1) { Write-Ok 'A DAG run finished successfully'; break }
        if ((Get-RunCount $runs 'failed') -gt $baseFailed) {
            $failedLine = @($runs | Where-Object { $_ -match '\sfailed(\s|$)' })[0]
            $runId = ($failedLine.Trim() -split '\s+')[1]
            Write-Host ''
            Write-Host "---- task states of $runId ----"
            DC exec -T airflow-scheduler airflow tasks states-for-dag-run $DagId $runId -o plain
            Fail "The DAG run $runId failed." "Open http://localhost:$WebPort , click the red task and read its log (also in logs\dag_id=$DagId\). Most often the computer has no internet access to vocadb.net."
        }
        $elapsed = [int]((Get-Date) - $start).TotalSeconds
        if (-not $triggered -and $elapsed -gt 90 -and $runs.Count -eq 0) {
            Write-Info 'No run was scheduled yet - triggering one manually.'
            DC exec -T airflow-scheduler airflow dags trigger $DagId *> $null
            $triggered = $true
        }
        if ($elapsed -ge $RunTimeoutSec) { Fail "The DAG did not finish within $([int]($RunTimeoutSec / 60)) minutes." "Open http://localhost:$WebPort and check the task logs." }
        Write-Info ("still running... ({0}m {1}s)" -f [int][math]::Floor($elapsed / 60), ($elapsed % 60))
        Start-Sleep -Seconds 15
    }

    $rowsText = ((DC exec -T postgres psql -U $PgUser -d $DataDb -tAc 'SELECT COUNT(*) FROM albums') 2>$null | Out-String).Trim()
    $rows = 0
    [void][int]::TryParse($rowsText, [ref]$rows)
    if ($rows -lt 200) { Fail "The albums table has only $rows rows (expected 200+)." "Check the task logs in http://localhost:$WebPort" }
    Write-Ok "Table albums in $DataDb has $rows rows"
    if (Test-Path -LiteralPath (Join-Path $Root 'data\clean_albums.csv')) { Write-Ok 'data/clean_albums.csv was created' }
} else {
    Write-Step '9/9 Skipping the wait for the first run (-NoWait)'
}

# ---------------------------------------------------------------- done
$bar = '################################################################'
Write-Host ''
Write-Host $bar -ForegroundColor Green
Write-Host '#                                                              #' -ForegroundColor Green
Write-Host '#              SETUP COMPLETE - EVERYTHING IS RUNNING          #' -ForegroundColor Green
Write-Host '#                                                              #' -ForegroundColor Green
Write-Host $bar -ForegroundColor Green
Write-Host ''
Write-Host "Airflow UI:   http://localhost:$WebPort"
Write-Host ("Login:        {0} / {1}" -f (Get-EnvValue '_AIRFLOW_WWW_USER_USERNAME'), (Get-EnvValue '_AIRFLOW_WWW_USER_PASSWORD'))
Write-Host "DAG:          $DagId (runs daily)"
Write-Host ("PostgreSQL:   localhost:{0}, user {1}, databases {2} and {3}" -f (Get-EnvValue 'POSTGRES_HOST_PORT'), $PgUser, $PgDb, $DataDb)
Write-Host ''
Write-Host 'Useful commands:'
Write-Host "  docker compose exec postgres psql -U $PgUser -d $DataDb -c `"SELECT COUNT(*) FROM albums;`""
Write-Host "  docker compose exec airflow-scheduler airflow dags trigger $DagId"
Write-Host '  docker compose down        # stop everything'
Write-Host ''
Stop-Script 0
