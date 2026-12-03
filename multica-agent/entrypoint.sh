#!/usr/bin/env bash
set -euo pipefail

log() {
  printf '[multica-agent] %s\n' "$*"
}

require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    printf '[multica-agent] required environment variable %s is empty\n' "$name" >&2
    exit 1
  fi
}

for name in PROXYAPI_KEY LITELLM_MASTER_KEY LITELLM_SALT_KEY DATABASE_URL FORGEJO_URL FORGEJO_TOKEN MULTICA_SERVER_URL MULTICA_APP_URL; do
  require_env "$name"
done

if [[ -z "${UI_PASSWORD:-}" ]]; then
  unset UI_PASSWORD
fi

mkdir -p \
  "$HOME/.config/opencode" \
  "$HOME/.multica" \
  "$HOME/multica_workspaces"

if [[ ! -f "$HOME/.config/opencode/opencode.json" ]]; then
  cp /app/opencode.default.json "$HOME/.config/opencode/opencode.json"
fi

litellm --config /app/litellm/config.yaml --host 0.0.0.0 --port 4000 > >(tee "$HOME/.litellm.log") 2>&1 &
litellm_pid=$!
daemon_pid=""

shutdown() {
  trap - TERM INT
  log 'stopping'
  if [[ -n "$daemon_pid" ]]; then
    kill -TERM "$daemon_pid" 2>/dev/null || true
  fi
  kill -TERM "$litellm_pid" 2>/dev/null || true
  if [[ -n "$daemon_pid" ]]; then
    wait "$daemon_pid" 2>/dev/null || true
  fi
  wait "$litellm_pid" 2>/dev/null || true
  exit 0
}
trap shutdown TERM INT

log 'waiting for litellm'
ready=0
for _ in $(seq 1 60); do
  if curl -sf http://127.0.0.1:4000/health/liveliness >/dev/null; then
    ready=1
    break
  fi
  if ! kill -0 "$litellm_pid" 2>/dev/null; then
    log 'litellm exited before becoming healthy; last log lines:'
    tail -100 "$HOME/.litellm.log" >&2 || true
    exit 1
  fi
  sleep 1
done
if [[ "$ready" != 1 ]]; then
  log 'litellm did not become healthy in 60 seconds; last log lines:'
  tail -100 "$HOME/.litellm.log" >&2 || true
  exit 1
fi
log 'litellm is healthy'

git config --global user.name "${GIT_USER_NAME:-multica-agent}"
git config --global user.email "${GIT_USER_EMAIL:-multica-agent@localhost}"
git config --global credential.helper store
git config --global init.defaultBranch main

credential_input="$(python3 - "$FORGEJO_URL" "${FORGEJO_USER:-forgejo}" "$FORGEJO_TOKEN" <<'PY'
import sys
from urllib.parse import urlparse

raw_url, username, token = sys.argv[1:4]
parsed = urlparse(raw_url if '://' in raw_url else f'https://{raw_url}')
if parsed.scheme not in {'http', 'https'} or not parsed.hostname:
    raise SystemExit(f'invalid FORGEJO_URL: {raw_url!r}')
host = parsed.hostname
try:
    port = parsed.port
except ValueError as exc:
    raise SystemExit(f'invalid FORGEJO_URL port: {exc}')
if port is not None:
    host = f'{host}:{port}'
print(f'protocol={parsed.scheme}')
print(f'host={host}')
print(f'username={username}')
print(f'password={token}')
print()
PY
)"
printf '%s\n' "$credential_input" | git credential approve
chmod 600 "$HOME/.git-credentials" 2>/dev/null || true

rewritten_multica_server_url="$(python3 - "$MULTICA_SERVER_URL" "${MULTICA_BACKEND_PROXY_PORT:-18080}" <<'PY'
import sys
from urllib.parse import urlsplit, urlunsplit

raw_url, proxy_port = sys.argv[1:3]
parts = urlsplit(raw_url)
try:
    port = parts.port
except ValueError:
    port = None
if parts.scheme in {'http', 'https'} and parts.hostname in {'127.0.0.1', 'localhost', 'host.docker.internal'} and port in {8080, 18080}:
    print(urlunsplit((parts.scheme, f'host.docker.internal:{proxy_port}', parts.path, parts.query, parts.fragment)))
else:
    print(raw_url)
PY
)"
if [[ "$rewritten_multica_server_url" != "$MULTICA_SERVER_URL" ]]; then
  log "rewriting host-loopback Multica URL to the bridge proxy at port ${MULTICA_BACKEND_PROXY_PORT:-18080}"
  MULTICA_SERVER_URL="$rewritten_multica_server_url"
  export MULTICA_SERVER_URL
fi

multica config set server_url "$MULTICA_SERVER_URL" >/dev/null
multica config set app_url "$MULTICA_APP_URL" >/dev/null
multica config set workspaces_root "${MULTICA_WORKSPACES_ROOT:-$HOME/multica_workspaces}" >/dev/null
if [[ -n "${MULTICA_DAEMON_DEVICE_NAME:-}" ]]; then
  multica config set device_name "$MULTICA_DAEMON_DEVICE_NAME" >/dev/null
fi

multica_has_stored_token() {
  python3 - "$HOME/.multica/config.json" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding='utf-8') as config_file:
        config = json.load(config_file)
except (OSError, json.JSONDecodeError):
    sys.exit(1)
sys.exit(0 if config.get('token') else 1)
PY
}

multica_login_with_env_token() {
  log "$1"
  if ! printf '%s\n' "$MULTICA_TOKEN" | multica login --token; then
    log 'multica token login failed' >&2
    exit 1
  fi
  if ! multica_has_stored_token; then
    log 'multica token login did not store a session' >&2
    exit 1
  fi
}

multica_recover_invalid_token() {
  if [[ -n "${MULTICA_TOKEN:-}" ]]; then
    multica_login_with_env_token 'stored multica token is invalid; logging in with MULTICA_TOKEN'
  else
    log 'stored multica token is invalid; set MULTICA_TOKEN or re-import ~/.multica' >&2
    exit 1
  fi
}

if multica_has_stored_token; then
  auth_status_rc=0
  auth_status_output="$(env -u MULTICA_TOKEN multica auth status 2>&1)" || auth_status_rc=$?
  if grep -Eiq 'invalid or expired|invalid_token|unauthorized|authentication required' <<<"$auth_status_output"; then
    multica_recover_invalid_token
  elif [[ "$auth_status_rc" -eq 0 ]]; then
    log 'using existing multica authentication'
  else
    log 'could not validate stored multica authentication; using the stored token anyway'
  fi
elif [[ -n "${MULTICA_TOKEN:-}" ]]; then
  multica_login_with_env_token 'no stored multica authentication; logging in with MULTICA_TOKEN'
else
  log 'multica is not authenticated; set MULTICA_TOKEN or import an authorized ~/.multica first' >&2
  exit 1
fi
unset MULTICA_TOKEN

rm -f "$HOME/.multica/daemon.pid" "$HOME/.multica/daemon.port"

log "starting multica daemon for $MULTICA_SERVER_URL"
multica daemon start --foreground --no-auto-update --no-auto-reload &
daemon_pid=$!

process_running() {
  local pid="$1" state
  [[ -r "/proc/$pid/stat" ]] || return 1
  state="$(sed -E 's/^.*\) +([^ ]+) +.*$/\1/' "/proc/$pid/stat" 2>/dev/null)"
  [[ "$state" != Z && "$state" != X ]]
}

while process_running "$daemon_pid" && process_running "$litellm_pid"; do
  sleep 1
done

set +e
if process_running "$daemon_pid"; then
  wait "$litellm_pid"
  status=$?
  log "litellm exited with status $status"
  if [[ "$status" -eq 0 ]]; then
    status=1
  fi
else
  wait "$daemon_pid"
  status=$?
  log "multica daemon exited with status $status"
fi
set -e

kill -TERM "$daemon_pid" "$litellm_pid" 2>/dev/null || true
wait "$daemon_pid" 2>/dev/null || true
wait "$litellm_pid" 2>/dev/null || true
exit "$status"
