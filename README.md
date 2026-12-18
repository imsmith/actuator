# Actuator

Actuator is a project to make it easy to control a system remotely, using a generic
transducer that converts HTTPS requests into changes to an API endpoint.  This permits building systems that can have a relatively simple API that abstracts away the complexity of the system or systems being controlled.

## Persistent development workbench

Use `demo/workbench.sh` to start both roles. Find `actuator-authoring` and
`actuator-runtime` in [Busybody](http://localhost:5150/). On the configured demo
machine, use `systemctl --user start actuator-workbench` to start both and
`systemctl --user stop actuator-workbench` to stop both. The service runs until
stopped or the user session ends. The demo launchers share a lock.

The runtime keeps `actuator_dev.db`. The first launch copies its SQLite state to
`actuator_authoring.db` using the backup API. Later launches reuse both files.
The nodes share `tmp/channel` and stream events over loopback Erlang distribution.
When the local warehouse policy is deployed, the mock listens on 4188.
Open the active version from `/admin/deployments` on the authoring node.
The PVE example and Home policy are available in the same workbench.

## Isolated warehouse rehearsal (alternative to the persistent pair)

Run `demo/warehouse.sh` from a configured development checkout with Python 3.
It starts two BEAM nodes on OS-assigned ports and a loopback mock warehouse on
port 4198. Each launch keeps separate databases and logs under `tmp/warehouse.*`.
Ctrl+C stops the rehearsal.

The launcher imports [the warehouse OpenAPI document](demo/warehouse.openapi.json),
uses `readBin` and `updateBin` to compose two reversible actions, then approves
and deploys the policy using demo identities. It exercises both outcomes before
printing the workbench link. The first two jobs are those checks.

1. Open the printed link. Compare the remote operations with the served
   `POST /t/quarantine-pair`. The caller supplies only `primary` and `backup`.
   The policy chooses the status and handles recovery.
2. In **Telemetry**, click **Refuse second bin**. Expand **Warehouse request log**.
   A-17 changes, D-LOCKED returns 409, and the final PUT restores A-17.
3. Click **Accept both**. Both bins remain quarantined. Compare the streamed
   Comn.Events with the [warehouse state](http://127.0.0.1:4198/).

Each button resets the mock before calling the deployed version. Use one
presenter at a time. Editing the policy hides those controls. The graph
simulation is independent of the live requests.

## What exists today

The prototype is a Phoenix 1.8 app on SQLite with one admin user. The action
model is the part that runs; YANG modules are stored, place types resolve
against them, and a detection body is checked against the version's data
model before it is queued. Anemos is not wired in yet.

```text
HTTPS request ──▶ POST /t/<name> ──▶ job row (queued) ──▶ 202 + job id
                                          │
                       Actuator.Jobs.Worker claims the oldest queued job
                                          │ one token on the entry place of a
                                          │ fresh ExCpn.Instance, which dies with the job
                       bound? ──▶ Actuator.Transducers.Action ──▶ Req ──▶ third-party API
                                          │ 2xx: response merged into the token
                                          │ else: job fails with that status
                       GET /t/<name>/jobs/<id> ──▶ status, code, result
```

* **Definitions** are `cpn-spec 1.0` nets, stored with a name and an entry
  place and validated with [`ex_cpn`](https://github.com/imsmith/ex_cpn) on
  every change. Dropping a `.cpn.tcl` file on the new-transducer form creates
  one: the name comes from the filename and the entry place is the place the
  net reads but never writes. `Actuator.Transducers`.
* **Jobs** are the queue. A request is a row; `:workers` (default 4) claim
  rows one at a time and run each in its own `ExCpn.Instance`, so no process
  holds a backlog. The outcome code follows the downstream request: `200`
  with the final marking, the downstream status when it refused, `504` when
  the downstream request timed out, `502` on any other transport failure.
  `Actuator.Jobs`.
* **Listener** `POST /t/<name>` queues the JSON body as a job and replies
  `202` with the job id and `href`. `GET /t/<name>/jobs/<id>` reports it.
  Status changes also broadcast on PubSub topic `jobs:<name>`.
  `ActuatorWeb.TransducerController`.
* **API specs** are OpenAPI 3 documents, JSON or YAML, with a base URL and,
  optionally, the name of a secret sent as `Authorization`. `Actuator.ApiSpecs`.
* **YANG modules** are stored as given, name and prefix read from the source.
  A net that says `yang import home` must have `home` stored, and every
  `place -type hm:request` must name a top-level node, typedef, or grouping
  of it. A net with no imports is not checked. `Actuator.YangModules`.
* **Bindings** attach one transition to one operation. When it fires, the
  consumed token becomes the request and the response becomes the produced
  token. `Actuator.Transducers.Action`.
* **Admin UI** under `/admin`: transducers with their live job list, API specs with their operations, YANG modules, bindings, and the
  listener API doc. Every source form takes a pasted document or a dropped
  file. Built on [gos-ui](https://github.com/imsmith/gos-ui), the Phoenix
  consumer of the GRID·OPS design system; one theme per deployment via
  `config :actuator, theme: :tron, mode: :dark`.
* **Published listener API** at `GET /t/openapi.json`.
* **Versions**: a transducer's content lives on `transducer_versions`;
  jobs and bindings pin the version they were accepted on; deploy retires the
  previous version once it is quiescent. `Actuator.Versions`.
* **Principals** with capabilities `author approve approve_relax restore`;
  approval refuses the author. `Actuator.Principals`.
* **Artifacts**: an accepted version as files with a Tcl manifest, and the
  files back into a version. `Actuator.Artifacts`.
* **Channel**: a bearer credential in the secrets broker, `POST
  /channel/deploy`, `GET /channel/journal`, a channel file for the colocated
  case. `Actuator.Channel`, `Actuator.Channel.Client`.
* **Two releases**, `actuator` and `authoring`, from one application; routes
  and children follow `Actuator.role/0`. `rel/Containerfile`.
* **Dry run** as the simulator with declared responses and one action made
  to fail; recorded on the version as Tcl. `Actuator.Authoring.DryRun`.
* **Scenarios**: a Gherkin parser of our own and a fixed step vocabulary
  evaluated against the simulator; inline blocks and a scenario catalog.
  `Actuator.Scenarios`.
* **Gates**: accept needs a passing dry run and scenarios; approve needs the
  records and a snapshot before every change.
* **Drawings**: the net and a context map as SVG, with the artifacts.
  `Actuator.Drawings`.
* **Journal**: every run event as a `Comn.Events.EventStruct` on one
  content-addressed chain in SQLite, exported as CloudEvents and verified
  with `mix actuator.verify`. `Actuator.Journal`.
* **MTTC**: a typed containment confirmation on the listener ends the clock;
  mean, p50 and p95 per transducer from the journal. `Actuator.Jobs.Mttc`.
* **Telemetry** displays individual `Comn.Events.EventStruct` events. Subscribe
  with `Actuator.Events.subscribe/0` for local delivery. The authenticated
  `/channel/events?transducer=NAME` feed returns the latest 100 events for a
  policy, combining journal history with the runtime’s last 500 operational
  signals across policies. The workbench subscribes before replaying this
  window, deduplicates by event ID, and reconnects on disconnect. Deployments
  subscribes to run events and catches up from its journal cursor.
* **Event transport** uses local Comn subscriptions on a combined node. On
  trusted distributed BEAM nodes, configure the authoring node with
  `config :actuator, Actuator.Channel, runtime_node: :"runtime@host"`.
  Both nodes need compatible distribution names and the same Erlang cookie.
  The channel credential is also checked. Erlang distribution grants broad
  trust between nodes. Keep it on a trusted network with protected distribution
  or use the authenticated HTTPS stream across trust boundaries.
  `demo/two-nodes.sh` binds distribution to loopback and sets the peer via
  `-actuator runtime_node actuator_runtime@localhost`.
  Without a configured BEAM peer, the authoring node opens one authenticated
  `GET /channel/events/stream?transducer=NAME` request. The NDJSON response
  starts with a history frame, then one event per line. Blank lines keep
  idle connections alive. Disable response buffering on reverse proxies.
* **Callers**: a bearer credential per caller per transducer, issued once on
  the transducer page and stored as a hash; `POST /t/<name>` without one is
  `401`, journaled as `run.rejected`. The caller's name travels on the job
  and in `run.accepted`. `Actuator.Callers`.
* **Validation**: every trigger field is required and typed by the version's
  YANG module (typedef chains to string with pattern and length, enumeration,
  boolean, integers with range, `inet:` prefixes, addresses and domain
  names); anything else is `422` with the violations, field names journaled,
  values not. `Actuator.DataModel`.
* **Bounds**: `listener_body_limit` (1 MB) answers `413`; `queue_capacity`
  (1000 queued jobs) answers `503` with `retry-after`. Both journaled.
* **Idempotency**: the trigger field of term `detection-id` names the
  detection; the same id on the same transducer within `dedupe_window_s`
  (3600) answers `200 duplicate` with the existing run and starts nothing.
  `Actuator.Jobs.Dedupe`.
* **Scope**: a `tighten` or `relax` change is sent only when the snapshot of
  its target carries the version's policy label anywhere in it (tag values,
  label maps, bare lists); otherwise `action.refused` is journaled, nothing
  is sent, and the run settles as a 500 would. `GET /labels/<label>` decodes
  a label found on a target into the policy behind it, on both roles.
  `Actuator.Transducers.Scope`.
* **Lineage**: accept journals `version.accepted` with the statement, the
  catalog revision and the composition; the version's own entries travel in
  the bundle as `lineage.json`, are verified on receipt and recorded on the
  runtime as `version.lineage`. `GET /t/<name>/detections/<id>/journal` and
  `?lineage=true` on a job's journal export the run with the policy behind
  it. `Actuator.Journal.for_version/2`, `Actuator.Journal.Export.with_lineage/1`.
* **Run states** are the PRD's: `queued`, `running`, `pending_approval`,
  `contained`, `reversed`, `failed`, `rejected`, `restored`.
* **Restoration**: a principal holding `restore` undoes a `contained` run
  with a reason; the before-states are written back newest first, exactly as
  reversal does, and `run.restored` records who, when and why. A set-back
  that fails leaves the run `contained` and journals what stands.
  `Actuator.Jobs.restore/3`.
* **Relax gate**: a `relax` action pauses the run in `pending_approval`
  after its snapshot and scope check until the version's `corroboration_n`
  callers with distinct credentials have posted
  `{"type":"corroboration","job":N}` and a principal holding `approve_relax`
  has approved that transition; the snapshot is taken again before the
  change goes out. A gate still closed at the end of the time budget ends the
  run `rejected` with earlier changes set back; a node restart while paused
  sets the run back too. The simulator and the scenario vocabulary know the gate
  (`Given the relax gate is closed`). `Actuator.Jobs.Gate`.
* **Run views** at `/admin/runs`: every run live with its state, the action
  in flight and the gate's counts; a run page with its journal, corroborations,
  approve-relax and restore, acting as a chosen principal. `ActuatorWeb.RunsLive`.

## Running it

```sh
mix setup
mix phx.server
```

Then:

* Authoring: `/admin/authoring` on the port the log shows.
* Listener: `/t/<name>` on the same port. A detection or a confirmation
  needs a caller credential issued on the transducer page; the read routes,
  the admin pages and the label decoder have none, and the network in front
  of the service decides who reaches them.

## Demo: author a policy, drive a lamp

`demo/lamp.tcl` is a pretend device with an HTTP API and an OpenAPI spec, so
there is something real to drive. In one terminal:

```sh
tclsh demo/lamp.tcl        # http://localhost:4100, prints every state change
```

Open `/admin/authoring`. The page starts with a policy document already in
the editor:

````markdown
# Lights

When the SOC says a lamp should change, set it.

```trigger
device: device-id
state: lamp-state
```

```action set
fire lamp setState
id: $device
```
````

The right-hand card is the projection, re-derived on every keystroke: the
policy statement, the trigger request a caller must send, the YANG data
model, the action model as a net and as cpn-spec text, the templates each
action fires with their slot bindings, the simulated run with the request
each step would send, and the diagnostics. Change `lamp-state` to
`lamp-stat` and watch the diagnostics tab count up; change it back.

Type a name, `lights`, and press Accept. The YANG module, the `lamp` API
spec from the catalog, the transducer and its bindings are created, and the
page moves to the transducer. Now a listener request changes the lamp, and
the lamp says so:

```sh
curl -X POST http://localhost:$PORT/t/lights \
  -H "Content-Type: application/json" \
  -d '{"device": "lamp-2", "state": "on"}'
# lamp terminal:  14:03:21  lamp-2: off -> on
```

The `device` field fills the `{id}` path slot, `state` fills the body slot,
and the lamp's response lands on `done` with the token.

The catalog is the `catalog/` directory: `specs/` holds OpenAPI 3 documents
named by file stem, `terms/` holds YANG modules whose typedefs are the
vocabulary, `actions/` holds reusable action blocks. Drop a spec file in
`catalog/specs/` and press Reload catalog; its operations are available to
`fire`. [Writing transducers](guides/writing-transducers.md) explains the
cpn-spec notation the action model is generated in.

## Demo: reversal when a change is refused

Every `tighten` or `relax` action names a snapshot: the operation that reads
what it is about to change. The read happens first and its response is
kept. If a later action fails, or the run outlives its time budget, each
completed action's own operation is fired again with its body filled from
the before-state, newest first, so the enforcement point is set back to
what the snapshot read. A lamp whose id ends in `-stuck` refuses every
change with 409, which is enough to show it. Author this and accept it as
`two-lamps`:

````markdown
# Two lamps

Set both lamps, or neither.

```trigger
device: device-id
other: device-id
state: lamp-state
```

```action first
fire lamp setState
snapshot getDevice
effect tighten
id: $device
```

```action second
fire lamp setState
snapshot getDevice
effect tighten
id: $other
```

```scenarios
every-action-fires
change-refused
```
````

The `scenarios` block lists catalog features the version must pass before it
can be accepted (see "Demo: prove it before you ship it"). The Simulation tab shows, per action, the snapshot it takes, the change it
sends, and the reversal it would send. Then:

```sh
curl -X POST http://localhost:$PORT/t/two-lamps \
  -H "Content-Type: application/json" \
  -d '{"device": "lamp-2", "other": "lamp-stuck", "state": "on"}'
# lamp terminal:  17:24:34  lamp-2: off -> on
#                 17:24:34  lamp-stuck: refused (stuck)
#                 17:24:34  lamp-2: on -> off
```

The job ends `reversed` with code 409 and `"reversed": ["first"]`. A change
the enforcement point refused with a 4xx was never in effect, so only the
actions before it are set back; a 5xx or a change lost in transit may have
landed, so that action is set back too. A set-back that itself fails leaves the job `failed`
with `"left_in_effect"` naming the action and the state it should hold.

Credentials never sit on an API spec. The spec names a secret; the value
is locked with `Comn.Secrets` under the seed in `ACTUATOR_SECRETS_SEED`
and unlocked for each call.

## Demo: confirm, measure, export, verify

Every run event is journaled before the next one proceeds: acceptance, the
token, each snapshot, each request and response, each set-back, the
terminal state. Each entry carries the SHA-256 of the entry before it, so
the chain commits to everything that came first. If the journal cannot be
written, the listener answers 503 and no run starts.

Run the two-lamp policy against two working lamps, then tell Actuator the
threat is contained. The confirmation is a typed message on the same path,
carrying the job id the listener handed back:

```sh
curl -X POST http://localhost:$PORT/t/two-lamps \
  -H "Content-Type: application/json" \
  -d '{"device": "lamp-2", "other": "lamp-1", "state": "on"}'
# {"status":"queued","job":6,...}

curl -X POST http://localhost:$PORT/t/two-lamps \
  -H "Content-Type: application/json" \
  -d '{"type": "confirmation", "job": 6}'
# {"status":"confirmed","job":6,"confirmed_at":"2026-12-03T01:58:22.477342Z"}
```

A second confirmation answers 409. Only a contained run can be confirmed.
The clock runs from the journal's `run.accepted` entry to its
`run.confirmed` entry, and the report is on the transducer page and at:

```sh
curl http://localhost:$PORT/t/two-lamps/mttc
# {"mttc_s":2.113,"p50_s":2.113,"p95_s":2.113,"confirmed":1,
#  "unconfirmed_contained":0,"counts":{"contained":1,"reversed":2,...},"reason":null}
```

Export the run as a CloudEvents 1.0 batch and verify it with nothing but
the file. The chain is one chain for every run, so a per-job export is a
subsequence of it: where another run's entries sat between two of this
job's, the verifier counts a gap and says so. The file proves that what it
holds is unaltered and in order; completeness is proved against the whole
chain, which `Actuator.Journal.verify_all/0` checks in place.

```sh
curl http://localhost:$PORT/t/two-lamps/jobs/6/journal > run.json
mix actuator.verify run.json
# intact (14 entries, first prev taken on trust)

sed 's/lamp-2/lamp-9/' run.json > tampered.json
mix actuator.verify tampered.json
# ** (Mix) altered at entry 0 (e306c349...)
```

Requests are journaled as method, path, query and body; headers never are,
so no credential reaches the journal. A restart closes any run it
interrupted by setting it back from its snapshots, never by re-running it.

## Demo: author here, run there

Actuator is two deployables (NFR-04): the `actuator` release runs the
listener, the jobs and the deployment API; the `authoring` release runs the
authoring session and talks to an instance over the channel. One codebase,
one `ACTUATOR_ROLE`. Dev runs both roles in one node; this runs them as two,
each on its own SQLite file:

```sh
sh demo/two-nodes.sh
# Find both Actuator nodes in Busybody. The lamp listens on port 4100.
```

The runtime writes `tmp/channel`, one line, `url credential`, mode 600. The
authoring node reads it, so `/admin/deployments` shows the runtime URL
with its assigned port. A remote
instance is configured instead with `ACTUATOR_CHANNEL_URL` and the secret
name of its credential, and must be `https`.

Author the two-lamp policy on the authoring node as `alice`, name it `two-lamps`, and give
an artifacts directory. Accepting writes a draft version, never a deployment,
and the version's files, ready for the author's own version control:

```text
artifacts/two-lamps/
  action-model.cpn.tcl
  bindings.tcl
  data-model/two-lamps.yang
  manifest.tcl
  specs/lamp.json
```

```tcl
transducer two-lamps
version 1
label p-e71f85b4-095d-464b-9c4a-ef26bb5e3254
author alice
approved_by -
entry_place inbox
time_budget_ms 60000
catalog /home/imsmith/github/actuator/catalog -
spec lamp 2f0e59b7af06a3b4dda2b03b93c4a37192599c0cf551e405708fa016f3a1c864
terms two-lamps eeccd57e35dce4e4b3cd4e1be36f93e00d2d1332a51d38fdae2b12c7305207fd
```

```tcl
first lamp setState tighten getDevice 10000 {id device state state}
second lamp setState tighten getDevice 10000 {id other state state}
```

The manifest names what the version was composed from: the catalog path and
its git revision (`-` in this run, where the catalog directory was not yet
read as part of the enclosing repository), and the SHA-256 of every spec and
module carried. Loading the
directory into a fresh environment rebuilds the same version; a hash that no
longer matches is reported, not refused.

On `/admin/deployments`, act as `bob` and approve. `alice` cannot: a
principal never approves their own version. Then deploy. The bundle goes to
`POST /channel/deploy` with the bearer credential; the runtime rebuilds the
version under the manifest's number and label, records `bob` as approver,
journals `version.deployed`, and answers with the secret names it does not
hold, if any. The same bundle again is the same version, not a second one.
Without the credential the API answers 401 and nothing else. A spec that
changes while a version still binds to it is superseded, never changed under
that version: the old row is renamed with a content hash and the new content
takes the name.

A deploy disturbs no run. With version 2 deployed, a detection on a lamp that
takes eight seconds to answer was posted, and version 3 deployed five seconds
later. The runtime's journal:

```text
version.deployed  3   03:00:01.430
version.retired   2   03:00:04.576
job 4   version 2   started 02:59:56   finished 03:00:04   contained
job 5   version 3   contained
```

The job in flight finished on version 2; version 2 retired when it did; the
next detection ran on version 3. The remote runs section on the deployments
page is the same journal, pulled over the channel with a cursor.

Containers:

```sh
podman build -f rel/Containerfile --build-arg RELEASE=actuator  -t actuator:dev .
podman build -f rel/Containerfile --build-arg RELEASE=authoring -t actuator-authoring:dev .
```

## Demo: prove it before you ship it

A version is accepted only when a dry run has passed and its scenarios pass,
and it cannot be approved without both (PR-11, PR-14). Both are computed by
the session on every keystroke, from the same simulator that renders the
requests, with nothing sent anywhere.

Scenarios are Gherkin. The policy document lists catalog features in a
`scenarios` block and adds its own in `scenario NAME` blocks. The catalog
ships two generic ones, written against positions so they fit any policy:

```gherkin
Scenario: A later change is refused and the network is put back
  Given the last action answers 409
  When the version runs
  Then the run is reversed
  And every earlier action is set back
```

Add this to the two-lamp policy (accepted here as `demo-lamps`) and watch
the Scenarios tab:

```markdown
```scenario Never
When the version runs
Then second does not fire
```
```

```text
Never · failed · at: second does not fire (second fired)
Every action fires on the sample detection · passed
A later change is refused and the network is put back · passed
```

Accept is disabled and its tooltip says `scenario Never failed`. The Dry run
tab has a selector to make one action fail; choosing `second` shows:

```text
outcome reversed · failed at second · set back first
first   PUT /devices/example-device/state  → 200
second  PUT /devices/example-other/state   → 409
```

Replace the scenario with one that asserts that reversal and Accept returns:

```gherkin
Scenario: Second refused
  Given second answers 409
  When the version runs
  Then the run is reversed
  And first is set back
```

The accepted version carries its records and its drawings:

```text
artifacts/demo-lamps/
  dry-run.tcl               passed yes · fired … · preview second reversed {first} left {}
  scenario-results.tcl      scenario {Second refused} passed {} …
  scenarios/demo-lamps.feature
  drawings/net.svg          the net in the standard graphical form
  drawings/context.svg      caller → demo-lamps → lamp (localhost:4100), one arrow per action
```

The manifest gains one `drawing NAME SHA256` line per drawing. A draft made
without a session has none of this, and approval says so:

```text
approve without records: {:error, {:unverified, ["a dry run and its scenarios are required"]}}
alice approves her own:  {:error, :own_version}
bob approves:            :ok
```

The step vocabulary is listed under the Scenarios tab. A step it does not
know fails the scenario with `no such step: …`; nothing raises.

## Demo: who may call, what may be touched, and why

The two-lamp policy again, with one more trigger field, `id: detection-id`,
accepted, approved by `bob` and deployed. The lamp is started with the
version's label so its devices carry it:

```sh
LAMP_LABELS=p-09bf8385-219c-4ab9-8679-8ed47e9006a9 tclsh demo/lamp.tcl 4100
```

On the transducer page, the Callers card issues a credential for `sentinel`;
the token is shown once and stored only as a hash. Without it the listener
says nothing useful; with it, a body that does not fit the data model is
refused with every violation; a body that fits is queued; the same detection
id again is the same run:

```sh
curl -X POST http://localhost:$PORT/t/two-lamps -H 'content-type: application/json' \
  -d '{"id":"INC-4471","device":"lamp-1","other":"lamp-2","state":"on"}'
# {"error":"unauthorized"}                                                   401

curl -X POST http://localhost:$PORT/t/two-lamps -H "authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' -d '{"id":"INC-4471","device":"lamp-1","state":"dim"}'
# {"error":"invalid detection","violations":[{"field":"other","message":"is required"},
#  {"field":"state","message":"is not one of on, off"}]}                     422

curl -X POST http://localhost:$PORT/t/two-lamps -H "authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"id":"INC-4471","device":"lamp-1","other":"lamp-2","state":"on"}'
# {"status":"queued","job":1,"href":"/t/two-lamps/jobs/1",...}              202
# lamp terminal:  21:08:31  lamp-1: off -> on
#                 21:08:31  lamp-2: off -> on

# the same detection id, a second time
# {"status":"duplicate","job":1,"href":"/t/two-lamps/jobs/1",...}           200
```

The job carries who called: `GET /t/two-lamps/jobs/1` shows
`"caller":"sentinel"`, and so does its `run.accepted` entry. The refusals are
in the journal too, with the caller when known and the field names, never
the values:

```text
run.rejected   401
run.rejected   422  sentinel  ["other","state"]
run.duplicate       sentinel
```

The label on the lamp decodes to the policy that put it there:

```sh
curl http://localhost:$PORT/labels/p-09bf8385-219c-4ab9-8679-8ed47e9006a9
# {"label":"p-09bf…","transducer":"two-lamps","version":1,"status":"deployed",
#  "author":"alice","approved_by":"bob",
#  "statement":"When a caller posts a trigger with id (detection-id), device (device-id), …"}
```

Restart the lamp without `LAMP_LABELS` and post a new detection. The
snapshot of `lamp-1` is taken, the label is not in it, and the change is not
sent; nothing was touched, so there is nothing to set back:

```text
job 2   failed   500   target does not carry policy label p-09bf8385-…   transition first

run.accepted · run.token
action.request   GET /devices/lamp-1
action.response  {"id":"lamp-1","labels":[],"state":"off"}
action.snapshot
action.refused   reason scope  label p-09bf8385-…
run.terminal
```

Had the first lamp carried the label and the second not, the first change
would have been set back from its snapshot and the run would read
`reversed`, as in the reversal demo.

An export by detection id is the run with the policy behind it: the job's
entries, then the version's own, then the ones the authoring environment
journaled when the version was accepted and approved there, carried over the
channel in `lineage.json` and recorded on the runtime as `version.lineage`:

```sh
curl http://localhost:$PORT/t/two-lamps/detections/INC-4471/journal > INC-4471.json
mix actuator.verify INC-4471.json
# intact (17 entries, first prev taken on trust, 1 gap where other runs interleave)
```

The gap is the version's entries sitting elsewhere in the chain than the
run's. A `lineage.json` altered in transit (`alice` to `mallory`, say) is
refused at `POST /channel/deploy` with `lineage altered at entry N`, and
nothing of the bundle takes effect.

## Demo: relax on corroboration, restore on decision

The two-lamp policy with `second` declared `effect relax`, accepted, approved
by `bob`, deployed, the lamp labelled, two credentials issued (`sentinel`
and `edr`), and principals `carol` (`approve_relax`) and `dana` (`restore`).
The dry run already shows the gate: its previews include `gate closed`,
which reverses `first` and ends `rejected`.

A detection tightens `lamp-1` and then stops at the relax:

```sh
curl -X POST http://localhost:$PORT/t/two-lamps -H "authorization: Bearer $SENTINEL" \
  -H 'content-type: application/json' \
  -d '{"id":"INC-5001","device":"lamp-1","other":"lamp-2","state":"on"}'
# {"status":"queued","job":1,...}                                            202
# lamp terminal:  21:46:30  lamp-1: off -> on
curl http://localhost:$PORT/t/two-lamps/jobs/1
# {"status":"pending_approval","corroborations":[],"relax_approved_by":null,...}
```

`/admin/runs` shows the run `pending_approval`, `second` in flight and the
gate at `0/2`. The same caller twice counts once; the second credential
counts; neither opens the gate without `carol`:

```sh
curl -X POST http://localhost:$PORT/t/two-lamps -H "authorization: Bearer $SENTINEL" \
  -H 'content-type: application/json' -d '{"type":"corroboration","job":1}'
# {"status":"corroborated","job":1,"corroborations":1,"required":2}          200  (twice)
curl -X POST http://localhost:$PORT/t/two-lamps -H "authorization: Bearer $EDR" \
  -H 'content-type: application/json' -d '{"type":"corroboration","job":1}'
# {"status":"corroborated","job":1,"corroborations":2,"required":2}          200
```

On the run page, acting as `alice` the approve button is disabled and the
context refuses anyway (`{:error, :forbidden}`); acting as `carol` it
approves, the gate opens and the relax fires:

```text
lamp terminal:  21:46:34  lamp-2: off -> on

run.accepted · run.token
run.pending_approval   {"corroborations":0,"required":2}
run.corroborated       sentinel 1/2
run.corroborated       edr 2/2
run.relax_approved     {"by":"carol"}
run.gate_opened        {"approved_by":"carol","corroborations":2,"required":2}
run.terminal           200 · contained
```

A second detection left alone expires at the end of the time budget: nothing
is sent to `lamp-2`, `first` is set back, and the run reads `rejected`:

```text
job 2   rejected   403   relax not approved within the time budget
        gate {"approved_by":null,"corroborations":0,"required":2}   reversed ["first"]
lamp terminal:  21:46:37  lamp-1: on -> off      (first)
                21:47:37  lamp-1: off -> on      (first set back)
```

The owner says the first detection was a false positive. `alice`, an author
and approver, is refused; `dana` holds `restore`:

```text
restore as alice:  {:error, :forbidden}
restore as dana:   job 1 restored by dana

run.restore_requested  {"by":"dana","reason":"false positive confirmed by the owner"}
action.request   PUT /devices/lamp-2/state {"state":"off"}   restoration true
action.request   PUT /devices/lamp-1/state {"state":"off"}   restoration true
run.restored     {"by":"dana","reason":"false positive confirmed by the owner","reversed":["second","first"]}
lamp terminal:   21:47:44  lamp-2: on -> off
                 21:47:44  lamp-1: on -> off
```

The before-states went back newest first, as reversal does; the run page
offers the restore form only to a principal holding `restore`, and the
context would refuse anyone else.

## Author from a desire

`/author` on the authoring node is the no-code front end: the author says
what should happen, the system hears it in the behavior-catalog vocabulary,
states it as a commonrule policy, writes the Anemos rule, and derives the
data model, the action model, the inbound spec and the outbound requests.
Every pane is a buffer on one loop: edit the rule and the vocabulary line it
came from changes; edit a heard line and the rule follows; edit the action
model and the rule is read back from it. Information in the rule is marked
with a dotted underline; everything else is frame, and a frame edit goes to
the hidden code template so every handler takes it at once.

```sh
sh demo/two-nodes.sh
# Open /author?demo=home on actuator-authoring via Busybody.
```

The lamp serves the Home spec as well as its own (`catalog/specs/home.json`
names it as the server): `/lights/{id}/state` is a lamp, `/sensors/{id}` a
presence sensor. Press **Accept**; on Deployments act as `bob`, **Approve**,
then **Deploy**. The version's label is in the table. Scope (PR-06) sends a
change only to a target that carries that label, so tell the lamp:

```sh
curl -X PUT localhost:4100/labels -d '{"labels": ["p-<the label>"]}'
```

On the runtime's transducer page, `/admin/transducers/1`,
issue a credential for `sensor` (shown once), then report presence:

```sh
RUNTIME=$(cut -d' ' -f1 tmp/channel)
curl -X POST "$RUNTIME/t/home" -H "authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"sensor":"hall","presence":true,"light":"lamp-1"}'
# {"status":"queued","job":1,"href":"/t/home/jobs/1",...}             202
# lamp terminal:  10:58:06  lamp-1: off -> on
```

The run reads the lamp (`prior_light`, observe), takes the snapshot, puts
`state: "on"` from the rule's literal, and lands on `done`; the Runs page
and the journal at `/t/home/jobs/1` show every step. `presence: false`
runs the second policy and turns it off again.

```text
you    when the presence sensor detects someone is there, turn on the lights.
heard  WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "off" CHANGE "on"
       O "light state=on when sensor presence=true"  ≝ urn:actuator:home#1 ∴ cf6bb205-…
```

What the author put in is one Tcl file, `author.tcl` (`Actuator.Authoring.Record`):
the utterances, the heard lines as pinned, the target spec, the YANG imports,
the namespaces, the listener path, and any of the four transformations
(`reading`, `grammar`, `policy`, `code`) edited away from `priv/authoring/`.
Everything else is derived on load. `save` writes it under the artifacts
directory; `?load=NAME` reads it back.

Accepting hands the loop's projection to the same session `/admin/authoring`
uses, so the dry run, the scenarios, the draft version, the manifest and the
channel are unchanged. The bundle gains three files, hashed in the manifest:

```text
author.tcl      the loop record
policies.cr     the commonrule policies, one per line (ex_commonrule)
rule.anemos     the Anemos rule, carried, not executed: the CPN owns control flow
```

The catalog gains `vocabulary/` (the Common Interaction Vocabulary CSV from
behavior-catalog and a `synonyms.tcl` overlay for verbs it does not list) and
the demo's specs and terms. `Actuator.Authoring.Loop` is the loop,
`Vocabulary.{Civ, Grammar, Reading, Things}` the tightening, `Policy` the
syllogism, `Rule` and `Lens` the projection, `Derive2` and `Reverse` the
derivations each way.

## Model: preparing an order to ship

[The shipping net](demo/shipping.cpn.tcl) models two independent pieces of
work. Address approval and a stock reservation can arrive in either order.
The net allows label creation once it has both receipts for the order.

An address refusal or a deadline closes that path. If a stock request is
still outstanding, the net waits for its result. It asks for a release if
stock was reserved and reaches `corrected` only when the release is confirmed
or there was no reservation to release.

Run `mix test test/actuator/transducers/shipping_net_test.exs` to try those
cases. The tests supply service replies and the deadline as tokens. The
model ends at readiness to create a label and makes no HTTP calls.

## Configuration

| Setting | Dev and test | Prod |
|---|---|---|
| Database | `actuator_dev.db` beside the project | `DATABASE_PATH` |
| Outbound HTTP options | `Req.Test` stub in test | none |

## Development

The endpoint binds every interface on a port the OS assigns; nothing in the
app or its config pins an interface, host, or port. In dev,
[busybody-client](https://github.com/imsmith/busybody-client) reads the bound
port and registers `actuator` for combined mode or `actuator-authoring` and
`actuator-runtime` for separate roles with Busybody on `localhost:5150`,
so look it up there rather than guessing. `PORT=4000 mix phx.server` pins a
port on purpose; `PHX_HOST` overrides the hostname in generated URLs.

```sh
mix precommit   # compile --warnings-as-errors, unused deps, format, test
mix quality     # credo --strict, sobelow --skip --exit, dialyzer
mix docs
```

Sobelow runs with `--skip` so that `# sobelow_skip` comments in the source
apply; each one states why.

Known shortcuts and their upgrade paths are in [ISSUES.md](ISSUES.md).

## License

AGPL-3.0-only.
