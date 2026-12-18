#!/usr/bin/env bash
# Independent rehearsal. Each launch creates private databases and a channel.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p tmp
exec 9>tmp/workbench.lock
flock -n 9 || { echo 'An Actuator demo is already running. Check Busybody for the active ports.' >&2; exit 1; }
export SHOW_DIR=$(mktemp -d "$PWD/tmp/warehouse.XXXXXXXX")
export WAREHOUSE_RESET_TOKEN=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
export WAREHOUSE_PORT=4198
echo "Rehearsal logs and databases in $SHOW_DIR"
python3 - <<'PY'
import socket
for port in (4198,):
    with socket.socket() as s:
        s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
        s.bind(("127.0.0.1",port))
PY
pids=()
cleanup() { for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done; }
trap cleanup EXIT
trap 'exit 0' TERM INT
mix assets.build >"$SHOW_DIR/assets.log" 2>&1
for role in runtime authoring; do
  export DATABASE_PATH="$SHOW_DIR/$role.db" ACTUATOR_ROLE="$role"
  mix ecto.migrate --quiet
  elixir --hidden --sname "warehouse_${role}_$$@localhost" --erl '-kernel inet_dist_use_interface {127,0,0,1}' -S mix run --no-start demo/warehouse.exs >"$SHOW_DIR/$role.log" 2>&1 &
  pids+=("$!")
  marker=runtime
  if [[ $role == authoring ]]; then marker=label; fi
  for i in {1..300}; do
    [[ -s "$SHOW_DIR/$marker" ]] && break
    kill -0 "$!" 2>/dev/null || break
    sleep .1
  done
  if [[ ! -s "$SHOW_DIR/$marker" ]]; then tail -25 "$SHOW_DIR/$role.log"; exit 1; fi
done
python3 demo/warehouse.py "$(cat "$SHOW_DIR/label")" >"$SHOW_DIR/mock.log" 2>&1 &
pids+=("$!")
for i in {1..400}; do
  [[ -s "$SHOW_DIR/ready" ]] && break
  kill -0 "${pids[1]}" 2>/dev/null || break
  sleep .1
done
if [[ ! -s "$SHOW_DIR/ready" ]]; then tail -30 "$SHOW_DIR/authoring.log"; exit 1; fi
cat "$SHOW_DIR/ready"
wait -n
