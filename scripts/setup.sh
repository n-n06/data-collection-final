#!/usr/bin/env bash
# One-command setup for the VocaDB Airflow pipeline (Linux and macOS).
# Usage: bash scripts/setup.sh [--reset] [--no-wait]

set -uo pipefail

DAG_ID="vocadb_albums_pipeline"
WAIT_FOR_RUN=1
RESET=0
RUN_TIMEOUT=1500

if [ -t 1 ]; then
    RED=$'\033[1;31m'; GREEN=$'\033[1;32m'; YELLOW=$'\033[1;33m'; BLUE=$'\033[1;34m'; RESET_C=$'\033[0m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; RESET_C=""
fi

STEP_NAME="starting"
step() { STEP_NAME="$1"; printf '\n%s==> %s%s\n' "$BLUE" "$1" "$RESET_C"; }
ok()   { printf '%s  [OK]%s %s\n' "$GREEN" "$RESET_C" "$1"; }
warn() { printf '%s  [WARNING]%s %s\n' "$YELLOW" "$RESET_C" "$1"; }
info() { printf '  %s\n' "$1"; }

fail() {
    printf '\n%s' "$RED"
    printf '################################################################\n'
    printf '#                                                              #\n'
    printf '#                  SETUP FAILED - NOT RUNNING                  #\n'
    printf '#                                                              #\n'
    printf '################################################################\n'
    printf '%s\n' "$RESET_C"
    printf '%sStep:%s     %s\n' "$RED" "$RESET_C" "$STEP_NAME"
    printf '%sProblem:%s  %s\n' "$RED" "$RESET_C" "$1"
    if [ -n "${2:-}" ]; then
        printf '%sFix:%s      %s\n' "$RED" "$RESET_C" "$2"
    fi
    printf '\nAfter fixing the problem, run the script again: bash scripts/setup.sh\n\n'
    exit 1
}

usage() {
    cat <<EOF
Usage: bash scripts/setup.sh [options]

Sets up and starts the whole pipeline (PostgreSQL + Airflow) with Docker,
then waits until the DAG $DAG_ID has finished successfully.

Options:
  --reset     delete the containers and the database volume first (fresh start)
  --no-wait   do not wait for the first DAG run to finish
  -h, --help  show this help
EOF
}

for arg in "$@"; do
    case "$arg" in
        --reset) RESET=1 ;;
        --no-wait) WAIT_FOR_RUN=0 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; fail "Unknown option: $arg" "Use one of the options listed above." ;;
    esac
done

cd "$(dirname "$0")/.." || fail "Cannot open the project folder."
ROOT="$(pwd)"
OS="$(uname -s)"

# ---------------------------------------------------------------- tools
step "1/9 Checking required tools"

[ -f "$ROOT/docker-compose.yml" ] || fail "docker-compose.yml not found in $ROOT." "Run the script from inside the cloned project: bash scripts/setup.sh"

if ! command -v docker >/dev/null 2>&1; then
    if [ "$OS" = "Darwin" ]; then
        fail "Docker is not installed." "Install Docker Desktop for Mac from https://docs.docker.com/desktop/setup/install/mac-install/ , start it once, then run this script again."
    else
        fail "Docker is not installed." "Install Docker Engine from https://docs.docker.com/engine/install/ (or Docker Desktop), then run this script again."
    fi
fi
if docker --version 2>/dev/null | grep -qi podman; then
    fail "'docker' is Podman, which is not supported." "Install Docker Engine or Docker Desktop: https://docs.docker.com/get-docker/"
fi
ok "Docker found: $(docker --version)"

DOCKER=(docker)
docker_running() { "${DOCKER[@]}" info >/dev/null 2>&1; }

if ! docker_running; then
    DOCKER_ERR="$(docker info 2>&1 || true)"
    if printf '%s' "$DOCKER_ERR" | grep -qi "permission denied"; then
        if command -v sudo >/dev/null 2>&1 && sudo docker info >/dev/null 2>&1; then
            DOCKER=(sudo docker)
            warn "Your user cannot access Docker directly, so docker commands will run with sudo."
            info "(To avoid this: sudo usermod -aG docker \$USER, then log out and back in.)"
        else
            fail "Your user has no permission to use Docker." "Run: sudo usermod -aG docker \$USER , log out and log back in, then run this script again."
        fi
    else
        warn "Docker is installed but not running. Trying to start it..."
        if [ "$OS" = "Darwin" ]; then
            open -a Docker >/dev/null 2>&1 || true
        elif command -v systemctl >/dev/null 2>&1; then
            if systemctl list-unit-files docker.service >/dev/null 2>&1; then
                sudo systemctl start docker >/dev/null 2>&1 || true
            fi
            systemctl --user start docker-desktop >/dev/null 2>&1 || true
        fi
        for _ in $(seq 1 60); do
            docker_running && break
            if [ "${DOCKER[0]}" = "docker" ] && docker info 2>&1 | grep -qi "permission denied" \
                && command -v sudo >/dev/null 2>&1 && sudo docker info >/dev/null 2>&1; then
                DOCKER=(sudo docker)
                warn "Docker commands will run with sudo."
                break
            fi
            sleep 3
        done
        docker_running || fail "Docker is installed but the Docker engine is not running." "Start Docker Desktop (or run: sudo systemctl start docker), wait until it is ready, then run this script again."
    fi
fi
ok "Docker engine is running"

if "${DOCKER[@]}" compose version >/dev/null 2>&1; then
    COMPOSE=("${DOCKER[@]}" compose)
elif command -v docker-compose >/dev/null 2>&1 && docker-compose version --short 2>/dev/null | grep -qE '^v?[2-9]'; then
    if [ "${DOCKER[0]}" = "sudo" ]; then COMPOSE=(sudo docker-compose); else COMPOSE=(docker-compose); fi
else
    fail "Docker Compose v2 is not installed." "Install the Docker Compose plugin: https://docs.docker.com/compose/install/ (it is included in Docker Desktop)."
fi
dc() { "${COMPOSE[@]}" "$@"; }
ok "Docker Compose found: $(dc version --short 2>/dev/null || dc version | head -n1)"

OSTYPE_D="$("${DOCKER[@]}" info --format '{{.OSType}}' 2>/dev/null || echo linux)"
[ "$OSTYPE_D" = "linux" ] || fail "Docker is running in '$OSTYPE_D' container mode." "Switch Docker to Linux containers and run this script again."

MEM_BYTES="$("${DOCKER[@]}" info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
case "$MEM_BYTES" in ''|*[!0-9]*) MEM_BYTES=0 ;; esac
if [ "$MEM_BYTES" -gt 0 ] && [ "$MEM_BYTES" -lt 3500000000 ]; then
    warn "Docker has only $((MEM_BYTES / 1000000)) MB of memory. Airflow needs about 4 GB - increase it in Docker Desktop > Settings > Resources if containers crash."
fi

if command -v curl >/dev/null 2>&1; then
    if curl -sS -o /dev/null -m 15 https://vocadb.net >/dev/null 2>&1; then
        ok "Internet connection to vocadb.net works"
    else
        warn "Could not reach https://vocadb.net - the image build and the scraper need internet access."
    fi
fi

# ---------------------------------------------------------------- .env
step "2/9 Preparing the .env file"

[ -f .env.example ] || fail ".env.example is missing." "Restore it from the repository: git checkout -- .env.example"

if [ ! -f .env ]; then
    cp .env.example .env || fail "Could not create .env."
    ok "Created .env from .env.example (default logins: Airflow admin / admin)"
else
    ok "Using the existing .env"
fi

tr -d '\r' < .env > .env.tmp && mv .env.tmp .env
[ -n "$(tail -c1 .env)" ] && echo >> .env

env_get() { grep -E "^$1=" .env | tail -n1 | cut -d= -f2-; }
env_set() {
    if grep -qE "^$1=" .env; then
        K="$1" V="$2" awk 'BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"] }
            index($0, k "=") == 1 { print k "=" v; next } { print }' .env > .env.tmp && mv .env.tmp .env
    else
        printf '%s=%s\n' "$1" "$2" >> .env
    fi
}

while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|\#*) continue ;; esac
    key="${line%%=*}"
    if ! grep -qE "^$key=" .env; then
        printf '%s\n' "$line" >> .env
        info "added missing setting $key"
    fi
done < .env.example

for key in POSTGRES_USER POSTGRES_PASSWORD POSTGRES_DB VOCADB_DB_HOST VOCADB_DB_NAME VOCADB_DB_USER \
           VOCADB_DB_PASSWORD AIRFLOW__DATABASE__SQL_ALCHEMY_CONN AIRFLOW__WEBSERVER__SECRET_KEY \
           _AIRFLOW_WWW_USER_USERNAME _AIRFLOW_WWW_USER_PASSWORD; do
    [ -n "$(env_get "$key")" ] || fail "$key is empty in .env." "Set it in .env (see .env.example), or delete .env and run the script again."
done

PG_USER="$(env_get POSTGRES_USER)"
PG_DB="$(env_get POSTGRES_DB)"
DATA_DB="$(env_get VOCADB_DB_NAME)"
[ "$(env_get VOCADB_DB_USER)" = "$PG_USER" ] || fail "VOCADB_DB_USER and POSTGRES_USER in .env are different." "Make them the same, or delete .env and run the script again."
[ "$(env_get VOCADB_DB_PASSWORD)" = "$(env_get POSTGRES_PASSWORD)" ] || fail "VOCADB_DB_PASSWORD and POSTGRES_PASSWORD in .env are different." "Make them the same, or delete .env and run the script again."
[ "$(env_get VOCADB_DB_HOST)" = "postgres" ] || fail "VOCADB_DB_HOST in .env must be 'postgres' for Docker." "Set VOCADB_DB_HOST=postgres in .env."
[ "$DATA_DB" = "vocadb_albums" ] || fail "VOCADB_DB_NAME in .env must be 'vocadb_albums' (it is created by docker/init-db.sql)." "Set VOCADB_DB_NAME=vocadb_albums in .env."
case "$(env_get AIRFLOW__DATABASE__SQL_ALCHEMY_CONN)" in
    "postgresql+psycopg2://$PG_USER:"*"@postgres:5432/$PG_DB") ;;
    *) fail "AIRFLOW__DATABASE__SQL_ALCHEMY_CONN in .env does not match POSTGRES_USER / POSTGRES_DB." "It must look like postgresql+psycopg2://$PG_USER:<password>@postgres:5432/$PG_DB" ;;
esac
ok ".env settings are consistent"

# ---------------------------------------------------------------- user id
step "3/9 Setting the user id for Airflow"

HOST_UID="$(id -u)"; HOST_GID="$(id -g)"
if [ "$HOST_UID" = "0" ] && [ -n "${SUDO_UID:-}" ]; then
    HOST_UID="$SUDO_UID"; HOST_GID="${SUDO_GID:-0}"
fi
if [ "$HOST_UID" = "0" ]; then
    AIRFLOW_UID=50000
    warn "Running as root - Airflow will use the default user id 50000."
else
    AIRFLOW_UID="$HOST_UID"
fi
if [ "$(env_get AIRFLOW_UID)" != "$AIRFLOW_UID" ]; then
    env_set AIRFLOW_UID "$AIRFLOW_UID"
    ok "AIRFLOW_UID set to $AIRFLOW_UID"
else
    ok "AIRFLOW_UID is already $AIRFLOW_UID"
fi

# ---------------------------------------------------------------- folders
step "4/9 Preparing the logs/ and data/ folders"

mkdir -p logs data || fail "Could not create the logs/ and data/ folders." "Check that you have write access to $ROOT."

if [ "$OS" != "Darwin" ]; then
    WRONG_OWNER="$(find logs data ! -uid "$AIRFLOW_UID" -print 2>/dev/null | head -n1)"
    if [ -n "$WRONG_OWNER" ]; then
        warn "Some files in logs/ or data/ belong to another user (e.g. $WRONG_OWNER). Fixing ownership..."
        if [ "$(id -u)" = "0" ]; then
            chown -R "$AIRFLOW_UID:$HOST_GID" logs data || fail "Could not change the owner of logs/ and data/."
        elif "${DOCKER[@]}" run --rm -v "$ROOT/logs:/fix/logs:z" -v "$ROOT/data:/fix/data:z" alpine:3.20 \
                chown -R "$AIRFLOW_UID:$HOST_GID" /fix/logs /fix/data >/dev/null 2>&1; then
            info "fixed with a temporary Docker container"
        elif command -v sudo >/dev/null 2>&1; then
            info "sudo may ask for your password."
            sudo chown -R "$AIRFLOW_UID:$HOST_GID" logs data \
                || fail "Could not change the owner of logs/ and data/." "Run: sudo chown -R $AIRFLOW_UID:$HOST_GID logs data"
        else
            fail "logs/ or data/ belong to another user." "Run as root: chown -R $AIRFLOW_UID:$HOST_GID logs data"
        fi
    fi
fi
chmod -R u+rwX logs data 2>/dev/null || true
ok "logs/ and data/ are ready"

# ---------------------------------------------------------------- ports
step "5/9 Checking ports"

port_busy() {
    (exec 3<>"/dev/tcp/127.0.0.1/$1") >/dev/null 2>&1 && return 0
    if command -v nc >/dev/null 2>&1; then nc -z 127.0.0.1 "$1" >/dev/null 2>&1 && return 0; fi
    return 1
}

if [ "$RESET" = "1" ]; then
    warn "--reset: removing the containers and the database volume"
    dc down -v --remove-orphans || fail "docker compose down failed." "Check the messages above."
fi

if [ -n "$(dc ps -q --status running 2>/dev/null)" ]; then
    info "Containers of this project are already running - keeping their ports."
else
    for pair in "AIRFLOW_WEB_PORT:8080" "POSTGRES_HOST_PORT:5432"; do
        key="${pair%%:*}"; port="$(env_get "$key")"
        case "$port" in ''|*[!0-9]*) port="${pair##*:}" ;; esac
        original="$port"
        tries=0
        while port_busy "$port"; do
            tries=$((tries + 1))
            [ "$tries" -le 50 ] || fail "No free port found for $key near $original." "Stop the programs using ports $original-$port, then run the script again."
            port=$((port + 1))
        done
        env_set "$key" "$port"
        if [ "$port" != "$original" ]; then
            warn "Port $original is already in use, using $port for $key instead."
        else
            ok "Port $port is free ($key)"
        fi
    done
fi
WEB_PORT="$(env_get AIRFLOW_WEB_PORT)"

# ---------------------------------------------------------------- start
step "6/9 Building the image and starting the containers (first run: 5-10 minutes)"

dc config -q || fail "docker-compose.yml or .env is invalid." "Check the error above."

if ! dc up -d --build; then
    printf '\n---- last log lines of postgres and airflow-init ----\n'
    dc logs --tail 40 postgres airflow-init 2>&1 | tail -n 60
    HINT="Read the log lines above."
    if dc logs airflow-init 2>&1 | grep -qi "password authentication failed"; then
        HINT="The database volume was created with a different password. Run: bash scripts/setup.sh --reset"
    elif dc logs airflow-init 2>&1 | grep -qi "PermissionError"; then
        HINT="Folder permissions are wrong. Run: sudo chown -R $AIRFLOW_UID:$HOST_GID logs data , then run the script again."
    fi
    fail "docker compose could not start the containers." "$HINT"
fi
ok "Containers started"

# ---------------------------------------------------------------- database
step "7/9 Checking the databases"

for _ in $(seq 1 30); do
    dc exec -T postgres pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1 && break
    sleep 2
done
dc exec -T postgres pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1 || fail "PostgreSQL is not ready." "Run: docker compose logs postgres"

if ! dc exec -T postgres psql -U "$PG_USER" -d "$PG_DB" -tAc "SELECT 1 FROM pg_database WHERE datname = '$DATA_DB'" 2>/dev/null | grep -q 1; then
    warn "Database $DATA_DB is missing (old database volume) - creating it."
    dc exec -T postgres psql -U "$PG_USER" -d "$PG_DB" -c "CREATE DATABASE $DATA_DB" >/dev/null \
        || fail "Could not create the database $DATA_DB." "Run: bash scripts/setup.sh --reset"
fi
ok "Databases $PG_DB and $DATA_DB exist"

# ---------------------------------------------------------------- airflow
step "8/9 Waiting for Airflow"

READY=0
for _ in $(seq 1 60); do
    if dc exec -T airflow-webserver curl -fsS http://localhost:8080/health >/dev/null 2>&1; then READY=1; break; fi
    sleep 5
done
[ "$READY" = "1" ] || { dc logs --tail 40 airflow-webserver; fail "The Airflow webserver did not start within 5 minutes." "Read the log lines above, or run: docker compose logs airflow-webserver"; }
ok "Airflow webserver is up"

if command -v curl >/dev/null 2>&1; then
    HOST_OK=0
    for _ in $(seq 1 12); do
        curl -fsS --noproxy '*' -m 5 "http://localhost:$WEB_PORT/health" >/dev/null 2>&1 && { HOST_OK=1; break; }
        sleep 5
    done
    [ "$HOST_OK" = "1" ] || fail "Airflow runs, but http://localhost:$WEB_PORT is not reachable from this computer." "Check that no firewall or VPN blocks localhost:$WEB_PORT."
    ok "http://localhost:$WEB_PORT is reachable"
fi

[ -n "$(dc ps -q --status running airflow-scheduler 2>/dev/null)" ] || { dc logs --tail 40 airflow-scheduler; fail "The Airflow scheduler is not running." "Read the log lines above, or run: docker compose logs airflow-scheduler"; }
ok "Airflow scheduler is running"

FOUND=0
for _ in $(seq 1 24); do
    if dc exec -T airflow-scheduler airflow dags list -o plain 2>/dev/null | grep -q "$DAG_ID"; then FOUND=1; break; fi
    sleep 5
done
if [ "$FOUND" != "1" ]; then
    dc exec -T airflow-scheduler airflow dags list-import-errors 2>&1 | tail -n 30
    fail "The DAG $DAG_ID was not loaded by Airflow." "Read the import errors above."
fi
dc exec -T airflow-scheduler airflow dags unpause "$DAG_ID" >/dev/null 2>&1 || true
ok "DAG $DAG_ID is loaded and active"

# ---------------------------------------------------------------- first run
count_runs() { printf '%s\n' "$1" | grep -E "^ *$DAG_ID " | grep -cw "$2"; }
list_runs() { dc exec -T airflow-scheduler airflow dags list-runs -d "$DAG_ID" -o plain 2>/dev/null | tr -d '\r'; }

if [ "$WAIT_FOR_RUN" = "1" ]; then
    step "9/9 Waiting for the pipeline run (scrape -> clean -> load, usually 1-3 minutes)"
    RUNS="$(list_runs)"
    BASE_FAILED="$(count_runs "$RUNS" failed)"
    START=$SECONDS
    TRIGGERED=0
    while true; do
        RUNS="$(list_runs)"
        if [ "$(count_runs "$RUNS" success)" -ge 1 ]; then
            ok "A DAG run finished successfully"
            break
        fi
        if [ "$(count_runs "$RUNS" failed)" -gt "$BASE_FAILED" ]; then
            RUN_ID="$(printf '%s\n' "$RUNS" | grep -E "^ *$DAG_ID " | grep -w failed | awk '{print $2}' | head -n1)"
            printf '\n---- task states of %s ----\n' "$RUN_ID"
            dc exec -T airflow-scheduler airflow tasks states-for-dag-run "$DAG_ID" "$RUN_ID" -o plain 2>/dev/null
            fail "The DAG run $RUN_ID failed." "Open http://localhost:$WEB_PORT , click the red task and read its log (also in logs/dag_id=$DAG_ID/). Most often the computer has no internet access to vocadb.net."
        fi
        ELAPSED=$((SECONDS - START))
        if [ "$TRIGGERED" = "0" ] && [ "$ELAPSED" -gt 90 ] && [ "$(printf '%s\n' "$RUNS" | grep -cE "^ *$DAG_ID ")" = "0" ]; then
            info "No run was scheduled yet - triggering one manually."
            dc exec -T airflow-scheduler airflow dags trigger "$DAG_ID" >/dev/null 2>&1 || true
            TRIGGERED=1
        fi
        [ "$ELAPSED" -lt "$RUN_TIMEOUT" ] || fail "The DAG did not finish within $((RUN_TIMEOUT / 60)) minutes." "Open http://localhost:$WEB_PORT and check the task logs."
        info "still running... ($((ELAPSED / 60))m $((ELAPSED % 60))s)"
        sleep 15
    done

    ROWS="$(dc exec -T postgres psql -U "$PG_USER" -d "$DATA_DB" -tAc "SELECT COUNT(*) FROM albums" 2>/dev/null | tr -d '[:space:]')"
    case "$ROWS" in ''|*[!0-9]*) ROWS=0 ;; esac
    [ "$ROWS" -ge 200 ] || fail "The albums table has only $ROWS rows (expected 200+)." "Check the task logs in http://localhost:$WEB_PORT"
    ok "Table albums in $DATA_DB has $ROWS rows"
    [ -f data/clean_albums.csv ] && ok "data/clean_albums.csv was created"
else
    step "9/9 Skipping the wait for the first run (--no-wait)"
fi

# ---------------------------------------------------------------- done
printf '\n%s' "$GREEN"
printf '################################################################\n'
printf '#                                                              #\n'
printf '#              SETUP COMPLETE - EVERYTHING IS RUNNING          #\n'
printf '#                                                              #\n'
printf '################################################################\n'
printf '%s\n' "$RESET_C"
printf 'Airflow UI:   http://localhost:%s\n' "$WEB_PORT"
printf 'Login:        %s / %s\n' "$(env_get _AIRFLOW_WWW_USER_USERNAME)" "$(env_get _AIRFLOW_WWW_USER_PASSWORD)"
printf 'DAG:          %s (runs daily)\n' "$DAG_ID"
printf 'PostgreSQL:   localhost:%s, user %s, databases %s and %s\n' "$(env_get POSTGRES_HOST_PORT)" "$PG_USER" "$PG_DB" "$DATA_DB"
printf '\nUseful commands:\n'
printf '  %s exec postgres psql -U %s -d %s -c "SELECT COUNT(*) FROM albums;"\n' "${COMPOSE[*]}" "$PG_USER" "$DATA_DB"
printf '  %s exec airflow-scheduler airflow dags trigger %s\n' "${COMPOSE[*]}" "$DAG_ID"
printf '  %s down        # stop everything\n\n' "${COMPOSE[*]}"
