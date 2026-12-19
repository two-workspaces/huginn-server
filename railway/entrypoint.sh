#!/bin/bash
# Railway entrypoint for Huginn: one container runs
#   Puma on $PORT        the web app; it also looks after the next one (huginn_worker.rb)
#   bin/threaded.rb      the scheduler and job worker: without it no agent runs on its own
#   Smokescreen          an outgoing proxy that refuses private addresses, for agents' requests
# Anything that would stop Huginn at startup shows a notice page on $PORT instead, so the deploy
# doesn't restart in a loop. Everything Huginn keeps is in Postgres; there is no volume here.
set -u
set -o pipefail
cd /app || exit 1
export HOME=/app PORT="${PORT:-8080}"

R=/app/railway
NOTICE_PID=
NOTICE_TEXT=
PIDS=()
STOPPING=
web=

log() { echo "railway: $*" >&2; }

stop_notice() {
  if [ -n "$NOTICE_PID" ]; then
    kill "$NOTICE_PID" 2>/dev/null
    wait "$NOTICE_PID" 2>/dev/null
    NOTICE_PID=
    NOTICE_TEXT=
  fi
}

# show_notice TITLE BODY: the notice page in the background while we keep retrying
show_notice() {
  if [ "$NOTICE_TEXT" = "$1|$2" ] && kill -0 "$NOTICE_PID" 2>/dev/null; then return 0; fi
  stop_notice
  env -i PATH="$PATH" LANG=C.UTF-8 ruby "$R/notice.rb" "$PORT" "$1" "$2" &
  NOTICE_PID=$!
  NOTICE_TEXT="$1|$2"
}

# notice TITLE BODY: stop here until a variable changes (which redeploys the service)
notice() {
  log "$1"
  printf '%s\n' "$2" | sed 's/^/railway:   /' >&2
  stop_notice
  exec env -i PATH="$PATH" LANG=C.UTF-8 ruby "$R/notice.rb" "$PORT" "$1" "$2"
}

on_term() {
  STOPPING=1
  stop_notice
  for p in "${PIDS[@]}" $web; do kill -TERM "$p" 2>/dev/null; done
  for p in "${PIDS[@]}" $web; do wait "$p" 2>/dev/null; done
  exit 0
}
trap on_term TERM INT

# --- sign-up: an invitation code is always needed unless SKIP_INVITATION_CODE is true. With no
# code of its own Huginn falls back to a public one ("try-huginn"); use a random one instead.
if [ "${INVITATION_CODE:-try-huginn}" = try-huginn ]; then
  INVITATION_CODE=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
  log "INVITATION_CODE is not set (or is the public default), so nobody can sign up"
fi
export INVITATION_CODE

# --- agents that run commands or read files in this container stay off in this template
case "${ENABLE_INSECURE_AGENTS:-false}" in
  false|'') ;;
  *) log "ENABLE_INSECURE_AGENTS is ignored: the Shell Command and Local File agents stay off" ;;
esac
export ENABLE_INSECURE_AGENTS=false

# --- memory
limit=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
mem_mb=0
case "$limit" in ''|max) ;; *[!0-9]*) ;; *) mem_mb=$((limit / 1024 / 1024)) ;; esac
floor="${HUGINN_MIN_MEMORY_MB:-450}"
if [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -lt "$floor" ] 2>/dev/null; then
  notice "not enough memory" "This service has ${mem_mb} MB of memory; Huginn needs at least ${floor} MB.
Raise the memory limit in the service's settings (or remove it), then redeploy."
fi

# --- variables
if ! out=$(ruby "$R/check.rb" vars 2>&1); then
  notice "$(head -n 1 <<<"$out")" "$(tail -n +2 <<<"$out")"
fi
export TIMEZONE="${TIMEZONE:-UTC}"
export SMTP_DOMAIN="${SMTP_DOMAIN:-$DOMAIN}"
export SMTP_ENABLE_STARTTLS_AUTO="${SMTP_ENABLE_STARTTLS_AUTO:-true}"
export EMAIL_FROM_ADDRESS="${EMAIL_FROM_ADDRESS:-huginn@$DOMAIN}"

# --- agents' web requests go through Smokescreen, which refuses private addresses: other Railway
# services, this container, cloud metadata. ENABLE_SMOKESCREEN=false turns that off.
smokescreen=
case "${ENABLE_SMOKESCREEN:-true}" in
  false|0|no|off) log "ENABLE_SMOKESCREEN is off: agents can reach this project's private network" ;;
  *)
    smokescreen=1
    export OUTBOUND_PROXY="${OUTBOUND_PROXY:-http://127.0.0.1:4750}"
    export AGENT_PROXY="${AGENT_PROXY:-http://127.0.0.1:4750}"
    # ALLOWED_PRIVATE_HOSTS=api.railway.internal,other.railway.internal: hosts agents may reach
    # all the same. (Smokescreen's --allow-address takes IP addresses only, and Railway's change.)
    SMOKESCREEN_OPTS="${SMOKESCREEN_OPTS:-}"
    for host in $(tr ',' ' ' <<<"${ALLOWED_PRIVATE_HOSTS:-}"); do
      if ! [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
        notice "ALLOWED_PRIVATE_HOSTS is not a list of host names" "Separate host names with commas, without http://, port or path, e.g. api.railway.internal"
      fi
      SMOKESCREEN_OPTS="$SMOKESCREEN_OPTS --unsafe-ip-filter-bypassed-domain=$host"
    done
    if [ -n "$SMOKESCREEN_OPTS" ]; then
      # shellcheck disable=SC2086 # a list of flags
      out=$(env -i PATH="$PATH" timeout 2 smokescreen --listen-ip 127.0.0.1 --listen-port 4750 $SMOKESCREEN_OPTS 2>&1)
      case $? in
        0|124) ;;
        *) notice "SMOKESCREEN_OPTS is not valid" "Smokescreen, the proxy for agents' web requests, refuses these options:
$(tail -n 1 <<<"$out" | cut -c1-300)
Correct or remove SMOKESCREEN_OPTS. To let agents reach another Railway service, use ALLOWED_PRIVATE_HOSTS=name.railway.internal." ;;
      esac
    fi ;;
esac

# One web process of ~200 MB in a small container, two from 900 MB: each answers one request at a
# time (Huginn's own setting), so with one a slow page makes the others wait.
# The background worker is replaced when it outgrows the second figure (MB).
if [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -lt 900 ]; then
  processes=1 worker_mb=220
  export RAILWAY_SMALL=1
else
  processes=2 worker_mb=512
fi
export DELAYED_JOB_MAX_MEMORY="${DELAYED_JOB_MAX_MEMORY:-$worker_mb}"
export WEB_CONCURRENCY="${WEB_CONCURRENCY:-$processes}"

# Notice within ~15 seconds that Postgres was restarted, instead of waiting on a dead connection.
add_db_option() {
  case "$DATABASE_URL" in
    *[?\&]"$1"=*) ;;
    *\?*) DATABASE_URL="$DATABASE_URL&$1=$2" ;;
    *) DATABASE_URL="$DATABASE_URL?$1=$2" ;;
  esac
}
add_db_option connect_timeout 5
add_db_option keepalives_idle 10
add_db_option keepalives_interval 5
add_db_option keepalives_count 2
add_db_option tcp_user_timeout 15000
export DATABASE_URL

# --- wait for Postgres, behind a notice page after a few tries
wait_for_postgres() {
  local tries=0 out
  while :; do
    out=$(ruby "$R/check.rb" db 2>&1) && break
    tries=$((tries + 1))
    if [ $tries -eq 1 ] || [ $((tries % 20)) -eq 0 ]; then
      log "$(head -n 1 <<<"$out"): $(tail -n +2 <<<"$out" | head -n 1)"
    fi
    # some grace first: Postgres often starts alongside us
    [ $tries -ge 8 ] && show_notice "$(head -n 1 <<<"$out")" "$(tail -n +2 <<<"$out")"
    if [ $tries -lt 20 ]; then sleep 5 & else sleep 15 & fi
    wait $!
  done
  log "Postgres answers"
}

# --- tables and administrator
mkdir -p tmp/pids tmp/cache tmp/sockets log
try=1
while :; do
  wait_for_postgres # each time: a Postgres that went away meanwhile doesn't count as a try
  bundle exec rake railway:setup &
  PIDS=("$!")
  wait "${PIDS[0]}"
  rc=$?
  PIDS=()
  [ $rc -eq 0 ] && break
  if [ $rc -eq 3 ]; then
    notice "$(head -n 1 /tmp/railway-notice)" "The first administrator is created from SEED_USERNAME, SEED_EMAIL and SEED_PASSWORD.
Correct the variable; nothing has been changed yet."
  fi
  if [ $try -ge 3 ]; then
    notice "the database could not be prepared" "Creating or migrating the tables failed three times. The deploy logs have the full message; redeploy to try again."
  fi
  log "preparing the database failed (code $rc); trying again in 10 seconds"
  try=$((try + 1))
  sleep 10 &
  wait $!
done
stop_notice

if [ -n "$smokescreen" ]; then
  # shellcheck disable=SC2086 # SMOKESCREEN_OPTS is a list of flags
  (
    child=
    trap 'kill -TERM "$child" 2>/dev/null; exit 0' TERM INT
    while :; do
      env -i PATH="$PATH" GOMEMLIMIT=48MiB smokescreen --listen-ip 127.0.0.1 --listen-port 4750 $SMOKESCREEN_OPTS &
      child=$!
      wait "$child"
      log "Smokescreen ended with code $?; starting it again in 5 seconds"
      sleep 5 &
      child=$!
      wait "$child"
    done
  ) &
  PIDS+=("$!")
fi

rm -f /tmp/huginn-worker.pid
bash "$R/memory-guard.sh" &
PIDS+=("$!")

log "starting Huginn on port $PORT"
while :; do
  bundle exec puma -C "$R/puma.rb" &
  web=$!
  wait "$web"
  rc=$?
  [ -n "$STOPPING" ] && exit 0
  [ $rc -eq 137 ] || break
  # killed for its memory: start it again here, without using up Railway's restarts
  log "the web process was killed, probably out of memory; starting it again"
  sleep 3 & # its background worker notices and leaves
  wait $!
done
log "Huginn stopped (code $rc)"
for p in "${PIDS[@]}"; do kill -TERM "$p" 2>/dev/null; done
exit "$rc"
