# Actuator — Code Quality Forensics

Scope: `lib/`, `test/`, `config/`, `priv/`, `docs/`, `demo/`, `rel/`, `README.md`, `ISSUES.md`, `mix.exs`, `mix.lock`, `.formatter.exs`, `.gitignore`. Vendored libraries under `deps/` and `artifacts/` were not graded.

Snapshot: `main` at `fc24a05`, `mix.lock` modified and uncommitted. Review date 2026-12-03. Read-only review; nothing in the repository was changed.

Size: 91 `.ex` files in `lib/` (about 12.5k lines), 62 test files, 26 migrations, 116 commits.

## Summary grade table

| # | Area | Grade |
| --- | --- | --- |
| 1 | Code organization | ADEQUATE |
| 2 | Error handling | ADEQUATE |
| 3 | Test coverage | GOOD |
| 4 | Type safety | ADEQUATE |
| 5 | Code smells | ADEQUATE |
| 6 | Dependency health | ADEQUATE |
| 7 | Naming | GOOD |
| 8 | Architectural debt | POOR |
| 9 | Build and CI | POOR |
| 10 | Documentation state | ADEQUATE |
| 11 | Language-specific (OTP/Ecto) | POOR |
| 12 | Frontend (LiveView) | ADEQUATE |

**Overall: ADEQUATE.** This is careful, well-commented code by someone who knows OTP. The tests are honest. Two areas drag it down. First, the concurrency primitives that the safety story depends on (`:global` locks and lock ordering) include one real inversion bug and one ordering violation, and neither has a test. Second, there is no build or CI discipline around a codebase whose own `quality` alias fails.

## Evidence: commands run

```text
$ mix compile --warnings-as-errors --force
Compiling 91 files (.ex)
Generated actuator app
exit 0

$ mix format --check-formatted
exit 0

$ mix xref graph --format cycles --label compile-connected
No cycles found

$ mix hex.audit
No retired or security advisory packages found

$ mix deps.unlock --check-unused
exit 0

$ mix test --cover
Finished in 7.3 seconds (1.8s async, 5.5s sync)
Result: 360 passed (6 doctests, 354 tests)
|     90.41% | Total
exit 0

$ mix credo --strict
1096 mods/funs, found 1 warning, 24 refactoring opportunities,
14 code readability issues, 31 software design suggestions.
exit 30

$ mix sobelow --skip
15 findings (1 Medium BinToTerm, 2 Medium XSS, rest Low traversal/XSS)

$ mix hex.outdated
dns_cluster            0.2.0   0.3.1   Update not possible
phoenix_live_dashboard 0.8.7   0.9.1   Update not possible
(all others Up-to-date)
```

Dialyzer was not run. No PLT exists under `_build/`, so it has never been run in this checkout.

I verified the lock semantics of `:global.trans` empirically with `erl -noshell`. Two processes taking `{{jobs, restore}, 42}` overlapped. Two taking `{{jobs, restore}, 1}` and `{{jobs, restore}, 2}` ran strictly one after the other. See §8.1.

---

## 1. Code organization — ADEQUATE

What is right:

- Contexts are cleanly named and bounded: `Actuator.Jobs`, `Journal`, `Versions`, `Transducers`, `Authoring.*`, `Channel`, `Principals`, `Callers`, `Secrets`, `ApiSpecs`, `YangModules`, `Scenarios`.
- `mix xref` finds no compile-connected cycles.
- One module per file, with one exception: `Actuator.Journal.WriteError` is nested in `lib/actuator/journal.ex:26`. That breaks the AGENTS.md rule, although it is harmless for an exception.
- The role split (`runtime` / `authoring` / `both`) is handled at the supervisor (`lib/actuator/application.ex:21-22`) and at the router via `ActuatorWeb.Plugs.Role` plus `on_mount`. That is clean.

What is wrong:

- **Business logic in the web layer.**
  - `ActuatorWeb.ChannelController.import_and_deploy/2` (`lib/actuator_web/controllers/channel_controller.ex:109-140`) is a whole deploy transaction: import, lineage verification, deploy, journal and rollback mapping. It belongs in `Actuator.Versions` or `Actuator.Channel`.
  - `ChannelController.versions/2` (`:88-106`), `DeploymentsLive.load_versions/1` (`lib/actuator_web/live/deployments_live.ex:95-106`) and `RunsLive.Show.mount/3` (`lib/actuator_web/live/runs_live/show.ex:15,41`) all query `Repo` directly.
- **Context depends on web.** `Actuator.Drawings` renders `<ActuatorWeb.NetDiagram.net>` (`lib/actuator/drawings.ex:50`), and `Actuator.Channel.Announce` reads `ActuatorWeb.Endpoint.public_url()` (`lib/actuator/channel/announce.ex:36`). The dependency arrow points the wrong way.
- **`Actuator.Jobs` is a god module** (667 lines). It mixes:
  - the queue (`enqueue`, `claim`, `work`, `run`)
  - crash recovery
  - the relax gate API (`corroborate`, `approve_relax`)
  - operator restoration (`restore`)
  - MTTC confirmation (`confirm`)
  - run-view helpers (`in_flight_action`, `all_recent`)

  At minimum, restoration and the gate API should split out.
- **Two content surfaces for one thing.** `Transducer` still carries `source`, `entry_place` and `time_budget_ms` as "mirror columns" of the current `Version`. Callers use both `Transducer.net/1` (`lib/actuator_web/live/transducer_live/show.ex:219-220`, which also computes it twice) and `Versions.net/1`.

## 2. Error handling — ADEQUATE

What is right:

- Rescues are narrow. Nearly every `rescue` names `Journal.WriteError` and converts it into a 503 with `retry-after` or into a `failed` terminal state. There are only two catch-alls:
  - `lib/actuator/jobs.ex:494`: `e -> {500, ...}` around version build and execute. This is deliberate, so the job closes.
  - `lib/actuator/secrets.ex:77-78`: deliberate, with the comment "stacktrace can carry key material". It is justified.
- Fail-closed is the default. A journal outage closes the job `failed` instead of leaving it `running` (`lib/actuator/jobs.ex:628-643`). The listener refuses with 503 rather than accepting unrecorded work (`lib/actuator_web/controllers/transducer_controller.ex:103-108`).
- Context functions return tagged tuples with documented error shapes in their `@spec`s.

What is wrong:

- **Zero logging.** `grep -rn 'Logger\.' lib` returns nothing.
  - A journal outage, a failed set-back that leaves changes `left_in_effect`, a worker crash and a lineage refusal all happen silently to anyone reading the logs.
  - The journal is the system of record, but when the journal is the thing that is down, nothing records it anywhere.
  - Telemetry events exist (`Actuator.Transducers.Telemetry`), but nothing attaches a handler that logs.
- **The 503 "journal unavailable" block is copy-pasted four times**: `plugs/caller_auth.ex:43-49`, `plugs/body_limit.ex:37-43`, `controllers/channel_controller.ex:60-65`, `controllers/transducer_controller.ex:169-174`.
- **Crash on a recoverable path.** In `ChannelController.deploy/2`, the `{:error, :already_deployed}` branch (`:39-47`) calls `Versions.by_label(label_of(...))`. When `label_of/1` returns `""`, that yields `nil`, and `v.number` then raises. The result is a 500 on a malformed bundle.
- **`Journal.Rejections.record/3` is not atomic** (`lib/actuator/journal/rejections.ex:30-43`). It does `lookup` and then `insert` on a public ETS table. Concurrent rejections can journal twice per window or lose a suppressed count. The line `_ = count` (`:33`) is dead.

## 3. Test coverage — GOOD

- ExUnit is configured with the SQL sandbox (`test/support/data_case.ex:41`) and `Req.Test` stubs for downstream HTTP. There are 360 tests in 7.3 s, and 90.41% line coverage. There are 31 `async: false` files and 30 `async: true`.
- Coverage is behaviour-shaped: reversal, restore, gate, recover, dedupe and MTTC each have a dedicated file. Concurrency tests exist for dedupe (`test/actuator/jobs/dedupe_test.exs:77`) and confirm (`test/actuator/jobs/mttc_test.exs:73`), using `Task.async_stream`.
- `Actuator.Journal` (86%) has chain-tamper tests.

Gaps:

- **`Actuator.Jobs.Worker`: 7.69%.** `config/test.exs:21` sets `workers: 0`, so the production execution path is never exercised: GenServer wake, `handle_continue(:recover)`, persistent-term flag, pool restart. Every test drives `Jobs.work/0` by hand.
- **No concurrency test for `Jobs.restore/3`.** The lock bug in §8.1 would have been caught by the same `Task.async_stream` pattern used for `confirm`.
- `Mix.Tasks.Actuator.Verify` is at 50% and `DeploymentsLive` at 73%. The latter's polling and remote-pull paths are mostly unexercised.

Timing-based tests:

- `test/actuator/jobs/reversal_test.exs:165-170` sets a 300 ms budget against a stub that does `Process.sleep(1_500)`.
- `test/actuator/jobs/gate_test.exs:31` uses a 2 000 ms budget, so gate-expiry tests wait about 1.5 s of wall clock. They are deterministic enough on an idle box but slow, and margin-sensitive on a loaded CI runner, if one ever exists.

No CI runs any of this. See §9.

## 4. Type safety — ADEQUATE

- `@spec` coverage on context public functions is high. Every module has a `@moduledoc`. There are 24 `@type t ::` definitions and no `any()` / `term()` specs.
  - Web modules (LiveViews, controllers, plugs) have no specs. That is normal for callbacks.
- Dialyxir is a dependency and `mix quality` runs it, but no PLT has ever been built. The specs are unverified documentation.
- **The state machines are stringly typed.**
  - `Job.status` and `Version.status` are `:string` fields (`lib/actuator/jobs/job.ex:19`, `lib/actuator/versions/version.ex:22`).
  - There are 73 bare status literals across `lib/`, and `"pending_approval"` / `"contained"` appear in 8 files. A typo there compiles.
  - `Ecto.Enum` would make each literal a checked atom at the schema boundary.
- Job results are string-keyed maps built ad hoc in `outcome/2` (`lib/actuator/jobs.ex:587-616`), with no struct or type.
- There is no `String.to_atom/1` on input. `String.to_existing_atom(method)` in `lib/actuator/transducers/action.ex:335` is fed from a parsed OpenAPI method, which is acceptable.

## 5. Code smells — ADEQUATE

- Markers: there are no `TODO`, `FIXME`, `XXX` or `HACK` markers. There are nine `ponytail:` markers, each naming its ceiling:
  - `lib/actuator/journal.ex:88`
  - `lib/actuator/authoring/document.ex:60`
  - `lib/actuator/authoring/simulate.ex:211`
  - `lib/actuator/authoring/derive.ex:90`
  - `lib/actuator/jobs/mttc.ex:104`
  - `lib/actuator/jobs/reversal.ex:65`
  - `lib/actuator/data_model.ex:70`
  - `lib/actuator/authoring/template.ex:129`
  - `lib/actuator/transducers/action.ex:224`

  This is the right way to leave debt.
- Commented-out code: only the Phoenix scaffold remnants in `lib/actuator_web/router.ex:137-140` and `lib/actuator_web/controllers/error_json.ex:11-13`.
- Dead code:
  - `Actuator.Mailer` (`lib/actuator/mailer.ex:2` says "Unused by the prototype") together with the `swoosh` dependency, its config, and the `/dev/mailbox` route.
  - `IrisUI.md` is a zero-byte tracked file.
  - `Jobs.corroborations/1` (`lib/actuator/jobs.ex`) is a one-line alias of `Gate.corroborators/1`.
- Duplication:
  - The "transducer name by id" query appears four times: `versions.ex:101`, `versions.ex:257`, `channel/client.ex:160`, `channel_controller.ex:218`.
  - The 503 block appears four times (see §2).
  - Job broadcast is done in both `Jobs.broadcast/1` and `Gate.set/2` (`lib/actuator/jobs/gate.ex:134-140`).
- Complexity: credo `--strict` reports 21 functions over its nesting or complexity limits. The worst:

  | Function | Location | Cyclomatic complexity |
  | --- | --- | --- |
  | `Scenarios.Gherkin.scan` | `lib/actuator/scenarios/gherkin.ex:56` | 15 |
  | `Authoring.Template.from_operation` | `lib/actuator/authoring/template.ex:41` | 13 |
  | `Authoring.Simulate.settle` | `lib/actuator/authoring/simulate.ex:104` | 13 |
  | `DataModel.validate` | `lib/actuator/data_model.ex:32` | 12 |

  The other 31 credo items are alias-ordering and "nested module could be aliased" noise.
- Test-only hooks in production modules: `Journal.Rejections.expire_all/0` ("For tests") and `Worker.recovered_flag/0`.

## 6. Dependency health — ADEQUATE

- There are 66 locked packages. Every Hex dependency is current except `dns_cluster` and `phoenix_live_dashboard`, which are blocked by constraints. `mix hex.audit` is clean.
- **There are five git dependencies, and only one is pinned in `mix.exs`.** `ex_yang` uses `tag: "v0.3.0"`. `ex_cpn`, `comn`, `gos_ui` and `busybody_client` float on the default branch; only `mix.lock` holds them. A `mix deps.update --all` silently moves the CPN engine and the journal's hashing library (`Comn.Merkel`). For a system whose journal addresses depend on `Comn.Merkel.to_content/1` byte-for-byte, an unpinned `comn` is a chain-integrity risk.
- **There is a path dependency outside the repository.** `{:vet_cli, path: Path.expand("~/github/vet/apps/vet_cli"), only: :dev}` (`mix.exs:79`) means a dev `mix deps.get` fails on any machine without that checkout. `comn` also pulls `vet_cli`.
- Transitive weight from `comn`: `gnat` (a NATS client), `kcl`, `salsa20`, `poly1305`, `curve25519`, `ed25519` and `libgraph`. These are pure-Elixir crypto libraries that are largely unmaintained upstream. They are loaded in production for a feature set that uses `Comn.Secrets` and `Comn.Merkel`.
- `mix.lock` is dirty in the working tree (ecto 3.14.3 to 3.15.0, ecto_sql 3.14 to 3.15, ecto_sqlite3 0.26 to 0.27, gettext 1.0.2 to 1.1.0). Commit it or revert it.
- `swoosh` is unused (see §5).

## 7. Naming — GOOD

- The domain vocabulary is consistent and matches the PRD: transducer, version, binding, effect (`tighten` / `relax` / `observe`), snapshot, reversal, restoration, corroboration, principal, caller.
- There are no misspellings in Actuator's own identifiers. `Comn.Merkel` (`lib/actuator/journal.ex:7,260`) is a misspelling of Merkle in the upstream `comn` public API that leaks into Actuator's moduledoc. Fix it upstream.
- **"Job" and "run" name the same thing.** The table, module and URLs say `jobs`, `Actuator.Jobs` and `/t/:name/jobs/:id`. The journal topics, the UI and the PRD say `run.*`, `RunsLive` and "run". Pick one at the API boundary.
- `Jobs.enqueue/3` and `Jobs.enqueue_detection/3` differ only in whether the duplicate flag is thrown away. `corroborations/1` and `corroborators/1` return the same thing.

## 8. Architectural debt — POOR

### 8.1 Restore lock is inverted (bug, HIGH)

The code is at `lib/actuator/jobs.ex:260-272`:

```elixir
# One restoration of a run at a time; the status is read under the lock.
:global.trans({{__MODULE__, :restore}, id}, fn -> ...
```

`:global` lock ids are `{ResourceId, LockRequesterId}`. Here the resource is the constant `{Actuator.Jobs, :restore}` and the **requester is the job id**. A lock re-requested by the same requester is granted again. The effect:

- **Two concurrent restores of the same job both acquire the lock.** Both read `status == "contained"`, both run `Reversal.reverse/2`, and both write before-states downstream twice. `do_restore/3` then updates `status: "restored"` unconditionally (`:305`).
- **Restores of different jobs serialize on one global lock**, and they hold it across downstream HTTP set-backs.

This was verified empirically. The comment states the opposite of what happens.

The fix is `:global.trans({{__MODULE__, :restore, id}, self()}, ...)` plus a conditional `update_all where status == "contained"`. Add a `Task.async_stream` test like the existing confirm race test.

### 8.2 Lock-order inversion between the chain lock and SQLite write transactions (MEDIUM)

`Jobs.enqueue_detection/3` (`lib/actuator/jobs.ex:58-70`) documents the invariant: take the journal chain lock *before* the DB transaction, "so no worker can wait on our write lock while we wait on its chain lock". `Authoring.Session.do_accept/5` repeats it: "as every other journaling write does".

That is false for these paths:

- `Versions.approve/2`: `Repo.transaction` (`lib/actuator/versions.ex:91`), then `Journal.record!` inside it (`:103`).
- `Transducers.create_transducer/1` and `update_transducer/2`: `Repo.transaction` (`lib/actuator/transducers.ex:44,69`), then `approve` and `deploy`, which take the lock inside it.

With SQLite, the transaction holds the write lock while waiting on the chain lock, and an enqueue holding the chain lock blocks on `busy_timeout` and then fails with `WriteError`. The outcome is a spurious 503 at the listener whenever someone approves or edits a transducer under load. Wrap those two call sites in `Journal.serialized/1`.

### 8.3 Global serialization of all journaled writes (documented ceiling)

`Journal.serialized/1` (`lib/actuator/journal.ex:60-86`) is one node-wide lock. Every enqueue, confirm, corroborate, deploy and per-action journal entry passes through it. It is marked `ponytail:` at `:88`, and that is honest. It is the throughput ceiling of the listener. Know it is there before anyone load-tests.

### 8.4 Worker crash orphans a running job (MEDIUM)

- `execute/6` does `ExCpn.Instance.start_link` (`lib/actuator/jobs.ex:503`) without trapping exits. An instance crash kills the worker.
- The pool restarts that worker, but `Jobs.recover/0` only runs on worker 1, and only while the `:persistent_term` flag is unset (`lib/actuator/jobs/worker.ex:30-35`).
- The job stays `running` and its version stays `retiring` until the next node restart.

The moduledoc acknowledges this ("a later worker crash must not set back runs other workers are still driving"). Nothing reaps it, though. Use a per-job owner, for example recovery keyed on a `worker_pid`/`node` column, or `Process.flag(:trap_exit, true)` and close the job in the worker.

### 8.5 The legacy admin path bypasses acceptance (MEDIUM)

`Transducers.create_transducer/1` and `update_transducer/2` (`lib/actuator/transducers.ex:43-88`) create, self-approve as `"system"` and deploy in one transaction. `Versions.unverified/1` exempts `author: "system"` from the dry-run and scenario requirement (`lib/actuator/versions.ex:124`), and `own_version` is waived for `system` (`:84`).

So the runtime admin form at `/admin/transducers/new` and `/edit` is an unauthenticated path that skips the dry-run and scenario requirements (PR-11/PR-14) and the self-approval rule. Meanwhile the authoring channel enforces them. This is two deploy paths with different rules. Either delete the legacy path or put it behind the same gates.

### 8.6 Principal identity is a form field

`RunsLive.Show` lets the viewer *choose* which principal to act as (`lib/actuator_web/live/runs_live/show.ex:20-26`), and the router states "No authentication" (`lib/actuator_web/router.ex:16-17`). `Principals.can?/2` therefore checks a name the client supplied. The capability model is real in the context and decorative at the edge. This is documented in ISSUES.md as a known shortcut. It is flagged here because the gate and restore logic above it is built as if identity were real.

### 8.7 Listener token is the merged `params` map (LOW/MEDIUM)

`TransducerController.actuate/2` builds the token with `Map.delete(params, "name")` (`lib/actuator_web/controllers/transducer_controller.ex:46`). Phoenix `params` merges the query string, the path params and the body. As a result:

- A query-string key becomes part of the detection token and its dedupe key.
- A body field literally named `name` is silently dropped.
- A detection whose body has `"type": "confirmation"` or `"type": "corroboration"` is routed to a different action.

Use `conn.body_params` and a dedicated envelope.

### 8.8 Smaller items

- `Jobs.queue_full?/0` is check-then-insert outside the lock (`lib/actuator/jobs.ex:358-361`). Capacity is advisory.
- Every enqueue wakes all N workers through PubSub (`lib/actuator/jobs/worker.ex:25`). Each one runs a claim query, and N-1 lose. That is fine at N=4.
- The gate loop re-reads three queries once a second as a fallback to PubSub (`lib/actuator/jobs/gate.ex:128`). That is acceptable.

## 9. Build and CI — POOR

- **There is no CI at all.** No `.github/`, `.gitlab-ci.yml` or any other pipeline exists. 360 tests, credo, sobelow and dialyzer run only when someone remembers.
- **The `quality` alias fails today.** `mix credo --strict` exits 30 with 70 findings. There is no `.credo.exs` to tune it, and dialyzer has never been run.
- The **`precommit` alias mutates instead of checking** (`mix.exs:126`). It runs `format`, not `format --check-formatted`, and `deps.unlock --unused`, which rewrites the lock. That is fine locally and wrong as a gate.
- **The release cannot migrate its database.** There is no `Actuator.Release` / `Ecto.Migrator` module (grep for `Migrator` in `lib/` and `rel/` returns nothing). `rel/Containerfile` ends in `bin/${RELEASE} start`. A fresh container boots against an empty `DATABASE_PATH`, and `Jobs.Worker` crashes on its first query. The moduledoc says this is intentional, but it leaves no supported way to migrate.
- `rel/Containerfile` builds on `debian:trixie-slim` with distro Elixir. That works, but it diverges from the house preference of Alpine for containers, and the Elixir/OTP version is set by whatever Debian ships. It has no `HEALTHCHECK`.
- `.gitignore` is mostly complete: databases, `tmp/`, `iris/`, `artifacts/` and `erl_crash.dump` are covered. `.elixir_ls/` and `.superpowers/` are absent from it and are only ignored by some global excludes file. They should be in the repo's `.gitignore`. An 8 MB `erl_crash.dump` from 2026-11-12 sits in the root.
- `.formatter.exs` is standard and `mix format --check-formatted` passes.

## 10. Documentation state — ADEQUATE

What is right:

- Every module has a `@moduledoc`.
- Public context functions carry `@doc` with PRD requirement ids (PR-xx / NFR-xx). That gives traceability most codebases never get.
- Comments explain *why* (lock ordering, fail-closed choices). They do not narrate what the code does.

What is stale:

- **`ISSUES.md`'s "PRD deviations" section describes a codebase that no longer exists.** It covers:
  - "No credential per caller" (`ISSUES.md:128`)
  - "Admin has no principals" (`:136`)
  - "Transducers are enabled on create, no versions, no approval" (`:146`)
  - "Journal is in-memory telemetry" (`:198`)
  - "Timeouts and retries are implicit" (`:182`)

  Each is marked **rewrite**, and all have since been built (callers, principals, versions, the SQLite hash-chained journal, binding `timeout_ms`). The file ships as an ex_doc extra (`mix.exs:85`).
- **`README.md`** says "one admin user" (`README.md:8`). The router says there is no authentication. The top diagram still says "else: job fails with that status", which predates reversal.
- **The `mix.exs` ex_doc `groups_for_modules`** reference `ActuatorWeb.PageHTML`, which does not exist. They also omit almost everything added in S1-S7: Journal, Versions, Authoring, Channel, Principals, Callers, Secrets, Scenarios, RunsLive and DeploymentsLive.
- `IrisUI.md` is an empty tracked placeholder. `docs/superpowers/plans/*.md` (7 files) are process artifacts sitting in the product docs tree.

## 11. Language-specific issues — POOR

- **`:global` misuse**, §8.1, is the headline bug. It also uses the default node list, so with `DNS_CLUSTER_QUERY` set it would become a cluster-wide lock. `Journal.serialized/1` correctly passes `[node()]`.
- **The `DocumentCache` index update is racy** (`lib/actuator/api_specs/document_cache.ex:63-68`). It reads `index()`, prepends and writes back with no serialization. Two concurrent misses can drop a key from the index. That `:persistent_term` entry is then never erased: a leak of a "tens of megabytes" document, and each `put`/`erase` triggers a global GC scan. Concurrent misses for the same source also both run the tens-of-seconds YAML decode. One `GenServer` or `:global.trans` around `put/2` fixes both problems.
- **N+1 queries:**
  - `RunsLive.Index.load/1` (`lib/actuator_web/live/runs_live/index.ex:18-29`) calls `Jobs.in_flight_action/1`, which loads the job's full journal, for every running job. It also calls `Gate.counts/1` (three queries) for every pending job. This happens for up to 200 rows, on every job broadcast, for every connected viewer.
  - `Jobs.Mttc.report/1` runs one journal query per confirmed job (`lib/actuator/jobs/mttc.ex:51,88-94`). It is called on every job event in `TransducerLive.Show` (`lib/actuator_web/live/transducer_live/show.ex:316`).
- **Unbounded reads:**
  - `Journal.verify_all/0` loads the entire journal table into memory (`lib/actuator/journal.ex:213-214`).
  - `Journal.for_version/2` loads all version entries for a transducer and filters by number in Elixir (`:144-151`).
  - `ChannelController.versions/2` and `DeploymentsLive.load_versions/1` return every version.
- ETS is public and named for `Journal.Rejections`, with a non-atomic read-modify-write (§2). Keys are bounded, because `name` is only recorded for transducers that exist.
- GenServer bottlenecks are absent. The queue is the table. Workers hold no backlog. The only serial point is the journal lock (§8.3), and it is deliberate.
- Process leaks: none found. Gate subscribe and unsubscribe are paired in `after` (`lib/actuator/jobs/gate.ex:83-104`). The ExCpn instance is unlinked and killed in `after` (`lib/actuator/jobs.ex:517-520`).

## 12. Frontend (LiveView) — ADEQUATE

Compliant with AGENTS.md:

- Every LiveView wraps its content in `<Layouts.app flash={@flash}>`.
- No inline `<script>`.
- `<.icon>`, `<.input>` and `to_form` are used throughout.
- The index pages for transducers, API specs and YANG modules use streams.
- The API spec form reads large documents with `start_async` (`lib/actuator_web/live/api_spec_live/form.ex:150`).

Violations and costs:

- **`RunsLive.Index` keeps up to 200 rows in assigns** and re-fetches all of them, plus the N+1 in §11, on every `{:job, ...}` message. That is a direct violation of the AGENTS.md "always use streams for collections" rule. It is also the most expensive page in the app under load. Use a stream with `stream_insert` of the changed job.
- **`TransducerLive.Show` keeps `:jobs` (50 rows) in assigns** and reloads jobs plus MTTC on every event for that transducer (`:316`).
- **`DeploymentsLive` polls every 5 s** (`lib/actuator_web/live/deployments_live.ex:16,90-93`) and does the remote HTTP pull synchronously inside the LiveView process. `Channel.Client` uses `receive_timeout: 15_000`, so a slow remote freezes the page for up to 15 s per tick. The `:runs` map (`:118-134`) accumulates every remote run subject ever seen and never prunes. Use `start_async` for the pull and cap or stream `:runs`.
- `Phoenix.HTML.raw(@projection.context_map)` (`lib/actuator_web/live/authoring_live.ex:317`) inlines SVG. The symbols are sanitized and re-serialized by `Catalog.sanitize_symbol/1` (`lib/actuator/authoring/catalog.ex:129-147`), so this is acceptable. Keep that invariant tested.
- Style is set inline (`style="color:var(--muted)"`) throughout, which is why CSP keeps `'unsafe-inline'` (`lib/actuator_web/router.ex:27-31`). It is documented in ISSUES.md.

---

## Prioritized fixes

1. **Fix the restore lock** (`lib/actuator/jobs.ex:262`). Lock on `{{Jobs, :restore, id}, self()}` with `[node()]`, and make the `restored` transition a conditional `update_all ... where status == "contained"`. Add a concurrent-restore test. It is a real double-actuation bug on the safety path.
2. **Restore the lock-order invariant.** Wrap `Versions.approve/2` and `Transducers.create_transducer/1` / `update_transducer/2` in `Journal.serialized/1` *outside* their `Repo.transaction`. Then the "as every other journaling write does" comment becomes true.
3. **Close or gate the legacy deploy path.** `system` self-approval with no dry run (`lib/actuator/transducers.ex:43-88`, `lib/actuator/versions.ex:84,124`) undercuts every control in PR-11/PR-14.
4. **Add CI** that runs `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix test`, `mix credo` (with a committed `.credo.exs` tuned to the house style) and `mix sobelow`. Build a dialyzer PLT once and run it.
5. **Add a release migration entry point** (`Actuator.Release.migrate/0`) and call it from the container start or document it.
6. **Reap orphaned `running` jobs after a worker crash** (§8.4).
7. **Pin the git dependencies** with `tag:` or `ref:`, especially `comn` (journal hashing) and `ex_cpn` (the engine). Drop the `~/github/vet` path dependency from the shared `mix.exs` or make it conditional on the directory existing. Commit or revert the dirty `mix.lock`.
8. **Fix the RunsLive and MTTC N+1s.** Convert `RunsLive.Index` to a stream with per-job `stream_insert`, and compute MTTC in one joined query.
9. **Move `DeploymentsLive.pull/1` to `start_async`** and bound `:runs`.
10. **Serialize `DocumentCache.put/2`** to stop the `persistent_term` leak.
11. **Use `conn.body_params` for the detection token** and stop overloading `"type"` in the body (§8.7).
12. **Add `Logger` calls** at the points where the system fails closed: journal write failure, `left_in_effect`, lineage refusal, recover.
13. **Use `Ecto.Enum` for `Job.status` and `Version.status`.**
14. **Housekeeping:**
    - Rewrite the ISSUES.md "PRD deviations" section against the current code.
    - Fix the README "one admin user" line and the top diagram.
    - Fix the ex_doc groups.
    - Delete the `Mailer` / `swoosh` code after confirming.
    - Delete `IrisUI.md` and the root `erl_crash.dump`.
    - Add `.elixir_ls/` and `.superpowers/` to `.gitignore`.
    - Extract the duplicated 503 helper and the "transducer name by id" query.
