#!/usr/bin/env bash
# Standalone authoring and simulation only. No runtime or Proxmox credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
if ! command -v mix >/dev/null; then
  export PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.2/bin:$PATH"
fi
mkdir -p tmp
exec 9>tmp/workbench.lock
flock -n 9 || { echo 'An Actuator demo is already running. Check Busybody for the active ports.' >&2; exit 1; }
export ACTUATOR_ROLE=authoring DATABASE_PATH="$PWD/tmp/pve-rehearsal.db"
mix assets.build
mix ecto.migrate --quiet
exec mix run --no-start -e '
endpoint = ActuatorWeb.Endpoint
config = Application.fetch_env!(:actuator, endpoint)
Application.put_env(:actuator, endpoint, Keyword.merge(config,
  watchers: [], server: true,
  code_reloader: false, live_reload: nil))
Application.put_env(:actuator, Actuator.Channel, file: Path.expand("tmp/pve-rehearsal.channel"))
{:ok, _} = Application.ensure_all_started(:actuator)
Code.require_file("priv/repo/seeds.exs")
IO.puts("#{endpoint.public_url()}/admin/authoring?demo=pve-quarantine")
Process.sleep(:infinity)'
