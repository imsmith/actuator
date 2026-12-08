# Authoring port: `/author` in Phoenix LiveView

Date: 2026-12-08. Status: built on branch `author` (plan `docs/superpowers/plans/2026-12-08-authoring-port.md`). Prototype: `docs/design/authoring-ux.html` at `d027d7c` on
branch `authoring-ux`. Builds on `main` at `fc24a05`, which is 85 commits
ahead of that branch and already holds the authoring session, versions,
artifacts and the two-node channel.

## Intent

Turn the prototype into the real authoring tool. The author types a desire;
the system tightens it into the behavior-catalog vocabulary, states it as a
commonrule policy, writes the Anemos rule, and derives the YANG data model,
the CPN action model, the inbound API spec and the outbound requests. Every
pane is a buffer on one loop. The rule is a projection: information spans
route edits to the statement, frame edits route to the hidden template.

The output is a transducer package, the artifacts bundle that `main` already
defines. The data plane imports the bundle over the existing channel. That is
the only coupling between authoring and the data plane, and `main` already
enforces it: two releases from one application, routes and children by
`Actuator.role/0`.

## What main already has, and is kept

- `Actuator.Authoring.Session`: `evaluate/2` projects a policy document into
  statement, YANG, net, templates, sample, simulation, dry run, scenarios,
  diagnostics; `accept/4` writes the draft version, the bindings with slots,
  effect, snapshot and timeout, the manifest, the journal entry and the
  artifacts. Accept needs a passing dry run and scenarios.
- `Actuator.Authoring.Document`: the Markdown document with `trigger`,
  `term`, `action`, `scenarios` fences. Its net is a chain with no guards.
- `Actuator.Authoring.Catalog`: `catalog/{specs,terms,actions,scenarios,drawings}`.
- `Actuator.Artifacts`: bundle, write, load; `manifest.tcl`,
  `action-model.cpn.tcl`, `bindings.tcl`, `data-model/*.yang`,
  `specs/*.json`, `scenarios/*.feature`, `scenario-results.tcl`,
  `dry-run.tcl`, `drawings/*.svg`.
- `ActuatorWeb.AuthoringLive` at `/admin/authoring`: the document editor with
  ten tabs. It stays as it is. `/author` is the second front end to the same
  session.
- `Actuator.Scenarios.Gherkin`: a Gherkin parser. No `ex_gherkin` needed.
- `ApiSpec` operations and `Authoring.Template.from_operation/3`: OpenAPI
  reading. No `ex_openapi` needed.

## Goals

- `/author` works end to end for the Home demo (presence sensor, lights) and
  the two-lamps demo, with the prototype's buffers and loop.
- The transformations live in Elixir and use the real parsers: ExYang, ExCpn,
  Anemos, ex_commonrule.
- Accept from `/author` produces a version whose bundle deploys over the
  channel and answers `POST /t/home` on the runtime node.

## Non-goals

- Voice input. The dot stays a placeholder.
- Replacing `/admin/authoring` or the Document format.
- Template-editable YANG, inbound spec or CPN frame. They stay code-generated
  as in the prototype.
- Executing the Anemos rule on the runtime. The CPN owns control flow; the
  rule is carried as an artifact until the runtime gains an Anemos step.

## Anti-goals

- Forms, dropdowns, stacked panes, visible template or grammar tabs.
- Transformation logic in JavaScript.
- A new persistence store for authoring state. The loop record is a file in
  the bundle, under the author's own version control like the rest.
- YAML or JSON anywhere new. OpenAPI documents are the one existing JSON.

## Constraints

- Phoenix 1.8, LiveView 1.2, SQLite, gos_ui, Tailwind v4.
- CSP `script-src 'self'`: JavaScript lives in `assets/js` or colocated hooks.
- `/author` sits in the `:authoring_node` pipeline beside `/admin/authoring`,
  with the same auth and principal handling.
- New deps: `anemos` (github imsmith/anemos, parser only; its application
  must not need to run for `Anemos.Parser.parse/1`, or the dep is
  `runtime: false` and the parser's error registry is started by the test
  and the authoring release explicitly) and `ex_commonrule` (new, github
  imsmith/ex_commonrule, written as part of this work).
- CLAUDE.md rules: no pattern kills, no deletions without asking, lint-clean
  markdown, generated artifacts carry only the policy reference.

## Approaches considered

1. Client-side port, the prototype JavaScript as one hook. Rejected: the
   parsers and the session are Elixir.
2. A separate authoring app posting bundles to the channel. Already what
   `main` is, by release role; a second repo adds nothing now.
3. Chosen: a second front end on the existing session. The loop produces a
   `Session.Projection` the way `Document` does today, and everything after
   the projection (simulate, dry run, scenarios, accept, artifacts, channel)
   is reused unchanged.

## Design

### Where the work lands

Start a branch from `main`. Cherry-pick the prototype commit (one file,
`docs/design/authoring-ux.html`) so the reference travels with the code.

### The loop record: `author.tcl`

One Tcl file, one command per line, the author's whole input and nothing
derived:

```tcl
name home
said {the lights should come on when someone is in the room}
said {and go off ten minutes after they leave}
heard {WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" CHANGE "state=on"}
import avx-common
target home
namespace home HOME
inbound /t/home
field detection-id string
reading {...}
grammar {...}
policy {...}
code {...}
```

`said` lines are the transcript; `heard` lines are the vocabulary lines as
pinned by the author (an unpinned heard line is re-derived from `said`).
`reading`, `grammar`, `policy`, `code` carry the four transforms only when
edited away from the defaults in `priv/authoring/{reading,grammar,policy,code}.txt`.
`target` names an OpenAPI document in `catalog/specs/`. `import` names a
YANG module in `catalog/terms/`. `namespace`, `inbound`, `field` and
`transition` lines are the prototype's prompt-line overrides.

The bundle gains `author.tcl`, `policies.cr` and `rule.anemos`.
`Actuator.Artifacts.load/1` reads them back; `Version` gains three text
columns `author_record`, `policies`, `rule` for them. Two small data-plane
changes ride along: `Template.fill/3` treats a quoted slot binding (`state {"on"}`)
as a literal, and the simulator caps a run at 200 firings. Nothing else in
the data plane changes.

### Modules, all under `Actuator.Authoring`

Pure functions, text in, text or struct out, ported from the prototype
function by function:

- `Vocabulary.Catalog`: the CIV ids, synonyms and facets from
  `catalog/vocabulary/catalog-v1.csv` (copied from `~/github/behavior-catalog`).
  `Catalog.load/1` gains the `vocabulary` kind.
- `Vocabulary.Grammar`: ISO 14977 EBNF subset (`ebnf`, `gmatch`, `gparse`,
  `gfind`, `vkeys`), `parse_line/2`, `rename_terminal/3`.
- `Vocabulary.Reading`: `tighten/3` with the reading patterns, synonyms,
  number words and the last-THING anaphora.
- `Mustache`: `{{k}}`, `{{#s}}`, `{{^s}}`, `{{.}}` with segment provenance:
  each output segment is a literal template range or a value path.
- `Policy`: vocabulary lines → policy maps → commonrule text through the
  policy template, encoded and re-parsed with `ExCommonrule`.
- `Rule`: policies → Anemos text through the code template;
  `Anemos.Parser.parse/1` is the lint. `parse_rule/1` ports `parseRule`
  (handlers, dwell, commands, conditions, notes).
- `Lens`: `edit/3` → `{:info, path, value} | {:frame, range, text} | :derived`;
  heard-line keyword edits go to `Grammar.rename_terminal/3`.
- `Namespaces`: `ns_of/2` from the YANG prefix, overrides, collision lint.
- `Derive2`, or extend `Derive`: from the parsed rule, the imports and the
  target spec: the YANG module as ExYang structs encoded with
  `ExYang.format/1`; one net with one `inbox` where each handler's first
  transition is guarded on its event (the prototype's `inbox-N` nets fold
  into one), encoded with `ExCpn.encode/1`; the bindings rows; the inbound
  OpenAPI document; the outbound request previews via `Template`.
- `Reverse`: `cpn_to_rule/2`, `rule_to_vocab/2`, `apply_inbound_spec/2`.
- `Repl`: the prompt lines, `eval/3`, one clause per prompt form.
- `Loop`: the state struct (record, derived buffers, lints, carets) and
  `edited/3` in the prototype's settled order: snapshot, apply, re-derive,
  reverse-derive. `projection/2` builds a `%Session.Projection{}` with a
  synthesized `Document` (name, prose = transcript, trigger from the
  package module, one `action` per bound step with fire, effect, snapshot,
  slots, `scenario_refs` defaulting to `every-action-fires`), the loop's own
  `net_source` and `yang_source`, and `Derive.resolve_actions/2` for the
  templates. Simulation, dry run and scenarios then come from `Session`
  unchanged.

### LiveView: `ActuatorWeb.AuthorLive` at `/author`

One LiveView, no LiveComponents. Assigns: `loop`, active buffer, tab per
pane, principal. Layout is the prototype's: header with the bus line; API
pane (inbound, inbound spec, outbound); IDE pane (transcript with the
omnibox, rule); DATA MODEL pane (one buffer per module); ACTION MODEL pane
(graph via `ActuatorWeb.NetDiagram` with the prototype's spacing, cpn).
gos_ui for chrome only.

Events: `say`, `edit` (buffer, text, caret), `prompt`, `tab`, `save`
(writes `author.tcl` to the artifacts path), `accept` (as
`/admin/authoring` does: `Session.accept/4` with the author principal and
the artifacts dir). `?load=NAME` reads `artifacts/NAME/author.tcl`.

### The `Buffer` hook, the only JavaScript

Ports `ce(el)` and the wrap: contenteditable `<pre>` of line blocks with
hanging indent, comment column, dotted information marks, lint highlight,
prompt line. Sends `edit` on input (debounced), restores the caret from the
reply. Never transforms text. `assets/js/buffer.js`, registered in `app.js`.

### `ex_commonrule`

At `~/github/ex_commonrule`, Elixir, AGPLv3, shaped like `ex_cpn`:
`parse/1` per `commonrule.ebnf` → `%ExCommonrule.Policy{}`; `encode/1`
byte-stable inverse; `ExCommonrule.Modality` from `commonrule.yang` with
symbol and English form; the two files vendored under `priv/`; doctests plus
round trips over the prototype's policies.

### Catalog additions

`catalog/specs/home.json`, `thermostat.json`, `dns.json` from the prototype's
`CATALOG`; `catalog/terms/avx-common.yang` and the other `YLIB` modules;
`catalog/vocabulary/catalog-v1.csv`. Demo loop records in
`priv/authoring/demo/{home,two-lamps}.tcl`.

## Left to the builder

- Module boundaries inside `Derive2`; the EBNF subset's edge cases. The
  prototype is the reference and its scripted checks (`lens.html`,
  `home1-4.html` in the session scratchpad) are the acceptance behaviour.
- Debounce and caret protocol of the hook.
- Whether `Derive` is extended or a sibling module is cleaner.
- Test layout per the repo's `test/` conventions and AGENTS.md.

## Acceptance

1. `/author?load=home` shows the three heard lines, three policies, the
   rule, `home.yang`, one net and the inbound spec as the prototype does.
2. Editing `"on"` to `"off"` in the rule changes the statement, the heard
   line, the policy, the YANG and the net.
3. Editing `prior_` to `was_` in the rule changes the hidden code template
   and every handler.
4. Editing `DIFFERENCE` to `UNLESS` in a heard line renames the grammar
   terminal and every line follows.
5. Accept writes a bundle with `author.tcl`, `policies.cr`, `rule.anemos`;
   `sh demo/two-nodes.sh`, approve and deploy as today, and the runtime
   answers `POST /t/home`.
6. `mix precommit` is clean. `ex_commonrule` tests pass.
