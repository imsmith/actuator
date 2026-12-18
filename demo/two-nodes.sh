#!/bin/sh
# Two deployables on one machine (PRD NFR-04, PR-19): an Actuator runtime
# and an authoring environment, each with its own SQLite file, plus the
# demo lamp. The runtime writes tmp/channel; the authoring node reads it.
#
#   sh demo/two-nodes.sh            # runs until Ctrl-C or 30 minutes
#
# Runtime:   http://localhost:4001   (listener /t, channel /channel, admin runtime pages)
# Authoring: http://localhost:4002   (/admin/authoring, /admin/deployments)
set -eu
cd "$(dirname "$0")/.."
mkdir -p tmp
for db in runtime authoring; do
  DATABASE_PATH="$PWD/tmp/$db.db" mix ecto.migrate --quiet
  DATABASE_PATH="$PWD/tmp/$db.db" mix run priv/repo/seeds.exs
done
timeout 1800 tclsh demo/lamp.tcl 4100 &
ACTUATOR_ROLE=runtime DATABASE_PATH="$PWD/tmp/runtime.db" PORT=4001 timeout 1800 elixir --hidden --sname actuator_runtime@localhost --erl '-kernel inet_dist_use_interface {127,0,0,1}' -S mix phx.server &
ACTUATOR_ROLE=authoring DATABASE_PATH="$PWD/tmp/authoring.db" PORT=4002 timeout 1800 elixir --hidden --sname actuator_authoring@localhost --erl '-kernel inet_dist_use_interface {127,0,0,1} -actuator runtime_node actuator_runtime@localhost' -S mix phx.server &
wait
