# Authoring Port (`/author`) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/author` is the prototype's buffer loop in LiveView, on top of the authoring session `main` already has, producing a version whose bundle deploys over the channel.

**Architecture:** Pure `Actuator.Authoring.*` modules port the prototype function by function (reading → grammar → policy → rule → derive, plus lens and reverse). `Actuator.Authoring.Loop` holds the state and builds a `Session.Projection`, so dry run, scenarios, accept and artifacts are reused unchanged. One LiveView, one JS hook for the editor surface.

**Tech Stack:** Elixir, Phoenix 1.8, LiveView 1.2, SQLite/Ecto, ExYang, ExCpn, Anemos (parser), ex_commonrule (new), gos_ui.

**Spec:** `docs/superpowers/specs/2026-12-08-authoring-port-design.md`

Reference: `docs/design/authoring-ux.html` (the prototype). Line ranges below are from that file at `d027d7c`. Where this plan and the prototype disagree on behaviour, the prototype wins; where the prototype and the spec disagree, the spec wins.

## Global Constraints

- Build on `main` (`fc24a05`). No change to `Document`, `/admin/authoring`, the runtime role or the channel.
- CSP `script-src 'self'`: JavaScript only in `assets/js/*.js` or colocated hooks.
- No YAML or JSON for anything new. Tcl lists for records; OpenAPI stays JSON.
- Generated artifacts carry only the policy reference (`urn:actuator:<name>#<n>`), no commentary.
- Every public function has `@spec`; `mix precommit` clean at the end of every task.
- No deletions of existing code without asking. No `pkill`/pattern kills.
- Markdown written to the repo is lint-clean (fenced blocks tagged, blank lines around lists and fences).

## Review Focus

1. An utterance no reading pattern matches: the transcript shows a hint line, nothing else changes, no crash (Task 7).
2. A rule edit that makes the Anemos text unparseable: the lint shows the parser's message, the previous projection stays, the author can keep typing (Task 9).
3. A namespace collision between two imports: a lint on the data model, nothing renamed (Task 11).
4. `author.tcl` with an unknown command or an unterminated brace: load reports the line, the rest loads (Task 13).
5. Accept while the dry run fails: the existing refusal reasons appear in the bus line; no version written (Task 16).

---

### Task 0: Branch from main, carry the prototype

**Files:**
- Branch: `author` from `main`
- Cherry-pick: `d027d7c` (`docs/design/authoring-ux.html`), `26aa9dc` (the design doc)

- [ ] **Step 1: Create the branch**

```bash
cd /home/imsmith/config/t3/worktrees/actuator/t3-11fb5713-4aac2e8e7f37f299
git checkout -b author main
git cherry-pick d027d7c 26aa9dc
```

- [ ] **Step 2: Verify the baseline**

Run: `mix test`
Expected: all green (main's suite).

### Task 1: `ex_commonrule` library

**Files:**
- Create: `~/github/ex_commonrule/` (mix project `ex_commonrule`, app `:ex_commonrule`, AGPLv3 from `~/github/AGPL-3.0.txt`)
- Create: `lib/ex_commonrule.ex`, `lib/ex_commonrule/policy.ex`, `lib/ex_commonrule/modality.ex`, `lib/ex_commonrule/parser.ex`
- Create: `priv/commonrule.ebnf`, `priv/commonrule.yang` (copied from `~/github/commonrule/`)
- Test: `test/ex_commonrule_test.exs`

**Interfaces:**
- Produces:
  - `%ExCommonrule.Policy{modality: atom, statement: String.t, reference: String.t, result: String.t, narrative: String.t | nil, scope: String.t | nil, justified_by: [String.t], temporal: nil, audit: nil}`
  - `ExCommonrule.parse(String.t) :: {:ok, Policy.t} | {:error, {pos_integer, String.t}}` (one policy)
  - `ExCommonrule.parse_all(String.t) :: {:ok, [Policy.t]} | {:error, {pos_integer, String.t}}` (one per non-blank line)
  - `ExCommonrule.encode(Policy.t) :: String.t` and `encode_all([Policy.t]) :: String.t`
  - `ExCommonrule.Modality.symbol(atom) :: String.t` (`:obligatory` → `"O"`), `english(atom)` (`"it is required that"`), `from_symbol(String.t) :: {:ok, atom} | :error`, `all() :: [atom]` in `commonrule.yang` order.

Modality atoms: `:necessary :possible :impossible :obligatory :permitted :forbidden :known :believed_by_all :believed_by`. English forms as the prototype's `MODAL_TEXT` (line 926).

Text form per `commonrule.ebnf`: `MODALITY "statement" ≝ uri ∴ uuid [narrative "…"] [scope id] [justified-by [uuid,…]]` on one line. `justified-by` in the prototype carries `civ:OBJECT.EDIT`, `spec:PUT /lights/{id}/state` strings, not uuids: the parser accepts any `[…]` items split on `,` and trimmed. `uri` accepts `urn:` as well as `http(s)://` because the prototype's reference is `urn:actuator:home#1`. Note both relaxations in the moduledoc.

- [ ] **Step 1: Scaffold**

```bash
cd ~/github && mix new ex_commonrule && cd ex_commonrule && cp ~/github/AGPL-3.0.txt LICENSE && mkdir priv && cp ~/github/commonrule/commonrule.{ebnf,yang} priv/ && git init -q && git add -A && git commit -qm "ex_commonrule: scaffold"
```

- [ ] **Step 2: Write the failing tests**

```elixir
test "parses the prototype's obligatory policy" do
  line = ~s(O "light state=on when sensor presence=true" ≝ urn:actuator:home#1 ∴ 1b2c3d4e-5f60-4718-8a9b-0c1d2e3f4a5b narrative "turn on the lights" scope actuator.home justified-by [civ:OBJECT.EDIT, spec:PUT /lights/{id}/state])
  assert {:ok, p} = ExCommonrule.parse(line)
  assert p.modality == :obligatory
  assert p.statement == "light state=on when sensor presence=true"
  assert p.reference == "urn:actuator:home#1"
  assert p.scope == "actuator.home"
  assert p.justified_by == ["civ:OBJECT.EDIT", "spec:PUT /lights/{id}/state"]
  assert ExCommonrule.encode(p) == line
end

test "every modality round-trips" do
  for m <- ExCommonrule.Modality.all() do
    line = ~s(#{ExCommonrule.Modality.symbol(m)} "s" ≝ urn:x ∴ 00000000-0000-4000-8000-000000000000)
    assert {:ok, %{modality: ^m} = p} = ExCommonrule.parse(line)
    assert ExCommonrule.encode(p) == line
  end
end

test "a missing result is an error with the line" do
  assert {:error, {1, _}} = ExCommonrule.parse(~s(O "s" ≝ urn:x))
end

test "parse_all skips blank lines and numbers errors" do
  assert {:ok, [_, _]} = ExCommonrule.parse_all("O \"a\" ≝ urn:a ∴ 00000000-0000-4000-8000-000000000000\n\nP \"b\" ≝ urn:b ∴ 00000000-0000-4000-8000-000000000001\n")
  assert {:error, {3, _}} = ExCommonrule.parse_all("O \"a\" ≝ urn:a ∴ 00000000-0000-4000-8000-000000000000\n\nnonsense\n")
end
```

- [ ] **Step 3: Run, expect failure** `mix test` → modules undefined.
- [ ] **Step 4: Implement** `Modality`, `Policy` struct, a hand-written tokenizer in `Parser` (quoted strings with `\"` escapes, the symbols above, bare words), `parse/1`, `parse_all/1`, `encode/1`, `encode_all/1`. `believed_by` keeps the agent in the struct field `agent`. Doctests on `parse/1` and `encode/1`.
- [ ] **Step 5: Run, expect pass** `mix test`, `mix format --check-formatted`.
- [ ] **Step 6: Commit and publish**

```bash
git add -A && git commit -qm "ex_commonrule: parse and encode commonrule policies; modality table"
gh repo create imsmith/ex_commonrule --private --source=. --push
```

### Task 2: Dependencies and defaults

**Files:**
- Modify: `mix.exs` (deps), `mix.lock`
- Create: `priv/authoring/reading.txt`, `grammar.txt`, `policy.txt`, `code.txt`
- Create: `lib/actuator/authoring/defaults.ex`
- Test: `test/actuator/authoring/defaults_test.exs`

**Interfaces:**
- Produces: `Actuator.Authoring.Defaults.reading/0 grammar/0 policy/0 code/0 :: String.t` (file contents, read at compile time with `@external_resource`).

- [ ] **Step 1: Add deps**

```elixir
{:anemos, github: "imsmith/anemos"},
{:ex_commonrule, github: "imsmith/ex_commonrule"},
```

Run `mix deps.get`. If `Anemos.Parser.parse("rule {")` raises `unknown error code` under `mix test`, the error registry needs the app started: keep the dep a normal runtime dep (it starts `Anemos.Application`) and record in the moduledoc of `Rule` (Task 9) that this is why. Do not use `runtime: false` unless the parse works without the app.

- [ ] **Step 2: Copy the defaults** from the prototype: `READING0` (lines 1266–1271) → `reading.txt`; `GRAMMAR0` (1272–1285) → `grammar.txt`; `POLICY0` (1286–1298) → `policy.txt`; `CODE0` (1299–1341) → `code.txt`. In `code.txt` change `context "actuator.{{pkg}}"` to `context actuator.{{pkg}}` (the real Anemos parser needs a bare identifier; `pkg` names are `[a-z0-9-]`, so also change `{{pkg}}` on that line to `{{pkg_id}}` where `pkg_id` is the name with `-` replaced by `_`).

- [ ] **Step 3: Test and implement `Defaults`**

```elixir
test "defaults load and the code template parses as Anemos with no policies" do
  assert Actuator.Authoring.Defaults.grammar() =~ "statement = \"WHEN\""
  assert {:ok, _} = Anemos.Parser.parse("rule x {\n  context actuator.x\n}\n")
end
```

- [ ] **Step 4: `mix test test/actuator/authoring/defaults_test.exs`** → PASS. Commit: `deps: anemos, ex_commonrule; authoring defaults`.

### Task 3: Vocabulary catalog (CIV)

**Files:**
- Create: `catalog/vocabulary/catalog-v1.csv` (copy of `~/github/behavior-catalog/catalog/catalog-v1.csv`)
- Create: `lib/actuator/authoring/vocabulary/civ.ex`
- Modify: `lib/actuator/authoring/catalog.ex` (new kind `vocabulary`, struct field `civ: Civ.t | nil`)
- Test: `test/actuator/authoring/vocabulary/civ_test.exs`

**Interfaces:**
- Produces:
  - `%Actuator.Authoring.Vocabulary.Civ{entries: [%{id: "OBJECT.EDIT", name: String.t, synonyms: [String.t], facets: %{String.t => String.t}}]}`
  - `Civ.load(Path.t) :: {:ok, t} | {:error, String.t}`
  - `Civ.for_verb(t, String.t) :: entry | nil` (prototype `civFor`, line 243: first synonym match wins, a synonym's first word counts)
  - `Civ.get(t, "OBJECT.EDIT") :: entry | nil`
- `Catalog.load/1` loads `vocabulary/*.csv`; `Catalog.t` gains `civ`.

- [ ] **Step 1: Failing tests**

```elixir
test "turn resolves to OBJECT.EDIT and carries facets" do
  {:ok, civ} = Civ.load("catalog/vocabulary/catalog-v1.csv")
  assert %{id: "OBJECT.EDIT"} = e = Civ.for_verb(civ, "turn")
  assert Map.has_key?(e.facets, "reversibility")
  assert Civ.for_verb(civ, "zzz") == nil
end

test "the catalog loads the vocabulary kind" do
  cat = Actuator.Authoring.Catalog.load("catalog")
  assert cat.civ != nil
end
```

Check the CSV header first (`head -1`) and name the columns in the test if they differ from `id,name,synonyms,…`.

- [ ] **Step 2: Run, fail. Step 3: Implement** (a CSV reader of our own: split on `,` outside quotes; no dep). **Step 4: Pass. Step 5: Commit** `vocabulary: the CIV catalog as a catalog kind`.

### Task 4: Mustache with provenance

**Files:**
- Create: `lib/actuator/authoring/mustache.ex`
- Test: `test/actuator/authoring/mustache_test.exs`

**Interfaces:**
- Produces:
  - `Mustache.render(template :: String.t, data :: map) :: String.t`
  - `Mustache.render_segments(String.t, map) :: {String.t, [segment]}` where `segment :: %{s: non_neg_integer, e: non_neg_integer, kind: :lit | :val, path: String.t | nil, t0: non_neg_integer, t1: non_neg_integer}` — `s..e` in the output, `t0..t1` the template range for a literal, `path` the dotted data path (`"policies.0.acts.1.to"`) for a value. Ports `trender`/`tmplSeg` (lines 784–803).
  - Tags: `{{k}}`, `{{a.b}}`, `{{#sec}}…{{/sec}}` (list → iterate, truthy → once, with the `{{.}}` current item), `{{^sec}}`, `{{.}}`. Standalone section tags on their own line eat the line (prototype `standalone`, line 788). Lookup walks the context stack outward. `{{revs.length}}` is `length` of a list.

- [ ] **Step 1: Failing tests**

```elixir
test "sections, inverted sections, dotted paths, standalone lines" do
  t = "a\n{{#xs}}\n- {{n}}\n{{/xs}}\n{{^xs}}none{{/xs}}z {{p.q}}"
  assert Mustache.render(t, %{"xs" => [%{"n" => 1}, %{"n" => 2}], "p" => %{"q" => "Q"}}) == "a\n- 1\n- 2\nz Q"
  assert Mustache.render(t, %{"xs" => [], "p" => %{"q" => "Q"}}) == "a\nnonez Q"
end

test "segments give provenance for values and literals" do
  {out, segs} = Mustache.render_segments("x={{#ps}}{{v}},{{/ps}}", %{"ps" => [%{"v" => "a"}, %{"v" => "b"}]})
  assert out == "x=a,b,"
  assert Enum.find(segs, &(&1.kind == :val and &1.path == "ps.1.v")).s == 4
  assert Enum.find(segs, &(&1.kind == :lit and &1.t0 == 0)).e == 2
end
```

- [ ] **Step 2: Run, fail. Step 3: Implement. Step 4: Pass. Step 5: Commit** `authoring: mustache with segment provenance`.

### Task 5: Vocabulary grammar (EBNF)

**Files:**
- Create: `lib/actuator/authoring/vocabulary/grammar.ex`
- Test: `test/actuator/authoring/vocabulary/grammar_test.exs`

**Interfaces:**
- Produces:
  - `Grammar.parse(ebnf :: String.t) :: {:ok, t} | {:error, {pos_integer, String.t}}`; `t` is `%{rules: %{name => expr}, start: "statement"}`; expr nodes: `{:seq, [..]} {:alt, [..]} {:opt, x} {:rep, x} {:term, "WHEN"} {:ref, "thing"}`. Comments `(* *)`. Ports `ebnf` (line 807).
  - `Grammar.keywords(t) :: [String.t]` (`vkeys`, line 782: every `{:term, _}` in order of first appearance).
  - `Grammar.parse_line(t, line :: String.t) :: {:ok, tree} | {:error, {col, String.t}}`; `tree :: %{node: String.t, children: [tree] | nil, tok: token | nil}`; tokens are keywords, `"strings"`, CIV ids (`/^[A-Z]+\.[A-Z_]+$/`), facets (`k=v[,k=v]`), words; token classes `string civ facets word` match the rule names of the same name (`GCLASS`, line 821; `gmatch`/`gparse`, 822–836).
  - `Grammar.find(tree, node :: String.t) :: tree | nil`, `Grammar.all(tree, node) :: [tree]`, `Grammar.text(tree) :: String.t` (`gfind`, `gall`, `gstr`).
  - `Grammar.rename_terminal(ebnf :: String.t, from :: String.t, to :: String.t) :: String.t` (rewrites `"FROM"` → `"TO"` in the EBNF text only).

- [ ] **Step 1: Failing tests** using `Defaults.grammar/0`:

```elixir
test "parses the default grammar and the Home line" do
  {:ok, g} = Grammar.parse(Actuator.Authoring.Defaults.grammar())
  assert Grammar.keywords(g) == ~w(WHEN CHANGE DIFFERENCE TIME THING)
  line = ~s(WHEN THING "sensor" DIFFERENCE "presence=false" TIME "10 minutes" OBJECT.EDIT THING "light" CHANGE "state=off")
  {:ok, tree} = Grammar.parse_line(g, line)
  assert Grammar.text(Grammar.find(tree, "time")) == ~s("10 minutes")
  assert [a] = Grammar.all(tree, "action")
  assert Grammar.text(Grammar.find(a, "civ")) == "OBJECT.EDIT"
end

test "a line missing CHANGE fails with the column" do
  {:ok, g} = Grammar.parse(Actuator.Authoring.Defaults.grammar())
  assert {:error, {col, _}} = Grammar.parse_line(g, ~s(WHEN THING "sensor" "x"))
  assert col > 0
end

test "rename_terminal rewrites only the terminal" do
  out = Grammar.rename_terminal(Actuator.Authoring.Defaults.grammar(), "DIFFERENCE", "UNLESS")
  assert out =~ ~s("UNLESS", kv, "TIME")
  refute out =~ "DIFFERENCE"
end
```

- [ ] **Step 2–5:** run, implement (recursive descent over the node tree with backtracking as `gmatch` does), pass, commit `vocabulary: EBNF grammar and line parser`.

### Task 6: Things and targets

**Files:**
- Create: `lib/actuator/authoring/vocabulary/things.ex`
- Test: `test/actuator/authoring/vocabulary/things_test.exs`

**Interfaces:**
- Consumes: `Catalog.specs` (decoded OpenAPI maps) and `Actuator.ApiSpecs.ApiSpec.operations/1` if it exists on main (check; else walk `paths`).
- Produces:
  - `Things.from_spec(name :: String.t, document :: map) :: [thing]`; `thing :: %{name: "light", get: op | nil, put: op | nil, path: String.t, field: String.t | nil, schema: map}` where `op :: %{id, method, path}`; one thing per path family, name = last static path segment singularised (`/lights/{id}/state` → `light`; `/sensors/{id}` → `sensor`). Ports `things`/`findThing` (lines 841–846) with synonyms `SYN` (840).
  - `Things.find(things, word) :: thing | nil` (synonyms, plural stripping).
  - `Things.kv(thing, "k=v" | "on") :: %{field, value, type: "boolean" | "string" | "enumeration"} | nil` (`kvOf`, 847: a bare value resolves to the thing's single writable field).
  - `Things.duration("10 minutes" | "ten minutes") :: {:ok, "10min"} | :error` (`durOf`, 848; number words `NUM`, 903; Anemos units `s min h`).

- [ ] **Step 1: Failing tests** against `catalog/specs/home.json` (created in this task from the prototype `CATALOG[0].spec`, lines 197–227: `/sensors/{id}` GET presence boolean; `/lights/{id}/state` GET/PUT state on|off):

```elixir
test "home spec yields sensor and light" do
  {:ok, doc} = Jason.decode(File.read!("catalog/specs/home.json"))
  things = Things.from_spec("home", doc)
  assert %{name: "light", put: %{id: "setLightState", method: "put"}} = Things.find(things, "lamps")
  assert %{name: "sensor", put: nil} = Things.find(things, "occupancy")
  assert Things.kv(Things.find(things, "light"), "on") == %{field: "state", value: "on", type: "enumeration"}
  assert Things.duration("ten minutes") == {:ok, "10min"}
end
```

Use the operationIds the prototype's spec declares; read them from `CATALOG[0]` before writing the test.

- [ ] **Step 2–5:** run, implement, pass, commit `vocabulary: things from a target spec; catalog/specs/home.json`.

### Task 7: Reading (tightening)

**Files:**
- Create: `lib/actuator/authoring/vocabulary/reading.ex`
- Test: `test/actuator/authoring/vocabulary/reading_test.exs`

**Interfaces:**
- Consumes: Tasks 3, 5, 6.
- Produces:
  - `Reading.parse(text :: String.t) :: [%{pattern: Regex.t, slots: [String.t], template: String.t, line: pos_integer}]` (`readingRules`, 905: lines `pattern => template`, `{x}` slots become named captures `(?<x>.+?)`, `;` comments).
  - `Reading.tighten(utterance :: String.t, ctx) :: {:ok, [String.t]} | {:error, String.t}` where `ctx :: %{reading: [rule], civ: Civ.t, things: [thing], last_thing: thing | nil}`. Splits the utterance on `.` into sentences, applies the first matching pattern per sentence, resolves `{x.thing}` `{x.kv}` `{x.dur}` `{x.civ}` `{x.to}` `{x.from}` and `{modality}` (`never`/`do not` → `modality=forbidden`, `may` → `permitted`, `always` → `necessary`, else nothing) as `slotProps`/`desireToVocab` do (908–924). Anaphora: a clause with no recognisable thing uses `last_thing`; `last_thing` carries across sentences and calls. Returns the hint `"no reading matches: <sentence>"` on failure.

- [ ] **Step 1: Failing tests**

```elixir
test "the three Home sentences tighten to the prototype's lines" do
  ctx = home_ctx()   # Defaults.reading, the CIV, Things from catalog/specs/home.json
  {:ok, lines} = Reading.tighten("when the presence sensor detects someone is there, turn on the lights. after 10 minutes of no one there, turn off the lights. never turn the lights off when someone is there.", ctx)
  assert lines == [
    ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" CHANGE "state=on"),
    ~s(WHEN THING "sensor" DIFFERENCE "presence=false" TIME "10 minutes" OBJECT.EDIT THING "light" CHANGE "state=off"),
    ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" CHANGE "state=off" modality=forbidden)
  ]
end

test "an unreadable sentence is a hint" do
  assert {:error, "no reading matches: fly me to the moon"} = Reading.tighten("fly me to the moon", home_ctx())
end
```

Before pinning, open `?demo=home` in the prototype and copy the three heard lines exactly; replace the expected values above if they differ.

- [ ] **Step 2–5:** run, implement, pass, commit `vocabulary: reading patterns tighten an utterance`.

### Task 8: Policy

**Files:**
- Create: `lib/actuator/authoring/policy.ex`
- Test: `test/actuator/authoring/policy_test.exs`

**Interfaces:**
- Consumes: Grammar (Task 5), Things (6), Civ (3), Mustache (4), `ExCommonrule`.
- Produces:
  - `Policy.from_lines(lines :: [String.t], ctx) :: {[policy], [lint]}`; `ctx :: %{grammar: Grammar.t, things: [thing], civ: Civ.t, pkg: String.t, mod: String.t}`; `lint :: %{line: pos_integer, msg: String.t}`. `policy` is the map the prototype's `policies()` builds (929–937), string keys for Mustache: `i sym modalText modality statement ref uuid scope narrative pkg pkg_id EV MOD reversible consent gate forbidden permitted necessary obligatory facets trig acts justified`. `uuid` is UUIDv5-style from the statement: `:crypto.hash(:sha256, statement)` formatted `8-4-4-4-12` with version nibble `4` and variant `8` (deterministic; the prototype's FNV is not kept).
  - `Policy.text(policies, template :: String.t) :: String.t` (the policy buffer; `policyText`, 938).
  - `Policy.records(policies) :: String.t` — `policies.cr`: one `ExCommonrule.encode/1` line per policy with `narrative`, `scope`, `justified-by [civ:…, spec:…, civ-facets:…]`.

- [ ] **Step 1: Failing tests** with the three Home lines:

```elixir
test "three lines give three policies with modalities O O ¬P" do
  {ps, []} = Policy.from_lines(home_lines(), home_ctx())
  assert Enum.map(ps, & &1["sym"]) == ["O", "O", "¬P"]
  assert hd(ps)["statement"] == "light state=on when sensor presence=true"
  assert Enum.at(ps, 1)["trig"]["dur"] == "10min"
  assert hd(ps)["ref"] == "urn:actuator:home#1"
end

test "records parse back with ex_commonrule" do
  {ps, _} = Policy.from_lines(home_lines(), home_ctx())
  assert {:ok, [_, _, _]} = ExCommonrule.parse_all(Policy.records(ps))
end

test "an unknown thing is a lint, not a policy" do
  {ps, [%{line: 1, msg: msg}]} = Policy.from_lines([~s(WHEN THING "toaster" CHANGE "x=1" THING "light" CHANGE "state=on")], home_ctx())
  assert ps == [] and msg =~ "toaster"
end
```

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: policies from vocabulary lines; policies.cr`.

### Task 9: Rule (Anemos)

**Files:**
- Create: `lib/actuator/authoring/rule.ex`
- Test: `test/actuator/authoring/rule_test.exs`

**Interfaces:**
- Produces:
  - `Rule.render(policies, template :: String.t) :: {text :: String.t, segments :: [Mustache.segment]}` — data is `%{"pkg","pkg_id","EV","MOD","policies" => policies, "revs" => [%{"thing","put","MOD"}]}` as `codegen` builds it (966–977).
  - `Rule.lint(text) :: [] | [%{line: pos_integer, msg: String.t}]` from `Anemos.Parser.parse/1` (the error struct's line and message; one lint).
  - `Rule.parse(text) :: %{name, context, handlers: [handler]}`; `handler :: %{event, dwell: String.t | nil, note: String.t | nil, cmds: [cmd], conds: [cond], line}`; `cmd :: %{mod, verb, args: [String.t], effect: "tighten"|"relax"|"observe"|nil, inverse: %{verb, args} | nil, line}`. Ports `parseRule` (369–431) over the lines, not the Anemos AST, because the prototype's `;` notes and `CMD` regex (368) are what `Reverse` and `Lens` rely on.

- [ ] **Step 1: Failing tests**

```elixir
test "the Home rule renders, parses as Anemos, and has three handlers plus a revert" do
  {text, segs} = Rule.render(home_policies(), Defaults.code())
  assert Rule.lint(text) == []
  assert %{handlers: hs} = Rule.parse(text)
  assert length(hs) == 4
  assert Enum.at(hs, 1).dwell == "10min"
  assert Enum.any?(segs, &(&1.kind == :val and &1.path == "policies.0.acts.0.to"))
end

test "a broken rule is one lint with the parser's line" do
  assert [%{line: 1}] = Rule.lint("rule {")
end
```

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: the Anemos rule from policies; parser lint`.

### Task 10: Lens

**Files:**
- Create: `lib/actuator/authoring/lens.ex`
- Test: `test/actuator/authoring/lens_test.exs`

**Interfaces:**
- Produces:
  - `Lens.edit(old :: String.t, new :: String.t, segments) :: {:info, path :: String.t, value :: String.t} | {:frame, {t0, t1}, text :: String.t} | :derived | :both`. Ports `lensRule` (541–556): common prefix/suffix gives the changed region; touched segments; derived paths (`^policies\.\d+\.(ref|sym|uuid|statement|EV)$|^EV$|^MOD$|^revs\.`) are never info; at a boundary insertion starting with a word char prefer the value whose end is there; a single value path → `:info`; only literals → `:frame` with the template range covering the touched literals; anything else → `:both` (the caller treats `:both` as a rule edit and falls back to `Reverse.rule_to_vocab`).
  - `Lens.apply_info(lines :: [String.t], grammar, path, value) :: {:ok, [String.t]} | :error` — ports `infoEdit` (557–569): `policies.<i>.acts.<j>.to` rewrites the `to` token of the `j`th action of the `i`th policy's line; `.from`, `.thing`, `trig.kv`, `trig.time`, `trig.thing` likewise; the token is found by `Grammar.parse_line` and replaced in place, quotes kept.
  - `Lens.apply_frame(template :: String.t, {t0, t1}, text) :: String.t`.
  - `Lens.marks(segments) :: [{s, e}]` for value segments that are not derived (`ruleMarks`, 537).

- [ ] **Step 1: Failing tests** built on Task 9's rendered Home rule:

```elixir
test "changing \"on\" to \"off\" in the rule is an info edit on acts.0.to" do
  {text, segs} = home_rule()
  new = String.replace(text, ~s(?light "on"), ~s(?light "off"), global: false)
  assert {:info, "policies.0.acts.0.to", "off"} = Lens.edit(text, new, segs)
  {:ok, lines} = Lens.apply_info(home_lines(), home_grammar(), "policies.0.acts.0.to", "off")
  assert hd(lines) =~ ~s(CHANGE "state=off")
end

test "renaming prior_ to was_ once is a frame edit" do
  {text, segs} = home_rule()
  new = String.replace(text, "set prior_light", "set was_light", global: false)
  assert {:frame, {t0, t1}, "set was_light"} = Lens.edit(text, new, segs)
  assert Lens.apply_frame(Defaults.code(), {t0, t1}, "set was_light") =~ "set was_light = ["
end

test "an unchanged text is derived" do
  {text, segs} = home_rule()
  assert Lens.edit(text, text, segs) == :derived
end
```

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: the lens routes rule edits to information or frame`.

### Task 11: Namespaces and derivation

**Files:**
- Create: `lib/actuator/authoring/namespaces.ex`, `lib/actuator/authoring/derive2.ex`
- Create: `catalog/terms/avx-common.yang` and the other `YLIB` modules (1156–1199), `catalog/specs/thermostat.json`, `catalog/specs/dns.json`, `catalog/specs/lamp.json` already exists
- Test: `test/actuator/authoring/namespaces_test.exs`, `test/actuator/authoring/derive2_test.exs`

**Interfaces:**
- Consumes: `ExYang.parse/1`, `ExYang.format/1`, `ExCpn.parse/1`, `ExCpn.encode/1`, `Actuator.Authoring.Template.from_operation/3`.
- Produces:
  - `Namespaces.of(module_name, prefix :: String.t | nil) :: String.t` (`nsOf`, 333: prefix upcased with `-` → `_`, else the name's first segment upcased).
  - `Namespaces.table(modules :: [%{name, prefix}], target :: %{name}, overrides :: %{name => ns}) :: {%{ns => source_name}, [lint]}` (collision → lint `"namespace X: a and b"`, nothing bent).
  - `Derive2.yang(pkg, policies, things, imports) :: String.t` — the package module: `module <pkg> { namespace "urn:actuator:<pkg>"; prefix <pkg>; import …; container trigger { leaf <field> … } }` with `description "Payload of the <pkg> listener."` and `reference "urn:actuator:<pkg>#1"`; formatted by `ExYang.format/1` after `ExYang.parse/1` (the output must parse).
  - `Derive2.net(pkg, rule :: Rule.parse result, things, bindings_ctx) :: {cpn :: String.t, bindings :: [row]}` — one `cpn-spec 1.0` net, `yang import <pkg>`, one `inbox`, one `done`; per handler `h` with suffix `-N` for N ≥ 2: a first transition `guard {local {$r(event) eq "<EV>"}}` plus the handler's own `if` guard as in `guardOf`; forbidden handlers become `refuse-N`; steps chain through `after-<step>` places; the revert handler is not a transition. `row :: %{transition, spec, operation_id, effect, snapshot_operation_id, timeout_ms: 10_000, slots: %{slot => field}}` matching `Actuator.Transducers.Binding` columns. The text must pass `ExCpn.parse/1` and `ExCpn.validate/1`.
  - `Derive2.inbound_spec(pkg, path :: String.t, fields) :: map` (the listener OpenAPI document, `inboundSpec`, 513) and `Derive2.inbound_text(map) :: String.t` (`Jason.encode!(pretty: true)`).
  - `Derive2.outbound(policies, things, catalog) :: [%{step, request :: String.t, civ, effect, inverse}]` via `Template.from_operation/3` and `Template.fill/3` with the sample token.

- [ ] **Step 1: Failing tests**

```elixir
test "prefix gives the namespace; a collision is a lint" do
  assert Namespaces.of("avx-common", "avx") == "AVX"
  assert Namespaces.of("openconfig-bfd", nil) == "OPENCONFIG"
  {_, [lint]} = Namespaces.table([%{name: "a-x", prefix: "home"}], %{name: "home"}, %{})
  assert lint.msg =~ "HOME"
end

test "the Home net is one net with one inbox and three guarded handlers" do
  {cpn, rows} = Derive2.net("home", Rule.parse(elem(home_rule(), 0)), home_things(), home_ctx())
  {:ok, net} = ExCpn.parse(cpn)
  assert {:ok, _} = ExCpn.validate(net)
  assert Enum.count(net.places, &(&1.name == "inbox")) == 1
  assert Enum.any?(net.transitions, &(&1.name == "refuse-3"))
  assert [%{operation_id: "setLightState", effect: "tighten", slots: %{"id" => "light", "state" => "state"}} | _] = rows
end

test "the yang parses and names the listener payload" do
  y = Derive2.yang("home", home_policies(), home_things(), [])
  assert {:ok, _} = ExYang.parse(y)
  assert y =~ ~s(reference "urn:actuator:home#1")
end
```

Read `ExCpn.Net` field names before writing the assertions (`net.places`, `net.transitions`, `.name`).

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: namespaces; derive the data model, one net, bindings, inbound spec, outbound requests`.

### Task 12: Reverse derivations

**Files:**
- Create: `lib/actuator/authoring/reverse.ex`
- Test: `test/actuator/authoring/reverse_test.exs`

**Interfaces:**
- Produces:
  - `Reverse.cpn_to_rule(cpn :: String.t, bindings_text :: String.t, ctx) :: {:ok, rule_text} | {:error, lint}` — ports `cpnToRule` (991–1022): transitions become commands, guards become `if`, `refuse` becomes a forbidden handler, suffixes map to handlers. Round trip `Derive2.net |> cpn_to_rule |> Rule.parse` equals `Rule.parse` of the original on `handlers[].cmds[].{mod,verb,args}` and `conds`.
  - `Reverse.rule_to_vocab(rule_text, ctx) :: {:ok, [String.t]} | {:error, lint}` (`ruleToVocab`, 978–990).
  - `Reverse.apply_inbound_spec(text :: String.t, state) :: {:ok, %{path, fields, pkg}} | {:error, lint}` (`applyInboundSpec`, 524: a changed `/t/<name>` renames the package; new properties become `field` overrides).

- [ ] **Step 1: Failing tests**

```elixir
test "cpn → rule → parse round-trips the commands" do
  {cpn, rows} = home_net()
  {:ok, rule} = Reverse.cpn_to_rule(cpn, Artifacts.encode_bindings_rows(rows), home_ctx())
  assert cmds(Rule.parse(rule)) == cmds(Rule.parse(elem(home_rule(), 0)))
end

test "rule → vocab gives the three lines back" do
  assert {:ok, lines} = Reverse.rule_to_vocab(elem(home_rule(), 0), home_ctx())
  assert lines == home_lines()
end

test "editing the inbound path to /t/garage renames the package" do
  text = Derive2.inbound_text(Derive2.inbound_spec("home", "/t/home", home_fields())) |> String.replace("/t/home", "/t/garage")
  assert {:ok, %{pkg: "garage"}} = Reverse.apply_inbound_spec(text, home_state())
end
```

`Artifacts.encode_bindings_rows/1` is `Artifacts`' private `encode_bindings/1` made public for rows (Task 15 adds it; here add a `@doc false` public wrapper to `Artifacts` taking plain maps).

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: cpn → rule, rule → vocabulary, inbound spec edits`.

### Task 13: The loop record (`author.tcl`)

**Files:**
- Create: `lib/actuator/authoring/record.ex`
- Test: `test/actuator/authoring/record_test.exs`

**Interfaces:**
- Produces:
  - `%Actuator.Authoring.Record{name: String.t, said: [String.t], heard: [String.t | nil] (nil = re-derive), imports: [String.t], target: String.t | nil, namespaces: %{String.t => String.t}, inbound: String.t | nil, fields: [{name, type}], transitions: [String.t], reading: String.t | nil, grammar: …, policy: …, code: …, rule: String.t | nil}` (`rule {…}` pins a starting rule for records with no `said`, the two-lamps demo)
  - `Record.decode(String.t) :: {:ok, t, [diagnostic]}`; `diagnostic :: String.t` `"author.tcl line N: …"`. Uses `ExCpn.Tcl` for words (verify its public function name first; else `Actuator.Artifacts`' `tcl_commands/2` made `@doc false` public). Unknown commands and unterminated braces are diagnostics; the rest loads.
  - `Record.encode(t) :: String.t`, byte-stable round trip; the four transforms are written only when they differ from `Defaults`.
  - `Record.transforms(t) :: %{reading, grammar, policy, code}` with defaults filled.

- [ ] **Step 1: Failing tests**

```elixir
test "round trip" do
  r = %Record{name: "home", said: ["turn on the lights"], heard: [nil], imports: ["avx-common"], target: "home", namespaces: %{"avx-common" => "AVX"}, inbound: "/t/home", fields: [{"detection-id", "string"}], transitions: [], reading: nil, grammar: nil, policy: nil, code: nil}
  text = Record.encode(r)
  assert text =~ "said {turn on the lights}"
  refute text =~ "grammar"
  assert {:ok, ^r, []} = Record.decode(text)
end

test "an unknown command and an unterminated brace are diagnostics" do
  {:ok, r, diags} = Record.decode("name home\nfoo bar\nsaid {open\n")
  assert r.name == "home"
  assert ["author.tcl line 2: unknown command foo", "author.tcl line 3: " <> _] = diags
end
```

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: author.tcl, the loop record`.

### Task 14: The loop

**Files:**
- Create: `lib/actuator/authoring/loop.ex`, `lib/actuator/authoring/repl.ex`
- Test: `test/actuator/authoring/loop_test.exs`, `test/actuator/authoring/repl_test.exs`

**Interfaces:**
- Consumes: everything above plus `Session`'s `Projection`, `Derive.resolve_actions/2`, `Simulate.run/3`, `DryRun.record/1`, `Derive.scenarios/2`, `Scenarios.Runner.run/2`.
- Produces:
  - `%Actuator.Authoring.Loop{record: Record.t, catalog: Catalog.t, lines: [String.t], policies: [map], lints: %{buffer => [lint]}, buffers: %{String.t => String.t}, segments: [Mustache.segment], marks: [{s,e}], bus: [String.t], projection: Session.Projection.t | nil, last_thing: thing | nil}`. Buffer keys: `"transcript" "rule" "policy" "model:<module>" "cpn" "inbound" "inbound-spec" "outbound"`.
  - `Loop.new(Record.t, Catalog.t) :: t` (derive everything).
  - `Loop.say(t, utterance) :: t` (append `said`, tighten, append `heard` nil or a hint to the bus).
  - `Loop.edited(t, buffer, text) :: t` — order from the prototype's `edited()`: snapshot the record, apply the buffer's reverse mapping (`rule` → `Lens.edit`; `transcript` heard-line edit → pin the heard line, keyword edits → `Grammar.rename_terminal` on the record's grammar and every heard line; `cpn` → `Reverse.cpn_to_rule` → `rule_to_vocab`; `inbound-spec` → `Reverse.apply_inbound_spec`; `model:<pkg>` → declared leaves become `fields`; `model:<import>` → import source replaced), re-derive, then record one bus line `"<buffer> → <what changed>"`.
  - `Loop.prompt(t, pane, line) :: t` via `Repl.eval/3` (ports `replEval`, 1023–1042: `api`: `/t/name`, `field name type`, `drop name`; `model`: `module name`, `namespace NAME`, any YANG statement appended; `action`: `guard step {expr}`, `binding …`, `transition …`; `ide`: Anemos statements, `when …`, `revert`).
  - `Loop.extra(t) :: %{author_record: String.t, policies: String.t, rule: String.t}` (`Record.encode`, `Policy.records`, the rule buffer) for `Session.accept/4`'s `:extra` (Task 15).
  - `Loop.projection(t) :: Session.Projection.t` — synthesized `%Document{name, prose: said joined, trigger: fields, actions: one %Document.Action{name: step, source: {:fire, target, operation_id}, slots, snapshot: snapshot_operation_id, effect} per binding row, scenario_refs: ["every-action-fires"]}`; `net_source`/`yang_source` from the loop; `templates` via `Derive.resolve_actions/2`; `sample` via `Derive.sample/2`; `simulation`, `dry_run`, `scenarios`, `context_map`, `diagnostics` as `Session.project/2` computes them. Make `Session.project/2` reusable by extracting its tail into a public `Session.finish(%Projection{}, catalog) :: Projection.t` (`@doc false`) that takes a projection with document, net_source, yang_source, templates, sample filled; `Session.project/2` calls it too.

- [ ] **Step 1: Failing tests** reproducing the prototype's checks:

```elixir
setup do
  {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
  %{loop: Loop.new(rec, Catalog.load("catalog"))}
end

test "home derives three policies, a rule, a module, one net and the spec", %{loop: l} do
  assert length(l.policies) == 3
  assert l.lints["rule"] == []
  assert l.buffers["model:home"] =~ "module home"
  assert l.buffers["inbound-spec"] =~ "/t/home"
  assert l.projection.dry_run.passed?
end

test "an info edit on the rule rewrites the statement everywhere", %{loop: l} do
  l2 = Loop.edited(l, "rule", String.replace(l.buffers["rule"], ~s(?light "on"), ~s(?light "off"), global: false))
  assert hd(l2.lines) =~ ~s(CHANGE "state=off")
  assert hd(l2.policies)["statement"] =~ "state=off"
  assert l2.buffers["cpn"] =~ "off"
end

test "a frame edit updates the hidden template and every handler", %{loop: l} do
  l2 = Loop.edited(l, "rule", String.replace(l.buffers["rule"], "set prior_light", "set was_light", global: false))
  assert l2.record.code =~ "set was_light"
  assert length(Regex.scan(~r/set was_light/, l2.buffers["rule"])) == 2
end

test "a keyword edit in a heard line renames the grammar", %{loop: l} do
  t = String.replace(l.buffers["transcript"], "DIFFERENCE", "UNLESS", global: false)
  l2 = Loop.edited(l, "transcript", t)
  assert l2.record.grammar =~ ~s("UNLESS")
  assert Enum.all?(l2.lines, &(not String.contains?(&1, "DIFFERENCE")))
  assert l2.lints["rule"] == []
end

test "a broken rule keeps the previous projection and lints", %{loop: l} do
  l2 = Loop.edited(l, "rule", "rule {")
  assert [%{line: 1}] = l2.lints["rule"]
  assert l2.buffers["cpn"] == l.buffers["cpn"]
end

test "repl: /t/garage renames the package", %{loop: l} do
  l2 = Loop.prompt(l, "api", "/t/garage")
  assert l2.record.name == "garage" and l2.buffers["cpn"] =~ "yang import garage"
end
```

`priv/authoring/demo/home.tcl`: `name home`, the three `said` lines from the prototype's `?demo=home` (line 1344), `import avx-common`, `target home`, `inbound /t/home`. `two-lamps.tcl`: `name two-lamps`, `target lamp`, imports `two-lamps` and `lamp-types` as `module` text in `catalog/terms/` (from `DEMO_YANG`, `DEMO_TYPES`, 1239–1265), and the rule pinned via `rule {…}`? No: the two-lamps demo starts from a rule, not a desire. When `record.rule` is set and `said` is empty the loop starts from `Reverse.rule_to_vocab`.

- [ ] **Step 2–5:** run, implement, pass, commit `authoring: the loop; prompts; demo records`.

### Task 15: Bundle additions

**Files:**
- Create: `priv/repo/migrations/<ts>_versions_author_record_policies_rule.exs` (text columns `author_record`, `policies`, `rule` on `transducer_versions`)
- Modify: `lib/actuator/versions/version.ex` (fields, cast), `lib/actuator/artifacts.ex` (bundle `author.tcl`, `policies.cr`, `rule.anemos`; load reads them back into `loaded.attrs`; manifest hashes the three), `lib/actuator/authoring/session.ex` (`accept/4` takes `opts[:extra]` `%{author_record, policies, rule}` merged into the draft attrs)
- Test: `test/actuator/artifacts_test.exs` (extend), `test/actuator/authoring/accept_test.exs` (extend)

**Interfaces:**
- Produces: a bundle with the three files when the version has them; `Artifacts.load/1` returns them in `attrs`; the channel carries them unchanged (it carries the map).

- [ ] **Step 1: Failing tests**

```elixir
test "a version with author record, policies and rule bundles and loads them" do
  v = version_fixture(author_record: "name home\n", policies: "O \"s\" ≝ urn:actuator:home#1 ∴ 00000000-0000-4000-8000-000000000000\n", rule: "rule home {\n}\n")
  b = Artifacts.bundle(v)
  assert b["author.tcl"] == "name home\n" and b["rule.anemos"] =~ "rule home"
  assert b["manifest.tcl"] =~ "rule "
  {:ok, loaded} = Artifacts.load(b)
  assert loaded.attrs.policies =~ "urn:actuator:home#1"
end
```

Follow `artifacts_test.exs`'s existing fixture helpers.

- [ ] **Step 2–5:** `mix ecto.migrate`, run, implement, pass, commit `artifacts: author.tcl, policies.cr, rule.anemos travel with the version`.

### Task 16: `AuthorLive`, the route, the hook

**Files:**
- Create: `lib/actuator_web/live/author_live.ex`, `assets/js/buffer.js`
- Modify: `lib/actuator_web/router.ex` (`live "/author", AuthorLive, :index` in the `:authoring_node` scope's `live_session`), `assets/js/app.js` (register `Buffer`), `assets/css/app.css` (the prototype's `.l`, `.code`, `.c`, `.mark`, `.bad`, `.prompt` rules, ported from its `<style>`, tokens from gos_ui)
- Test: `test/actuator_web/live/author_live_test.exs`

**Interfaces:**
- Consumes: `Loop`, `Session.accept/4`, the principal handling `AuthoringLive` uses (copy its `mount` for the principal and the catalog).
- Produces: events `say %{"text"}`, `edit %{"buffer","text","caret"}`, `prompt %{"pane","line"}`, `tab %{"pane","id"}`, `save`, `accept %{"name"}`; `?load=NAME` reads `<artifacts_path>/NAME/author.tcl`, `?demo=home|two-lamps` reads `priv/authoring/demo/<x>.tcl`. Push event `"buffer"` `%{buffer, text, caret, marks, lints}` to the hook after each loop step for every changed buffer.
- Hook contract: element `id="buf-<key>"`, `phx-hook="Buffer"`, `phx-update="ignore"`, `data-buffer=<key>`, `data-prompt="pane"`; the hook renders text into `<div class="l">` line blocks with hanging indent from the line's leading whitespace and a `.c` column for `;`/`#`/`//` trailing comments (prototype `cols`/`bw`, 453–454), applies marks and lints, sends `edit` 150 ms after the last keystroke, and sends `prompt` on Enter in the prompt line.

- [ ] **Step 1: Failing LiveView tests**

```elixir
test "the home demo renders every pane", %{conn: conn} do
  {:ok, view, _} = live(conn, ~p"/author?demo=home")
  assert has_element?(view, "#buf-transcript")
  assert has_element?(view, "#buf-rule")
  assert has_element?(view, "#buf-model\\:home")
  assert has_element?(view, "#buf-cpn")
  assert has_element?(view, "#omni")
end

test "saying a sentence adds a heard line", %{conn: conn} do
  {:ok, view, _} = live(conn, ~p"/author")
  view |> form("#omni", %{"text" => "when the presence sensor detects someone is there, turn on the lights"}) |> render_submit()
  assert render(view) =~ "no target"   # before a target is chosen the bus asks for one
end

test "accept with a failing dry run refuses in the bus line", %{conn: conn} do
  {:ok, view, _} = live(conn, ~p"/author?demo=home")
  view |> element("#accept") |> render_click()
  assert has_element?(view, "#bus")
end
```

Use the `conn` setup `authoring_live_test.exs` on main uses (basic auth header, principal).

- [ ] **Step 2–5:** run, implement, pass, commit `author: the LiveView at /author; the Buffer hook`.

- [ ] **Step 6: Look at it**

Run: `mix phx.server` in the background, open `http://localhost:4000/author?demo=home` with the preview tool, and compare against `docs/design/authoring-ux.html?demo=home`. Fix layout drift in `app.css`. Commit.

### Task 17: End to end and docs

**Files:**
- Modify: `README.md` (a section "Author from a desire": `/author`, `author.tcl`, the three new bundle files, `ex_commonrule`), `docs/superpowers/specs/2026-12-08-authoring-port-design.md` (status line)
- Test: `test/actuator/authoring/author_e2e_test.exs`

- [ ] **Step 1: Failing end-to-end test**

```elixir
test "home: record → loop → accept → bundle → load → version answers on the listener" do
  {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
  loop = Loop.new(rec, Catalog.load("catalog"))
  {:ok, v} = Session.accept(Loop.projection(loop), "home", loop.catalog, author: "alice", extra: Loop.extra(loop))
  b = Artifacts.bundle(v)
  assert Map.has_key?(b, "author.tcl") and Map.has_key?(b, "policies.cr") and Map.has_key?(b, "rule.anemos")
  assert {:ok, _} = Artifacts.load(b)
  # approve as bob, deploy, post a trigger, as accept_test / channel_test do on main
end
```

Copy the approve/deploy/post steps from `test/actuator/channel_test.exs` on main.

- [ ] **Step 2–4:** run, fix, pass.
- [ ] **Step 5: `sh demo/two-nodes.sh`**, author on 4002 at `/author?demo=home`, accept, approve as `bob`, deploy, `curl -X POST localhost:4001/t/home` with the sample body from the inbound spec. Expected: 202 and a job.
- [ ] **Step 6: `mix precommit`** clean. Commit `docs: author from a desire`.
