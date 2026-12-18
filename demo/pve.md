# The Proxmox demo target

A real enforcement point for the actuator demo: a detection posted to the
listener **contains a guest end to end** through the Proxmox VE api2 — stop
it, preserve a forensic snapshot, stand a clean replacement up in its place
on the same address and MAC — with the snapshot, scope, journal and run
views doing what they do for the lamp, on a real system.

The pieces: `catalog/specs/pve.json` (a hand-written subset of the api2 —
not the full API; QEMU and LXC operations, v2 adds the containment writes
`createLxc` and `createLxcSnapshot`), `catalog/terms/pve-types.yang` (the
trigger vocabulary), and the policy in `demo/pve-quarantine.md`.

The demo ran against **angkor** (PVE 8.4, two-node cluster with anasazi) and
LXC **152** `actuator-demo`, created for this demo; **153** is the
replacement slot. The cluster's other guests (rpi3, rpi5, grafana,
prometheus) are real — the demo ACLs reach 152, the 153 slot, the demo pool
and the two storage targets, nothing else.

The full chain has run for real: job 13 (`INC-6003`) contained 152 —
snapshot `INC-6003` on its disks, 153 up from template on 10.10.1.158 with
the guest's MAC, ping 3/3 from the actuator machine — and the journal
carries every request, before-state and UPID.

## 1. Host setup (on the PVE node, as root) — done, recorded here

A least-privilege token, roles and grants for the demo. The token
`agent-zero@pam!agent-zero-proxmox-token` was created with **privsep=1**.

**The privsep rule that shapes everything:** with privsep, the token's
effective permissions are the **intersection** of the token's own grants and
the owning user's (`agent-zero@pam`) grants — `compile_acl_path` in
`RPCEnvironment.pm` compiles both and takes the crossing. A grant to the
token alone (or the user alone) is not enough. **Every grant below is
mirrored to the user and the token.** (A CLI probe with
`PVE::RPCEnvironment->init('cli')` reports empty permissions and is *not*
trustworthy — the API is the ground truth.)

```sh
pveum role add ActuatorDemo --privs "VM.Audit,VM.PowerMgmt,VM.Snapshot,VM.Config.CPU,VM.Config.Disk,VM.Config.Memory,VM.Config.Network,VM.Config.Options"
pveum role add ActuatorSpawn --privs "VM.Allocate,VM.Audit,VM.PowerMgmt,VM.Snapshot,VM.Config.CPU,VM.Config.Disk,VM.Config.Memory,VM.Config.Network,VM.Config.Options"
pveum role add ActuatorStore --privs "Datastore.AllocateSpace,Datastore.Audit"
pveum role add ActuatorNet   --privs "SDN.Use"

TOK="agent-zero@pam!agent-zero-proxmox-token"
for p in "/vms/152:ActuatorDemo" "/vms/153:ActuatorSpawn" "/pool/actuator-demo:ActuatorSpawn" \
         "/storage/local:ActuatorStore" "/storage/local-lvm:ActuatorStore" \
         "/sdn/zones/localnetwork/vmbr0:ActuatorNet"; do
  path="${p%%:*}"; role="${p##*:}"
  pveum acl modify "$path" --users  "agent-zero@pam"        --roles "$role"
  pveum acl modify "$path" --tokens "$TOK"                  --roles "$role"
done
```

Why each grant exists — every one of these was learned by being refused:

* **`ActuatorDemo` carries the full `VM.Config.*` set, not just
  PowerMgmt.** Any config PUT re-checks the *whole merged* config, so a
  stop-only role still needs every Config privilege the guest's existing
  config touches.
* **`/vms/153` needs its own grant; a pool grant does not cover it.** Pool
  permissions do not reach the create-time config check — it falls back to
  `/vms/<vmid>` even when the pool is granted (`Permission check failed
  (/vms/153, VM.Config.Options)`). And **`pct destroy <vmid> --purge`
  deletes the `/vms/<vmid>` ACLs** — so every teardown of the replacement
  takes its grant with it. Consequence for the design: **the trigger
  carries the replacement vmid**, and the `/vms/153` grant must exist
  before each run (the re-arm in §4 does it).
* **`/pool/actuator-demo`** is where the replacement's pool membership is
  granted (the create joins the pool). Pools live in `user.cfg`, not
  `pool.cfg`; membership is a `pool:<poolid>:<vmids>` line there — the
  guest's own conf carries **no** `pool:` line, which is normal, not a
  dropped parameter.
* **`/storage/local` and `/storage/local-lvm`** carry
  `Datastore.AllocateSpace` — the create pulls the template from `local`
  and writes the rootfs to `local-lvm`.
* **`/sdn/zones/localnetwork/vmbr0`** carries `SDN.Use`. `localnetwork` is
  a **hardcoded default zone name** in `check_vnet_access`
  (`GuestHelpers.pm`) for non-SDN bridges: any `net0` write naming a bridge
  is checked against that zone. The per-bridge check works — a grant on
  vmbr0 allows it and refuses vmbr1 (ungranted), which is the boundary
  holding the replacement onto the demo's bridge.

**The trap that cost an hour:** after an ACL change the preforked API
workers keep serving the old ACL table — `Permission check failed` even
though `pveum acl list` shows the grant. Restart the daemons:

```sh
systemctl restart pveproxy pvedaemon
```

The demo guest (the cluster had no guest visible to the token; templates
were on `local`):

```sh
pct create 152 local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst \
  --hostname actuator-demo --memory 512 --swap 512 --rootfs local-lvm:4 \
  --unprivileged 1 --onboot 0 --cores 1 --net0 name=eth0,bridge=vmbr0,ip=dhcp
pct start 152
pveum user create ... # (token pre-exists)
pct set 152 --description "actuator demo target — quarantine me"
pct set 152 --tags p-quarantine-demo
```

Check the token from the actuator machine (the node's certificate carries
the IP in its SAN, so `https://<ip>:8006` passes hostname verification;
`-k` skips the CA check, which the actuator side does properly — see §2):

```sh
curl -k -H "Authorization: PVEAPIToken=agent-zero@pam!agent-zero-proxmox-token=<uuid>" \
  https://10.10.1.21:8006/api2/json/nodes/angkor/lxc/152/config
```

## 2. TLS — trust extended, never relaxed

PVE serves 8006 with a cluster-CA certificate (http 301s to https). OTP 29
**ignores `SSL_CERT_FILE`**, so the bundle route does not work; the lever is
Req's own transport options, which `Action` merges from
`config :actuator, :req_options` (dev.exs reads `ACTUATOR_EXTRA_CA`):

```sh
# once: the cluster root CA, appended to the system bundle
ssh angkor 'cat /etc/pve/pve-root-ca.pem' > tmp/pve-root-ca.pem
cat /etc/ssl/certs/ca-certificates.crt tmp/pve-root-ca.pem > tmp/pve-trust-bundle.pem

# every run:
PORT=4001 ACTUATOR_EXTRA_CA=$PWD/tmp/pve-trust-bundle.pem mix phx.server
```

Do not relax verification through `req_options` — ISSUES.md already carries
that against NFR-05. (`cacertfile` extends trust; it never turns checking
off.)

## 3. Actuator setup — done, recorded here

1. Register the spec the way the admin form does — the document
   (`catalog/specs/pve.json`), `base_url`
   `https://10.10.1.21:8006/api2/json`, secret name `pve-token`, secret
   value the whole header `PVEAPIToken=agent-zero@pam!agent-zero-proxmox-token=<uuid>`.
   The value is locked under the deployment seed and never reaches the
   journal — headers are never journaled. (The catalog file keeps a
   placeholder server URL; `base_url` is deployment configuration.)
   To grow the spec (v1 → v2), the same upsert supersedes the bound row:
   `Actuator.ApiSpecs.upsert_content("pve", File.read!("catalog/specs/pve.json"))`
   renames the old row (bindings keep resolving against it) and the new row
   takes the name carrying `base_url` and the secret. In the subset spec a
   **required body property is how an operation exposes a bindable slot**,
   so the properties the policy binds are marked required even where the
   full API defaults them; the api2 coerces the numeric strings the engine
   sends (`"512"` → 512, `"1"` → true for a boolean), proven against the
   real host.
2. Author the policy: `demo/pve-quarantine.md`, transducer name
   `pve-quarantine`, label **`p-quarantine-demo`**, author `alice`. Three
   actions — `isolate` (stop, tighten, snapshot `getLxcConfig`), `preserve`
   (`createLxcSnapshot`, snapname keyed to the detection id, tighten),
   `replace` (`createLxc`, **observe** — there is no before-state for a
   guest that does not exist yet, and no scope gate on a non-existent
   vmid). The trigger carries `id`, `node`, `vmid` and `repl` (the
   replacement slot). The accept writes the YANG module, the draft, the
   bindings, the dry run and both scenario records, and journals
   `version.accepted`.
3. Approve as `bob` (a second principal — `own_version` forbids the
   author), deploy. `version.approved` and `version.deployed` land in the
   journal.
4. Issue the caller credential on the transducer page (or
   `Actuator.Callers.issue/2`); e.g. `soc-analyst`. The token is shown once,
   stored only as its SHA-256.
5. Label the target. A tighten is sent only when the snapshot carries the
   version's policy label, and PVE reports tags as one comma-joined string,
   so the label must be the guest's only tag:

   ```sh
   pct set 152 --tags p-quarantine-demo
   ```

   A guest with a second tag, or none, is refused (`action.refused`, reason
   `scope`) — that refusal is half the demo.

## 4. Driving it

```sh
curl -X POST http://localhost:4001/t/pve-quarantine \
  -H "authorization: Bearer $SOC_ANALYST" \
  -H 'content-type: application/json' \
  -d '{"id":"INC-6003","node":"angkor","vmid":152,"repl":153}'
# 202 {"status":"queued","job":13,...}
```

The chain (job 13's journal, verbatim shape):

1. `isolate`: GET `.../lxc/152/config` → 200 (before-state journaled),
   then POST `.../lxc/152/status/stop` → 200 `{"data":"UPID:...vzstop..."}`.
2. `preserve`: GET config again → 200, then POST `.../lxc/152/snapshot`
   body `{"snapname":"INC-6003"}` → 200 `{"data":"UPID:...vzsnapshot..."}`.
3. `replace`: POST `.../lxc` with the policy's full body — vmid 153,
   template, resources, `pool`, `tags`, and `net0` carrying the contained
   guest's projected identity (same MAC `BC:24:11:B8:6F:97`, same address
   `10.10.1.158/24`, gw, bridge vmbr0) and `start: 1` — → 200
   `{"data":"UPID:...vzcreate..."}`.

The replacement is created with `start: 1` on purpose: PVE starts it inside
the create task, once the disks are built. A separate start call races the
create lock — the pmxcfs lock `/run/lock/lxc/pve-config-<vmid>.lock` is
still held after the `lock:` conf key clears, and the race answers
`can't lock file ... got timeout`. The engine has no task wait yet (§5);
`start: 1` removes the race entirely.

Verify on the host:

```sh
ssh angkor 'pct list | grep -E "152|153"; pct listsnapshot 152'
# 152 stopped, snapshot INC-6003; 153 running actuator-repl
ping -c 3 10.10.1.158        # 152 is stopped: the reply is 153, on the old identity
```

The run ends when the API answers. The UPID is the task id; completion is
read at `getTaskStatus` — but a raw UPID in the task URL (it carries a
trailing `:` and the `!` of the tokenid) returns a bogus listing; poll
`status/current` or the config instead.

The same detection id again is the same run (`200 duplicate`). A body that
does not fit the data model — a `vmid` under 100, a node name off-pattern —
is `422` with the violations, and a caller without the credential is `401`;
both are journaled.

**Re-arm for another run** (the destroy purges the slot's ACLs — §1):

```sh
ssh angkor '
pct destroy 153 --purge                      # fails while running: stop first
pct removesnapshot 152 <snapname>
pveum acl modify /vms/153 --users  "agent-zero@pam"    --roles ActuatorSpawn
pveum acl modify /vms/153 --tokens "agent-zero@pam!agent-zero-proxmox-token" --roles ActuatorSpawn
systemctl restart pveproxy pvedaemon
pct start 152'
```

and use a fresh `id` — the dedupe window is an hour.

## 5. What it shows, and what it does not yet

Shows: the listener with per-caller credentials, intake validation against
the version's data model, dedupe by detection id, the snapshot before the
change, scope at the edge (an unlabelled guest is refused), an ordered
multi-action containment chain with per-action effects, the hash-chained
journal with every request, before-state and response and no headers, the
run views, and MTTC once the run is confirmed.

Does not yet — the gaps this demo sets up, in the order they matter:

* **No task wait — now proven critical.** The run ends at the UPID. The
  create→start lock race forced `start: 1` into the design (§4); the
  stop→snapshot step survives today only because PVE's lock wait absorbs
  the overlap, and a busy guest would expose it. A poll-until-task-done
  primitive is the next code gap to close.
* **No inverse operation.** Reversal re-fires the same operation with the
  before-state; for `stop` the undo is `start`, and a binding carries no
  inverse. The `change-refused` scenario passes on the mechanism (the walk
  runs) but the re-fired stop is not an honest undo — bindings must carry
  an inverse operation before reversal of a command op is truthful.
* **The envelope breaks body-slot set-backs.** Reversal reads the
  before-state flat; PVE nests everything under `data`, so a config-PUT
  tighten could not be set back until nested lookups land.
* **Scope matches whole strings.** PVE's comma-joined tags mean the label
  must be the guest's only tag until Scope splits tag strings.
* **A scope refusal answers 500, not 4xx.** The guest is refused before any
  request leaves, but the job surfaces the refusal as a server error —
  carried in ISSUES.md; the refusal itself is journaled correctly.