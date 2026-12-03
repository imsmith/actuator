# Authoring Environment S1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An author types a policy document; the page shows, live, the policy statement, the data model, the action model as text and diagram, the filled templates, the simulated run and the diagnostics; accepting it yields a running transducer that drives the lamp demo.

**Architecture:** One pure function, `Actuator.Authoring.Session.evaluate/2`, turns a document plus a catalog into a `Projection`, re-run on every edit (the xm-workbench loop). Documents are Markdown with three fenced block kinds; the catalog is a directory of files; templates are derived from OpenAPI operations and filled from the trigger (PRD D3). A LiveView page shows the projection with the existing net diagram. Accepting writes the generated YANG module, net and slot-bound bindings into the existing contexts, so the colocated Actuator runs it.

**Tech Stack:** Elixir, Phoenix 1.8 LiveView, ex_cpn (parse, validate, `Marking.run`), ex_yang (parse, encode), existing `ApiSpecs`, `YangModules`, `Transducers`, `Layout`, `NetDiagram`, gos-ui components. No new dependencies. No D2 in S1: the existing `Layout` draws the net.

**Spec:** `docs/prd.md` Draft 0.2, §1, §3, §4, PR-01, PR-03, PR-16 (specs, terms, actions), NFR-07, NFR-08, D1 to D3, D6, D10. Reference material, not code sources: `~/github/xm-workbench`, `~/github/visual`.

## Global Constraints

- Everything in Elixir. The two prototypes are read, never called, vendored or ported.
- The authoring environment is colocated with Actuator in this repo for S1 (PRD §1.2 colocated case), in its own namespaces `Actuator.Authoring` and `ActuatorWeb.AuthoringLive`, so the S4 split into a second release moves files, not code.
- No YAML or JSON for configuration or stored data. Catalog action files and binding slot maps are Tcl word lists parsed with `ExCpn.Tcl`. OpenAPI documents in the catalog may be JSON or YAML because that is their native format.
- No language model anywhere (D2 in PRD §10).
- Diagnostics use the fixed strings in Task 4 and nothing else. No "error", "missing", "invalid", "broken" (visual's no-verdict rule).
- The session answers an edit in under one second (NFR-08). Evaluation is a pure function with no process, no database read, no network.
- Every net is shown as text and as the diagram from the same `ExCpn.Net` (NFR-07).
- `mix precommit` clean at every commit. Tests use `Actuator.DataCase` or `ActuatorWeb.ConnCase`; LiveView tests assert on element ids.
- Markdown written to README is lint-clean: language tag on every fence, blank lines around fences and lists.

## Review Focus

1. A document whose fence is unterminated, or whose block header is a kind the grammar does not know. Expected: the known blocks still evaluate, one diagnostic names the line, nothing raises. Test in Task 3.
2. An action that names a slot the operation does not have, or a trigger field no action uses. Expected: a diagnostic for the slot, a fact line for the unused field, the net still generates. Test in Task 4.
3. Two actions with the same name, or an action named like a reserved place (`inbox`, `done`). Expected: a diagnostic, and the net never contains duplicate transition names. Test in Task 4.
4. A catalog directory that is absent, empty, or holds a spec that does not parse. Expected: the session evaluates with "spec X is not in the catalog" diagnostics, and the catalog loader reports the bad file by name without dropping the others. Test in Task 1.
5. Accepting a document twice under one name. Expected: the second accept is refused with the changeset error on name, nothing half-written. Test in Task 8.

---

## File map

Create:

- `catalog/specs/lamp.json`, `catalog/terms/actuator-terms.yang`, `catalog/actions/lamp-set-state.action` — the seed catalog (D6, D10: one repository, directories per kind; `scenarios/` and `drawings/` exist and are empty in S1)
- `lib/actuator/authoring.ex` — `@moduledoc` for the context, nothing else
- `lib/actuator/authoring/catalog.ex` — load a catalog directory
- `lib/actuator/authoring/template.ex` — templates from operations, filling, narrowing
- `lib/actuator/authoring/document.ex` — parse a policy document
- `lib/actuator/authoring/derive.ex` — statement, terms, YANG, net, diagnostics
- `lib/actuator/authoring/simulate.ex` — run the net on a sample trigger, render requests
- `lib/actuator/authoring/session.ex` — `evaluate/2`, `accept/3`, `Projection` struct
- `lib/actuator_web/live/authoring_live.ex` — the page
- `priv/repo/migrations/<ts>_add_slots_to_bindings.exs`
- `test/actuator/authoring/{catalog,template,document,derive,simulate,session}_test.exs`
- `test/actuator_web/live/authoring_live_test.exs`
- `test/support/fixtures/catalog/**` — a copy of the seed catalog plus one unparsable spec

Modify:

- `demo/lamp.tcl` — the OpenAPI document declares its parameters and request body
- `lib/actuator/transducers/binding.ex`, `lib/actuator/transducers.ex`, `lib/actuator/transducers/action.ex` — slot-bound bindings render through a template
- `lib/actuator_web/router.ex`, `lib/actuator_web/components/layouts.ex` — route and nav entry
- `config/config.exs`, `config/test.exs` — catalog path
- `README.md` — the authoring walkthrough replaces the paste-the-source steps

## The document grammar (fixed here, used by Tasks 3 to 8)

A policy document is Markdown. Its first `#` heading is the policy name. Prose is the author's words and is carried into the statement verbatim as its first sentence. Three fenced block kinds, by info string:

````markdown
# Lights

When the SOC says a lamp should change, set it.

```trigger
device: device-id
state: lamp-state
```

```term lamp-state
type enumeration { enum on; enum off; }
```

```action set
fire lamp setState
id: $device
```
````

- `trigger`: one `field: term` per line. The only trigger block; a second is a diagnostic.
- `term NAME`: the body is one YANG `type` statement, verbatim. Defines a term local to the document. A catalog term of the same name is shadowed.
- `action NAME`: first line `fire SPEC OPERATION_ID`, or `use CATALOG_ACTION` to pull a catalog action file whose body has the same shape. Remaining lines `slot: $field` bind a template slot to a trigger field. A slot with no line binds to the trigger field of the same name when one exists.

Actions fire in document order as a chain: `inbox` to `after-NAME` to the next action, the last producing `done`.

---

### Task 1: Seed catalog and loader

**Files:**
- Create: `catalog/specs/lamp.json`, `catalog/terms/actuator-terms.yang`, `catalog/actions/lamp-set-state.action`, `catalog/scenarios/.keep`, `catalog/drawings/.keep`
- Create: `lib/actuator/authoring.ex`, `lib/actuator/authoring/catalog.ex`
- Create: `test/support/fixtures/catalog/` (copy of `catalog/` plus `specs/broken.json` containing `{"openapi": "3.0.3"}` with no paths)
- Test: `test/actuator/authoring/catalog_test.exs`
- Modify: `demo/lamp.tcl` (the `openapi` proc), `config/config.exs`, `config/test.exs`

**Interfaces:**
- Produces:
  - `%Actuator.Authoring.Catalog{path: String.t(), specs: %{String.t() => map()}, terms: %{String.t() => ExYang.Model.Typedef.t()}, actions: %{String.t() => String.t()}, skipped: [{Path.t(), String.t()}]}`
  - `Catalog.load(path :: Path.t()) :: Catalog.t()` — never raises; unreadable or unparsable files go in `skipped` as `{path, reason}`.
  - `Catalog.update(path) :: :ok | {:error, String.t()}` — runs `git -C path pull --ff-only`; `{:error, output}` when git exits non-zero or `path` is not a repository.
  - `Catalog.spec_name(path) :: String.t()` — the file stem.
  - `Catalog.default_path() :: Path.t()` — `Application.fetch_env!(:actuator, Actuator.Authoring)[:catalog_path]`.

- [ ] **Step 1: Rewrite the lamp OpenAPI document in `demo/lamp.tcl` so `setState` declares `{"name":"id","in":"path","required":true,"schema":{"type":"string"}}` and a `requestBody` with `required: true`, `content.application/json.schema` of `{"type":"object","required":["state"],"properties":{"state":{"type":"string","enum":["on","off"]}}}`; `getDevice` declares the same path parameter. Copy the resulting document, with `servers[0].url` set to `http://localhost:4100`, to `catalog/specs/lamp.json`.**

- [ ] **Step 2: Write `catalog/terms/actuator-terms.yang`:**

```yang
module actuator-terms {
  namespace "urn:actuator:terms";
  prefix at;
  import ietf-inet-types { prefix inet; }
  typedef device-id { type string; description "An identifier the enforcement point assigned."; }
  typedef address { type inet:ip-prefix; description "An address always carries its netmask."; }
  typedef hostname { type inet:domain-name; }
  typedef lamp-state { type enumeration { enum on; enum off; } }
}
```

Check first whether `ExYang.parse/1` accepts an `import` of a module it has not seen; if it does not, drop the import and write `address` as `type string { pattern '.+/[0-9]+'; }` and record that in the typedef's description. The test in Step 4 fixes the four names, not the bodies.

- [ ] **Step 3: Write `catalog/actions/lamp-set-state.action`:**

```text
fire lamp setState
id: $device
state: $state
```

- [ ] **Step 4: Write the failing tests**

```elixir
defmodule Actuator.Authoring.CatalogTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.Catalog
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  test "loads specs, terms and actions by name" do
    c = Catalog.load(@fixtures)
    assert %{"paths" => _} = c.specs["lamp"]
    assert Map.keys(c.terms) |> Enum.sort() == ["address", "device-id", "hostname", "lamp-state"]
    assert c.actions["lamp-set-state"] =~ "fire lamp setState"
  end

  test "a spec without paths is skipped by name and the rest load" do
    c = Catalog.load(@fixtures)
    assert Enum.any?(c.skipped, fn {p, _} -> String.ends_with?(p, "specs/broken.json") end)
    assert Map.has_key?(c.specs, "lamp")
  end

  test "an absent directory loads as empty" do
    c = Catalog.load("/nonexistent/catalog")
    assert c.specs == %{} and c.terms == %{} and c.actions == %{}
  end

  test "update on a non-repository returns an error" do
    assert {:error, _} = Catalog.update(@fixtures)
  end
end
```

- [ ] **Step 5: Run `mix test test/actuator/authoring/catalog_test.exs`; expected: fails, module undefined**

- [ ] **Step 6: Implement `Catalog` per the Interfaces block.** Specs: every `specs/*.json` and `specs/*.yaml|yml`, decoded with `Jason`/`YamlElixir` as `ApiSpec.decode/1` does, kept only when `operations/1` on the document is non-empty. Terms: every `terms/*.yang` parsed with `ExYang.parse/1`, typedefs merged by name. Actions: every `actions/*.action` read as text. Add `config :actuator, Actuator.Authoring, catalog_path: Path.expand("catalog", File.cwd!())` to `config/config.exs` and the fixtures path to `config/test.exs`.

- [ ] **Step 7: Run the tests; expected: 4 pass. Run `mix precommit`.**

- [ ] **Step 8: Commit**

```bash
git add catalog demo/lamp.tcl config lib/actuator/authoring.ex lib/actuator/authoring/catalog.ex test/support/fixtures/catalog test/actuator/authoring/catalog_test.exs
git commit -m "Authoring: seed catalog and loader; lamp spec declares its parameters"
```

---

### Task 2: Templates from operations

**Files:**
- Create: `lib/actuator/authoring/template.ex`
- Test: `test/actuator/authoring/template_test.exs`

**Interfaces:**
- Consumes: an OpenAPI document map and an `ApiSpec.operation()` (`%{id, method, path, summary}`) from `Actuator.ApiSpecs.ApiSpec.operations/1`.
- Produces:
  - `%Actuator.Authoring.Template{spec: String.t(), operation: String.t(), method: String.t(), path: String.t(), slots: [Slot.t()]}`
  - `%Actuator.Authoring.Template.Slot{name: String.t(), in: :path | :query | :body, required: boolean, schema: map()}`
  - `Template.from_operation(spec_name, document, operation) :: Template.t()` — slots are path parameters, required query parameters, and the request body's `required` properties, in that order.
  - `Template.fill(template, bindings :: %{slot => field}, token :: map()) :: {:ok, %{method: String.t(), path: String.t(), query: map(), body: map() | nil}} | {:error, [String.t()]}` — the error list is unfilled slot names.
  - `Template.narrow(value :: String.t(), slot_schema :: map()) :: String.t()` — one rule: a value containing `/` whose slot schema has `"format" => "ipv4"` or `"ipv6"` loses its `/mask`. Everything else returns unchanged.

- [ ] **Step 1: Write the failing tests**

```elixir
defmodule Actuator.Authoring.TemplateTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.{Catalog, Template}
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  setup do
    doc = Catalog.load(@fixtures).specs["lamp"]
    op = doc |> Actuator.ApiSpecs.ApiSpec.operations() |> Enum.find(&(&1.id == "setState"))
    %{doc: doc, op: op}
  end

  test "slots are path params then required body properties", %{doc: doc, op: op} do
    t = Template.from_operation("lamp", doc, op)
    assert Enum.map(t.slots, &{&1.name, &1.in}) == [{"id", :path}, {"state", :body}]
    assert t.method == "put" and t.path == "/devices/{id}/state"
  end

  test "fill renders path and body from bound trigger fields", %{doc: doc, op: op} do
    t = Template.from_operation("lamp", doc, op)
    assert {:ok, req} = Template.fill(t, %{"id" => "device", "state" => "state"}, %{"device" => "lamp-2", "state" => "on"})
    assert req.path == "/devices/lamp-2/state" and req.body == %{"state" => "on"}
  end

  test "fill names unfilled slots", %{doc: doc, op: op} do
    t = Template.from_operation("lamp", doc, op)
    assert {:error, ["state"]} = Template.fill(t, %{"id" => "device"}, %{"device" => "lamp-2"})
  end

  test "canonical CIDR narrows to a bare address for an ipv4 slot" do
    assert Template.narrow("10.4.2.17/32", %{"type" => "string", "format" => "ipv4"}) == "10.4.2.17"
    assert Template.narrow("10.4.2.17/32", %{"type" => "string"}) == "10.4.2.17/32"
  end
end
```

- [ ] **Step 2: Run the file; expected: fails, module undefined**
- [ ] **Step 3: Implement `Template` and `Template.Slot` per the Interfaces block.** Operation lookup inside `from_operation` is by `document["paths"][path][method]`; parameters may also appear at the path level and are merged.
- [ ] **Step 4: Run the file; expected: 4 pass. `mix precommit`.**
- [ ] **Step 5: Commit** — `git commit -m "Authoring: templates derived from OpenAPI operations"`

---

### Task 3: Document parser

**Files:**
- Create: `lib/actuator/authoring/document.ex`
- Test: `test/actuator/authoring/document_test.exs`

**Interfaces:**
- Produces:
  - `%Actuator.Authoring.Document{name: String.t() | nil, prose: String.t(), trigger: [{field :: String.t(), term :: String.t()}] | nil, terms: %{String.t() => String.t()}, actions: [Action.t()], problems: [{line :: pos_integer, String.t()}]}`
  - `%Actuator.Authoring.Document.Action{name: String.t(), source: {:fire, spec :: String.t(), operation :: String.t()} | {:use, String.t()}, slots: %{slot :: String.t() => field :: String.t()}, line: pos_integer}`
  - `Document.parse(markdown :: String.t()) :: Document.t()` — never raises.
- Problem strings, fixed: `"fence opened at line N is not closed"`, `"block kind KIND is not trigger, term or action"`, `"a second trigger block; the first one stands"`, `"action NAME needs a first line fire SPEC OPERATION or use CATALOG_ACTION"`, `"slot line L is not slot: $field"`.

- [ ] **Step 1: Write the failing tests** with the grammar example from the file map as `@doc`, asserting: `name == "Lights"`, `prose` starts with `"When the SOC"`, `trigger == [{"device","device-id"},{"state","lamp-state"}]`, `terms["lamp-state"] == "type enumeration { enum on; enum off; }"`, one action `%{name: "set", source: {:fire, "lamp", "setState"}, slots: %{"id" => "device"}}`; a second test with an unterminated fence asserting the known blocks still parse and one problem names the line; a third with a `yaml` fence asserting the kind problem; a fourth with two trigger blocks.
- [ ] **Step 2: Run; expected: fails.**
- [ ] **Step 3: Implement `Document.parse/1`.** Line-based: track fences by a line starting with three backticks; the info string's first word is the kind. No Markdown library.
- [ ] **Step 4: Run; expected: pass. `mix precommit`.**
- [ ] **Step 5: Commit** — `git commit -m "Authoring: policy document parser"`

---

### Task 4: Derivation

**Files:**
- Create: `lib/actuator/authoring/derive.ex`
- Test: `test/actuator/authoring/derive_test.exs`

**Interfaces:**
- Consumes: `Document.t()`, `Catalog.t()`, `Template.from_operation/3`.
- Produces:
  - `Derive.resolve_actions(doc, catalog) :: [{Document.Action.t(), Template.t() | nil, bindings :: %{slot => field}}]` — `use` actions are expanded from the catalog text through `Document.parse/1`'s action-body rules; a slot with no explicit binding binds to a trigger field of the same name.
  - `Derive.terms(doc, catalog) :: %{String.t() => String.t()}` — term name to YANG `type` statement text for every term the trigger names; document terms shadow catalog terms (catalog typedefs are re-encoded with `ExYang.encode/1` of the typedef's type node, or, if that is not exposed, by slicing the typedef's source span).
  - `Derive.yang(doc, terms) :: String.t()` — a module named after the document (lower-kebab of `name`), prefix the same, namespace `urn:actuator:NAME`, one `typedef` per term, `container trigger` with one `leaf` per trigger field typed by its term.
  - `Derive.net(doc, resolved) :: String.t()` — cpn-spec 1.0 source: `yang import NAME`, `place inbox -type NAME:trigger`, for each action in order `place after-ACTION -type NAME:trigger` (the last is `done`), `transition ACTION { in {PREV r} out {NEXT $r} }`.
  - `Derive.statement(doc, resolved) :: String.t()` — the prose, then `"When a caller posts a trigger with FIELD (TERM), ..., fire OPERATION on SPEC with SLOT = $FIELD, ..., then done."`
  - `Derive.sample(doc, terms) :: map()` — one trigger token: enumeration takes its first enum, `inet:ip-prefix` takes `"10.0.0.1/32"`, anything else `"example-FIELD"`.
  - `Derive.diagnostics(doc, catalog, resolved) :: [String.t()]` — the fixed strings below, plus `ExCpn.validate/1` problems rendered as `"net: MESSAGE"` and `ExYang.parse/1` errors as `"data model: MESSAGE"`.
- Diagnostic strings, fixed: `"no trigger block"`, `"no action blocks"`, `"spec NAME is not in the catalog"`, `"operation OP is not in SPEC"`, `"catalog action NAME is not in the catalog"`, `"slot SLOT of ACTION has no binding"`, `"term TERM is not in the catalog or the document"`, `"trigger field FIELD is not used by any action"`, `"action NAME appears twice"`, `"action NAME is a reserved place name"`.

- [ ] **Step 1: Write the failing tests** using the grammar example and the fixtures catalog: `resolve_actions` yields one template with bindings `%{"id" => "device", "state" => "state"}` (the `state` slot auto-bound); `terms` has `device-id` and `lamp-state`; `yang` parses with `ExYang.parse/1` and `YangModule.node_names/1` includes `"trigger"`; `net` parses with `ExCpn.parse/1` and validates, with transitions `["set"]` and places `["inbox", "done"]`; `statement` contains `"fire setState on lamp"`; `sample == %{"device" => "example-device", "state" => "on"}`; `diagnostics == []`. Add one test each for: an action naming `nosuch` spec; a trigger field `extra: device-id` nobody uses; two actions both named `set`; an action named `inbox`; a slot bound to a field the trigger lacks.
- [ ] **Step 2: Run; expected: fails.**
- [ ] **Step 3: Implement `Derive`.** String templates for YANG and cpn-spec; no AST building. Diagnostics are computed, never thrown.
- [ ] **Step 4: Run; expected: pass. `mix precommit`.**
- [ ] **Step 5: Commit** — `git commit -m "Authoring: derive statement, data model, action model and diagnostics"`

---

### Task 5: Simulation

**Files:**
- Create: `lib/actuator/authoring/simulate.ex`
- Test: `test/actuator/authoring/simulate_test.exs`

**Interfaces:**
- Consumes: `ExCpn.Net.t()`, the resolved actions from `Derive.resolve_actions/2`, the sample token from `Derive.sample/2`, `Template.fill/3`.
- Produces:
  - `Simulate.run(net, resolved, sample) :: %{fired: [Step.t()], marking: ExCpn.Marking.marking()}`
  - `%Actuator.Authoring.Simulate.Step{transition: String.t(), request: %{method, path, query, body} | nil, unfilled: [String.t()]}`
  - Runs `ExCpn.Marking.run(net, ExCpn.Marking.put(ExCpn.Marking.initial(net), "inbox", sample))`. For each fired transition with a template, `Template.fill/3` on the token that was consumed; nothing is sent.

- [ ] **Step 1: Write the failing test**: the lamp document simulates to one step, `transition == "set"`, `request.method == "put"`, `request.path == "/devices/example-device/state"`, `request.body == %{"state" => "on"}`, final marking has one token on `done` and none on `inbox`. A second test with the `state` slot bound to a field the trigger lacks asserts `unfilled == ["state"]` and `request == nil`.
- [ ] **Step 2: Run; expected: fails.**
- [ ] **Step 3: Implement `Simulate.run/3`.** The consumed token per firing is the sample token carried along the chain, since the generated net passes `$r` unchanged; read it from the marking of the transition's single in-place before each step rather than assuming.
- [ ] **Step 4: Run; expected: pass. `mix precommit`.**
- [ ] **Step 5: Commit** — `git commit -m "Authoring: simulate the generated net and render each action's request"`

---

### Task 6: Session evaluate

**Files:**
- Create: `lib/actuator/authoring/session.ex`
- Test: `test/actuator/authoring/session_test.exs`

**Interfaces:**
- Consumes: Tasks 1 to 5.
- Produces:
  - `%Actuator.Authoring.Session.Projection{document: Document.t(), statement: String.t(), terms: %{String.t() => String.t()}, yang_source: String.t(), net: ExCpn.Net.t() | nil, net_source: String.t(), templates: [{Document.Action.t(), Template.t() | nil, map()}], sample: map(), simulation: %{fired: [Simulate.Step.t()], marking: map()} | nil, diagnostics: [String.t()], elapsed_ms: non_neg_integer}`
  - `Session.evaluate(markdown :: String.t(), catalog :: Catalog.t()) :: Projection.t()` — never raises; a net that does not parse leaves `net: nil`, `simulation: nil` and the parse error in `diagnostics`.

- [ ] **Step 1: Write the failing tests**: the lamp document evaluates with `diagnostics == []`, one simulation step, `elapsed_ms < 1000` (NFR-08); an empty string evaluates to `diagnostics == ["no trigger block", "no action blocks"]` and does not raise; a document whose only action names a spec not in the catalog has `net` non-nil (the chain still generates) and the spec diagnostic.
- [ ] **Step 2: Run; expected: fails.**
- [ ] **Step 3: Implement `Session.evaluate/2`** as a pipeline of the Task 3 to 5 functions wrapped in `:timer.tc/1`.
- [ ] **Step 4: Run; expected: pass. `mix precommit`.**
- [ ] **Step 5: Commit** — `git commit -m "Authoring: Session.evaluate composes one projection per edit"`

---

### Task 7: The page

**Files:**
- Create: `lib/actuator_web/live/authoring_live.ex`
- Modify: `lib/actuator_web/router.ex:29-48` (add `live "/authoring", AuthoringLive, :index` in the `/admin` scope), `lib/actuator_web/components/layouts.ex:10-16` (add `{:authoring, "Authoring", "m-edit", "/admin/authoring"}` first in `@sections`; pick an icon name that exists in gos-ui's sprite)
- Test: `test/actuator_web/live/authoring_live_test.exs`

**Interfaces:**
- Consumes: `Session.evaluate/2`, `Catalog.load/1`, `Catalog.default_path/0`, `ActuatorWeb.NetDiagram.net/1` (`id`, `net`, `marking`, `enabled`, `bindings` attrs), gos-ui `tabs`, `card`, `breadcrumb`, `button`, `textarea`, `log_view`.
- Produces: route `/admin/authoring`. Element ids: `authoring-source` (textarea, `phx-change="evaluate"`, `phx-debounce="150"`), `authoring-statement`, `authoring-trigger` (the sample as pretty JSON in a `<pre phx-no-curly-interpolation>`), `authoring-yang`, `authoring-net-source`, `authoring-net-diagram`, `authoring-templates`, `authoring-simulation`, `authoring-diagnostics`, `authoring-elapsed`, `authoring-accept-form` with input `authoring-name` and button `authoring-accept`.
- The catalog is loaded in `mount/3` and held in assigns; a `reload` event reloads it. The textarea starts with the lamp document from the grammar section so the page is complete at rest.

- [ ] **Step 1: Write the failing tests**

```elixir
defmodule ActuatorWeb.AuthoringLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  test "renders the projection of the starting document", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    assert has_element?(view, "#authoring-source")
    assert has_element?(view, "#authoring-net-diagram")
    assert has_element?(view, "#authoring-simulation", "/devices/example-device/state")
    refute has_element?(view, "#authoring-diagnostics li")
  end

  test "an edit re-derives the projection", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    view |> element("#authoring-source") |> render_change(%{"source" => "# Nothing\n"})
    assert has_element?(view, "#authoring-diagnostics", "no trigger block")
    refute has_element?(view, "#authoring-simulation", "/devices")
  end
end
```

- [ ] **Step 2: Run; expected: fails, no route.**
- [ ] **Step 3: Implement the LiveView.** Two columns at wide widths, stacked at narrow: source left, projections right in gos-ui tabs in this order: Statement, Trigger, Data model, Action model (diagram above source text), Templates, Simulation, Diagnostics. The marking passed to the diagram is the simulation's final marking; `enabled` is `[]`. Elapsed milliseconds shown under the tabs. The accept form is disabled while `diagnostics != []`. Wire the route and nav entry.
- [ ] **Step 4: Run; expected: pass. `mix precommit`.**
- [ ] **Step 5: Start the server, open `/admin/authoring`, edit the trigger term to `lamp-stat`, confirm the diagnostic appears within a keystroke and the diagram stays. This is the manual check of NFR-08.**
- [ ] **Step 6: Commit** — `git commit -m "Authoring page: live projections of a policy document"`

---

### Task 8: Accept into the runtime, slot-bound bindings

**Files:**
- Create: `priv/repo/migrations/<ts>_add_slots_to_bindings.exs` (`mix ecto.gen.migration add_slots_to_bindings`): `add :slots, :text`
- Modify: `lib/actuator/transducers/binding.ex` (field `:slots, :string`; `Binding.slots_map/1 :: %{String.t() => String.t()}` parsing the Tcl word list with `ExCpn.Tcl.words/1` as alternating `slot field` pairs), `lib/actuator/transducers.ex:63-72` (`bind/5` with a `slots :: %{} ` argument, `bind/4` keeps calling it with `%{}`), `lib/actuator/transducers/action.ex:48-60` (`perform/4` renders through `Template.fill/3` when the binding's slots map is non-empty; the whole-token path stays for empty slots), `lib/actuator/authoring/session.ex`
- Test: `test/actuator/authoring/session_test.exs`, `test/actuator/transducers/action_test.exs`

**Interfaces:**
- Produces:
  - `Session.accept(projection, name :: String.t(), catalog) :: {:ok, Transducer.t()} | {:error, Ecto.Changeset.t() | [String.t()]}` — refused with the diagnostics list when non-empty. Otherwise, in one `Repo.transaction`: `YangModules.create_yang_module(%{source: yang_source})` (update when a module of that name exists), `ApiSpecs.create_api_spec/1` for each catalog spec the document fires that is not yet stored (name, source as JSON text, base_url from `servers[0].url`), `Transducers.create_transducer(%{name, source: net_source, entry_place: "inbox"})`, and `Transducers.bind/5` per action with its slot bindings serialized as `slot field slot field`.
  - Binding slots serialized as a Tcl word list, never JSON.

- [ ] **Step 1: Write the failing tests.** In `session_test.exs` under `Actuator.DataCase`: accepting the lamp projection as `"lights"` creates a transducer with `entry_place == "inbox"`, one binding on `"set"` whose `Binding.slots_map/1 == %{"id" => "device", "state" => "state"}`, a stored YANG module `"lights"`, and a stored API spec `"lamp"`; accepting again as `"lights"` returns `{:error, %Ecto.Changeset{}}` and the counts are unchanged; accepting a projection with diagnostics returns `{:error, [_ | _]}`. In `action_test.exs`, following the file's existing `Req.Test` pattern: a binding with slots `%{"id" => "device", "state" => "state"}` and token `%{"device" => "lamp-2", "state" => "on"}` sends `PUT /devices/lamp-2/state` with body `%{"state" => "on"}`; a binding with no slots still sends the whole token as before.
- [ ] **Step 2: Run; expected: fails.**
- [ ] **Step 3: Implement the migration, the `Binding` field and `slots_map/1`, `bind/5`, the `Action` template path, and `Session.accept/3`.** `Action.build/2` carries the binding into the closure so `perform/4` can see its slots; add the slots map as a fifth argument `perform/5` and keep `perform/4` delegating with `%{}`.
- [ ] **Step 4: Run both files; expected: pass. Run the whole suite. `mix precommit`.**
- [ ] **Step 5: Wire the accept form in `AuthoringLive` to `Session.accept/3`; on success `push_navigate` to `~p"/admin/transducers/#{t.id}"`, on error flash the first message. Add a LiveView test: submit `#authoring-accept-form` with name `lights`, assert redirect to the transducer page.**
- [ ] **Step 6: Run the LiveView test; expected: pass. `mix precommit`.**
- [ ] **Step 7: End-to-end by hand: `tclsh demo/lamp.tcl`, `mix phx.server`, open `/admin/authoring`, accept as `lights`, then:**

```bash
curl -X POST http://localhost:$PORT/t/lights -H 'Content-Type: application/json' -d '{"device":"lamp-2","state":"on"}'
```

Expected: the lamp terminal prints `lamp-2: off -> on`, and the job page shows status 200.

- [ ] **Step 8: Commit** — `git commit -m "Authoring: accept a document into a running transducer; bindings carry template slots"`

---

### Task 9: README walkthrough

**Files:**
- Modify: `README.md` ("Running it" and "Demo: a lamp to transduce" sections)

- [ ] **Step 1: Replace the paste-the-source steps with: start the lamp, open `/admin/authoring`, read the starting document, edit the trigger and watch the projection, accept as `lights`, curl. Keep the curl block and the lamp terminal line. State in one sentence that the catalog is the `catalog/` directory and how to add a spec to it. Lint-clean: language tags on every fence, blank lines around fences and lists.**
- [ ] **Step 2: `mix precommit`; `mix test test/actuator/guide_test.exs` if it parses README fences.**
- [ ] **Step 3: Commit** — `git commit -m "README: authoring walkthrough for the lamp demo"`

---

## Self-review notes

- PR-01 scenarios: reflect back (Tasks 4, 6, 7), refine (Task 7 edit test), derive backwards from the API (Task 2 slots, Task 4 auto-binding and the unused-field fact), extend the vocabulary mid-session (`term` blocks, Task 3 and 4), acceptance yields a version (Task 8; artifacts as files are PR-17, S4, out of scope here).
- PR-03 scenarios: import yields a client (Task 2), canonical form narrows (Task 2 `narrow/2`), new enforcement point without code change (Task 8 end-to-end).
- PR-16 in S1: specs, terms, actions directories, local items, remote update (Task 1). Scenario catalog and acceptance-by-scenario are S5. Drawings are S5; NFR-07 is met by the diagram and the text from one `ExCpn.Net`.
- Not in S1, by the slicing table: snapshot and reversal, journal, channel, principals, policy labels, D2 renders, cursor-keyed grounded panes (visual's frame), proposal-and-accept of inferred terms (xm's Model Lab). The first two the demo will be asked about; the answer is S2 and S3.
- Deliberate simplifications to mark with `ponytail:` comments in code: the chain-shaped net (`Derive.net`), the single narrowing rule (`Template.narrow`), the line-based fence scanner (`Document.parse`).
