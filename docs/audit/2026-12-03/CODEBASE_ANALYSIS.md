# Actuator: Post-Acquisition Technical Codebase Analysis

| | |
| --- | --- |
| Date | 2026-12-03 |
| Commit | `fc24a05` on local `main` (116 commits, 2026-11-12 to 2026-12-02); `mix.lock` modified and uncommitted |
| Spec | `docs/prd.md` Draft 0.2; all seven release slices S1 to S7 merged |
| Method | Five independent read-only analyses (architecture, security, data flow, usability, quality), correlated here. Commands run: `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix xref`, `mix hex.audit`, `mix test --cover`, `mix credo --strict`, `mix sobelow`. Nothing in the repository was changed. |
| Size | 91 `.ex` files, about 12.5k lines in `lib/`; 63 test files; 26 migrations; 360 tests passing in 7.3 s with 90.4% line coverage |

Individual reports: [architecture.md](architecture.md), [security.md](security.md), [data-processing.md](data-processing.md), [usability.md](usability.md), [quality.md](quality.md).

## Executive summary

Actuator is a Phoenix 1.8 / LiveView / SQLite application that turns HTTP detections into changes on third-party infrastructure using stored credentials, with before-state snapshots, reversal, a hash-chained journal, a relax approval gate and operator restoration. The domain code is careful, well tested and traceable to the PRD by requirement id. The engineering quality is adequate to good.

The system is not deployable outside a fully trusted network. Five independent analyses converged on the same root cause: **there is no authentication on the admin plane and the acting principal is a client-supplied string.** Every capability check, separation-of-duties rule, approval gate and restore control downstream of that is decorative. From an unauthenticated admin page an attacker can point any stored secret at any host, inject runs, write files to arbitrary directories, and delete the before-states that make containment reversible. PRD §7 says the absence of authentication "ends with Release 1". Every Release 1 slice is merged and it has not ended.

Below that headline there are four classes of defect that matter regardless of authentication:

1. **Two concurrency bugs on the safety path.** The restore lock is keyed so two restores of one run both proceed, verified empirically. Approve and the legacy create/edit path take the SQLite write lock before the journal lock, inverting the documented order.
2. **Recovery (NFR-03) has holes.** A single worker crash strands its run in `running` until the next node boot, and boot recovery can reverse a run another worker is driving.
3. **What was approved is not what runs.** Bound specs, YANG modules and deployed bindings can all change in place after approval. Channel import skips every approval check the authoring side enforces.
4. **The secret invariant does not hold.** A secret value with a non-ASCII byte is copied by Mint into an error that lands in the journal, the job result (served without credential), the snapshot table and telemetry.

There is no CI, no logging, no release migration step, and three of the five git dependencies of the author's own libraries float on a branch.

## 1. Architecture

### 1.1 System overview

One OTP application, two releases (`mix.exs:22-27`). The `actuator` release is the runtime: `/t/*` listener, `/channel/*`, runtime admin pages, the job pool, channel announcement. The `authoring` release serves `/admin/authoring` and `/admin/deployments`. Both ship all modules; the role is a runtime check on routes (`lib/actuator_web/plugs/role.ex`) and two supervision children. Dev and test run as `:both`.

The runtime accepts a detection, validates it against a YANG data model, dedupes it, queues it in the `jobs` table, and runs it through a Coloured Petri Net (`ex_cpn`) whose transitions are bound to OpenAPI operations. A change action takes a snapshot, checks the policy label is present in the before-state, waits at a corroboration gate if it is a relax, then sends the request with a stored credential. Failure reverses from snapshots. Every step is appended to a SHA-256 hash-chained journal exported as CloudEvents.

The authoring side derives YANG, a CPN, templates, a simulation, a dry run and Gherkin scenario results from a Markdown policy document on every keystroke, writes a draft version on accept, requires a second principal to approve, and deploys a file bundle over an HTTPS channel.

### 1.2 Technology stack and dependencies

Phoenix 1.8.17, LiveView 1.2.15, Bandit, Ecto SQL with `ecto_sqlite3`, Req over Finch/Mint, Jason, YamlElixir, telemetry. Author's own libraries: `ex_cpn` (net engine, Tcl parsing), `ex_yang` (tag `v0.3.0`), `comn` (event struct, Merkle canonicalisation, secrets at rest), `gos_ui` (design system), `busybody_client` (dev only). `vet_cli` is a path dependency into `~/github/vet` (`mix.exs:134`), so a dev `mix deps.get` fails on any other machine.

Only `ex_yang` is pinned in `mix.exs`. `comn`, `ex_cpn`, `gos_ui` and `busybody_client` track a branch and are held only by `mix.lock`. `comn` supplies the bytes the journal hashes, so an unpinned `comn` is a chain-integrity risk. `comn` also pulls `gnat`, `kcl`, `salsa20`, `poly1305`, `ed25519`, `curve25519` into the production release; Actuator uses none of them. `mix hex.audit` is clean.

### 1.3 Module map

Domain contexts in `lib/actuator/`: `Transducers` (CRUD, legacy create/edit, bind, `Action` the enforcement edge, `Scope`, `ListenerSpec`), `Versions` (draft/approved/deployed/retiring/retired lifecycle, approval gates, import), `Jobs` (queue, run, settle, reversal, restore, confirm, corroborate, gate, recovery, MTTC), `Journal` (chain, export, rejections throttle), `ApiSpecs` (with `DocumentCache` in `:persistent_term` and Swagger 2 conversion), `YangModules`, `DataModel`, `Callers`, `Principals`, `Secrets`, `Channel` (announce, client), `Artifacts` (bundle in and out), `Authoring.*` (catalog, document, derive, template, simulate, dry run, session), `Scenarios.*` (own Gherkin subset and runner), `Drawings`. Full table in architecture.md §2.1.

`Actuator.Jobs` is a 667-line god module mixing queue, recovery, gate API, restoration, confirmation and view helpers. `mix xref` shows a 20-file domain cycle crossing the authoring/runtime boundary the PRD draws as separate bounded contexts (`Jobs.Reversal` uses `Authoring.Template`; `Authoring.Simulate` uses `Jobs.Reversal`; `Versions.approve` uses `Authoring.DryRun`). Two context modules depend on the web layer (`Drawings` renders a HEEx component, `Channel.Announce` reads the endpoint URL).

### 1.4 Communication architecture

| From | To | Auth | Notes |
| --- | --- | --- | --- |
| Caller (SIEM/SOAR) | `POST /t/:name` | Bearer caller token, SHA-256 stored, bound to one transducer | 1 MB limit checked before read; three message types on one path, dispatched by body `type` |
| Anyone | `GET /t/:name/jobs/:id`, `.../journal`, `/t/:name/mttc`, `/t/openapi.json`, `/labels/:label` | none | Returns detection bodies, target responses, before-states |
| Browser | `/admin/*` over LiveView websocket | none; CSRF only | Every admin page |
| Authoring node | runtime `/channel/*` | Bearer channel credential, `secure_compare` | HTTPS required unless `insecure: true` (dev/test) |
| Runtime action | enforcement point | `Authorization: <secret>` resolved per call | Any `base_url`, http allowed, redirects followed |
| Runtime | itself | PubSub `jobs`, `jobs:<name>`, `runs`, `jobs:<id>:gate` | |

Internal record formats are Tcl word lists parsed with `ExCpn.Tcl` (bindings, slots, capabilities, manifests, dry runs, scenario results). No YAML or JSON configuration exists. Configuration is `config/*.exs` plus environment variables (full table in architecture.md §8).

### 1.5 Data architecture

One SQLite file per node, WAL mode, pool size 5. Eleven tables: `transducers`, `transducer_versions`, `bindings`, `api_specs`, `yang_modules`, `jobs`, `snapshots`, `journal`, `corroborations`, `callers`, `principals`, `secrets`. Schema in architecture.md §5.2.

Design facts with consequences:

- `transducers.current_version_id` is a plain integer with no FK. `transducer_versions.label` has no unique index, though `Repo.get_by(label:)` assumes one.
- Cascades destroy evidence: `jobs`, `snapshots`, `corroborations`, `bindings`, `callers` and versions cascade-delete from a transducer; `journal.job_id` is nullified, rewriting the "never updated" journal and breaking per-job lookup. `bindings.api_spec_id` cascades, so deleting a spec silently unbinds deployed actions.
- Journal immutability is application-only. No trigger blocks `UPDATE` or `DELETE`. The chain is unkeyed SHA-256; a DB writer can rewrite and recompute. Lineage over the channel is checked for self-consistency only.
- The unique index on `journal.prev` admits multiple NULLs, so "one genesis" is enforced only by the lock.
- `transducers` still carries `source`, `entry_place`, `time_budget_ms` as mirrors of the current version; `bindings.transducer_id` looks vestigial.
- Secrets at rest: ChaCha20-Poly1305 under `SHA-256(seed)` with no KDF, AAD not bound to the secret name, no key version. Changing the seed orphans every secret and crashes the runtime at boot on a `CaseClauseError` in `Channel.credential/0`.

### 1.6 Concurrency model

Four `Jobs.Worker` GenServers under a `one_for_one` pool, woken by a PubSub broadcast on enqueue, each draining the queue with an optimistic compare-and-set claim. Each run starts an `ExCpn.Instance` (`gen_statem`, linked) which runs one action task at a time. A relax action blocks its task in `Gate.await/3` for up to the run's budget, and the worker blocks with it.

Synchronisation: one node-wide `:global` journal lock with infinite retries (`Journal.serialized/1`), re-entrant through the process dictionary; a `:global` restore lock; SQLite's single writer; unique indexes. Lock order is documented as journal lock first, then transaction.

### 1.7 Build and deployment

Mix aliases for setup, test, assets and docs. `precommit` runs `format` and `deps.unlock --unused`, which rewrite files rather than check. `quality` (credo strict, sobelow, dialyzer) fails today: credo exits 30 with 70 findings and no PLT has ever been built. `rel/Containerfile` builds either release on `debian:trixie-slim` with distro Elixir of unpinned version, no `HEALTHCHECK`, no migration step and `RELEASE_DISTRIBUTION` left at its default so the build-time cookie ships in the image. There is no CI pipeline of any kind and no SBOM (NFR-09).

## 2. Concept of Operations

### 2.1 Detection to containment

```text
POST /t/lamps  Authorization: Bearer T  {"id":"d-1","device":"lamp-1","state":"on"}
  Endpoint: BodyLimit on content-length (1 MB) -> Parsers
  Router :api -> Role(:runtime) -> CallerAuth (401 journaled, throttled) -> BodyLimit on encoded size
  TransducerController.actuate
    get_enabled(name)                      404
    DataModel.validate(first YANG import)  422 with every violation
    Jobs.queue_full?()                     503 retry-after 5   (checked outside the lock)
    Jobs.enqueue_detection
      Journal.serialized( Repo.transaction(
        re-read current_version_id; Dedupe.key -> existing? rollback {:duplicate}
        insert job queued; journal run.accepted, run.token ))
      PubSub wake all workers
    202 {job, href} + Location    or 200 duplicate
Worker: claim (CAS) -> Jobs.run
  Versions.get! -> ExCpn.parse -> one closure per binding, deadline = now + budget - 500 ms
  ExCpn.Instance: per transition Action.perform
    snapshot (tighten|relax) -> scope: label must appear in before-state -> gate (relax)
    -> shape request (slots encode; slot-less path does not) -> Req -> journal request/response
  await_quiescent(budget) -> settle: 2xx contained | gate 403 rejected | else reverse -> reversed|failed
  finish: journal run.terminal (fail closed) -> update row -> retire_if_quiescent -> broadcast
```

The detection token is the merged Phoenix params map minus `"name"`, so query-string keys enter the token and dedupe key, a body field named `name` is dropped, and a body with `"type": "confirmation"` or `"corroboration"` is diverted to those handlers.

### 2.2 Relax gate

A relax pauses after snapshot and scope. The job becomes `pending_approval` with `pending_transition`. It opens when the version's `corroboration_n` distinct caller names have corroborated (`POST /t/:name {"type":"corroboration","job":N}`) and an `approve_relax` principal has approved that transition from the run page. On open the stale snapshot is refused, a fresh one taken and scope re-checked. On expiry the run ends `rejected` with earlier changes set back. The wait loop re-reads counts on every PubSub signal and at least once a second. The originating caller's own corroboration counts. After expiry and before `finish/4` completes, new signals are still accepted and journaled for a run already being rejected.

### 2.3 Reversal and restoration

Reversal walks non-refused, non-restored snapshots newest first, re-fires the change operation with path and query from the original token and body from the before-state, no retries, not bounded by the run budget. Operations with a request body but no required properties are refused as unreversible. Restoration is the same walk under a `restore` capability, with a reason, journaled as `run.restore_requested` before any set-back and `run.restored` or `run.restore_failed` after. Both resolve the operation from the spec's current content, current secret and current `base_url`, not what was approved.

### 2.4 Authoring, approval, deployment

Authoring re-evaluates the full projection every 150 ms after typing stops. Accept refuses on any diagnostic, failed dry run or failing scenario, then under the journal lock creates the YANG module, specs, transducer, draft version, bindings, manifest and bundle files. Approve requires a different principal with `approve`, re-runs the dry-run and scenario gates (unless the author is `system`), and refuses tighten/relax without a snapshot. Deploy posts the bundle to `/channel/deploy`. The runtime checks only that `approved_by` names a local principal with `approve`, then imports and deploys without re-running any approval check.

The runtime admin pages offer a second path: "New transducer" and "Edit" create, self-approve as `system` and deploy in one transaction, skipping every gate; "Bind" and "Unbind" edit the deployed version's bindings in place with effect defaulting to `observe`. Nothing on screen distinguishes the two paths.

### 2.5 Persistence and recovery

Durable: everything in the schema, the channel file (plaintext `url credential`, mode 0600), artifact directories. In memory only: the CPN marking mid-run, the run deadline, the gate wait, rejection suppression counts, the recovery flag, decoded OpenAPI documents, deployment cursor and remote runs, the authoring document.

`Jobs.recover/0` runs once per pool incarnation from Worker 1: every `running` or `pending_approval` job is journaled `run.recovered`, settled as 500 and reversed. It never resumes forward, where NFR-03 says "resumed from the journal or reversed". Two holes:

- A single worker crash (any exception in `settle/3` or `finish/4`, which sit outside the `rescue`; for example `Ecto.StaleEntryError` when a transducer is deleted mid-run) restarts only that worker. The `:persistent_term` flag is already set, so nothing recovers the job. It stays `running`, its version stays `retiring`, its changes are neither reversed nor recorded as terminal, until the next node boot.
- Worker 1's recovery query runs while Workers 2 to 4 are already claiming. A job claimed just before the query is reversed and closed while another worker is still driving it.

### 2.6 Monitoring and real-time

`RunsLive.Index` subscribes to `runs` and on every job event anywhere reloads 200 rows, reads the full journal of every running job and runs three gate queries per pending job. `TransducerLive.Show` reloads 50 jobs and the MTTC report (one journal query per confirmed job) on every event. `DeploymentsLive` pulls the remote journal every 5 s synchronously inside the LiveView process with a 15 s receive timeout, starting from cursor 0 on every mount, into a map that never prunes.

There are no `Logger` calls anywhere in `lib/`. Four telemetry events (`job.finished`, `job.restored`, `job.approval_pending`, `listener.duplicate`) are emitted but not in the metrics list, so they reach no reporter.

## 3. Security Issues

Full detail, 37 findings with line references, in security.md. Totals: 3 Critical, 10 High, 9 Medium, 11 Low, 4 Informational.

### 3.1 Critical

- **C-1 No authentication on the admin plane; bound to `0.0.0.0` in every environment.** `lib/actuator_web/router.ex:16-17` states "Reaching the port is the credential"; `config/runtime.exs:45-47`. Unauthenticated actions include injecting runs that bypass caller auth, validation and the queue bound (`transducer_live/show.ex:296-310`), issuing and revoking caller tokens, editing specs and secrets, binding operations to the deployed version, deleting transducers, and on an authoring node accepting, approving and deploying policy.
- **C-2 Principal identity is self-asserted.** "Acting as" is a string the browser sends (`runs_live/show.ex:43-47`, `deployments_live.ex:35-40`); the authoring `author` is free text (`authoring_live.ex:83`). `system` holds `approve` and is exempt from the dry-run, scenario and own-version checks (`versions.ex:84,124`). The first time `restore` or `approve_relax` is granted to anyone, every visitor holds it.
- **C-3 Any stored secret can be sent to any host.** A spec's `base_url` and `secret_name` are free fields and secrets are not bound to a destination (`api_spec.ex:39-52`, `action.ex:332-370`). Chain: create a spec with `base_url` of an attacker host and `secret_name = channel`, bind it, inject a token, receive the channel credential, then deploy arbitrary bundles. The same works by editing the `base_url` of a legitimately bound spec, and by a channel bundle's `secret` manifest line.

### 3.2 High

- **H-1 The secret invariant does not hold.** Mint rejects a header value with any non-printable-ASCII byte and puts the full value in the error (`deps/mint/lib/mint/http1/request.ex:71-80`). Actuator writes `inspect(reason)` to the journal (`action.ex:299-300`), `job.result` served without credential (`jobs.ex:615`), `snapshots.restore_error` (`reversal.ex:91`) and telemetry metadata. A smart quote or non-breaking space in a pasted credential leaks it everywhere, permanently.
- **H-2 Unauthenticated read of runs, tokens, target responses and journals** by sequential id (`router.ex:88-96`, `job.ex:41-61`).
- **H-3 Unrestricted outbound requests.** No scheme check, no deny-list for loopback, link-local or RFC 1918, redirects followed. Point a spec at `169.254.169.254`, inject, read cloud credentials from the job result. NFR-05 requires TLS and `http://` is accepted in every build.
- **H-4 Path traversal and parameter injection on slot-less bindings.** `Action.fill_path/2` substitutes raw token values into the path (`action.ex:351-356`); every remaining key is forwarded as query or body. Validation fails open when no data model exists, for unknown YANG types, and for uncompilable patterns; the admin inject path skips it entirely.
- **H-5 Channel deploy bypasses every runtime-side approval control.** Only `approved_by` naming a local `approve` principal is checked; `mark_approved/2` writes status directly (`versions.ex:352-356`). The bundle chooses which runtime secret each spec uses. Lineage is unsigned.
- **H-6 Deployed versions and bound specs are mutable without approval.** Bind/unbind on the deployed version (`transducers.ex:161-191`), the legacy create path, `update_api_spec/2` in place, YANG modules upserted in place on import (`artifacts.ex:449-457`). The manifest's spec hashes become fiction.
- **H-7 Arbitrary directory write** via the authoring "Artifacts directory" form field (`authoring_live.ex:84-85`, `artifacts.ex:132-149`).
- **H-8 Unauthenticated deletes destroy before-states and run records** through FK cascades, making containment permanent and erasing the run.
- **H-9 Resource exhaustion before auth.** `Plug.Parsers` with `length: 128_000_000` runs in the endpoint before any route or credential for everything outside `/t/*`; 64 MB uploads on three unauthenticated forms; websocket frames unbounded; every authoring keystroke re-sends the whole document.
- **H-10 Dev mode on all interfaces** with `check_origin: false`, LiveDashboard, debug errors and a live server-log stream to every browser (`config/runtime.exs:51-53`, `assets/js/app.js:58-61`). Combined with M-1, anyone on the LAN receives typed secret values in their console.

### 3.3 Medium

- **M-1** `secret_value` is not in `filter_parameters`; LiveView logs it at debug on every keystroke, and the form re-renders it into the password field after a failed save.
- **M-2** Journal tamper-evidence is an unkeyed hash chain; lineage unsigned.
- **M-3** Snapshot, scope and gate key on an author-declared effect. An `observe` binding (the admin default) on a `POST` or `DELETE` changes infrastructure with no before-state, no scope and no reversal. Scope passes when the version has no label and matches the label anywhere in the before-state.
- **M-4** Four workers; a relax holds one for the full budget; queue capacity is global; no per-caller quota. One caller can stall every transducer.
- **M-5** Erlang distribution cookie baked into the image, EPMD and distribution on all interfaces.
- **M-6** TLS delegated to a proxy the app does not enforce; `force_ssl` trusts `X-Forwarded-Proto` from any peer; cookie not `secure`.
- **M-7** No Host allow-list; DNS rebinding reads every unauthenticated GET.
- **M-8** xmerl with default entity resolution and atom creation on catalog SVGs pulled from a remote git repo; YAML decode of 64 MB documents from unauthenticated forms.
- **M-9** YANG `pattern` compiled as PCRE on every request against 1 MB strings: ReDoS; uncompilable patterns silently skipped.

### 3.4 Low and informational

Transducer name enumeration via the 404/401 order; any caller can confirm any job of the transducer and stop its MTTC clock; the restore lock inversion (L-3, treated as HIGH in §4); `inspect(reason)` leaks internal hostnames to callers; channel credential has no rotation and a seed change crashes boot; secrets at rest lack KDF, name-bound AAD and key versioning; SQLite files world-readable and the dropped plaintext `auth_header` column persists in free pages until `VACUUM`; unbounded telemetry tag cardinality; rejected-body field names journaled; supply chain (unpinned git deps, path dep, unpinned base image); channel client crashes on a malformed cursor header; `ISSUES.md` and the router moduledoc codify the absence of auth as the threat model.

### 3.5 Positive findings

Caller tokens are 256-bit random, shown once, SHA-256 stored, bound to one transducer, revocable. The channel credential is compared with `secure_compare` and the client refuses plain HTTP outside dev. The listener body is bounded before read and rejection journaling is throttled so floods do not grow the chain. Every query is Ecto with pinned parameters. Secret values never become a column; `redact: true` on the right fields; `binary_to_term` uses `[:safe]`. Slot-bound templates percent-encode; snapshot operations must be `GET`. The CPN expression language is interpreted, not evaluated. Journal writes fail closed: no run starts unrecorded, and a journal outage closes a run `failed` rather than leaving it `running`.

## 4. Quality Issues

Grades from quality.md: organization ADEQUATE, error handling ADEQUATE, tests GOOD, type safety ADEQUATE, smells ADEQUATE, dependencies ADEQUATE, naming GOOD, architectural debt POOR, build and CI POOR, documentation ADEQUATE, OTP/Ecto specifics POOR, LiveView ADEQUATE. Overall ADEQUATE.

### 4.1 Test coverage

360 tests, 90.4% line coverage, behaviour-shaped (reversal, restore, gate, recover, dedupe, MTTC each have a file), chain-tamper tests, concurrency tests for dedupe and confirm using `Task.async_stream`. Gaps: `Jobs.Worker` at 7.7% because tests run with zero workers, so the pool, PubSub wake, recovery race and gate starvation are never exercised; no concurrent-restore test, which would have caught §4.5 item 1; `DeploymentsLive` polling and remote pull mostly unexercised; two timing-based tests (`reversal_test.exs:165-170`, `gate_test.exs:31`) that wait real seconds and are margin-sensitive on a loaded runner. No CI runs any of it.

### 4.2 Error handling

Rescues are narrow and fail closed. Tagged tuples with documented shapes. But: zero `Logger` calls, so journal outages, changes left in effect, worker crashes and lineage refusals never reach the logs; the 503 "journal unavailable" block is copy-pasted four times; `ChannelController.deploy/2` raises on a bundle with an empty label (500 instead of 422); `Journal.Rejections.record/3` is a non-atomic lookup-then-insert on a public ETS table; several LiveView handlers use `{:ok, _} =` on deletes, revoke, unbind and `Jobs.enqueue`, so a failure crashes the view and the user sees only "Connection lost".

### 4.3 Documentation

Every module has a moduledoc; public context functions cite PRD ids; comments explain why. But `ISSUES.md` describes a codebase that no longer exists (no journal, no callers, no principals, no versions, plaintext `auth_header`), all marked "rewrite" and all since built. `README.md:8` says "one admin user" while the router says no authentication; its first three demos post without a credential and now get 401; "the page moves to the transducer" after Accept is stale. The ex_doc groups in `mix.exs` name a module that does not exist and omit most of S1 to S7. `IrisUI.md` is an empty tracked file. An 8 MB `erl_crash.dump` from 2026-11-12 sits in the root.

### 4.4 Architectural debt

- Two deploy paths with different rules (authoring with gates; legacy runtime admin without), visible side by side.
- The authoring/runtime bounded contexts share a 20-file compile cycle.
- One node-wide journal lock on every write path, including channel deploy holding it across YAML decode of tens-of-MB specs and authoring accept holding it across `git` subprocesses and file writes. This is the throughput ceiling for NFR-01 and is honestly marked `ponytail:`.
- A paused relax holds a worker for up to the full time budget. Plan decision S7-6, raised to the owner, still open.
- `Transducer` keeps mirror columns of the current `Version`; `Transducer.net/1` and `Versions.net/1` both exist and `show.ex` computes the former twice.
- `DataModel.validate/2` re-parses the YANG and the CPN on every POST; `Jobs.run/1` re-parses the net on every run.
- `ApiSpecs.DocumentCache` index update is racy (`document_cache.ex:63-68`): two concurrent misses can drop a key, leaking a multi-megabyte `:persistent_term` entry forever, with a global GC scan on every put and erase.
- Stringly typed state machines: 73 bare status literals across `lib/`; `Ecto.Enum` would check them.
- "Job" and "run" name the same thing across tables, URLs, journal topics, UI and PRD.

### 4.5 Concurrency defects

1. **Restore lock inverted (HIGH).** `:global.trans({{Jobs, :restore}, id}, ...)` at `jobs.ex:262` makes the job id the lock *requester* and `{Jobs, :restore}` the resource. Verified in `erl`: two restores of the same job both acquire the lock, both pass the `contained` check, both write before-states downstream twice. Restores of different jobs serialize on one lock held across HTTP set-backs. The comment states the opposite. Fix: `{{Jobs, :restore, id}, self()}` with `[node()]`, plus a conditional `update_all ... where status == "contained"`, plus a `Task.async_stream` test.
2. **Lock-order inversion (MEDIUM).** `Versions.approve/2` (`versions.ex:91,103`), `Transducers.create_transducer/1` and `update_transducer/2` (`transducers.ex:44,69`) open the SQLite transaction before taking the journal lock. Against a concurrent enqueue (lock, then transaction) this resolves only through SQLite's busy timeout as a `WriteError`, which the listener reports as a spurious 503.
3. **Worker crash strands a job** (§2.5).
4. **Boot recovery races live workers** (§2.5).
5. **Queue capacity is check-then-insert outside the lock**; capacity is advisory.
6. **`Rejections.record/3` and `DocumentCache.put/2`** are unserialized read-modify-writes.
7. **Two concurrent first uses of the channel credential** both generate; the loser raises on `:ok = Secrets.put`.

### 4.6 Naming

Domain vocabulary is consistent with the PRD. `Comn.Merkel` is a misspelling of Merkle in the upstream API. `Jobs.enqueue/3` and `enqueue_detection/3` differ only in whether the duplicate flag is dropped; `corroborations/1` and `corroborators/1` return the same thing.

### 4.7 Frontend quality

Compliant with the repo's LiveView rules on layouts, components, forms and uploads. Violations: `RunsLive.Index` keeps 200 rows in assigns instead of a stream and reloads them with N+1 queries on every job event anywhere; `TransducerLive.Show` the same at 50; `DeploymentsLive` does HTTP inside the LiveView process and accumulates an unbounded map; inline `style=` attributes throughout are why CSP keeps `'unsafe-inline'`.

Usability findings from usability.md that matter beyond polish: the sidebar ignores the node's role, so on a split deployment half the links 404 and `/` on an authoring node is a dead end; the in-app Listener API curl example has no bearer header and a placeholder body, so it cannot succeed; the OpenAPI document under-describes the API (free-form body, missing statuses and fields, no `/labels`); Accept and "Approve the relax" are disabled with the reason only in a tooltip or not at all, invisible to keyboard and screen-reader users; authoring drafts are lost on navigation; list rows for transducers, specs and modules open only on mouse click; there is no UI for principals and the README relax demo depends on principals nothing creates; an accepted-but-undeployed transducer shows as enabled and "Queue a job" or "Bind" on it crashes the view; delete modals under-describe the cascades; no confirmation on Deploy, Approve relax, Restore, Revoke or Unbind; error bodies come in two shapes (`error` vs `errors.detail`) and channel deploy returns 409 where 403 is meant.

## 5. Roadmap for Improvements

Effort: S under a day, M one to three days, L a week or more. Estimates assume one engineer who knows the code.

### Phase 0: Stop the bleeding

Crash, data-loss and double-actuation fixes. Do these before the next demo on anything real.

| # | Item | Effort |
| --- | --- | --- |
| 0.1 | Fix the restore lock key and make the `restored` transition conditional; add the concurrent-restore test | S |
| 0.2 | Wrap `Versions.approve/2` and the legacy create/update in `Journal.serialized/1` outside their transaction | S |
| 0.3 | Reap orphaned `running` jobs after a worker crash: trap exits in the worker and close the job, or key recovery by owner | M |
| 0.4 | Serialize boot recovery before any worker claims (recover in the pool's `init` or gate workers on the flag) | S |
| 0.5 | Replace `inspect(reason)` in journal, job result, snapshot and telemetry with a fixed error vocabulary; validate secrets as header-safe on entry | S |
| 0.6 | `ON DELETE RESTRICT` on everything a run references; soft-delete transducers and specs; DB trigger refusing `UPDATE`/`DELETE` on `journal` | M |
| 0.7 | Bind `127.0.0.1` by default in every environment; keep `check_origin` on in dev; stop streaming logs to the browser | S |
| 0.8 | Add `Logger` calls at every fail-closed point: journal write failure, `left_in_effect`, lineage refusal, recovery, worker crash | S |
| 0.9 | Serialize `DocumentCache.put/2` and `Rejections.record/3` | S |
| 0.10 | Commit or revert the dirty `mix.lock`; delete the root `erl_crash.dump` | S |

### Phase 1: Security hardening

| # | Item | Effort |
| --- | --- | --- |
| 1.1 | Authentication on the admin plane (both releases): `phx.gen.auth`, OIDC or mTLS; `live_session` `on_mount` loading `current_scope` | L |
| 1.2 | Derive the acting principal from the session; delete "Acting as" and the free `author` field; make `system` unable to approve anything a human authored | M |
| 1.3 | Bind each secret to allowed origins; make `base_url` and `secret_name` immutable once bound; forbid referencing `channel` from a spec; stop bundles choosing secret bindings | M |
| 1.4 | Require a caller credential on every `/t/:name/*` GET and scope results to that caller | S |
| 1.5 | Validate `base_url`: https only in prod, deny loopback/link-local/private by default; `redirect: false`; cap stored response size | S |
| 1.6 | Delete the slot-less request shape; require slots and a data model; fail closed on unknown YANG types and bad patterns; compile patterns at deploy | M |
| 1.7 | Make approved versions and their specs immutable; remove the legacy create/edit/bind paths from runtime builds; re-run approval checks on channel import; refuse `approved_by == author` and `system` over the channel | M |
| 1.8 | Artifacts directory becomes server configuration constrained to a root | S |
| 1.9 | Move body parsing behind authentication with per-route limits; set `max_frame_size`; shrink uploads | S |
| 1.10 | `filter_parameters` for `secret`, `token`, `credential`; drop `secret_value` from params on every branch | S |
| 1.11 | Derive effect from HTTP method; require snapshot and scope for every non-GET; match the label at declared paths only | M |
| 1.12 | `RELEASE_DISTRIBUTION=none` in the image; runtime cookie if clustering; terminate TLS in-app or bind to the proxy only; drop `rewrite_on` for untrusted peers; `secure` cookie | S |
| 1.13 | Host allow-list plug; harden xmerl (`allow_entities: false`, no atom creation); bound YAML input | S |
| 1.14 | Sign journal heads and lineage with keys outside the DB; bind secret name into AAD with HKDF and key versioning | M |
| 1.15 | Confirmation and corroboration bound to callers other than the detecting one; per-caller quotas | S |

### Phase 2: Stabilization

| # | Item | Effort |
| --- | --- | --- |
| 2.1 | CI: compile with warnings as errors, format check, test, credo with a committed `.credo.exs`, sobelow, dialyzer with a cached PLT, `hex.audit`; make `precommit` check-only | M |
| 2.2 | `Actuator.Release.migrate/0` called from the container entrypoint; `HEALTHCHECK` | S |
| 2.3 | Pin `comn`, `ex_cpn`, `gos_ui`, `busybody_client` by tag or ref; make `vet_cli` conditional or remove it | S |
| 2.4 | Run the suite with workers enabled in at least one file; cover the pool, wake, recovery and gate starvation | M |
| 2.5 | Replace timing-based gate and reversal tests with monitor-based waits | S |
| 2.6 | Use `conn.body_params` for the detection token and a dedicated envelope for control messages so `name`, `type` and query params stop being reserved | S |
| 2.7 | Unify error bodies on one shape; 403 for the channel approver check; 422 for the empty-label bundle instead of 500 | S |
| 2.8 | Handle every `{:ok, _} =` in LiveView handlers; rescue `Journal.WriteError` on "Queue a job" | S |
| 2.9 | Fix the Listener API curl example and the OpenAPI document (real sample body, bearer, all statuses, full `Job` schema, `/labels`); role-aware sidebar and root redirect | S |
| 2.10 | Rewrite `ISSUES.md` against the current code; fix README "one admin user", the first three demos and the Accept flow; fix ex_doc groups; delete `IrisUI.md` | S |
| 2.11 | Add `Ecto.Enum` for `Job.status` and `Version.status` | S |
| 2.12 | `VACUUM` guidance for any database that held `auth_header`; create DB files `0600` | S |

### Phase 3: Architecture simplification

| # | Item | Effort |
| --- | --- | --- |
| 3.1 | Release the worker while a relax waits: persist the paused marking and resume on signal (or re-entrant runs). Owner decision S7-6 | L |
| 3.2 | Take slow work out from under the journal lock: decode bundles and specs before taking it; write artifacts after releasing it | M |
| 3.3 | Split `Actuator.Jobs` into queue, gate, restoration and views; move `ChannelController.import_and_deploy/2` into a context | M |
| 3.4 | Break the authoring/runtime compile cycle (move `Template` and `Reversal.before_bindings` to a shared module) | M |
| 3.5 | Drop the `Transducer` mirror columns and `bindings.transducer_id`; one `net/1` | S |
| 3.6 | Cache parsed YANG and CPN per version instead of per request and per run | S |
| 3.7 | `RunsLive.Index` and `TransducerLive.Show` on streams with per-job `stream_insert`; MTTC in one joined query; `DeploymentsLive` pull in `start_async` with a bounded map | M |
| 3.8 | Remove `Mailer`, Swoosh, `/dev/mailbox`, `Journal.window/2`; decide on `Catalog.update/1` | S |
| 3.9 | One term for job/run at the API boundary | S |
| 3.10 | Trim `comn`'s transitive crypto and NATS dependencies from the runtime release, or vendor only what is used | M |

### Phase 4: Feature completeness

| # | Item | Effort |
| --- | --- | --- |
| 4.1 | Principals UI (create, grant, revoke); seeds for the README demo principals | M |
| 4.2 | Run page with the net and current marking (NFR-07, PR-13); live marking from the journal | M |
| 4.3 | Authoring draft persistence; load an existing version into the editor; version detail and diff on Deployments; rollback and retire in the UI | L |
| 4.4 | Confirmation dialogs on Deploy, Approve relax, Restore, Revoke, Unbind; disabled-control reasons as visible text; keyboard-openable list rows; tab panel ARIA | M |
| 4.5 | Forward resume from the journal on recovery (NFR-03 as written) | L |
| 4.6 | `journal_write_failed` telemetry (NFR-06); reporter for the four unsubscribed events; SPDX SBOM in the release (NFR-09) | S |
| 4.7 | Real Gherkin runner in CI (PRD §11.1); the catalog-scale work the owner has named | L |
| 4.8 | Channel credential rotation; per-caller rate limits; per-transducer fairness in the queue | M |

## Appendix: individual reports

- [architecture.md](architecture.md): system overview, component inventory, request and job flows, schema, configuration surface, build, concurrency, document/code divergence, uncertainties.
- [security.md](security.md): 37 rated findings with attack chains and line references; verification of the secret invariant; prioritized recommendations.
- [data-processing.md](data-processing.md): detection lifecycle, process management, queue and locks, bundles and import, polling, parsing, storage and journal mechanics, recovery, integrations, dead code, inconsistent transitions.
- [usability.md](usability.md): routes and navigation, every workflow traced, component inventory, state per LiveView, error UX, i18n, real-time, accessibility, API ergonomics, ranked UX problems.
- [quality.md](quality.md): twelve graded areas with command output, the empirical `:global` lock verification, prioritized fixes.
