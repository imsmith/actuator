# Dry Run, Scenarios, Approval Gates and Drawings (S5) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A version is accepted only when a recorded dry run has passed and its Gherkin scenarios pass against stubs; it cannot be approved without both; its drawings (the net and a context map) follow the session and ship with its artifacts.

**Architecture:** The dry run is the session's simulator with two additions: declared responses per operation and one action made to fail, so the result shows the outcome and the reversal path, and it is recorded on the version as a Tcl record. Scenarios are Gherkin features, inline in the policy document or composed from the catalog's `scenarios/` directory, parsed by a small parser of our own and evaluated by a fixed step vocabulary against the simulator, with no process, database or network. `Session.accept` refuses without both; `Versions.approve` refuses without the records and without a snapshot before every change. Drawings are SVG strings produced in Elixir from the net (the existing component) and from the session's callers and enforcement points (a new context map), with symbols from the catalog's `drawings/` directory, and are written among the artifacts.

**Tech Stack:** Elixir, existing `Authoring.{Document, Derive, Simulate, Session, Catalog}`, `ExCpn.Marking`, `Phoenix.LiveViewTest.rendered_to_string/1` for SVG strings, LiveView. No new dependencies.

**Spec:** `docs/prd.md` Draft 0.2: PR-11, PR-16 (scenarios and drawing elements), PR-14 (the gates), PR-18, PR-17 (artifacts gain scenarios and drawings), NFR-07, NFR-08, §11.2. §11.1 (a Gherkin runner over the PRD's own scenarios in CI) is a release criterion, not this slice.

## Decisions taken in this plan

| ID | Decision | Alternative not taken | Task |
|---|---|---|---|
| S5-1 | Our own Gherkin parser: `Feature`, `Scenario`, `Given/When/Then/And/But`, `"""` doc strings, `\|` tables, `#` comments, `@tags`. No Background, Outline or Rule in Release 1. | A hex Gherkin or Cucumber dependency. | 1 |
| S5-2 | Scenarios are evaluated against the simulator, pure. The step vocabulary is fixed (Task 3) and names actions by name or position (`the first action`, `the last action`), so catalog scenarios are generic and inline ones specific. | Running scenarios through the real job runner with Req stubs. | 3 |
| S5-3 | The policy document gains two blocks: ```` ```scenario NAME ```` with a Gherkin scenario body, and ```` ```scenarios ```` listing catalog feature stems to include. | Scenarios only in the catalog. | 1 |
| S5-4 | The dry run record is the nominal run plus one failure preview per change action, stored on the version as a Tcl record and written as `dry-run.tcl`. Scenario results are stored beside it. | A `dry_runs` table. | 2, 4 |
| S5-5 | A version authored by `system` (the legacy upload and form paths, S4-7) is exempt from the dry run and scenario gates; the snapshot gate applies to all. | Removing the legacy paths. | 4 |
| S5-6 | Drawings are SVG strings made in Elixir; the net reuses `ActuatorWeb.NetDiagram`. The context map places callers left, the transducer centre, one enforcement point per API spec right, with a symbol from `catalog/drawings/<spec>.svg` when one exists. | D2 as a renderer binary. | 5 |

## Global Constraints

- Everything in Elixir. Scenario results and dry run records are Tcl word lists; Gherkin is the scenario text format the spec names.
- Scenario and dry run evaluation never sends a request, opens a process, or touches the database: `Session.evaluate/2` stays pure and answers within NFR-08.
- Acceptance and approval refusals name what is missing: `"a dry run and its scenarios are required"`, `"scenario NAME failed at: STEP"`, `"action NAME changes configuration without a snapshot"`.
- Drawings and scenarios are regenerated on every evaluation and written with the artifacts; `Artifacts.load/1` reads them back so the round trip (PR-17) still holds.
- `mix precommit` clean at every commit. Authoring tests follow `test/actuator/authoring/accept_test.exs`.

## Review Focus

1. A scenario step the vocabulary does not know, or a doc string that is not JSON. Expected: the scenario fails at that step with a message naming the step text and the vocabulary is listed in the Scenarios tab; nothing raises. Test in Task 3.
2. A dry run where an action's template has an unfilled slot, or the chosen failure is an `observe` action with nothing to reverse. Expected: the dry run does not pass and names the slot; failing an observe shows no reversal and the run `failed`. Test in Task 2.
3. A catalog `.feature` file that does not parse, or a document listing a scenario stem the catalog lacks. Expected: a diagnostic naming the file or stem; the rest of the catalog and the other scenarios still evaluate. Test in Task 1.
4. Approval of a version whose scenarios passed at acceptance but whose spec was superseded since (S4). Expected: approval checks the stored records, not a re-run; deploy's manifest check (S4) catches the content change. Test in Task 4.
5. A context map with no API spec yet, or ten specs. Expected: a map with the caller and the transducer only; ten enforcement points laid out without overlap and the SVG still valid. Test in Task 5.

---

## File map

Create:

- `lib/actuator/scenarios/gherkin.ex` — parser
- `lib/actuator/scenarios/runner.ex` — step vocabulary and evaluation
- `lib/actuator/authoring/dry_run.ex` — the recorded dry run and its Tcl form
- `lib/actuator/drawings.ex` — net and context map SVG
- migration `versions_dry_run_scenarios`
- `catalog/scenarios/change-refused.feature`, `catalog/scenarios/every-action-fires.feature`, fixtures copies under `test/support/fixtures/catalog/scenarios/`
- tests named per task

Modify:

- `lib/actuator/authoring/{document,catalog,derive,simulate,session}.ex`, `lib/actuator/versions.ex`, `versions/version.ex`, `lib/actuator/artifacts.ex`, `lib/actuator_web/live/authoring_live.ex`, `lib/actuator_web/live/deployments_live.ex`, `README.md`

---

### Task 1: Gherkin parser, scenario blocks and the scenario catalog — PR-16, S5-1, S5-3

**Files:**
- Create: `lib/actuator/scenarios/gherkin.ex`
- Modify: `lib/actuator/authoring/document.ex`, `lib/actuator/authoring/catalog.ex`, `lib/actuator/authoring/derive.ex` (diagnostics)
- Create: `catalog/scenarios/change-refused.feature`, `catalog/scenarios/every-action-fires.feature`, same two under `test/support/fixtures/catalog/scenarios/`
- Test: `test/actuator/scenarios/gherkin_test.exs`, additions to `test/actuator/authoring/document_test.exs` and `catalog_test.exs`

**Interfaces:**
- Produces:
  - `Actuator.Scenarios.Gherkin.parse(text) :: {:ok, Feature.t()} | {:error, {line, String.t()}}` with structs `Feature{name, tags, scenarios}`, `Scenario{name, tags, steps, line}`, `Step{keyword :: "Given"|"When"|"Then", text, docstring :: String.t() | nil, table :: [[String.t()]], line}`. `And`/`But` take the previous step's keyword. A file with no `Feature:` line is an error; a step before any `Scenario:` is an error.
  - `Document` gains `scenarios :: [%{name, body, line}]` from ```` ```scenario NAME ```` blocks (body is the Gherkin steps, no `Scenario:` line needed; the block name is the scenario name) and `scenario_refs :: [String.t()]` from one ```` ```scenarios ```` block, one stem per line.
  - `Catalog` gains `scenarios :: %{stem => Feature.t()}` loaded from `scenarios/*.feature`; a file that does not parse goes to `skipped`.
  - `Derive.scenarios(doc, catalog) :: [Scenario.t()]` — inline blocks as scenarios (parsed as `"Feature: inline\nScenario: NAME\n" <> body`) followed by every scenario of each referenced catalog feature, in document order. `Derive.diagnostics/3` adds `"scenarios: no catalog feature named STEM"` and `"scenario NAME line L: MSG"` for an inline body that does not parse.
  - Catalog files:
    - `every-action-fires.feature`: `Scenario: Every action fires on the sample detection` — `When the version runs` / `Then every action fires` / `And the run is succeeded`.
    - `change-refused.feature`: `Scenario: A later change is refused and the network is put back` — `Given the last action answers 409` / `When the version runs` / `Then the run is reversed` / `And every earlier action is set back`.

- [ ] **Step 1: Write the failing tests**

```elixir
test "parses features with doc strings, tables, And/But and tags" do
  {:ok, f} = Gherkin.parse("""
  @smoke
  Feature: Lamps
    # a comment
    Scenario: On
      Given a detection
        \"\"\"
        {"device": "lamp-1"}
        \"\"\"
      When the version runs
      Then action first fires
      And action second fires
      But the run is not reversed
    Scenario: Table
      Given lamp setState answers 409
        | code | 409 |
  """)
  assert f.name == "Lamps" and f.tags == ["smoke"]
  [on, table] = f.scenarios
  assert [%Step{keyword: "Given", docstring: ~s({"device": "lamp-1"})}, %Step{keyword: "When"}, %Step{keyword: "Then"}, %Step{keyword: "Then", text: "action second fires"}, %Step{keyword: "Then", text: "the run is not reversed"}] = on.steps
  assert [%Step{table: [["code", "409"]]}] = table.steps
end

test "a step before a scenario and a missing Feature line are errors" do
  assert {:error, {1, _}} = Gherkin.parse("Scenario: x\n")
  assert {:error, {2, _}} = Gherkin.parse("Feature: f\n  Given x\n")
end
```

Document: a ```` ```scenario Refused ```` block yields `%{name: "Refused", body: _}`; ```` ```scenarios ```` with two lines yields two refs. Catalog: the fixtures dir loads two scenarios; a `broken.feature` lands in `skipped`. Derive: an unknown stem is a diagnostic and the known ones still resolve.

- [ ] **Step 2: Run** — `mix test test/actuator/scenarios test/actuator/authoring` — FAIL.
- [ ] **Step 3: Implement** per Interfaces. The parser is line based: trim, classify by prefix, collect doc string lines verbatim between `"""` fences (dedented by the fence's indent), split table rows on `|`.
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** — `git commit -m "Scenarios: a Gherkin parser, scenario blocks in the document, a scenario catalog"`

---

### Task 2: The dry run — PR-11, S5-4

**Files:**
- Modify: `lib/actuator/authoring/simulate.ex`
- Create: `lib/actuator/authoring/dry_run.ex`
- Test: `test/actuator/authoring/dry_run_test.exs`

**Interfaces:**
- Produces:
  - `Simulate.run(net, resolved, sample, opts \\ [])` — `opts[:responses] :: %{{spec, operation} => {status :: integer, body :: map}}` (default: every operation answers `200` with the template's response stand-in), `opts[:fail] :: action_name | nil` (that action's operation answers `409 %{"error" => "refused"}` unless `responses` says otherwise). `result` gains `outcome :: :succeeded | :failed | :reversed`, `failed :: action_name | nil`, `reversed :: [action_name]` (newest first, the change actions completed before the failure that have a snapshot), `left_in_effect :: [action_name]` (completed change actions without a usable reversal). A `Step` gains `status :: integer` and `response :: map | nil`. The rules mirror `Actuator.Jobs`: a non-2xx on a change action after its snapshot is a refusal, so that action is not set back; earlier completed change actions are; an action with `unfilled` slots makes the run `failed` at that step with nothing sent after it.
  - `Actuator.Authoring.DryRun.record(projection) :: record` where `record :: %{passed? :: boolean, nominal :: Simulate.result(), previews :: %{action_name => Simulate.result()}, reasons :: [String.t()]}` — nominal is `Simulate.run/4` with no failure; previews is one run per change action with `fail: name`; `passed?` is nominal `:succeeded` with no `unfilled` anywhere; `reasons` names each unfilled slot as `"action NAME: slot SLOT is unbound"`.
  - `DryRun.encode(record) :: String.t()` — Tcl, one command per line: `passed yes|no`, `fired ACTION METHOD PATH STATUS` per nominal step, `preview ACTION reversed {A B} left {C}` per preview, `reason {TEXT}`. `DryRun.decode(text) :: {:ok, %{passed?: boolean}} | {:error, String.t()}` reads back only what the gates need.

- [ ] **Step 1: Write the failing tests** (the two-lamp document from the README as the fixture document, with the lamp catalog fixture)

```elixir
test "a nominal dry run fires every action and sends nothing" do
  r = Simulate.run(p.net, p.templates, p.sample)
  assert r.outcome == :succeeded and Enum.map(r.fired, & &1.transition) == ["first", "second"]
  assert Enum.all?(r.fired, &(&1.status == 200))
end

test "failing the second action reverses the first" do
  r = Simulate.run(p.net, p.templates, p.sample, fail: "second")
  assert r.outcome == :reversed and r.failed == "second" and r.reversed == ["first"]
  assert Enum.find(r.fired, &(&1.transition == "second")).status == 409
end

test "an unfilled slot fails the dry run and is named" do
  record = DryRun.record(projection_with_unbound_slot)
  refute record.passed?
  assert ["action first: slot state is unbound"] = record.reasons
end

test "failing an observe action reverses nothing and the run fails" ...
test "the record round-trips through Tcl" do
  record = DryRun.record(p)
  assert {:ok, %{passed?: true}} = record |> DryRun.encode() |> DryRun.decode()
  assert DryRun.encode(record) =~ ~r/^fired first PUT \/devices\/example-device\/state 200$/m
end
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement** per Interfaces.
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** — `git commit -m "Dry run: declared responses, one action made to fail, the reversal path; recorded as Tcl"`

---

### Task 3: The scenario runner — PR-16, PR-11, S5-2

**Files:**
- Create: `lib/actuator/scenarios/runner.ex`
- Modify: `lib/actuator/authoring/session.ex` (`Projection` gains `scenarios :: [Runner.result()]`, `dry_run :: DryRun.record()`)
- Test: `test/actuator/scenarios/runner_test.exs`, additions to `test/actuator/authoring/session_test.exs`

**Interfaces:**
- Produces:
  - `Runner.run(Scenario.t(), Projection.t()) :: result` with `result :: %{name, status :: :passed | :failed, failed_step :: Step.t() | nil, message :: String.t() | nil, outcome :: Simulate.result() | nil}`.
  - `Runner.vocabulary() :: [String.t()]` — the step patterns below, for the UI.
  - Steps (exact text patterns; `ACTION` is an action name, `the first action`, `the last action` or `action N`):
    - `Given a detection` + JSON doc string → replaces the sample token.
    - `Given the detection has FIELD VALUE` → sets one field.
    - `Given SPEC OPERATION answers STATUS` [+ JSON doc string body] → declared response.
    - `Given ACTION answers STATUS` → the same, by action.
    - `When the version runs` → `Simulate.run/4` with the collected responses; `fail` is derived: the first action whose declared status is not 2xx.
    - `Then ACTION fires` / `Then ACTION does not fire`
    - `Then every action fires`
    - `Then ACTION sends METHOD PATH`
    - `Then the request of ACTION has FIELD VALUE` (body or query, string compare)
    - `Then the run is succeeded|failed|reversed` / `Then the run is not reversed`
    - `Then ACTION is set back` / `Then every earlier action is set back` (every change action before the failed one is in `reversed`)
    - `Then nothing is set back`
  - An unknown step fails the scenario with `message: "no such step: TEXT"`; a `Then` before `When` fails with `"the version has not run"`; a doc string that is not JSON fails with `"not JSON: ..."`.
  - `Session.evaluate/2` computes `scenarios` via `Derive.scenarios/2` and `Runner.run/2`, and `dry_run` via `DryRun.record/1`, when the net parses; otherwise both are empty/nil.

- [ ] **Step 1: Write the failing tests**

```elixir
test "the catalog scenarios pass on the two-lamp document" do
  [every, refused] = p.scenarios
  assert %{status: :passed} = every and %{status: :passed} = refused
end

test "an inline scenario can fail an action and check the reversal" do
  p = evaluate(two_lamps <> "\n```scenario Second refused\nGiven second answers 409\nWhen the version runs\nThen the run is reversed\nAnd first is set back\nAnd second sends PUT /devices/example-device/state\n```\n")
  assert [%{status: :passed, name: "Second refused"}] = Enum.filter(p.scenarios, &(&1.name == "Second refused"))
end

test "an unknown step, a Then before When, and a non-JSON doc string each fail with a message" do
  assert %{status: :failed, message: "no such step: the moon is full"} = run_steps(["Given the moon is full"])
  assert %{status: :failed, message: "the version has not run"} = run_steps(["Then first fires"])
  assert %{status: :failed, message: "not JSON" <> _} = run_steps([{"Given a detection", "{nope"}])
end

test "a failing assertion names the step" do
  assert %{status: :failed, failed_step: %{text: "second does not fire"}} = run_steps(["When the version runs", "Then second does not fire"])
end
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement** per Interfaces. Step matching is a list of `{regex, fun}`; ACTION resolution is one helper over the document's actions.
- [ ] **Step 4: Run** `mix test` — PASS; check `evaluate` of the two-lamp document stays under 1 s (`elapsed_ms`).
- [ ] **Step 5: Commit** — `git commit -m "Scenarios: a fixed step vocabulary evaluated against the simulator; the session carries results and the dry run"`

---

### Task 4: The gates — PR-11, PR-14, S5-5

**Files:**
- Modify: `lib/actuator/authoring/session.ex` (`accept/4`), `lib/actuator/versions.ex` (`approve/2`), `lib/actuator/versions/version.ex`, migration `versions_dry_run_scenarios`, `lib/actuator_web/live/deployments_live.ex` (refusal messages)
- Test: additions to `test/actuator/authoring/accept_test.exs`, `test/actuator/principals_test.exs`

**Interfaces:**
- Produces:
  - `transducer_versions` gains `dry_run :text` (Tcl, `DryRun.encode/1`), `scenarios :text` (the Gherkin of every scenario the version was accepted with, one `Feature: <transducer> version N` with each scenario), `scenario_results :text` (Tcl, one `scenario {NAME} passed|failed {MESSAGE}` per line).
  - `Session.accept/4` refuses `{:error, ["a dry run and its scenarios are required"]}` when `projection.dry_run` is nil or not passed (the dry run reasons follow in the list), and `{:error, ["scenario NAME failed at: STEP TEXT (MESSAGE)"]}` for the first failing scenario. On success the three columns are set from the projection. `Versions.create_draft/3` accepts them in `attrs`.
  - `Versions.approve/2` adds, before the principal checks: `{:error, {:unverified, reasons}}` when `dry_run` is nil, does not decode as passed, or any `scenario_results` line is `failed`, unless `author == "system"`; `{:error, {:no_snapshot, action}}` when any binding has `effect in ["tighten", "relax"]` and no `snapshot_operation_id` (the runtime path, since the authoring path already validates this). The deployments page shows both as flashes naming the reason.
  - `Scenarios.Gherkin.encode(feature_name, [Scenario.t()]) :: String.t()` — the inverse of parse, for the `scenarios` column and the artifacts.

- [ ] **Step 1: Write the failing tests**

```elixir
test "accept is refused without a passing dry run and names the reason" do
  p = Session.evaluate(two_lamps_with_unbound_state, c)    # one slot unbound → dry run not passed
  assert {:error, ["a dry run and its scenarios are required", "action first: slot state is unbound"]} = Session.accept(p, "lights", c, author: "alice")
end

test "accept is refused when a scenario fails" do
  p = Session.evaluate(two_lamps <> "\n```scenario Never\nWhen the version runs\nThen first does not fire\n```\n", c)
  assert {:error, ["scenario Never failed at: first does not fire" <> _]} = Session.accept(p, "lights", c, author: "alice")
end

test "an accepted version carries its dry run, scenarios and results" do
  {:ok, v} = Session.accept(Session.evaluate(two_lamps, c), "lights", c, author: "alice")
  assert v.dry_run =~ "passed yes" and v.scenarios =~ "Scenario: Every action fires" and v.scenario_results =~ "passed"
end

test "approval needs the records unless system authored it" do
  {:ok, v} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, "alice")
  assert {:error, {:unverified, _}} = Versions.approve(v, "bob")
  {:ok, s} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, "system")
  assert {:ok, _} = Versions.approve(s, "bob")
end

test "approval is refused when a change has no snapshot" do
  ... a version with a tighten binding whose snapshot_operation_id was nulled by SQL ...
  assert {:error, {:no_snapshot, "handle"}} = Versions.approve(v, "bob")
end
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement** per Interfaces (`mix ecto.gen.migration versions_dry_run_scenarios`).
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** — `git commit -m "Gates: accept needs a passing dry run and scenarios; approve needs the records and a snapshot before every change"`

---

### Task 5: Drawings and artifacts — PR-18, PR-17, S5-6

**Files:**
- Create: `lib/actuator/drawings.ex`
- Modify: `lib/actuator/authoring/catalog.ex` (`drawings :: %{stem => svg_symbol_text}` from `drawings/*.svg`), `lib/actuator/artifacts.ex`, `lib/actuator/authoring/session.ex` (`Projection` gains `context_map :: String.t()`)
- Create: `catalog/drawings/caller.svg`, `catalog/drawings/lamp.svg` (simple symbols), fixture copies
- Test: `test/actuator/drawings_test.exs`, additions to `test/actuator/artifacts_test.exs`

**Interfaces:**
- Produces:
  - `Drawings.net_svg(ExCpn.Net.t(), bindings :: %{transition => label}) :: String.t()` — `ActuatorWeb.NetDiagram.net/1` rendered with `Phoenix.LiveViewTest.rendered_to_string/1`, with `id="net"`.
  - `Drawings.context_svg(%{transducer: name, callers: [String.t()], enforcement_points: [%{name, base_url, actions: [action_name]}], symbols: %{stem => svg}}) :: String.t()` — `viewBox` sized to the content, one box per caller on the left (Release 1: one caller, `"caller"`), the transducer in the middle labelled `name`, one box per enforcement point on the right labelled `name` and its host, an arrow per action from the transducer to its point labelled with the action name; a symbol from `symbols[name]` is inlined above the label when present. Output is a single `<svg>` root with no script.
  - `Session.evaluate/2` sets `context_map` from the projection's templates (spec name, base_url from the catalog document's `servers[0].url`).
  - `Artifacts.bundle/2` adds `drawings/net.svg`, `drawings/context.svg`, `scenarios/<transducer>.feature` (the version's `scenarios` column) and `dry-run.tcl` (the `dry_run` column), and `scenario-results.tcl`; the manifest gains one `drawing NAME SHA256` line per drawing. `Artifacts.load/1` returns `scenarios`, `dry_run`, `scenario_results` texts; `Versions.import/2` stores them.
  - Round trip: after import, `bundle(v2)` equals `bundle(v)` outside the manifest, drawings included.

- [ ] **Step 1: Write the failing tests**

```elixir
test "the context map shows one enforcement point per spec and follows the session" do
  p = evaluate(two_lamps)
  assert p.context_map =~ "<svg" and count(p.context_map, "class=\"enforcement-point\"") == 1
  p2 = evaluate(two_lamps_plus_dns_action)   # a second spec in the fixture catalog, `dns.json`
  assert count(p2.context_map, "class=\"enforcement-point\"") == 2 and p2.context_map =~ "dns"
end

test "a session with no spec draws the caller and the transducer only" ...
test "ten enforcement points do not overlap" do
  svg = Drawings.context_svg(%{transducer: "t", callers: ["caller"], enforcement_points: ten, symbols: %{}})
  ys = Regex.scan(~r/class="enforcement-point" .* y="(\d+)"/, svg) |> Enum.map(&String.to_integer(List.last(&1)))
  assert ys == Enum.sort(ys) and Enum.chunk_every(ys, 2, 1, :discard) |> Enum.all?(fn [a, b] -> b - a >= 60 end)
end

test "artifacts include drawings, scenarios and the dry run, and round-trip" do
  {:ok, v} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)
  assert File.exists?(Path.join(dir, "drawings/net.svg")) and File.exists?(Path.join(dir, "drawings/context.svg"))
  assert File.read!(Path.join(dir, "scenarios/lights.feature")) =~ "Scenario:"
  assert File.read!(Path.join(dir, "dry-run.tcl")) =~ "passed yes"
  ... delete, load, import, compare bundles outside the manifest ...
end
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement** per Interfaces. Add `test/support/fixtures/catalog/specs/dns.json` (a minimal OpenAPI 3 document with one `PUT /zones/{zone}/sinkhole` operation `sinkhole` and `GET /zones/{zone}` operation `getZone`, server `http://dns.test`).
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** — `git commit -m "Drawings: the net and a context map as SVG, regenerated with the session and shipped with the artifacts"`

---

### Task 6: The session shows it — PR-01, PR-11, NFR-07

**Files:**
- Modify: `lib/actuator_web/live/authoring_live.ex`
- Test: additions to `test/actuator_web/live/authoring_live_test.exs`

**Interfaces:**
- Produces: three tabs after Simulation: `Dry run` (`#authoring-dry-run`: a `<select id="dry-run-fail">` over the change actions plus `none`; the chosen preview's fired steps with status, the reversal list, `left_in_effect`, the reasons when not passed), `Scenarios` (`#authoring-scenarios`: one row per result with name, status and the failing step and message; a collapsed `<details id="scenario-vocabulary">` listing `Runner.vocabulary/0`), `Drawings` (`#authoring-context-map` with the context map inline). The Accept button is disabled unless `dry_run.passed?` and every scenario passed, and its title says why. Tab counts: Scenarios shows `passed/total`.

- [ ] **Step 1: Write the failing tests**: mount with the starting document; `has_element?(view, "#authoring-scenarios", "Every action fires")`; selecting `second` in `#dry-run-fail` renders `reversed first`; editing the document to break a scenario disables `#authoring-accept`; `#authoring-context-map svg` present.
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement**.
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** — `git commit -m "Authoring session: dry run, scenarios and drawings tabs; accept gated"`

---

### Task 7: README — §11.2

- [ ] **Step 1: Run** the authoring node, author the two-lamp policy, read the Scenarios and Dry run tabs, add an inline scenario that fails and watch Accept disable, fix it, accept, look at the artifacts directory (`drawings/`, `scenarios/`, `dry-run.tcl`), approve as bob (then show the refusal for a `system`-free draft without records via `Versions.approve` in `iex` or the deployments page). Write "Demo: prove it before you ship it" from what happened, and update "What exists today".
- [ ] **Step 2: `mix precommit`.** Commit — `git commit -m "README: dry run, scenarios, gates and drawings"`

---

## Self-review

- PR-11 scenarios: preview (Task 2), preview reversal (Task 2), acceptance requires both (Task 4). PR-16 scenario scenarios: compose from catalog (Task 1), scenarios are part of acceptance (Task 4). PR-14: separation of duties (S4), no approval without snapshot (Task 4), dry run and scenarios (Task 4). PR-18: context map follows the session (Task 5), drawings ship (Task 5). PR-17: artifacts gain scenarios and drawings (Task 5). NFR-07 in the session and the artifacts (Tasks 5, 6); the run page already draws the net. NFR-08: Task 3 Step 4 checks the elapsed time.
- Names: `Gherkin.parse/1`, `Gherkin.encode/2`, `Feature`, `Scenario`, `Step`; `Simulate.run/4` opts `:responses`, `:fail`; `DryRun.record/1`, `encode/1`, `decode/1`; `Runner.run/2`, `vocabulary/0`; `Drawings.net_svg/2`, `context_svg/1`; projection fields `scenarios`, `dry_run`, `context_map`; version columns `dry_run`, `scenarios`, `scenario_results`.
- Not in this slice: the Gherkin runner over the PRD's own scenarios (§11.1); recorded responses from a journal; Background, Outline and Rule in Gherkin; caller identity in the context map beyond one `caller` box (PR-02 is S6).
