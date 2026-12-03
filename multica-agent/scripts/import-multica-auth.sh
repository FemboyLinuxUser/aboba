#!/usr/bin/env bash
set -euo pipefail

source_dir="${1:-$HOME/.multica}"
volume_name="${MULTICA_AGENT_VOLUME:-multica-agent-home}"

if [[ ! -d "$source_dir" ]]; then
  printf 'multica config directory not found: %s\n' "$source_dir" >&2
  printf 'run multica setup self-host first, or pass its config directory as the first argument\n' >&2
  exit 1
fi

docker volume create "$volume_name" >/dev/null

docker run --rm \
  --user root \
  -v "${volume_name}:/home/agent" \
  -v "${source_dir}:/host-multica:ro" \
  alpine:3 sh -eu -c '
    mkdir -p /home/agent/.multica
    cp -a /host-multica/. /home/agent/.multica/
    rm -f /home/agent/.multica/daemon.pid /home/agent/.multica/daemon.port
    chown -R 1000:1000 /home/agent
  '

printf 'copied %s into docker volume %s\n' "$source_dir" "$volume_name"
