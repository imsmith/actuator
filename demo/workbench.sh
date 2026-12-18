#!/usr/bin/env bash
# One persistent development pair. Reuse the same authoring database on restart.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p tmp
exec 9>tmp/workbench.lock
flock -n 9 || { echo 'Workbench already running. Check Busybody.'; exit 1; }
if ! command -v mix >/dev/null; then
  export PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.2/bin:$PATH"
fi
export WAREHOUSE_RESET_TOKEN=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
export WAREHOUSE_PORT=4188
export RUNTIME_READY=$(mktemp "$PWD/tmp/workbench-ready.XXXXXXXX")
export DATABASE_PATH="$PWD/actuator_dev.db"
export AUTHOR_DB="$PWD/actuator_authoring.db"
mix assets.build
mix ecto.migrate --quiet
python3 - <<'PY'
import sqlite3,os
if not os.path.exists(os.environ['AUTHOR_DB']):
    target=os.environ['AUTHOR_DB']+'.new'
    with sqlite3.connect(os.environ['DATABASE_PATH']) as src, sqlite3.connect(target) as dst:
        src.backup(dst)
        assert dst.execute('pragma integrity_check').fetchone()==('ok',)
    os.replace(target,os.environ['AUTHOR_DB'])
PY
DATABASE_PATH="$AUTHOR_DB" mix ecto.migrate --quiet
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  wait || true
  rm -f "$RUNTIME_READY"
}
trap cleanup EXIT
trap 'exit 0' TERM INT
label=$(python3 - <<'PY'
import sqlite3,os
c=sqlite3.connect(os.environ['DATABASE_PATH'])
row=c.execute("select v.label from transducers t join transducer_versions v on t.current_version_id=v.id where t.name='quarantine-pair'").fetchone()
print(row[0] if row else '')
PY
)
if [[ -n "$label" ]]; then
  python3 demo/warehouse.py "$label" &
  pids+=("$!")
fi
for role in runtime authoring; do
  if [[ $role == authoring ]]; then export DATABASE_PATH="$AUTHOR_DB"; fi
  ACTUATOR_ROLE=$role elixir --hidden --sname "actuator_${role}@localhost" --erl '-kernel inet_dist_use_interface {127,0,0,1}' -S mix run --no-start demo/workbench.exs &
  pids+=("$!")
  if [[ $role == runtime ]]; then
    for i in {1..200}; do
      kill -0 "$!" || exit 1
      [[ -s "$RUNTIME_READY" ]] && break
      sleep .1
    done
    [[ -s "$RUNTIME_READY" ]] || exit 1
  fi
done
wait -n
