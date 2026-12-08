# Actuator: Architecture Analysis

Forensic review of the Actuator application at commit `fc24a05` (local `main`, 116 commits, 2026-11-12 to 2026-12-02), plus an uncommitted `mix.lock` change (ecto 3.14.3 to 3.15.0, ecto_sql 3.14.0 to 3.15.0, ecto_sqlite3 0.26.0 to 0.27.0).

Scope: `lib/`, `test/`, `config/`, `priv/`, `docs/`, `demo/`, `catalog/`, `rel/`, `assets/`, `README.md`, `mix.exs`. Vendored dependencies under `deps/` are covered only where Actuator depends on their behaviour. Every source file in scope was read. `mix compile` is clean. `mix xref graph --format cycles` reports two cycles (section 2.4).

Line references are `path:line` against the working tree as read on 2026-12-03.

---

## 0. Summary of material findings

Ordered by consequence. Each is expanded later in the document.

1. **No authentication on any admin surface, and principals are a dropdown.** `/admin/*` has no login (`lib/actuator_web/router.ex:16-17`). The capability checks behind approve, approve-relax and restore take the principal name from a `<select>` the browser submits (`lib/actuator_web/live/runs_live/show.ex:43`, `:129-131`; `lib/actuator_web/live/deployments_live.ex:40`). Separation of duties (PRD PR-14, §7) is therefore advisory. PRD §7 states this ends with Release 1. It has not ended.
2. **The runtime admin UI bypasses the version and approval model.** The "legacy" create and edit paths author, approve and deploy as `system` in one call (`lib/actuator/transducers.ex:43-54`, `:63-77`). `system` is exempt from the dry-run, scenario and own-version gates (`lib/actuator/versions.ex:87`, `:124`). The transducer page binds and unbinds operations directly on the *deployed* version (`lib/actuator_web/live/transducer_live/show.ex:262-294`, `lib/actuator/transducers.ex:163-164`). A deployed version is therefore mutable, and the change applies to the next job.
3. **Arbitrary file write from the authoring page.** The "Artifacts directory" field is free text and is joined with the transducer name, then written to (`lib/actuator_web/live/authoring_live.ex:84-85`, `lib/actuator/authoring/session.ex:293-305`, `lib/actuator/artifacts.ex:132-149`). Combined with finding 1, any client that can reach the authoring port can write files anywhere the BEAM user can write.
4. **Run data is readable without a credential.** `GET /t/:name/jobs/:id`, `/journal`, `/detections/:id/journal`, `/mttc` and `/t/openapi.json` sit outside the caller-auth pipeline (`lib/actuator_web/router.ex:88-96`). They return the detection token, downstream response bodies, caller names and before-states. Job ids are sequential integers.
5. **Restore lock is probably keyed wrong.** `:global.trans({{Actuator.Jobs, :restore}, id}, ...)` (`lib/actuator/jobs.ex:262`) makes the *job id* the lock-requester id and `{Jobs, :restore}` the resource. Under `:global` semantics, two processes presenting the same requester id share the lock. The probable effect is that restores of *different* jobs serialize and two concurrent restores of the *same* job do not. Needs a test to confirm.
6. **Recovery can race a live worker.** Worker 1 runs `Jobs.recover/0` in `handle_continue` while workers 2..N start claiming immediately (`lib/actuator/jobs/worker.ex:30-37`, `lib/actuator/jobs/pool.ex:16-23`). A job claimed by worker 2 before worker 1's query is "recovered": reversed and closed `failed` while worker 2 still drives it.
7. **A worker crash strands a job in `running` until the next node boot.** Recovery runs once per pool incarnation (`:persistent_term` flag, `lib/actuator/jobs/worker.ex:31-34`). A single worker restart under `:one_for_one` does not recover. `Jobs.finish/4` uses `Repo.update!` (`lib/actuator/jobs.ex:644-647`), so a SQLite busy error after the run raises and kills the worker.
8. **Unslotted bindings put token values into the URL path without encoding.** `Action.fill_path/2` (`lib/actuator/transducers/action.ex:351-356`) uses `String.replace` with the raw value; the template path (`lib/actuator/authoring/template.ex:136-150`) encodes. Legacy-path bindings are unslotted, and legacy-path versions have no data model to validate against.
9. **Trigger fields named `name` or `type` are not usable.** The listener builds the token from merged Phoenix params and deletes `"name"` (`lib/actuator_web/controllers/transducer_controller.ex:46`), so a body field `name` is replaced by the path parameter and then dropped. A body with `"type": "confirmation"` or `"corroboration"` is routed as a control message (`:20`, `:27`). Query-string keys also enter the token.
10. **One journal lock serializes every write path.** Intake, every action request and response, deploy, accept, confirm and corroborate all take the node-wide `:global` lock in `Journal.serialized/1` (`lib/actuator/journal.ex:60-86`). Channel deploy holds it across bundle decode and import, including decoding OpenAPI documents of tens of megabytes (`lib/actuator_web/controllers/channel_controller.ex:26`).
11. **A pending relax holds a queue worker.** `Gate.await/3` blocks inside the instance's action task until the run's deadline (`lib/actuator/jobs/gate.ex:83-132`), and the worker is blocked in `await_quiescent` for the same period (`lib/actuator/jobs.ex:507`). With the default four workers, four paused relaxes stop the queue.
12. **Shared secret namespace.** The channel credential is stored as secret `channel` (`lib/actuator/channel.ex:17`). The API spec form stores any `secret_value` under any `secret_name` (`lib/actuator/api_specs.ex:82-95`). Anyone on the admin UI can replace the channel credential.

---

## 1. System overview

### 1.1 What it is

Actuator is a Phoenix 1.8 / LiveView 1.2 application on SQLite. It accepts HTTP POSTs ("detections") from security tooling, queues them, and runs each one through a Coloured Petri Net (CPN) whose transitions are bound to operations in stored OpenAPI documents. Bound transitions issue HTTP requests to third-party APIs ("enforcement points"). Before a configuration change it reads the target ("snapshot"), checks the target carries a policy label, and records the before-state. If the run does not complete, it writes the before-states back ("reversal"). Every step is appended to a SHA-256 hash-chained journal in SQLite and can be exported as CloudEvents.

The same codebase also contains an authoring environment. An author writes a Markdown policy document; the session parses it, derives a YANG data model, a CPN net, request templates, a simulated run, a dry run and Gherkin scenario results on every keystroke, and on acceptance writes a draft version. Versions are approved by a named principal and deployed, either locally or over an HTTPS "channel" to a separate runtime node.

The product framing is in `docs/mrd.md` and `docs/prd.md` (Draft 0.2, 2026-12-02): automated network containment with undo and evidence. All seven PRD release slices (S1 to S7, `docs/prd.md` §9) have code. Implementation plans for each slice are in `docs/superpowers/plans/`.

### 1.2 Deployables

One OTP application, two releases (`mix.exs:22-27`):

| Release | Role (`Actuator.role/0`) | Serves |
|---|---|---|
| `actuator` | `:runtime` | `/t/*` listener, `/channel/*`, runtime admin pages, job pool, channel announcement |
| `authoring` | `:authoring` | `/admin/authoring`, `/admin/deployments` |
| dev / test | `:both` | everything |

Both releases ship all modules. Role gating is a runtime check on routes (`lib/actuator_web/plugs/role.ex`) and on two supervision children (`lib/actuator/application.ex:20-21`). The authoring node therefore contains the job execution code and the runtime contains the authoring code.

### 1.3 Size

| Area | Files | Lines |
|---|---|---|
| `lib/actuator` (domain) | 49 | approx. 7,200 |
| `lib/actuator_web` (web) | 27 | approx. 3,700 |
| `lib/mix/tasks` | 1 | 50 |
| `test/` | 63 `.exs` + support | approx. 6,500; 354 `test` blocks; 30 files `async: true` |
| `priv/repo/migrations` | 26 | approx. 600 |

---

## 2. Component inventory

### 2.1 Domain contexts (`lib/actuator`)

| Module | File | Responsibility | Depends on |
|---|---|---|---|
| `Actuator` | `actuator.ex` | `role/0` from app env | config |
| `Actuator.Application` | `application.ex` | supervision tree | see 10.1 |
| `Actuator.Repo` | `repo.ex` | Ecto repo, `Ecto.Adapters.SQLite3` | ecto_sqlite3 |
| `Actuator.Mailer` | `mailer.ex` | Swoosh scaffold. Unused (`ISSUES.md` says remove) | swoosh |
| `Actuator.Transducers` | `transducers.ex` | transducer CRUD, legacy create/edit (auto-deploy as `system`), bind/unbind, build `ExCpn.Instance` action map | Versions, Action, Binding |
| `Transducers.Transducer` | `transducers/transducer.ex` | schema; net parse + `ExCpn.validate` + YANG resolution; entry-place inference | ExCpn, YangModules |
| `Transducers.Binding` | `transducers/binding.ex` | schema: transition to operation, effect, snapshot op, timeout, slots (Tcl word list) | ExCpn.Tcl, ApiSpec |
| `Transducers.Action` | `transducers/action.ex` | the enforcement edge: snapshot, scope check, relax gate, request shaping, Req call, journaling of request/response, secret resolution | Req, Template, Snapshot, Gate, Scope, Secrets, Journal |
| `Transducers.Scope` | `transducers/scope.ex` | recursive search for the policy label in a before-state | none |
| `Transducers.ListenerSpec` | `transducers/listener_spec.ex` | generates the listener's OpenAPI 3.0.3 document | Job, Versions |
| `Transducers.Layout` | `transducers/layout.ex` | longest-path rank layout for net drawing | ExCpn.Net |
| `Transducers.Telemetry` | `transducers/telemetry.ex` | `:telemetry.execute` wrappers | telemetry |
| `Actuator.Versions` | `versions.ex` | version lifecycle `draft -> approved -> deployed -> retiring -> retired`; approval gates; deploy; retire; import from artifacts | Journal, Principals, DryRun, Artifacts |
| `Versions.Version` | `versions/version.ex` | schema (net, budget, label, records, drawings, `corroboration_n`) | Transducer validators |
| `Actuator.Jobs` | `jobs.ex` | queue: enqueue with dedupe, claim, run, settle, reversal, restore, confirm, corroborate, approve-relax, recovery | ExCpn.Instance, Journal, Gate, Reversal, Snapshot, Versions |
| `Jobs.Job` | `jobs/job.ex` | schema, statuses, public view | none |
| `Jobs.Worker` | `jobs/worker.ex` | GenServer, drains queue on PubSub wake | Jobs |
| `Jobs.Pool` | `jobs/pool.ex` | Supervisor of N workers | Worker |
| `Jobs.Gate` | `jobs/gate.ex` | relax gate wait loop, counts | Corroboration, PubSub, Journal |
| `Jobs.Corroboration` | `jobs/corroboration.ex` | schema: corroboration/approval signal per job per transition | none |
| `Jobs.Snapshot` | `jobs/snapshot.ex` | schema + helpers for before-states | Repo |
| `Jobs.Reversal` | `jobs/reversal.ex` | set-back from snapshots, newest first | Template, Action |
| `Jobs.Dedupe` | `jobs/dedupe.ex` | detection-id idempotency window | Repo |
| `Jobs.Mttc` | `jobs/mttc.ex` | mean/p50/p95 time to containment from journal timestamps | Repo |
| `Actuator.Journal` | `journal.ex` | append-only hash chain; global append lock; verify | Comn.Events.EventStruct, Comn.Merkel |
| `Journal.Entry` | `journal/entry.ex` | schema | none |
| `Journal.Export` | `journal/export.ex` | CloudEvents 1.0 export, lineage, verify from file | Journal |
| `Journal.Rejections` | `journal/rejections.ex` | GenServer owning a public ETS table; rate-limits `run.rejected` entries to one per kind per transducer per 60 s | Journal |
| `Actuator.ApiSpecs` | `api_specs.ex` | spec CRUD; `upsert_content/3` supersedes bound specs by renaming | ApiSpec, Secrets |
| `ApiSpecs.ApiSpec` | `api_specs/api_spec.ex` | schema; JSON then YAML decode; operation list | DocumentCache, Swagger2, YamlElixir |
| `ApiSpecs.DocumentCache` | `api_specs/document_cache.ex` | decoded documents in `:persistent_term`, keyed by SHA-256 of source, max 8 | persistent_term |
| `ApiSpecs.Swagger2` | `api_specs/swagger2.ex` | Swagger 2.0 to OpenAPI 3 conversion of the decoded form | none |
| `Actuator.YangModules` | `yang_modules.ex` | YANG module CRUD; place-type resolution | ExYang |
| `YangModules.YangModule` | `yang_modules/yang_module.ex` | schema, name/prefix from parsed source | ExYang |
| `Actuator.DataModel` | `data_model.ex` | validates a detection body against the version's `trigger` container | ExYang |
| `Actuator.Callers` | `callers.ex` | per-transducer bearer credentials, SHA-256 stored | Repo |
| `Actuator.Principals` | `principals.ex` | named principals with capability word list | ExCpn.Tcl |
| `Actuator.Secrets` | `secrets.ex` | values locked with `Comn.Secrets.Local` under an Ed25519 key derived from a configured seed | Comn.Secrets |
| `Actuator.Channel` | `channel.ex` | channel config and credential (secret `channel`) | Secrets |
| `Channel.Announce` | `channel/announce.ex` | GenServer writing `url credential` to the channel file, removing it on terminate | Endpoint |
| `Channel.Client` | `channel/client.ex` | authoring-side HTTPS client: deploy, journal pull, versions | Req, Artifacts |
| `Actuator.Artifacts` | `artifacts.ex` | version to file bundle (Tcl manifest, bindings, specs, YANG, scenarios, dry run, SVGs, lineage) and back | Versions, Journal, Drawings |
| `Actuator.Drawings` | `drawings.ex` | net SVG via the HEEx component; context-map SVG | NetDiagram |
| `Actuator.Authoring` | `authoring.ex` | namespace doc only | none |
| `Authoring.Catalog` | `authoring/catalog.ex` | loads `catalog/` (specs, terms, actions, scenarios, drawings); sanitises SVG symbols with xmerl; `git` revision | ApiSpec, ExYang, Gherkin, xmerl |
| `Authoring.Document` | `authoring/document.ex` | line-based Markdown fence parser for policy documents | none |
| `Authoring.Derive` | `authoring/derive.ex` | document + catalog to templates, YANG, net, statement, sample, diagnostics | Template, ExCpn, ExYang |
| `Authoring.Template` | `authoring/template.ex` | OpenAPI operation to slot template; fill | none |
| `Authoring.Simulate` | `authoring/simulate.ex` | pure simulated run over `ExCpn.Marking`; failure injection; gate open/closed | ExCpn.Marking, Reversal |
| `Authoring.DryRun` | `authoring/dry_run.ex` | nominal run + one failure preview per change action; Tcl encode/decode | Simulate |
| `Authoring.Session` | `authoring/session.ex` | evaluate (pure) and accept (writes) | all of the above |
| `Scenarios.Gherkin` | `scenarios/gherkin.ex` | own Gherkin subset parser/encoder | none |
| `Scenarios.Runner` | `scenarios/runner.ex` | fixed step vocabulary evaluated against the simulator | Simulate |
| `Mix.Tasks.Actuator.Verify` | `lib/mix/tasks/actuator.verify.ex` | offline verification of an exported batch | Journal.Export |

### 2.2 Web layer (`lib/actuator_web`)

| Module | Role |
|---|---|
| `ActuatorWeb.Endpoint` | Bandit; static, body limit, parsers, session, router |
| `ActuatorWeb.Router` | four scopes, role gates (section 3.3) |
| `Plugs.Role` | 404 for routes outside this node's role; LiveView `on_mount` equivalent |
| `Plugs.CallerAuth` | bearer token to `Callers.authenticate/2` for `POST /t/:name` |
| `Plugs.ChannelAuth` | constant-time compare with channel credential |
| `Plugs.BodyLimit` | 413 on declared or encoded size over `:listener_body_limit` |
| `TransducerController` | listener: detection, confirmation, corroboration, job, journal, mttc |
| `ChannelController` | deploy, journal pull, versions |
| `LabelController` | policy label decoder |
| `ListenerSpecController` | `/t/openapi.json` |
| `ApiSpecController` | spec source download |
| `PageController` | `/` redirect to `/admin/transducers` |
| `ErrorHTML`, `ErrorJSON` | scaffold |
| LiveViews | `AuthoringLive`, `DeploymentsLive`, `TransducerLive.{Index,Show,Form}`, `RunsLive.{Index,Show}`, `ApiSpecLive.{Index,Show,Form}`, `YangModuleLive.{Index,Show,Form}`, `ListenerDocLive` |
| `CoreComponents` | button, input, file_drop, code_block (with colocated `.Copy` hook), header, state_tag, table, delete_modal |
| `Layouts` | app shell built from `GosUi.Components` |
| `NetDiagram` | SVG net component |
| `ActuatorWeb.Telemetry` | poller + LiveDashboard metric definitions |

### 2.3 Author's own libraries used

| Library | Pin (`mix.lock`) | Used for |
|---|---|---|
| `ex_cpn` | git `0cbef88b9a71`, no tag | `cpn-spec 1.0` parse/validate, `ExCpn.Instance` (gen_statem runtime), `ExCpn.Marking` (simulation), `ExCpn.Tcl` (word/command parsing used for every Tcl record) |
| `ex_yang` | tag `v0.3.0` | YANG parse/encode for modules, data-model validation, catalog terms |
| `comn` | git `c702fd1a3a83`, no tag | `Comn.Events.EventStruct` (journal record), `Comn.Merkel.to_content/1` (canonical bytes for addressing), `Comn.Secrets.Local` / `Key` / `LockedBlob`. Its application also starts two `Registry` processes and pulls `gnat` (NATS client) as a transitive dependency; Actuator uses neither |
| `gos_ui` | git `52eb76fd6d23`, no tag | design-system CSS, fonts, sprite, HEEx components, JS hooks |
| `busybody_client` | git `7452099c2a3d`, dev only | registers the OS-assigned port with a local directory on `localhost:5150` |
| `vet_cli` | path `~/github/vet/apps/vet_cli`, dev only | not referenced in `lib/`; a clone without that path cannot `mix deps.get` in dev (`ISSUES.md` notes this) |

Three of five git dependencies are pinned only by lock-file commit, not by tag.

### 2.4 Compile-time structure

`mix xref graph --format cycles` reports:

- A 23-file cycle across the web layer (router, endpoint, controllers, LiveViews, layouts). This is the usual verified-routes cycle in Phoenix apps.
- A 20-file cycle in the domain that crosses the authoring/runtime boundary: `Jobs.Reversal` uses `Authoring.Template` (`lib/actuator/jobs/reversal.ex:11`), `Authoring.Simulate` uses `Jobs.Reversal.before_bindings/4` (`lib/actuator/authoring/simulate.ex:222`), `Versions.approve/2` uses `Authoring.DryRun.decode/1` (`lib/actuator/versions.ex:128`), `Transducers.Action` uses `Authoring.Template`. PRD §4 draws these as separate bounded contexts; the code does not separate them.

---

## 3. Backend architecture

### 3.1 Supervision tree

`lib/actuator/application.ex:12-24`, strategy `:one_for_one`:

```text
Actuator.Supervisor (one_for_one)
  ActuatorWeb.Telemetry            Supervisor: telemetry_poller (10 s, no measurements configured)
  Actuator.Repo                    SQLite, pool_size 5
  DNSCluster                       :ignore unless DNS_CLUSTER_QUERY (prod only)
  Phoenix.PubSub (Actuator.PubSub) PG2 adapter, local
  Actuator.Journal.Rejections      GenServer owning ETS :Actuator.Journal.Rejections
  Actuator.Jobs.Pool               [runtime|both] Supervisor of N Actuator.Jobs.Worker
  ActuatorWeb.Endpoint             Bandit
  Actuator.Channel.Announce        [runtime|both, unless announce: false] writes channel file
  Busybody.Client                  [only if the module is loaded: dev]
```

Started by dependencies' own applications: `Comn.Supervisor` (two `Registry`), Finch pools for Req, Bandit/ThousandIsland acceptors.

### 3.2 Endpoint plug chain

`lib/actuator_web/endpoint.ex`, in order:

1. `socket "/live"` (LiveView, websocket and longpoll; session from cookie) (`:30-32`)
2. `Plug.Static` at `/gos-ui` from `gos_ui` (`:40`)
3. `Plug.Static` at `/` for `assets fonts images favicon.ico robots.txt` (`:42-47`)
4. dev only: LiveReloader socket, `Phoenix.LiveReloader`, `Phoenix.CodeReloader`, `Phoenix.Ecto.CheckRepoStatus` (`:51-56`)
5. `Phoenix.LiveDashboard.RequestLogger` (`:58-60`), present in all environments
6. `Plug.RequestId`, `Plug.Telemetry` (`:62-63`)
7. `ActuatorWeb.Plugs.BodyLimit`: for `POST /t/<name>` only, refuses a declared `content-length` above `:listener_body_limit` (1,000,000) with 413 and a rate-limited `run.rejected` (`:68`)
8. `parse_body/2`: `Plug.Parsers` (urlencoded, multipart, json; `pass: */*`) with length `:listener_body_limit` for any path under `/t`, otherwise 128,000,000 bytes (`:69-93`)
9. `Plug.MethodOverride`, `Plug.Head`, `Plug.Session` (cookie `_actuator_key`, signed, not encrypted, `SameSite=Lax`) (`:95-97`)
10. `ActuatorWeb.Router`

### 3.3 Routes

`lib/actuator_web/router.ex`:

| Path | Pipeline | Role | Auth | Handler |
|---|---|---|---|---|
| `/admin/authoring` | browser | authoring | none | `AuthoringLive` |
| `/admin/deployments` | browser | authoring | none | `DeploymentsLive` |
| `/admin/transducers[/new, /:id, /:id/edit]` | browser | runtime | none | `TransducerLive.*` |
| `/admin/runs[/:id]` | browser | runtime | none | `RunsLive.*` |
| `/admin/api_specs[...]`, `GET /admin/api_specs/:id/source` | browser | runtime | none | `ApiSpecLive.*`, `ApiSpecController` |
| `/admin/yang_modules[...]` | browser | runtime | none | `YangModuleLive.*` |
| `/admin/listener` | browser | runtime | none | `ListenerDocLive` |
| `GET /t/openapi.json` | api | runtime | none | `ListenerSpecController` |
| `GET /t/:name/jobs/:id` | api | runtime | none | `TransducerController.job` |
| `GET /t/:name/jobs/:id/journal[?lineage=true]` | api | runtime | none | `.journal` |
| `GET /t/:name/detections/:id/journal` | api | runtime | none | `.detection_journal` |
| `GET /t/:name/mttc` | api | runtime | none | `.mttc` |
| `POST /t/:name` | api + CallerAuth + BodyLimit | runtime | caller bearer | `.actuate` |
| `GET /labels/:label` | accepts_json | both | none | `LabelController` |
| `POST /channel/deploy`, `GET /channel/journal`, `GET /channel/versions` | channel | runtime | channel bearer | `ChannelController` |
| `GET /` | browser | both | none | redirect to `/admin/transducers` (404 on an authoring node) |
| `/dev/dashboard`, `/dev/mailbox` | browser | both | none | dev only (`dev_routes`) |

The browser pipeline sets a CSP with `style-src 'unsafe-inline'` (`router.ex:29-32`). `protect_from_forgery` applies to browser routes.

Each role has its own `live_session` with an `on_mount` role check (`router.ex:49`, `:59`), so live navigation between roles is a full request through the `Role` plug.

### 3.4 Request flow: a detection

```text
POST /t/lamps  Authorization: Bearer T   {"id":"d-1","device":"lamp-1","state":"on"}
 |
 | Endpoint BodyLimit (declared length) -> Parsers (1 MB)
 | Router :api  -> accepts json -> Role(:runtime)
 | CallerAuth   -> Transducers.get_by_name; Callers.authenticate(sha256(T), t)   401 + run.rejected
 | BodyLimit    -> encoded size when undeclared                                  413 + run.rejected
 v
TransducerController.actuate/2                                   transducer_controller.ex:43-108
  Transducers.get_enabled(name)            enabled AND current_version_id      404
  body = Map.delete(params, "name")        path + query + body params merged
  DataModel.validate(version's first YANG import, body)                         422 + run.rejected
  Jobs.queue_full?()  count(status = queued) >= 1000                             503 + run.rejected
  Jobs.enqueue_detection/3                                       jobs.ex:58-127
    Journal.serialized( Repo.transaction(
      read current_version_id under the lock
      Dedupe.key(version, token) -> Dedupe.existing(window)  -> rollback {:duplicate, job}
      insert jobs row (queued, version_id, caller, detection_id)
      Journal.record! run.accepted, run.token ))
    PubSub "jobs:<name>", "runs"  {:job, name, job}
    PubSub "jobs" :enqueued                                     wakes all workers
  202 {status: queued, job, href}    or 200 duplicate (+ run.duplicate)
  Journal.WriteError anywhere -> 503 retry-after 5
```

### 3.5 Job execution

```text
Worker (GenServer)  handle_info(:enqueued) -> handle_continue(:work) -> Jobs.work/0 loop
  Jobs.claim/0          SELECT oldest queued; UPDATE ... WHERE id AND status=queued  (CAS)
  Jobs.run/1                                                    jobs.ex:466-500
    v   = Versions.get!(job.version_id)        the version the job was accepted on
    net = ExCpn.parse(v.source)
    actions = Transducers.actions(v, net, ctx)  one closure per binding (Action.build/3)
       ctx: job_id, transducer, label, deadline = now + budget - 500 ms
    execute/6
      ExCpn.Instance.start_link(net, actions, journal: fn -> send(worker, ...) end)
      put_token(entry_place, job.token)
      await_quiescent(budget_ms)       :exit timeout -> 504
      state == :failed -> failure reason from the mailbox -> HTTP-style code
      after: unlink + exit(:shutdown)
    settle/3   2xx -> contained
               403 gate -> rejected (after reversal)
               else -> Snapshot.for_job empty -> failed
                       else Reversal.reverse -> reversed | failed (+ left_in_effect)
                       journal run.reversal
    finish/4   journal run.terminal (WriteError -> failed 500)
               UPDATE job status, code, result, finished_at
               Versions.retire_if_quiescent(job.version_id)
               PubSub broadcast
```

`ExCpn.Instance` is a `gen_statem` that runs each bound action in a task under its own `Task.Supervisor`, one at a time (`deps/ex_cpn/lib/ex_cpn/instance.ex:111`, `:196-197`). Action closures therefore execute in a task process, not in the worker.

### 3.6 The enforcement edge: one action

`Transducers.Action.perform/6` (`lib/actuator/transducers/action.ex:129-157`):

1. **Snapshot** (tighten or relax only): fill the snapshot operation's template from slots and token, GET it, insert a `snapshots` row, journal `action.snapshot` (`:227-251`).
2. **Scope**: if the version has a label, `Scope.carries?/2` must find it anywhere in the before-state; otherwise mark the snapshot refused, journal `action.refused`, return `{:error, {:scope, label}}` (`:211-222`).
3. **Gate** (relax only): `Jobs.Gate.await/3`; on open, re-snapshot and re-check scope; the first snapshot is marked refused (`:183-207`).
4. **Shape**: with slot bindings, fill the operation template (`:260-266`); without, substitute `{param}` path segments from token keys and send the rest as query or JSON body (`:268-271`, `:351-359`).
5. **Send**: journal `action.request` (method, path, query, body; never headers), `Req.request` with `retry: false` and `receive_timeout: timeout_ms`, journal `action.response` or `action.failed` (`:292-349`).
6. A 4xx marks the snapshot refused (not set back later). A 5xx or transport failure leaves it eligible for reversal.
7. The `Authorization` header is the unlocked secret value, fetched per call (`:362-370`).

### 3.7 Reversal and restoration

`Jobs.Reversal.reverse/2` (`lib/actuator/jobs/reversal.ex:25-63`) walks non-refused, non-restored snapshots newest first. For each, it re-fires the *change* operation with path and query slots from the original token and body slots from the before-state under a `before.` prefix (`:116-126`). Operations with a request body but no required properties are refused as unreversible (`:101-108`). No retries.

`Jobs.restore/3` (`lib/actuator/jobs.ex:260-322`) does the same for a `contained` run on the decision of a principal holding `restore`, journaling `run.restore_requested` first and `run.restored` or `run.restore_failed` after.

### 3.8 Relax gate

`Jobs.Gate.await/3` (`lib/actuator/jobs/gate.ex:83-104`): subscribes the action task to `jobs:<id>:gate`, journals `run.pending_approval`, sets the job `pending_approval` with `pending_transition`, then loops: re-reads the job, opens when distinct corroborating callers `>= corroboration_n` and an approval exists for that transition; otherwise waits for `:gate_changed` or 1 s, until the deadline (`:106-132`). Corroborations arrive as `POST /t/:name {"type":"corroboration","job":N}` from any authenticated caller of that transducer (`lib/actuator_web/controllers/transducer_controller.ex:27-41`). Approval comes from the run page (`lib/actuator_web/live/runs_live/show.ex:49-65`).

### 3.9 Channel deploy (authoring to runtime)

```text
DeploymentsLive "deploy"  -> Channel.Client.deploy(version, approved_by)   client.ex:66-76
  Artifacts.bundle(v)          map of path -> contents (manifest.tcl, bindings.tcl, specs/*.json, ...)
  unchanged?                   manifest spec/terms hashes equal the approved manifest
  POST {url}/channel/deploy  {"bundle": {...}, "approved_by": name}   Bearer channel credential
                                                                     timeout 15 s, retry: false
Runtime ChannelController.deploy                                     channel_controller.ex:24-66
  Principals.can?(approved_by, "approve") on the runtime             409
  Journal.serialized( Repo.transaction(
    Artifacts.load(bundle)                       Tcl manifest + bindings parse
    verify lineage.json chain + describes this label/number
    Versions.import(loaded, approved_by: by)     upsert YANG modules, upsert specs (supersede if bound),
                                                 find-or-create transducer, draft, bindings, mark approved
    Versions.deploy(v)                           deployed; previous -> retiring/retired; journal
    journal version.lineage with carried entries ))
  201 {transducer, version, label, previous, unresolved_secrets, diagnostics}
Client marks its local version deployed, journals version.deployed with "remote"
```

The runtime does not re-run `Versions.approve/2` on import; dry-run, scenario and own-version gates are evaluated only on the authoring node (`lib/actuator/versions.ex:352-356`). The channel credential is the trust boundary.

### 3.10 Authoring accept

`AuthoringLive` evaluates `Session.evaluate/2` on every `phx-change` with 150 ms debounce (`lib/actuator_web/live/authoring_live.ex:68-70`, `:137`). `Session.accept/4` refuses if any diagnostic exists, the dry run did not pass, or there are no or failing scenarios (`lib/actuator/authoring/session.ex:140-177`). Otherwise, under the journal lock and one transaction: create the derived YANG module (refuse if a different module of the same name exists), upsert each fired catalog spec, find or create the transducer, create a draft version with records and drawings, bind every action, store the manifest, journal `version.accepted`, and write artifacts to `<artifacts_dir>/<name>` (`:179-208`).

### 3.11 Error contract

`Journal.WriteError` is the cross-cutting failure. Intake, confirmation, corroboration and channel deploy map it to 503 with `retry-after: 5` (`transducer_controller.ex:103-108`, `channel_controller.ex:60-66`). Inside a run it becomes `{:error, {:journal, msg}}` and fails the action (`action.ex:314-330`). `finish/4` closes the job `failed` if `run.terminal` cannot be written (`jobs.ex:628-658`).

---

## 4. Frontend architecture

### 4.1 Structure

Server-rendered Phoenix LiveView. No SPA, no client-side state store. `assets/js/app.js` creates a `LiveSocket` with colocated hooks plus `GosUiHooks` imported by relative path from `deps/gos_ui/priv/static/gos-ui/gos-ui.js` (`assets/js/app.js:27`). `topbar` is vendored. Tailwind v4 is used for layout utilities only; component styling is the gos-ui stylesheet linked after `app.css` (`lib/actuator_web/components/layouts/root.html.heex:8-9`). Theme defaults to `:tron` / `:dark`; no config sets it (`lib/actuator_web/components/layouts.ex:77-82`).

### 4.2 Component hierarchy

```text
root.html.heex (sprite, CSRF meta)
  Layouts.app  (skip link, GosUi app_shell, sidebar menu of 7 sections, flash toasts, disconnect toast)
    <page LiveView>
      CoreComponents: header, table (list or stream), input, file_drop, code_block(.Copy hook),
                      state_tag, delete_modal, button
      GosUi.Components: card, tabs, key_value, stat_tile, state_panel, breadcrumb, modal, tag, mark
      NetDiagram.net (SVG)
```

### 4.3 State and data flow per page

| Page | State held in socket | Server interaction |
|---|---|---|
| `AuthoringLive` | document source, catalog struct, full projection, accept form | re-evaluates the whole projection on every change; catalog loaded from disk on mount and "Reload" |
| `DeploymentsLive` | versions, channel config, journal cursor, remote runs map | `Process.send_after` every 5 s pulls the runtime journal over the channel (`deployments_live.ex:16`, `:90-93`); cursor and runs live only in the socket |
| `TransducerLive.Show` | transducer, version, 50 recent jobs, MTTC, callers, bindings, operation options | subscribes `jobs:<name>`; on every job message re-queries jobs and recomputes MTTC |
| `RunsLive.Index` | 200 recent jobs with in-flight action and gate counts | subscribes `runs`; on every job message reloads all 200 and, for each running job, reads its whole journal (`runs_live/index.ex:15-30`, `jobs.ex:381-390`) |
| `RunsLive.Show` | job, journal entries, corroborations, gate, chosen principal | subscribes `jobs:<transducer>`; approve-relax and restore |
| `ApiSpecLive.Form` | form, upload, async read state | `start_async` for large YAML decode; sources over 256 kB are kept server-side and not round-tripped |
| Others | form/changeset or stream | standard CRUD |

Streams are used for the three index pages (transducers, API specs, YANG modules). Runs and job lists are plain lists.

### 4.4 Frontend-specific observations

- The context-map SVG is rendered with `Phoenix.HTML.raw/1` (`authoring_live.ex:317`). Catalog symbols are re-serialised from an xmerl parse with an element allow-list and no `on*` or `href` attributes (`lib/actuator/authoring/catalog.ex:128-209`); labels are HTML-escaped (`lib/actuator/drawings.ex:194-195`). This appears sound for the allow-list given.
- Caller tokens are shown once on the transducer page and kept in the socket assign until revoke or navigation (`transducer_live/show.ex:239-251`).
- The "Queue a job" form on the transducer page calls `Jobs.enqueue/3` directly (`transducer_live/show.ex:296-311`): no data-model validation, no queue-capacity check, no caller. A `Journal.WriteError` there is unhandled and crashes the LiveView.

---

## 5. Data layer

### 5.1 Store

One SQLite file per node via `ecto_sqlite3` / `exqlite` (NIF). The dev database has `-wal` and `-shm` files, consistent with the adapter's default WAL journal mode. Pool size 5. Test uses `Ecto.Adapters.SQL.Sandbox`.

### 5.2 Schema (as of the last migration)

```text
transducers           id, name UNIQUE, source, entry_place, enabled, time_budget_ms,
                      dedupe_window_s, corroboration_n, current_version_id (int, no FK), timestamps
transducer_versions   id, transducer_id FK(cascade), number, status, source, entry_place,
                      time_budget_ms, label, author, approved_by, approved_at, deployed_at,
                      retired_at, manifest, dry_run, scenarios, scenario_results, net_svg,
                      context_svg, detection_id_field, statement, corroboration_n
                      UNIQUE(transducer_id, number), INDEX(status)
bindings              id, transducer_id FK(cascade) NOT NULL, version_id FK(cascade),
                      api_spec_id FK(cascade), transition, operation_id, slots, effect,
                      snapshot_operation_id, timeout_ms   UNIQUE(version_id, transition)
api_specs             id, name UNIQUE, source, base_url, secret_name
yang_modules          id, name UNIQUE, prefix, source
jobs                  id, transducer_id FK(cascade), version_id FK(nilify), transducer (name copy),
                      status, token(json), code, result(json), started_at, finished_at,
                      confirmed_at, caller, detection_id, relax_approved_by, relax_approved_at,
                      restored_by, pending_transition
                      INDEX(status,id) (transducer_id,id) (version_id,status) (transducer_id,detection_id)
snapshots             id, job_id FK(cascade), api_spec_id FK(nilify), transition, operation_id,
                      slots, timeout_ms, token, before, restored_at, restore_error, refused
journal               id, job_id FK(nilify), transducer, topic, event(json), prev, address,
                      recorded_at(usec)   UNIQUE(address) UNIQUE(prev) INDEX(job_id) (recorded_at)
corroborations        id, job_id FK(cascade), transition, kind, name, inserted_at
                      UNIQUE(job_id, transition, kind, name)
callers               id, transducer_id FK(cascade), name, token_hash, revoked_at
                      UNIQUE(transducer_id,name) UNIQUE(token_hash)
principals            id, name UNIQUE, capabilities (Tcl word list)
secrets               id, name UNIQUE, locked (term_to_binary of Comn.Secrets.LockedBlob)
```

Data migrations embedded in schema migrations: existing transducers become version 1 deployed by `system` (`priv/repo/migrations/20261203023503_create_transducer_versions.exs`); `succeeded` becomes `contained` (`20261203053049`); `system` starts with every capability and loses `approve_relax restore` two migrations later (`20261203024110`, `20261203055926`). Seeds add `alice` (author, approve) and `bob` (approve) (`priv/repo/seeds.exs`).

### 5.3 Data-layer observations

- **Journal immutability is not total.** `journal.job_id` is `on_delete: :nilify_all`. Deleting a transducer from the admin UI cascades to jobs and then UPDATEs every journal row of those jobs to `job_id = NULL`. Addresses survive (job id is not in the hashed fields except as `correlation_id`), but `Journal.for_job/1` and per-job exports lose them.
- **"Only one genesis" is not enforced.** The migration comment says the unique index on `prev` allows one genesis; SQLite unique indexes admit multiple `NULL`s. The application lock is the only guard.
- **Deleting an API spec cascades to bindings of deployed versions** (`bindings.api_spec_id` `delete_all`), changing what a deployed version does. `ISSUES.md` records this.
- **YANG modules are updated in place on channel import** (`lib/actuator/artifacts.ex:449-457`), unlike specs, which are superseded. A deploy can change the data model a running version validates against. The authoring accept path refuses instead (`session.ex:307-315`).
- **Denormalised transducer name on jobs.** The legacy form allows renaming (`Transducer.changeset/2` casts `:name`); old jobs keep the old name, and `GET /t/:new/jobs/:id` no longer finds them.
- Large text columns: version rows carry SVGs, manifests, scenarios; `api_specs.source` holds documents up to 64 MB (upload limit) or 128 MB (channel parse limit).
- Secrets: Ed25519 key derived from `ACTUATOR_SECRETS_SEED` on every call (`secrets.ex:57-72`). Losing the seed loses every stored secret. Decryption errors are swallowed to avoid leaking key material in stack traces (`:74-79`).

### 5.4 In-memory state

| Holder | What | Lifetime |
|---|---|---|
| ETS `Actuator.Journal.Rejections` (public, named) | `{name, reason} -> {since_ms, suppressed_count}` | node lifetime; lookup-then-insert is not atomic, so concurrent rejections may both journal |
| `:persistent_term` `{DocumentCache, sha256}` | up to 8 decoded OpenAPI documents plus an index list | node lifetime; every insert and eviction triggers a global literal-area scan |
| `:persistent_term` `{Jobs.Worker, :recovered}` | recovery-done flag | erased on pool init |
| Process dictionary `{Journal, :locked}` | re-entrancy marker for the journal lock | per process |
| LiveView sockets | projections, remote-run maps, channel cursor | per browser tab |
| `Phoenix.PubSub` | job broadcasts and gate wake-ups | transient |

### 5.5 Files on disk

| Path | Writer | Content |
|---|---|---|
| `DATABASE_PATH` or `actuator_dev.db` | Repo | everything |
| channel file (`ACTUATOR_CHANNEL_FILE`, default `/var/lib/actuator/channel`; dev `tmp/channel`) | `Channel.Announce` | `url credential`, mode 0600, removed on terminate |
| `artifacts/<name>/...` (gitignored) or any author-supplied directory | `Artifacts.write/3` | version bundle |
| `catalog/` | read only | specs, terms, actions, scenarios, drawings |

---

## 6. Communication protocols

| From | To | Protocol | Auth | Format |
|---|---|---|---|---|
| Caller (SIEM/SOAR) | `POST /t/:name` | HTTP/1.1 (Bandit); TLS expected at a proxy | `Authorization: Bearer <caller token>` | JSON body; urlencoded and multipart also parsed |
| Anyone | `GET /t/...`, `/labels/:label` | HTTP | none | JSON; journals as `application/cloudevents-batch+json` |
| Browser | `/admin/*` | HTTP + LiveView websocket (`/live`, longpoll fallback 2.5 s) | none; CSRF token on socket | Phoenix channel frames |
| Authoring node | runtime `/channel/*` | HTTPS (HTTP only with `insecure: true`, set in dev and test) | `Authorization: Bearer <channel credential>` | JSON; journal pull is a cursor (`after`, `limit` up to 5000, `x-actuator-cursor` header) |
| Runtime | authoring node | filesystem: channel file | file mode 0600 | `url credential\n` |
| Runtime action | enforcement point | HTTP(S) via Req/Finch, TLS verification at Req defaults | `Authorization: <secret value>` | JSON body or query params |
| Runtime | itself | `Phoenix.PubSub` topics `jobs`, `jobs:<name>`, `runs`, `jobs:<id>:gate` | n/a | Erlang terms |
| Dev node | Busybody directory `localhost:5150` | busybody_client | n/a | port registration |

Internal record formats are Tcl word lists parsed with `ExCpn.Tcl`: binding slots, principal capabilities, `manifest.tcl`, `bindings.tcl`, `dry-run.tcl`, `scenario-results.tcl`. Exchange formats are JSON (specs, bundle transport, CloudEvents), YANG, Gherkin and SVG. There is no YAML or JSON configuration file; configuration is Elixir `config/*.exs` plus environment variables.

The listener's own contract is published as OpenAPI 3.0.3 at `/t/openapi.json` (`lib/actuator/transducers/listener_spec.ex`). The request schema is `anyOf` free-form object, corroboration, confirmation.

---

## 7. External dependencies

### 7.1 Runtime services and binaries

| Dependency | Needed by | Configuration | Notes |
|---|---|---|---|
| SQLite (embedded via `exqlite` NIF) | everything | `DATABASE_PATH`, `POOL_SIZE` | requires a C toolchain at build time |
| Enforcement-point HTTP APIs | runtime actions | `api_specs.base_url` (defaults to first `servers` entry), `secret_name` | arbitrary third parties |
| `git` binary | `Authoring.Catalog.revision/1` (`catalog.ex:76-83`), `Catalog.update/1` (`:64-72`) | catalog path from config | not installed in the runtime image (`rel/Containerfile:42-44`), so the manifest records `-` as revision; `Catalog.update/1` has no caller in the code base |
| TLS terminator (Caddy) | prod listener and channel | external | `rel/Containerfile:15-16`; `force_ssl` with `x-forwarded-proto` (`config/prod.exs:13-20`) |
| DNS for clustering | optional | `DNS_CLUSTER_QUERY` | no clustering behaviour is used; journal and restore locks are node-local or assume one node |
| Busybody directory | dev | `localhost:5150` (in busybody_client) | dev only |
| `tclsh` | `demo/lamp.tcl` demo enforcement point | port argument, `LAMP_LABELS` | demo only |
| esbuild 0.25.4, tailwind 4.3.3 | asset build | `config/config.exs:56-75` | downloaded by the mix tasks on first use |

### 7.2 Hex packages of note

Phoenix 1.8.15+, LiveView 1.2.x, Bandit, Ecto SQL + SQLite3, Req (Finch/Mint), Jason, YamlElixir (yamerl), Swoosh (unused), Gettext, telemetry_metrics/poller, phoenix_live_dashboard, dns_cluster. Dev/test: sobelow, credo, dialyxir, ex_doc, iris (docs visualisation), lazy_html.

### 7.3 Unused or vestigial

- `Actuator.Mailer`, Swoosh, `/dev/mailbox`.
- `gnat` and `nkeys` (via `comn`).
- `Catalog.update/1`.
- `ErrorHTML` embed comment, `PageController` home template (scaffold).
- `config :actuator, :dns_cluster_query`.

---

## 8. Configuration system

### 8.1 Load order

Standard Mix: `config/config.exs` then `config/<env>.exs` at compile time; `config/runtime.exs` at boot (including releases). Later wins.

### 8.2 Application keys

| Key | Default (`config.exs`) | Overrides | Read at |
|---|---|---|---|
| `:workers` | 4 (`:14`) | test 0 | `Jobs.Pool.init/1` |
| `:upload_limit` | 64,000,000 (`:20`) | none | LiveView uploads |
| `:listener_body_limit` | 1,000,000 (`:23`) | none | Endpoint, BodyLimit |
| `:queue_capacity` | 1000 (`:23`) | none | `Jobs.queue_full?/0` |
| `:role` | `:both` (`:26`) | runtime.exs from `ACTUATOR_ROLE` / `RELEASE_NAME` | `Actuator.role/0` on every request |
| `Actuator.Authoring` `catalog_path`, `artifacts_path` | `../catalog`, `../artifacts` (`:28-30`) | test catalog fixture | AuthoringLive |
| `Actuator.Secrets` `seed` | dev and test fixed base64 (`dev.exs:76`, `test.exs:51`) | prod `ACTUATOR_SECRETS_SEED` (required) | every secret op |
| `Actuator.Channel` `file`, `insecure`, `announce`, `public_url`, `url`, `credential_secret` | dev `tmp/channel`, insecure | test `announce: false`; prod env vars | Announce, Client |
| `:req_options`, `:channel_req_options` | unset | test: `Req.Test` plugs | Action, Client |
| `:theme`, `:mode` | unset (`:tron`, `:dark`) | none | Layouts |
| `:dev_routes` | dev true | compile time | Router |

### 8.3 Environment variables

| Variable | Env | Effect | Source line |
|---|---|---|---|
| `PHX_SERVER` | all | start the endpoint | `config/runtime.exs:19-21` |
| `ACTUATOR_ROLE` | all | `runtime`, `authoring`, `both`; anything else raises | `runtime.exs:26-35` |
| `RELEASE_NAME` | releases | `actuator` gives runtime, `authoring` gives authoring | `runtime.exs:26-35` |
| `PHX_HOST` | all | URL host; defaults to `:inet.gethostname()` | `runtime.exs:43-47` |
| `PORT` | all | listener port; default `0` (OS-assigned) | `runtime.exs:47` |
| `DATABASE_PATH` | dev, prod (required) | SQLite file | `dev.exs:5`, `runtime.exs:67-72` |
| `POOL_SIZE` | prod | repo pool | `runtime.exs:76` |
| `SECRET_KEY_BASE` | prod (required) | cookie signing | `runtime.exs:83-88` |
| `DNS_CLUSTER_QUERY` | prod | DNSCluster | `runtime.exs:90` |
| `ACTUATOR_SECRETS_SEED` | prod (required) | secrets key seed | `runtime.exs:94-100` |
| `ACTUATOR_CHANNEL_FILE` | prod | channel file path | `runtime.exs:110` |
| `ACTUATOR_CHANNEL_PUBLIC_URL` | prod | URL written to the channel file | `runtime.exs:111` |
| `ACTUATOR_CHANNEL_URL` | prod | remote runtime for an authoring node | `runtime.exs:112` |
| `ACTUATOR_CHANNEL_SECRET` | prod | secret name holding the remote credential | `runtime.exs:113` |
| `MIX_TEST_PARTITION` | test | database file suffix | `test.exs:9` |

Precedence for the channel client: explicit `url` (with credential from the secret store) wins over the channel file (`lib/actuator/channel/client.ex:28-52`). There is no UI to store the remote channel credential on an authoring node other than the API spec form's secret fields or IEx; this is inferred, not documented.

### 8.4 Committed secrets

`config/dev.exs:22` and `config/test.exs` contain `secret_key_base` values; the LiveView signing salt (`config.exs:38`) and session signing salt (`endpoint.ex:26`) are committed. Dev and test secret seeds are committed and labelled non-secret. Prod values come from the environment.

---

## 9. Build system

### 9.1 Mix aliases (`mix.exs:144-161`)

| Alias | Steps |
|---|---|
| `setup` | `deps.get`, `ecto.setup`, `assets.setup`, `assets.build` |
| `ecto.setup` | create, migrate, run seeds |
| `test` | `ecto.create --quiet`, `ecto.migrate --quiet`, `test` |
| `assets.build` | compile, tailwind, esbuild |
| `assets.deploy` | minified tailwind and esbuild, `phx.digest` |
| `precommit` (test env) | `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test` |
| `quality` | `credo --strict`, `sobelow --skip --exit`, `dialyzer` |
| `docs` | `iris.docs` (replaces ex_doc's task) |

`precommit` runs `format`, which rewrites files; it is not a check-only step.

### 9.2 Container

`rel/Containerfile`: two stages on `debian:trixie-slim`. Build stage installs distro `elixir` and `erlang-*` packages (versions unpinned, whatever trixie ships), `mix deps.get --only prod`, compiles, `assets.deploy`, `mix release ${RELEASE}`. Runtime stage installs `libstdc++6 openssl libncurses6 ca-certificates`, creates user `actuator` (uid 10001), volume `/var/lib/actuator`, exposes 4000, `PHX_SERVER=true`, `CMD bin/${RELEASE} start`. The same file builds either release by `--build-arg RELEASE`.

Observations:

- Distro Elixir in trixie must satisfy `elixir: "~> 1.17"` and Phoenix 1.8 / LiveView 1.2; not verified here.
- `mix deps.get --only prod` fetches git dependencies over the network at build time; `busybody_client` and `vet_cli` are excluded by `only: :dev`.
- No migration step runs at container start. There is no `rel/overlays` or `Release.migrate` module. A fresh volume boots with an empty database; the job worker's first query fails until migrated (`worker.ex:7-8` acknowledges this).
- No `.dockerignore`; `.containerignore` excludes `_build deps tmp artifacts *.db .git .superpowers .elixir_ls node_modules`.

### 9.3 CI/CD

None in the repository: no `.github/`, no pipeline file. NFR-09's SPDX SBOM is not produced anywhere.

### 9.4 Demo orchestration

`demo/two-nodes.sh` migrates and seeds two SQLite files, starts the Tcl lamp on 4100, a runtime on 4001 and an authoring node on 4002, each under `timeout 1800`.

---

## 10. Concurrency model

### 10.1 Processes

| Process | Count | Blocking behaviour |
|---|---|---|
| `Jobs.Worker` | `:workers` (4) | runs `Jobs.work/0` to queue exhaustion inside `handle_continue`; blocked in `ExCpn.Instance.await_quiescent/2` for up to `time_budget_ms` per job |
| `ExCpn.Instance` | one per running job, linked to the worker | `gen_statem`; one action task at a time under its own `Task.Supervisor` |
| Action task | one per firing transition | does HTTP; for a relax, blocks in `Gate.await/3` until deadline |
| `Journal.Rejections` | 1 | owns ETS; callers write directly |
| `Channel.Announce` | 1 | traps exits to remove the file |
| LiveView processes | per tab | DeploymentsLive polls every 5 s over HTTP (blocking `Req` call in the LiveView process, 15 s timeout) |
| Bandit connection processes | per connection | run intake synchronously including the journal lock and SQLite transaction |

### 10.2 Queue

The `jobs` table is the queue. Wake-up is a PubSub broadcast to every worker on enqueue (thundering herd on four workers; harmless at this scale). Claiming is an optimistic compare-and-set update (`jobs.ex:406-423`). Capacity is checked by `COUNT(*)` of queued rows before enqueue, outside the enqueue transaction (`transducer_controller.ex:50`, `jobs.ex:358-361`), so concurrent requests can overshoot by the number of in-flight requests.

### 10.3 Synchronisation primitives

| Primitive | Where | Scope |
|---|---|---|
| `:global.trans({Actuator.Journal, self()}, f, [node()], :infinity)` | `Journal.serialized/1` (`journal.ex:60-86`) | one lock per node; re-entrant through the process dictionary; infinite retries, so `:aborted` is unreachable |
| `:global.trans({{Actuator.Jobs, :restore}, job_id}, f)` | `Jobs.restore/3` (`jobs.ex:262`) | cluster-wide; requester id is the job id (see finding 5) |
| CAS `UPDATE ... WHERE status = ...` | `Jobs.claim/0`, `Versions.retire_if_quiescent/1` | database |
| SQLite single writer | all writes | database; `Database busy` surfaces as `Exqlite.Error` |
| Unique indexes | journal `prev`/`address`, corroborations, callers | database |
| `:persistent_term` flag | worker recovery | node |

Lock ordering is stated and followed: journal lock first, then the database transaction (`jobs.ex:61-63`, `session.ex:182`, `channel_controller.ex:26`, `versions.ex:181-182`, `:234-235`).

### 10.4 Time bounds

| Bound | Value | Source |
|---|---|---|
| Run budget | `time_budget_ms`, default 60,000 | version |
| Relax gate | budget minus 500 ms | `jobs.ex:489`; a budget under 500 ms expires the gate immediately |
| Per-call timeout | `binding.timeout_ms`, default 10,000 | `action.ex:339` |
| Channel calls | 15,000 ms | `client.ex:121` |
| Rejection window | 60,000 ms | `rejections.ex:14` |
| Dedupe window | `dedupe_window_s`, default 3600 | transducer |
| Journal lock wait | infinite | `journal.ex:79` |

### 10.5 Concurrency defects and risks

1. **Recovery race** (finding 6). `Jobs.recover/0` selects `running` and `pending_approval` rows while sibling workers are already claiming.
2. **Stranded jobs after a worker crash** (finding 7). Pool-level recovery only.
3. **Relax gate starves the pool** (finding 11). Each paused relax holds a worker for up to the full budget.
4. **Global journal lock on the hot path** (finding 10). Every `action.request` and `action.response` journaling call contends with intake and with channel deploys. NFR-01 (250 ms p95 acceptance to first action) is exposed to this, and to the deploy holding the lock while decoding large documents.
5. **Instance killed mid-request at budget expiry.** `execute/6` kills the instance on timeout; an in-flight Req call in its task dies with it. A recorded snapshot is reversed by `settle/3`, which is correct for a change that may have landed. A change sent *without* a snapshot (an `observe`, or a legacy binding) leaves no trace beyond `action.request`.
6. **`DocumentCache` on keystrokes.** The API spec form validates on every change; each distinct parseable source inserts into `:persistent_term`, which copies the decoded document and, on eviction, forces a global scan. With 8 slots and multi-megabyte documents this is a memory and pause risk under active editing.
7. **`RunsLive.Index` re-render cost.** Every job broadcast reloads 200 jobs and reads full journals for running jobs; with N open tabs and M job transitions per second the database load is O(N x M x 200).

---

## 11. Security and correctness observations not covered above

- **Confirmation is not bound to the detecting caller.** Any caller credential of a transducer can confirm any of its contained jobs and stop the MTTC clock (`jobs.ex:330-354`).
- **The detecting caller can corroborate its own relax.** Corroborations count distinct credential names, including the caller that raised the detection (`jobs.ex:160-203`). With `corroboration_n = 2`, two credentials held by one system satisfy the gate.
- **Channel-imported versions skip the approval gates** (section 3.9). A holder of the channel credential can deploy a version with no dry run, no scenarios, an author approving itself, or a change action without a snapshot.
- **`approved_by` on channel deploy is a claim.** The runtime only checks that a principal of that name with `approve` exists in its own database.
- **Scope check is a substring-free equality search over the whole before-state** (`lib/actuator/transducers/scope.ex:11-18`). A target whose response echoes arbitrary strings (descriptions, names) that equal the label passes. Labels are UUID-based, so accidental matches are unlikely; deliberate ones are a configuration question.
- **Scope only applies to tighten and relax.** `observe` bindings and legacy bindings have no snapshot, so `in_scope/3` returns `:ok` for them (`action.ex:211-212`). An `observe` binding to a write operation is not prevented.
- **`DataModel.validate/2` uses only the first YANG import** (`data_model.ex:17-28`) and admits any type it does not recognise (`:177-178`). YANG patterns (XSD regex) are compiled as PCRE (`:182-192`).
- **`Channel.Client.journal/1` calls `String.to_integer/1` on a response header** (`client.ex:94-98`); a malformed header raises inside the DeploymentsLive process.
- **Root redirect on an authoring node** lands on a 404 (`page_controller.ex:5-7`).
- **CSP permits inline styles** (documented in `ISSUES.md`).
- **LiveDashboard `RequestLogger` plug is compiled into prod** (`endpoint.ex:58-60`); the dashboard route itself is dev-only.

---

## 12. Divergence between documents and code

| Document | Statement | Code |
|---|---|---|
| PRD §7 | "The prototype's absence of authentication ends with Release 1." | no admin authentication; principal chosen from a list |
| PRD NFR-03 | runs not terminal are "resumed from the journal or reversed" | only reversed (`jobs.ex:444-463`), which the code documents |
| PRD NFR-05 | TLS on listener and channel | delegated to an external proxy; dev and test allow plain HTTP on the channel |
| PRD NFR-06 | telemetry for `journal-write-failed` and `contained` | no `journal_write_failed` event; `contained` is a status on `[:actuator, :job, :finished]` |
| PRD NFR-09 | SPDX SBOM on every release | absent |
| PRD §3 "Terminal state" | lists `pending_approval` as terminal | code treats it as non-terminal (recovered, gate wait); recorded as an open ruling |
| PRD MVF 3F | catalogs maintained "using remote repositories" | `Catalog.update/1` (git pull) exists but nothing calls it |
| PRD §11 item 1 | "a real Gherkin runner" | own parser and fixed step vocabulary (`scenarios/gherkin.ex`, `scenarios/runner.ex`) |
| `ISSUES.md` | "No audit journal", "Listener token is the raw JSON body", "No credential per caller", "Journal is in-memory telemetry" | all superseded by S3 and S6 code; the file is stale in these entries |
| `README.md` Configuration table | two rows | the real configuration surface is section 8 |
| `mix.exs` docs groups | lists `Actuator.Jobs.Worker`, `Pool` etc. | `Actuator.Versions`, `Journal`, `Authoring.*` absent from groups |

---

## 13. Test suite

63 test files, 354 `test` blocks. Coverage spans every context: authoring derivation and acceptance, dry run, scenarios, Gherkin, jobs (gate, dedupe, MTTC, recovery, restore, reversal, statuses), journal (chain, export, lineage), channel client against `Req.Test`, channel controller, intake bounds, validation and dedupe, role gating, every LiveView. Outbound HTTP is stubbed through `config :actuator, req_options: [plug: {Req.Test, ...}]`. Tests run with zero workers and call `Jobs.work/0` inside the sandbox (`config/test.exs:20`, `lib/actuator/jobs/pool.ex:3-6`), so the worker pool, the recovery race and the gate-starvation behaviour are not exercised by the suite. 30 files declare `async: true` against SQLite; the journal's `:global` lock is node-wide and is shared across async tests.

Tests were not run for this review.

---

## 14. Uncertainties

- **Restore lock semantics** (finding 5) rely on `:global` treating a shared `LockRequesterId` as one holder. This matches `global.erl` as I understand it, but should be confirmed with a two-process test before acting.
- **Recovery race window** (finding 6) depends on scheduler timing between `Supervisor` child starts and `handle_continue`; it is real in principle and small in practice.
- **SQLite busy behaviour**: the adapter's default `busy_timeout` was not checked in `deps/ecto_sqlite3`; the stranded-job scenario assumes a write can fail under contention.
- **Container build**: whether Debian trixie's packaged Elixir satisfies the project's requirements was not verified.
- **Channel credential provisioning on a remote authoring node** has no documented path; inferred from code only.
- **`gos_ui` and `ex_cpn` behaviour** were read only to the extent stated (instance task model, component names). Their correctness is out of scope.
