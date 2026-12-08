# Actuator: Data Processing, Lifecycles and State

Forensic read of the Actuator application at local `main` `fc24a05`
(working tree: `mix.lock` modified, nothing else). Scope is `lib/`,
`test/`, `config/`, `priv/`, `docs/`, `demo/`, `README.md`. Vendored
libraries (`ex_cpn`, `ex_yang`, `comn`, `busybody_client`, `gos_ui`) are
described only where Actuator calls them. All line numbers refer to that
tree. Nothing in the repository was modified.

## 0. Top findings

Ranked by consequence for a running system.

1. **A single worker crash strands its job in `running` until the next
   node boot.** Recovery runs only in Worker 1, only once per pool
   incarnation (`lib/actuator/jobs/worker.ex:54-58`,
   `lib/actuator/jobs/pool.ex:19`). Any exception in `Jobs.settle/3` or
   `Jobs.finish/4` (both outside the `rescue` at
   `lib/actuator/jobs.ex:479-495`) kills the worker; the restarted worker
   skips recovery. The job stays `running`, its version stays `retiring`
   forever, and any change it made is neither reversed nor recorded as
   terminal. The moduledoc admits this trade-off
   (`worker.ex:5-8`). NFR-03 ("no run is lost silently") is not met for
   this path.
2. **Boot-time recovery races the other workers.** Worker 1 runs
   `Jobs.recover/0` in `handle_continue` while Workers 2..n are already
   starting and claiming (`pool.ex:21`, `worker.ex:48-66`). A queued job
   claimed by Worker 2 before Worker 1's `Repo.all`
   (`jobs.ex:446-447`) is seen as `running`, "recovered", reversed and
   closed `failed`/`reversed` while Worker 2 is still driving it.
3. **Relax gates hold workers.** `Gate.await/3` blocks inside the action
   task for up to the run's whole time budget
   (`lib/actuator/jobs/gate.ex:83-132`), and the worker blocks on
   `await_quiescent` (`jobs.ex:507`). With the default 4 workers
   (`config/config.exs:14`), four paused relaxes stop all intake
   processing for every transducer. Queue capacity counts only `queued`
   rows (`jobs.ex:358-361`), so the listener keeps accepting work that
   cannot run.
4. **Long work runs under the global journal lock.** `Journal.serialized/1`
   is one node-local `:global.trans` with infinite retries
   (`lib/actuator/journal.ex:60-86`). A channel deploy holds it across
   bundle parsing, YAML decode of possibly tens-of-MB specs, YANG
   parsing and all DB writes (`channel_controller.ex:26`, `109-141`). An
   authoring accept holds it across `git rev-parse` subprocesses,
   drawing generation and artifact file writes
   (`lib/actuator/authoring/session.ex:183-207`, `273`, `287`, `293`).
   Every detection intake and every run event waits behind it.
5. **Lock-order inversion between SQLite and the chain lock.** The
   documented rule is "chain lock before the transaction"
   (`jobs.ex:61-62`, `session.ex:182`). `Versions.approve/2` opens a
   transaction, writes, then takes the chain lock via `Journal.record!`
   (`lib/actuator/versions.ex:91-116`). `Transducers.create_transducer/1`
   and `update_transducer/2` wrap approve + deploy inside an outer
   `Repo.transaction` (`lib/actuator/transducers.ex:44-53`, `69-76`).
   Against a concurrent `enqueue_detection` (lock, then transaction) this
   resolves only through SQLite's busy timeout as a raised error.
6. **Inputs a deployed version depends on are mutable after approval.**
   The admin spec form updates a bound spec in place
   (`lib/actuator_web/live/api_spec_live/form.ex:217-218`); a bundle's
   `secret` line rewrites the `secret_name` of an existing same-source
   spec globally (`lib/actuator/api_specs.ex:50-53`); YANG modules are
   upserted in place (`lib/actuator/artifacts.ex:449-456`); the runtime
   transducer page binds/unbinds transitions directly on the deployed
   version (`transducer_live/show.ex:262-288`,
   `transducers.ex:163-164`). Detection validation reads the module by
   name at request time (`lib/actuator/data_model.ex:17-28`), not the
   module the version was approved with. Reversal resolves the operation
   from the spec's current content (`lib/actuator/jobs/reversal.ex:214-219`).
7. **Deleting a transducer or spec destroys run evidence linkage.**
   `jobs`, `snapshots`, `corroborations`, `bindings`, `callers`,
   `transducer_versions` cascade-delete; `journal.job_id` is
   `on_delete: :nilify_all` (migration `20261203014950`). The "never
   updated" journal gets its `job_id` column rewritten, `for_job/1` can no
   longer find the entries, and any in-flight job's unreversed changes
   lose their snapshots.
8. **No `Logger` call anywhere in `lib/`.** Errors surface only as journal
   entries, telemetry counters, flashes, or crash reports. Several
   telemetry events are emitted but never subscribed in the metrics list.

## 1. Primary workflow lifecycle

### §1.1 Entry: endpoint and router

Request path for `POST /t/:name`:

```text
Bandit
 -> ActuatorWeb.Endpoint (lib/actuator_web/endpoint.ex)
    Plug.Static x2, LiveDashboard.RequestLogger, Plug.RequestId, Plug.Telemetry
    BodyLimit (content-length precheck)            endpoint.ex:81
    parse_body/2  (/t/* limit = :listener_body_limit) endpoint.ex:92-104
    MethodOverride, Head, Session
 -> ActuatorWeb.Router scope "/t" (router.ex:154-158)
    pipeline :api  -> accepts json, Plugs.Role only: :runtime
    Plugs.CallerAuth                                 plugs/caller_auth.ex
    Plugs.BodyLimit (again, post-parse size)         plugs/body_limit.ex
 -> TransducerController.actuate/2                   transducer_controller.ex:20-108
```

- `BodyLimit` runs twice by design: once before parsing using
  `content-length` (`body_limit.ex:52-63`), once after authentication,
  where an undeclared length is measured as `byte_size(Jason.encode!(params))`
  (`body_limit.ex:90-91`). The re-encoded size is not the wire size.
  A chunked body over the limit is refused by `Plug.Parsers` itself
  (raises `RequestTooLargeError`), which is not journaled.
- `/t/*` also accepts `:urlencoded` and `:multipart` (`endpoint.ex:98`),
  so a multipart detection spools a `Plug.Upload` temp file up to the
  limit.

### §1.2 Authentication (`Plugs.CallerAuth`)

- Looks up the transducer by name; unknown name passes through so the
  controller returns 404 (`caller_auth.ex:11-24`).
- `Bearer TOKEN` is hashed (SHA-256) and looked up globally by
  `token_hash`, then checked to belong to this transducer and be
  unrevoked (`lib/actuator/callers.ex:305-310`).
- Failure: `Journal.Rejections.record(name, "401", %{})`, then 401
  (`caller_auth.ex:28-34`). A `Journal.WriteError` becomes 503 with
  `retry-after: 5`.
- The caller name is assigned as `conn.assigns.caller`
  (`caller_auth.ex:19`).

### §1.3 Dispatch on body shape

`actuate/2` pattern-matches on merged params (path + query + body):

| Body | Clause | Effect |
| --- | --- | --- |
| `"type": "confirmation"`, `"job": id` | `transducer_controller.ex:20-25` | `Jobs.confirm/3` |
| `"type": "corroboration"`, `"job": id` | `:27-41` | `Jobs.corroborate/3` |
| anything else | `:43-102` | detection |

Data-shape consequences:

- Phoenix merges path params over body params, then the controller drops
  `"name"` (`:46`). A detection field named `name` is silently lost. Query
  string parameters become part of the token. A non-object JSON body
  arrives as `%{"_json" => ...}`.
- A detection whose own data carries `"type": "confirmation"` or
  `"corroboration"` is hijacked into those paths.
- Confirmation does not check which caller sent the detection: any caller
  credential for the transducer may confirm any `contained` job and so
  stop its MTTC clock (`jobs.ex:330-354`).

### §1.4 Detection path

```text
Transducers.get_enabled(name)          transducers.ex:29-34   (enabled AND current_version_id)
validate(t, body)                      transducer_controller.ex:137-148
  Versions.current(t) -> DataModel.for_version -> DataModel.validate
room(t) -> Jobs.queue_full?()          transducer_controller.ex:134, jobs.ex:358-361
Jobs.enqueue_detection(t, body, caller: caller)   jobs.ex:58-127
  Journal.serialized( Repo.transaction(
     re-read current_version_id under lock          :68-70
     Dedupe.key(version, token)                     :72, dedupe.ex:16-23
     Dedupe.existing -> rollback {:duplicate, job}  :74-77, dedupe.ex:26-36
     insert Job{status: "queued", version_id}       :80-88
     journal run.accepted, run.token                :90-102 ))
  broadcast {:job, name, job} on "jobs:<name>" and "runs"
  broadcast :enqueued on "jobs"                    :123-124
202 {status: "queued", job, transducer, place, href}; location header
```

- Validation runs before the lock against the *current* version; the job
  is then bound to the version re-read under the lock (`jobs.ex:66-70`).
  A deploy between the two validates against version N and runs on N+1.
- `queue_full?/0` is checked outside the lock: concurrent requests can
  overshoot `:queue_capacity` (TOCTOU). The capacity is global across all
  transducers.
- Dedupe window uses the `dedupe_window_s` of the transducer struct
  loaded before the lock (`dedupe.ex:27`).
- On duplicate: `run.duplicate` journaled, 200 with the existing job id
  (`transducer_controller.ex:72-86`).
- On 422: `Rejections.record(name, "422", ...)` with up to 50 field names.
- On `Journal.WriteError`: 503 with `retry-after: 5`
  (`transducer_controller.ex:103-107`). Any other exception (for example
  a `MatchError` from `DataModel.validate/2`, see §6) is a 500.

### §1.5 Worker run

```text
Worker.handle_info(:enqueued) -> {:continue, :work} -> Jobs.work/0   worker.ex:65-71
Jobs.claim/0  (oldest queued; conditional UPDATE ... WHERE status='queued')   jobs.ex:407-423
Jobs.run/1                                                             jobs.ex:467-500
  journal fun: Telemetry.journal + send(self(), {:journal, id, event})
  try
    v      = Versions.get!(job.version_id)
    net    = Versions.net(v)                 (ExCpn.parse on every run)
    actions= Transducers.actions(v, net, ctx) one closure per binding
             ctx.deadline = now + time_budget_ms - 500
    execute(net, actions, entry, budget, job, journal)
  rescue e -> {500, "cannot run version: ..."}
  flush(job.id)
  settle(job, code, result)  -> status
  finish(job, status, code, result)
```

`execute/6` (`jobs.ex:502-521`):

- `ExCpn.Instance.start_link` (a `:gen_statem` linked to the worker) with
  the actions map and the journal fun.
- `put_token(entry, token)`, then `await_quiescent(pid, budget_ms)`.
- Instance state `:failed` -> `failure/1` picks the first
  `{:failed, t, binding, reason}` from the mailbox and maps it through
  `outcome/2` (`jobs.ex:587-616`) to an HTTP-ish code.
- `{:exit, {:timeout, _}}` -> 504 with `in_flight/1`'s guess at the
  transition.
- `after`: unlink and `Process.exit(pid, :shutdown)`. The instance's
  `Task.Supervisor` (linked) takes the action tasks down with it. An HTTP
  request in flight is abandoned; it may already have landed.

### §1.6 Action: snapshot, scope, gate, change

Each binding becomes a closure built by `Action.build/3`
(`lib/actuator/transducers/action.ex:241-275`). ExCpn runs it under
`Task.Supervisor.async_nolink` inside the instance
(`deps/ex_cpn/lib/ex_cpn/instance.ex:196-197`). `perform/6`
(`action.ex:327-355`):

```text
take_snapshot   (tighten|relax with snapshot_operation_id)    action.ex:423-449
  fill snapshot template from token -> request()  (journals action.request/response)
  2xx -> Snapshot.record(before = body)  -> journal action.snapshot
in_scope        (label must occur in before-state)            action.ex:409-420, scope.ex
  miss -> Snapshot.refuse, journal action.refused, {:error, {:scope, label}}
gate            (relax only)                                  action.ex:381-405
  Gate.await(job_id, deadline, transition)
    open    -> refuse stale snapshot, take a fresh one, re-check scope
    expired -> refuse snapshot, {:error, {:gate, :expired, counts}}
    no deadline -> fail closed {:gate, :no_deadline}
shape -> send_request -> do_request (journal action.request; Req; action.response|failed)
  4xx  -> Snapshot.refuse (never in effect, not set back)     action.ex:347-349
  2xx  -> {:ok, %{out_place => token ++ status ++ response}}
  5xx / transport -> error; snapshot stays eligible for reversal
```

- `observe` bindings take no snapshot. Nothing prevents an `observe`
  binding from calling a mutating operation (the admin `bind` default is
  `observe`, `transducers.ex:146-150`).
- Every request and its outcome is journaled before and after the send;
  headers are not (`action.ex:489-501`). A journal failure inside an
  action becomes `{:error, {:journal, msg}}`, so the run fails and is
  reversed.
- Without slot bindings the legacy path substitutes `{param}` with
  `to_string(Map.get(token, key, ""))` and no URL encoding
  (`action.ex:549-554`). A token value containing `/`, `?` or `..`
  rewrites the target path; a map value raises inside the task. The
  template path (`lib/actuator/authoring/template.ex:140`) does encode.

### §1.7 Relax gate state machine

```text
running --(relax action reaches gate)--> pending_approval   gate.ex:88-99
   journal run.pending_approval; job.pending_transition = T
pending_approval --(>= N distinct corroborations AND an approval for T)--> running
   journal run.gate_opened; pending_transition = nil         gate.ex:109-118
pending_approval --(deadline passes)--> (action error {:gate, :expired})
   job row stays pending_approval until settle/finish
settle(403 with "gate") -> reversal -> rejected | failed      jobs.ex:527-533
```

- The wait loop re-reads the job and the counts on every `:gate_changed`
  PubSub message and at least once a second (`gate.ex:106-132`): four
  queries per second per paused run.
- `corroborate/3` and `approve_relax/2` accept signals only while the job
  is `pending_approval` with a `pending_transition` (`jobs.ex:166-167`,
  `216`). Callers cannot pre-corroborate.
- After expiry and before `finish/4` completes (which may include
  reversal HTTP calls), the row still reads `pending_approval`; new
  corroborations and approvals are accepted and journaled for a run that
  is already being rejected.
- `pending_transition` is never cleared on expiry; a `rejected` job keeps
  it and `Job.view/1` exposes it.
- The originating caller's own corroboration counts toward N. `N` comes
  from `transducer_versions.corroboration_n` with a fallback of 2
  (`gate.ex:32`).

### §1.8 Settlement

`settle/3` (`jobs.ex:524-567`):

| Code | Snapshots | Result status |
| --- | --- | --- |
| 2xx | any | `contained` (nothing reversed) |
| 403 with `"gate"` | reversal all ok / refused-only | `rejected` |
| 403 with `"gate"` | some left in effect | `failed` |
| other | none eligible | `failed` |
| other | all set back | `reversed` |
| other | some left in effect, or `run.reversal` journal write fails | `failed` |

`finish/4` (`jobs.ex:628-658`) journals `run.terminal` first; on
`WriteError` the row still closes as `failed` with `journal_error`. Then
`Repo.update!`, telemetry, `Versions.retire_if_quiescent/1`, broadcast.
If `Repo.update!` raises after `run.terminal` is written, the journal
says terminal and the row says `running` (see §2 for what happens then).

### §1.9 Reversal

`Reversal.reverse/2` (`reversal.ex:170-208`): every non-refused,
non-restored snapshot, newest first. For each:

- Re-resolve the operation from the spec's current document; build a
  template; require body slots when the operation has a `requestBody`
  (`reversal.ex:246-253`).
- Path and query slots from the token that made the change; body slots
  from the before-state under a `before.` prefix (`reversal.ex:261-281`).
- `Action.request/4` with the snapshot's timeout and journal context
  `reversal: true`.
- 2xx -> `Snapshot.mark(:restored)`; anything else -> `restore_error`.
  No retries.

Reversal time is not bounded by the run's time budget.

### §1.10 Restoration

`Jobs.restore/3` (`jobs.ex:260-322`): under
`:global.trans({{Actuator.Jobs, :restore}, id})` (not the journal lock),
requires principal capability `restore`, a non-blank reason, and status
`contained`. Journals `run.restore_requested`, runs the same reversal with
`kind: :restoration`, then `run.restored` and status `restored`, or
`run.restore_failed` leaving the job `contained`. A partially restored run
stays `contained` with some snapshots `restored_at` set; a retry only
re-sends the remaining ones.

### §1.11 Job status machine

```text
            enqueue                 claim
  (none) ----------> queued ----------------> running
                                                 |  \
                         relax gate              |   \ crash / restart
                 running <-> pending_approval    |    \--> recover() at next boot
                                                 v
                 contained  reversed  failed  rejected
                     |
                     | restore (principal with `restore`)
                     v
                 restored
```

Statuses are declared in `lib/actuator/jobs/job.ex:86`. `confirmed_at` is
a separate field set only on `contained`.

## 2. Process and task management

### §2.1 Supervision tree

```text
Actuator.Supervisor (one_for_one)                 application.ex:13-27
 ├─ ActuatorWeb.Telemetry (Supervisor: telemetry_poller)
 ├─ Actuator.Repo (Ecto SQLite3, pool_size 5)
 ├─ DNSCluster (:ignore unless DNS_CLUSTER_QUERY)
 ├─ Phoenix.PubSub  name: Actuator.PubSub
 ├─ Actuator.Journal.Rejections (GenServer owning a public ETS table)
 ├─ Actuator.Jobs.Pool (Supervisor, one_for_one)   runtime/both only
 │    └─ Worker 1..n  (GenServer, unnamed)          n = :workers (4; test 0)
 │         └─ per job: ExCpn.Instance (:gen_statem, start_link)
 │               └─ Task.Supervisor (linked) -> one action Task at a time
 ├─ ActuatorWeb.Endpoint (Bandit)
 ├─ Actuator.Channel.Announce (GenServer, traps exits) runtime/both, unless announce: false
 └─ Busybody.Client (dev only, if the module is loadable)
```

### §2.2 Worker crash mid-run

- The ExCpn instance is linked to the worker. If the worker dies, the
  instance and its action task die; an outbound HTTP request is abandoned.
- The job row stays `running` (or `pending_approval`). Snapshots stay
  unreversed.
- The Pool restarts the worker. `handle_continue(:recover, 1)` checks
  `:persistent_term` `{Worker, :recovered}`, which is already `true`, so
  recovery is skipped (`worker.ex:54-58`). Workers other than index 1
  never recover.
- The stranded job is closed only when the Pool itself restarts
  (`pool.ex:19` erases the flag) or the node reboots.
- Its version cannot retire: `retire_if_quiescent/1` treats `running` and
  `pending_approval` as busy (`versions.ex:236-246`).

Crash sources outside the `rescue` in `Jobs.run/1`: `settle/3` (Snapshot
queries, `Snapshot.mark` `Repo.update!`), `finish/4` (`Repo.update!`,
broadcast), `flush/1` is safe. A transducer deleted mid-run makes
`finish/4`'s `Repo.update!` raise `Ecto.StaleEntryError` and crash the
worker.

The Pool uses default restart intensity (3 in 5 s). A persistently
failing worker takes the Pool down; repeated Pool exits take the
application down.

### §2.3 Instance and action processes

- Actions run in `Task.Supervisor.async_nolink` children; an action crash
  becomes `{:failed, t, binding, {:crashed, reason}}` and the instance
  enters `:failed` (`instance.ex:180-186`). The worker maps it via
  `outcome/2` to 500.
- `Gate.await/3` subscribes the *action task* to `jobs:<id>:gate`
  (`gate.ex:84`) and blocks it. The worker is blocked meanwhile in
  `await_quiescent/2`.
- The journal callback runs inside the instance process and only does
  `:telemetry.execute` and `send/2` (`jobs.ex:470-473`). The worker's
  mailbox accumulates one message per fired transition until `flush/1`.

### §2.4 Other long-lived processes

- `Journal.Rejections`: owns the ETS table; `record/3` runs in the caller
  process. If the GenServer dies the table is lost with all suppression
  counts.
- `Channel.Announce`: writes the channel file in `init/1` and removes it
  in `terminate/2` (`announce.ex:72-92`). `init/1` calls
  `Channel.credential/0`, which reads (and on first boot writes) the
  `secrets` table. An unmigrated database therefore fails application
  boot here, unlike the workers, which avoid queries in init.
- `DeploymentsLive` self-schedules `:refresh` every 5 s
  (`deployments_live.ex:21`, `90-93`) and performs a blocking HTTP pull
  (15 s receive timeout) inside the LiveView process.

## 3. Queue / job system

### §3.1 Implementation

- The `jobs` table is the queue (`jobs.ex:5-8`). Index `(status, id)`
  serves `claim/0`.
- Claim: `SELECT` oldest `queued`, then
  `UPDATE ... WHERE id = ? AND status = 'queued'`; a 0-row update retries
  recursively (`jobs.ex:407-423`). Unbounded recursion under heavy
  contention, in practice short.
- Wake-up: a PubSub broadcast `:enqueued` to topic `"jobs"`
  (`jobs.ex:124`) reaches every worker (thundering herd; losers find
  nothing). There is no periodic poll. A worker that was busy sees the
  message after `run/1` returns because `work/0` loops until `claim/0`
  returns `nil`.
- Workers drain the queue on start (`worker.ex:60-68`), so a restart
  picks up anything missed.

### §3.2 Concurrency bounds

| Bound | Where | Value |
| --- | --- | --- |
| Concurrent runs | `:workers` | 4 (`config/config.exs:14`), 0 in test |
| Queued rows | `:queue_capacity` | 1000 (`config/config.exs:23`), checked racily |
| Body size | `:listener_body_limit` | 1 MB |
| Upload size | `:upload_limit` | 64 MB (admin forms) |
| Channel body | `@parsers length` | 128 MB (`endpoint.ex:88`) |
| Run time | `time_budget_ms` per version | default 60 000 |
| Per-call time | binding `timeout_ms` | default 10 000 |
| DB connections | `pool_size` | 5 (dev, test, prod default) |

No per-transducer fairness exists: one transducer's backlog or paused
relaxes delay every other transducer.

### §3.3 Locks

| Lock | Scope | Holders |
| --- | --- | --- |
| `:global.trans({Actuator.Journal, self()}, ..., [node()], :infinity)` | whole node, re-entrant via process dictionary `{Journal, :locked}` | every `Journal.record!/1`; `enqueue_detection`, `corroborate`, `approve_relax`, `confirm`, `Versions.deploy`, `retire_if_quiescent`, channel deploy, `Client.mark_deployed_remote`, `Session.do_accept` |
| `:global.trans({{Actuator.Jobs, :restore}, id})` | one job | `Jobs.restore/3` |
| SQLite write lock | database | every write; busy timeout is the `ecto_sqlite3` default |
| Unique index on `journal.prev` | database | guards a forked chain; `append/6` retries up to 5 times |

`serialized/1` never times out (`retries :infinity`). Any holder that
blocks (subprocess, YAML decode of a large spec, file I/O) blocks every
run's journaling, which blocks every action, which blocks every worker.

Inversion sites (transaction opened before the chain lock):

- `Versions.approve/2` (`versions.ex:91-116`).
- `Transducers.create_transducer/1`, `update_transducer/2`
  (`transducers.ex:44-53`, `69-88`) via the approve/deploy calls inside
  their outer transaction.

## 4. Batch and collection processing

### §4.1 Artifact bundles (`Actuator.Artifacts`)

Bundle = `%{path => contents}` (`artifacts.ex:57-76`):

```text
manifest.tcl            transducer, version, label, author, approved_by, entry_place,
                        time_budget_ms, detection_id_field, corroboration, statement,
                        catalog PATH REV, spec NAME SHA, secret SPEC SECRET, terms NAME SHA,
                        drawing NAME SHA
action-model.cpn.tcl    the net source
bindings.tcl            TRANSITION SPEC OP EFFECT SNAPSHOT|- TIMEOUT {slot field ...}
specs/<name>.json       OpenAPI (YAML re-encoded to JSON)
data-model/<m>.yang     modules the net imports
scenarios/<t>.feature, scenario-results.tcl, dry-run.tcl
drawings/net.svg, drawings/context.svg
lineage.json            CloudEvents batch of this side's version.* entries (not hashed)
```

Load (`artifacts.ex:164-227`): every value must be a binary; manifest and
action model required; Tcl parsed with `ExCpn.Tcl.commands/1`; integers
validated; `corroboration >= 2`. Hash mismatches between manifest and
carried bytes are **diagnostics only** (`artifacts.ex:426-432`); the
deploy proceeds and returns them in the 201 body.

The authoring client checks composition before sending
(`client.ex:174-178`), but the runtime does not enforce it on receipt.

`Artifacts.write/3` writes each bundle path under a directory with
`File.mkdir_p` + `File.write` and no containment check
(`artifacts.ex:132-149`). Path components come from DB names whose
formats exclude `/` (`^[a-z0-9][a-z0-9-]*$` for specs, transducers);
YANG module names are whatever `ExYang` parsed.

### §4.2 Import on the runtime (`POST /channel/deploy`)

```text
ChannelAuth (bearer == Channel.credential(), secure_compare)
Principals.can?(approved_by, "approve")              channel_controller.ex:25
Journal.serialized( Repo.transaction(
  Artifacts.load(bundle)
  verify_lineage  (Export.verify chain; describes this transducer/number/label)
  previous_number
  Versions.import(loaded, approved_by: by)          versions.ex:290-316
     by_label(label) -> existing version short-circuits (idempotent retry)
     upsert modules (in place), upsert specs (supersede if bound), find/create transducer,
     create_draft, bind_loaded, mark_approved
  Versions.deploy(v)                                versions.ex:180-222
  record_lineage -> journal version.lineage with carried entries ))
```

- `approved_by` is a name in the request body; the runtime only checks
  that a principal of that name holds `approve` locally. The
  "not your own version" rule of `Versions.approve/2` is not applied on
  import.
- `transducer_versions.label` has no unique index (only
  `[transducer_id, number]`); `Repo.get_by(Version, label: ...)` raises on
  duplicates.
- A label belonging to a different transducer short-circuits import to
  that version.

### §4.3 Catalog loading

`Catalog.load/1` (`lib/actuator/authoring/catalog.ex:44-60`) reads five
directories with `File.ls`, parses each file, and collects failures in
`skipped`. Specs go through `ApiSpec.decode/1` (cached); SVG symbols are
parsed with `:xmerl_scan`, whitelisted and re-serialised
(`catalog.ex:135-209`). Loaded on every `AuthoringLive` mount and on
"Reload catalog". `Catalog.update/1` (`git pull --ff-only`) is not called
from `lib/`.

### §4.4 Authoring accept

`Session.accept/4` (`session.ex:145-207`) under the chain lock and a
transaction: upsert the YANG module (refuses different content under the
same name), upsert catalog specs, find or create the transducer, create a
draft with dry run, scenarios, drawings, bind, store the manifest
(`Artifacts.bundle` again, including `Catalog.revision/1` -> `git
rev-parse`), journal `version.accepted`, write artifact files if a
directory is given. `upsert_module/1` asserts
`{:ok, %{name: name}} = ExYang.parse(source)` (`session.ex:308`): a parse
failure is a `MatchError` that crashes the LiveView.

## 5. Monitoring and polling

| Watcher | Mechanism | Trigger | Reaction |
| --- | --- | --- | --- |
| Workers | PubSub `"jobs"` `:enqueued` | enqueue | drain queue |
| Gate wait | PubSub `jobs:<id>:gate` `:gate_changed` + 1 s poll | corroborate / approve | re-read counts; open or keep waiting |
| `RunsLive.Index` | PubSub `"runs"` | any job change on any transducer | reload 200 jobs, plus per running job a full `Journal.for_job` scan and `Gate.counts` |
| `RunsLive.Show` | PubSub `jobs:<name>` | job change | reload if the same job |
| `TransducerLive.Show` | PubSub `jobs:<name>` | job change | `Jobs.recent` + `Mttc.report` (one journal query per confirmed job) |
| `DeploymentsLive` | 5 s timer | timer / button | `GET /channel/journal?after=cursor` |
| `Journal.Rejections` | ETS, 60 s window | listener rejection | journal first per `{transducer, reason}` per window; count the rest |

Observations:

- `RunsLive.Index` and `TransducerLive.Show` do O(jobs) work on every
  broadcast; under load each job state change fans out to every open page.
- `DeploymentsLive` starts each mount at cursor 0 and pulls 500 entries
  per 5 s, so a large journal takes many minutes to catch up, and the
  `runs` map in the socket grows without bound. A malformed
  `x-actuator-cursor` header crashes the LiveView
  (`client.ex:186-191`, `String.to_integer/1`).
- `Rejections.record/3` is check-then-insert on a public table: two
  concurrent rejections can both journal. The suppressed count is only
  reported by the next journaled rejection of the same kind; if none
  comes, it is never journaled. The window is set before
  `Journal.record!` runs, so a journal failure suppresses the next minute
  of that kind without an entry.

## 6. Data parsing

| Input | Parser | Where | Notes |
| --- | --- | --- | --- |
| Detection body | `Plug.Parsers` JSON/urlencoded/multipart | `endpoint.ex:92-104` | path/query merged into token (§1.3) |
| Detection schema | `ExYang.parse` + hand-rolled type check | `data_model.ex:32-68` | re-parses YANG and CPN on every POST |
| CPN net | `ExCpn.parse` + `ExCpn.validate` | `transducer.ex:344-363`, `versions.ex:57-60` | parsed again per run, per validation, per bundle |
| OpenAPI | `Jason`, then `YamlElixir`; Swagger 2 converted | `api_spec.ex:65-84`, `swagger2.ex` | cached by SHA-256 in `:persistent_term`, 8 entries |
| Tcl manifests, bindings, slots, capabilities, scenario results, dry run | `ExCpn.Tcl.commands/words` | `artifacts.ex:389-424`, `binding.ex`, `principals.ex:46-51`, `versions.ex:140-160`, `dry_run.ex:308-318` | malformed slots decode to `%{}` silently (`binding.ex` `slots_map/1`) |
| Policy document (Markdown) | `Authoring.Document.parse` | `session.ex:56` | pure, re-run on every keystroke (150 ms debounce) |
| Gherkin | `Scenarios.Gherkin.parse` | `catalog.ex:211-216` | |
| SVG symbols | `:xmerl_scan` | `catalog.ex:135-147` | whitelist and re-serialise |
| Channel responses | Req JSON decode | `client.ex:207-234` | |
| Target API responses | Req auto-decode | `action.ex:530-547` | non-map bodies wrapped as `%{"value" => body}` for snapshots |
| Lineage | `Jason.decode` + `Export.verify` | `channel_controller.ex:148-158` | |

`DataModel` gaps:

- `{:ok, module} = ExYang.parse(source)` (`data_model.ex:33`): a stored
  module that no longer parses is a 500 on every detection.
- `bound/3` uses `String.to_integer` (`data_model.ex:223`): a decimal or
  malformed range in the YANG raises.
- Patterns that fail `Regex.compile` are skipped, i.e. fail open
  (`data_model.ex:182-191`). YANG patterns are XSD regex; PCRE semantics
  differ.
- Unions, `bits`, `decimal64` and unknown types are admitted as-is
  (`data_model.ex:178`).
- A model with no `trigger` container admits only `{}`.

## 7. Storage

### §7.1 Schema (SQLite, from migrations)

| Table | Key columns | Constraints |
| --- | --- | --- |
| `transducers` | name, source, entry_place, enabled, time_budget_ms, dedupe_window_s, corroboration_n, current_version_id | unique name; `current_version_id` plain integer, no FK |
| `transducer_versions` | transducer_id, number, status, source, entry_place, time_budget_ms, label, author, approved_by/at, deployed_at, retired_at, manifest, dry_run, scenarios, scenario_results, net_svg, context_svg, detection_id_field, statement, corroboration_n | unique (transducer_id, number); FK delete_all; **label not unique** |
| `bindings` | version_id, transducer_id, transition, api_spec_id, operation_id, slots, effect, snapshot_operation_id, timeout_ms | unique (version_id, transition); api_spec FK delete_all |
| `api_specs` | name, source, base_url, secret_name | unique name |
| `yang_modules` | name, prefix, source | unique name |
| `jobs` | transducer_id, version_id, transducer, status, token, code, result, started/finished_at, confirmed_at, caller, detection_id, relax_approved_by/at, restored_by, pending_transition | idx (status,id), (transducer_id,id), (version_id,status), (transducer_id,detection_id); transducer FK delete_all; version FK nilify |
| `snapshots` | job_id, transition, api_spec_id, operation_id, slots, timeout_ms, token, before, restored_at, restore_error, refused | job FK delete_all; api_spec FK nilify |
| `journal` | job_id, transducer, topic, event, prev, address, recorded_at | unique address, unique prev; job FK nilify |
| `secrets` | name, locked (term_to_binary of `Comn.Secrets.LockedBlob`) | unique name |
| `principals` | name, capabilities (Tcl word list) | unique name; seeded `system` |
| `callers` | transducer_id, name, token_hash, revoked_at | unique (transducer_id,name), unique token_hash |
| `corroborations` | job_id, transition, kind, name | unique (job_id, transition, kind, name) |

Migration notes:

- `20261203023503` backfills every existing transducer as version 1,
  deployed by `system`, label `p-<random hex>`.
- `20261203053049` renames status `succeeded` to `contained`.
- `20261203055926` strips `approve_relax restore` from `system`. Its
  `down` restores them.
- `bindings.transducer_id` is still present and FK `delete_all` but new
  bindings are version-scoped; it appears vestigial.

### §7.2 Journal mechanics

- `record!/1` builds a `Comn.Events.EventStruct` (`:domain`, topic, data,
  `:actuator`), sets `timestamp` and `correlation_id` (job id), and stores
  the string-keyed map (`journal.ex:40-52`, `266-278`).
- `address = sha256(Comn.Merkel.to_content({prev, Map.take(event,
  @event_keys)}))` (`journal.ex:259-262`). `job_id`, `transducer`,
  `topic` column and `recorded_at` are outside the hash; `topic` and
  `timestamp` are inside the event.
- Append: `head()` (`ORDER BY id DESC LIMIT 1`), compute, insert; on
  constraint error retry up to 5 times; SQLite/connection errors become
  `WriteError` (`journal.ex:89-132`).
- One global chain for all transducers. `verify/1` counts interleaved
  entries of other runs as gaps; `verify_all/0` treats any gap as an
  error. `verify_all/0` and `status_as_of/2` are called only from tests.
- Export to CloudEvents puts `address` and `prev` as extension attributes
  (`journal/export.ex:315-335`); `mix actuator.verify FILE` re-checks a
  batch offline.

Integrity caveats:

- `job_id` is rewritten to NULL when a job is deleted (FK nilify). Chain
  still verifies (column is outside the hash), but per-job retrieval
  breaks.
- The chain proves order and content, not authenticity: anyone with DB
  write access can recompute a consistent chain from any point. No
  signature or external anchor exists.
- Lineage entries carried from the authoring side keep their own
  addresses and are verified only as a self-consistent batch.

## 8. Scheduled tasks

| Timer | Where | Interval | Recovery |
| --- | --- | --- | --- |
| Gate re-check | `gate.ex:125-129` | min(remaining, 1 s) | dies with the run; recovery reverses paused runs at boot |
| Deployments pull | `deployments_live.ex:21,91` | 5 s | per LiveView; restarts at cursor 0 on mount |
| Rejection window | `rejections.ex` | 60 s, lazy (compared on next call) | lost on GenServer restart |
| `telemetry_poller` | `ActuatorWeb.Telemetry` | 10 s | no periodic measurements configured |
| Run deadline | `jobs.ex:489`, `507` | per run | not persisted; a recovered run is never resumed |

There is no cron-like scheduler, no periodic sweep for stuck `running`
jobs, no periodic `verify_all/0`, and no retention or pruning of `jobs`,
`snapshots` or `journal`.

## 9. Persistence and recovery

### §9.1 In memory only

| State | Location | Lost on crash |
| --- | --- | --- |
| CPN marking mid-run | `ExCpn.Instance` | yes; never resumed |
| Run deadline | closure in action context | yes |
| Gate wait | action task | yes |
| Rejection suppression counts | ETS `Actuator.Journal.Rejections` | yes; counts never journaled |
| Recovery-done flag | `:persistent_term` | intentionally reset per pool |
| Decoded OpenAPI docs | `:persistent_term`, 8 entries | cache only |
| Deployments cursor and remote runs | LiveView assigns | yes |
| Authoring document | LiveView assigns | yes; no draft persistence before accept |

### §9.2 Durable

Everything in §7.1, plus the channel file (`url credential`, mode 0600)
and optional artifact directories.

### §9.3 Recovery (NFR-03)

`Jobs.recover/0` (`jobs.ex:445-463`): every job in `running` or
`pending_approval`, oldest first: journal `run.recovered` (ignored if the
journal is down), `settle(job, 500, "interrupted by restart")`,
`finish/4`. It never resumes forward. PRD NFR-03 says "resumed from the
journal or reversed"; only reversal is implemented.

Gaps:

- Runs only once per pool incarnation and only from Worker 1 (§2.2).
- Races concurrent claims at boot (§0 item 2).
- A crash between the remote change landing and the snapshot being
  recorded cannot happen (snapshot is first), but a crash between the
  journal `run.terminal` and `Repo.update!` leaves two terminal entries
  after recovery.
- `queued` jobs are simply picked up again; their bound version stays as
  accepted.
- Reversal on recovery uses current spec content, current secrets, and
  current `base_url`, which may have changed since the run.

## 10. Third-party integrations

### §10.1 Enforcement targets (the bound APIs)

- Outbound via Req with `retry: false`, `receive_timeout: timeout_ms`,
  `url: spec.base_url <> path` (`action.ex:530-547`). Test config injects
  a `Req.Test` plug (`config/test.exs:348`).
- `base_url` defaults to the spec's first `servers[].url` when blank
  (`api_spec.ex:174-180`); a spec arriving in a channel bundle under a new
  name therefore chooses its own target host.
- Authentication: if `secret_name` is set, `Secrets.fetch/1` unlocks the
  value per call and sends it verbatim as the `authorization` header
  (`action.ex:560-568`). Any secret name matching
  `^[a-z0-9][a-z0-9-]*$` may be named, including `channel`, the channel
  credential itself (`channel.ex:17`). A bundle's `secret SPEC NAME`
  manifest line sets that on the spec (`artifacts.ex:180-189`,
  `api_specs.ex:50-53`), so the holder of the channel credential plus an
  `approve` principal name can direct any stored secret to any host.
- Response bodies are journaled whole (`action.request`,
  `action.response`, `action.snapshot`). Secrets in response bodies land
  in the journal permanently.

### §10.2 The channel (authoring <-> runtime)

```text
Runtime boot: Announce writes "<public_url> <credential>\n" to channel file (0600)
Authoring:    Client.config/0 -> explicit url + credential_secret, else read file
              https required unless insecure: true (dev/test)
Deploy:       POST /channel/deploy {bundle, approved_by}  (Bearer credential)
              on 2xx: local version -> deployed, journal version.deployed with "remote"
Journal pull: GET /channel/journal?after=N&limit<=5000, cursor in x-actuator-cursor
Versions:     GET /channel/versions
```

- One symmetric credential per pair, generated on first use
  (`channel.ex:25-35`), stored locked in `secrets`, and written in
  plaintext to the channel file. Two concurrent first uses can both
  generate; the loser hits `:ok = Secrets.put(...)` and raises.
- The authoring side marks its version `deployed` only after a 2xx; a
  timeout after the runtime committed leaves the two sides disagreeing
  until a retry (import is idempotent by label).

### §10.3 Busybody

Dev-only `Busybody.Client` registers the OS-assigned port
(`application.ex:42-46`). Endpoint binds `port: 0` by default
(`config/runtime.exs:211-213`).

## 11. File management

| File | Written by | Read by | Deleted by | Access control |
| --- | --- | --- | --- | --- |
| Channel file | `Announce.init/1` | `Client.config/0` | `Announce.terminate/2` | mode 0600; survives a hard kill with a still-valid credential |
| Admin uploads (spec, YANG, net) | LiveView upload temp files | `consume_uploaded_entry` -> `File.read!` | LiveView | none (`/admin` is open) |
| Spec download | `GET /admin/api_specs/:id/source` | browser | n/a | none; runtime role only |
| Artifact directory | `Artifacts.write/3` from `Session.accept/4` | humans, `Artifacts.load/1` | never | client-chosen path (`authoring_live.ex:84-85`): any directory the BEAM user can write |
| Catalog | git checkout on disk | `Catalog.load/1` | n/a | config path |
| `mix actuator.verify FILE` | n/a | task | n/a | local CLI |

Access control observations:

- The router states there is no authentication on `/admin`
  (`router.ex:16-18`). The `artifacts_dir` text field lets any visitor of
  `/admin/authoring` write the bundle under any writable path.
- "Acting as" on `DeploymentsLive` and `RunsLive.Show` is a free select
  of principal names (`deployments_live.ex:35-40`,
  `runs_live/show.ex:41-46`). Capability checks therefore gate nothing
  against a visitor; the own-version rule in `Versions.approve/2` is
  bypassed by picking a different name. `AuthoringLive` accepts any
  author string (`authoring_live.ex:83`).
- Admin delete of a transducer, spec or YANG module is a hard delete with
  cascades (§0 item 7). Spec delete is guarded only by a typed-name
  confirmation; the ISSUES.md requirement to restrict delete while bound
  is unmet.

## 12. Observability

- **Journal**: the system of record; per-job CloudEvents at
  `GET /t/:name/jobs/:id/journal`, with lineage at
  `/t/:name/detections/:id/journal`; whole-chain pull over the channel.
- **Status endpoints**: `GET /t/:name/jobs/:id` (`Job.view/1`, which also
  runs a corroborations query), `GET /t/:name/mttc`,
  `GET /t/openapi.json`, `GET /labels/:label` (both roles, no auth),
  `GET /channel/versions`. The `/t` GET routes require no caller
  credential: anyone who can reach the port can read any job's token and
  result by enumerating ids.
- **Telemetry**: `Actuator.Transducers.Telemetry` emits
  `transducer.fired/failed/reversed/confirmed`, `listener.*`,
  `job.finished/restored/approval_pending`, `version.deployed`; the
  journal emits `journal.recorded` with the full event as metadata.
  `ActuatorWeb.Telemetry.metrics/0` does not include `job.finished`,
  `job.restored`, `job.approval_pending` or `listener.duplicate`, so they
  reach no reporter. No reporter other than LiveDashboard (dev only) is
  configured.
- **Logging**: no `Logger` calls in `lib/`. Default request logging and
  crash reports only. Worker crashes and stranded jobs produce no
  application log line.
- **Real-time UI**: PubSub topics `jobs:<name>`, `runs`,
  `jobs:<id>:gate`, consumed by the LiveViews in §5.

## 13. Dead or vestigial code

| Item | Evidence |
| --- | --- |
| `Actuator.Mailer`, Swoosh config, `/dev/mailbox` | no caller; ISSUES.md says remove |
| `Journal.window/2` | no caller in `lib/` or `test/` |
| `Journal.verify_all/0`, `Journal.status_as_of/2` | tests only |
| `Catalog.update/1` | tests only |
| `DocumentCache.clear/0`, `Rejections.expire_all/0` | tests only |
| `bindings.transducer_id` column | bindings are keyed by `version_id` since `20261203023503` |
| `transducers.corroboration_n`, `source`, `entry_place`, `time_budget_ms` | mirrors of the current version; the runtime reads the version |
| `ApiSpecs.update_api_spec/2` moduledoc "Running instances keep the old action until their transducer is synced" | no instances persist; the next job reads the new content |
| `Jobs.enqueue/3` | used by the admin "inject" button; bypasses validation, caller identity and queue capacity, and does not rescue `Journal.WriteError` (`transducer_live/show.ex:296-310`) |

## 14. Unclear or inconsistent transitions

- `Versions.records/4` numbers the scenario feature as
  `length(versions) + 1` (`session.ex:212`) while `create_draft/3` uses
  `max(number) + 1` (`versions.ex:22-25`); they diverge after a deletion.
- `Version.status` `deployed` on the authoring side means "sent to a
  remote instance", on the runtime side "current here"
  (`client.ex:242-270` vs `versions.ex:180-222`).
- The legacy admin path (`Transducers.create_transducer/1`) creates,
  approves and deploys as `system`, skipping dry run and scenario gates
  (`versions.ex:124`). The runtime admin can also bind and unbind on the
  deployed version directly. Both bypass PR-14.
- `Job.relax_approved_by` is a single column while gate signals are per
  transition; with two relax transitions in one run the row shows only
  the last approval.
- `pending_approval` jobs block version retirement and are counted as
  busy, but are not counted against `queue_capacity`.
