# Issues

Known shortcuts and open work. Each entry names the ceiling and the upgrade
path. Remove the entry when the shortcut is gone.

## Shortcuts

### Clients cannot register a websocket for updates

Requirement (Ian, 2026-11-24): a client registers *their* websocket, and
Actuator sends job status updates to it. Today `POST /t/<name>` replies `202`
with a job id and the caller polls `GET /t/<name>/jobs/<id>`. Status changes
are already broadcast on PubSub `jobs:<name>`; the missing piece is the
registration (a websocket URL the client owns, per job or per transducer)
and an outbound connection that relays those broadcasts.

## Requirements carried from the discarded admission-control branch

Worktree `t3-d3a8a805` (uncommitted, discarded 2026-11-24) bundled the
rejected admission-control runtime with other work. The runtime is gone by
design (see the queue model in README). These requirements it addressed
stand and are not yet met on this branch:

- **Bound API specs are immutable where it matters.** While any binding
  references a spec, its source, base URL, and auth header cannot change in
  ways that alter calls, and it cannot be deleted. Today
  `bindings.api_spec_id` is `on_delete: :delete_all` (see the shortcut
  above).
- **Approved versions pin their inputs.** Release 1: every approved
  transducer version pins the specs and bindings it was approved with, even
  while inactive.
- **Delete by typed name, tolerant of stale rows.** All admin indexes confirm
  deletion by typing the name, and a row deleted elsewhere is removed from
  the list with a notice instead of raising. Transducers have this;
  API specs and YANG modules do not.
- **One source-upload path for every admin form.** Transducers, API specs,
  and YANG modules each take a pasted document or a dropped file through the
  same handling, with name inference from the filename.
- **A rename retires the previous endpoint.** Renaming a transducer must stop
  serving `POST /t/<old-name>`.
- **Edits never drop in-flight work.** Met by the queue model: a running job
  finishes on the source it started with; the next job runs the new one.
- **No mailer.** Swoosh and `Actuator.Mailer` are scaffold leftovers with no
  use. Remove them.
- **Optional local dev deps.** `vet_cli` should be included only when
  `ACTUATOR_VET_CLI_PATH` is set, so a clone without the vet repo builds.

### No authentication

Removed 2026-11-24 on Ian's instruction: no bearer token on `/t`, no basic
auth on `/admin`. Reaching the port is the credential; the network in front
decides who reaches it. Per-caller identity, when it comes, is a requirement
below, not a token to put back.

### Listener token is the raw JSON body

`POST /t/:name` puts the whole body on the entry place with no schema check.
The entry place's YANG type now resolves to a stored module node, but the
body is not checked against it: `ex_yang` has no RFC 7951 instance validator
yet. Upgrade: when it does, validate the body against the entry place's node
before accepting, and derive the listener spec's request schema from it.

### Place types are only checked when the net imports

`Actuator.YangModules.resolve/1` skips a net with no `yang import` lines, so
the lamp demo's `home:request` passes with nothing stored. Upgrade: once
every net in use imports its modules, make an untyped prefix an error.

### API spec `auth_header` is stored in plaintext

`Actuator.ApiSpecs.ApiSpec.auth_header` holds a live credential in the SQLite
row, redacted from inspect but not encrypted. Prototype only. Upgrade: reference
a secret through the credentials broker (`Comn.Secrets`) and resolve at call
time.

### Deleting an API spec silently drops its bindings

`bindings.api_spec_id` is `on_delete: :delete_all`, so the next job for an
affected transducer runs the transition unbound, moving tokens as the arcs say
with no API call and no warning. Upgrade: restrict the delete while bindings
exist.

### Action response fan-out is uniform

`Actuator.Transducers.Action` produces the same token (input merged with
`status` and `response`) for every out place of the bound transition. The net
cannot route on the response yet. Upgrade: `local` guards on downstream
transitions already can read `$tok(status)`; a per-arc expression language in
`cpn-spec 1.1` would let the transition itself choose.

### A scope refusal is a definite refusal but answers 500

The scope gate (`Action.in_scope/3`, PRD PR-06) refuses a tighten whose
before-state does not carry the policy label: nothing is sent, and the
journal records `action.refused` with reason `scope`. But `Jobs.outcome/2`
maps `{:scope, label}` to **500** — a definite refusal (the target is out of
scope, the change never left) wearing a server-error code, next to genuine
failures like transport errors (502/504) and the no-deadline gate bug (500,
also wrong: that one is a 500 by construction, this is not). Upgrade: map
scope refusal to a 4xx class (403 reads closest — the caller's detection
names a target the version may not touch), and re-check the other `outcome/2`
clauses for the same mismatch while there.

### CSP allows inline styles

The browser pipeline sends a Content-Security-Policy with `style-src
'unsafe-inline'`: LiveView's JS commands and the design-system components set
`style` attributes. `script-src` is `'self'` only. Upgrade: none planned;
inline style attributes are how the components carry their token variables.

## PRD deviations

Written against PRD Draft 0.1 (2026-11-16) and renumbered to Draft 0.2
(2026-12-02). Draft 0.2 adopted several of the verdicts below (run = job,
request mapping as a decision, before-state in the journal) and replaced
"compensation" with reversal by before-state write-back. Each entry needs
re-reading against 0.2 before it is acted on.

Where the code as written differs from [docs/prd.md](docs/prd.md). Each entry
names the deviation, why it exists, and the verdict: **rewrite** (the code
moves to the PRD) or **requirement** (the PRD is wrong or incomplete and
should change). Entries that are also shortcuts above are cross-referenced,
not repeated. The lens: a transducer is an HTTP API for one thing. Each
request is processed and answered on its own, as in any web server. Any
coupling between requests is written into the net by its author. The journal
is the record of what each request did.

### Listener does no intake checks

`TransducerController.actuate/2` replies `202 {status, job, transducer, place,
href}`; the job is the run object PR-02 asks for. The web-server part of
PR-02 is plain intake and stands: `422` on schema violation, `401` per caller
credential, a bounded body size. `503` on a full mailbox does not apply: the
queue is the table, not a process. Verdict: **rewrite**, now that the data model is YANG (PRD §3). The code's
`404` for a transducer that is not enabled is right and missing from PR-02.
Verdict: **requirement**, add it. PR-07's `200` with the existing job id on a
duplicate detection id is open: dedupe is either the thing's own idempotency
(set lamp on twice is one state) or a place in the net the author adds.
Verdict: **requirement**, either drop PR-07 or restate it as a net pattern.

### No credential per caller

See the shortcut above. PR-02 and §8 require a credential per caller per
transducer. Verdict: **rewrite**. PR-08 counts corroboration by distinct
callers, and corroboration is a join written in the net, so the listener
must also stamp the authenticated caller onto the request it enqueues or the
net has nothing to join on. Same rewrite, one more field.

### Admin has no principals

`/admin` is open. PRD §8 needs named principals with `author` and
`approver` roles so PR-14 can
refuse self-approval. Why: "the only user of the multi-user system is the
admin" was the stated prototype assumption. Verdict: **rewrite**. Note the
review finding that run-time relax approval (PR-08) and version approval
(PR-14) are different authorities sharing the name `approver`; settle that
in the PRD before building roles.

### Transducers are enabled on create, no versions, no approval

`Transducer` has `enabled: true` by default and `Transducers.update/2`
rewrites the live definition in place. PR-14 wants versions, a draft that
never touches the running version, and enabling gated on an approver, a
recorded dry run (PR-11) and reversibility (PR-04). Why: a single mutable row
was enough to iterate on the lamp. Verdict: **rewrite**. Default to disabled,
add a versions table, and make `enabled` the result of approval rather than
a checkbox. PR-14's "old version finishes its in-flight runs" is a graceful
restart: stop accepting, let the marking drain, swap. Bandit does the same
for connections. "Instance restart drops in-flight tokens" above is the
runtime side of that.

### Bindings carry no effect, inverse, or scope

`Binding` is transition, api spec, operation id. Per-row and per-operation
facts belong here and are missing: PR-04's `effect` (`tighten`, `relax`,
`observe`) and the inverse operation for a `tighten`, PR-06's scope (which
subjects this row may touch) and the rule for reading a step's target out of
its request (D4). Verdict: **rewrite** (additive), after D1 and D4. Not
here: PR-08's `N` and expiry and PR-07's dedupe window. Those describe how
requests combine, which is the net's job, not a config column. Verdict:
**requirement**, move them into the net (expiry needs D1's timed
transitions).

### Request is the whole token, response fan-out is uniform

`Action.perform/4` sends the consumed token as the request and merges
`status` and `response` into every out place (see "Action response fan-out
is uniform"). PR-03 acknowledges this and defers the request mapping to D3.
What the PRD misses: the **Confirmation** step (§3, PR-10) must judge
whether the readback proves the change, which is a predicate on the
response, and D3 only covers request mapping. Verdict: **requirement** for
D3 (add response predicates), then **rewrite** once `cpn-spec 1.1` settles
the expression language.

### Timeouts and retries are implicit and global

`Action` passes `retry: false` and inherits Req's default receive timeout.
PR-04 and NFR-02 want a declared timeout on every step. A step is one HTTP call to the thing, so its
timeout is a property of the binding, not of the net; there is no retry in
the net by design (a failed call fails the job, and the caller decides).
Verdict: **rewrite**, now: a `receive_timeout` column on `Binding`. No
`cpn-spec 1.1` dependency. D1 is only needed for net-level time
(corroboration expiry).

### Credential in the row, not the broker

See "API spec `auth_header` is stored in plaintext". PR-15 names
`Comn.Secrets`, which exists in the comn dependency. Verdict: **rewrite**;
the spec stores a secret name, `Action.auth/1` resolves it per call.

### Journal is in-memory telemetry

`Jobs.run/1` wires the `ExCpn.Instance` journal to `Telemetry.journal/2`;
the job row keeps only the outcome. Nothing per transition is written to
SQLite, nothing is hash-chained, and the `{:fired, transition, binding,
marking}` event carries no request or response body, so even a persisted
copy would not satisfy PR-09. Under this lens the journal is the
only record of what a request did, so it carries more weight, not less.
Verdict: **rewrite**. `Action` must emit request and response events itself,
since ex_cpn does not see HTTP, and each entry must carry the detection id
from the request. One point the PRD must fix first: §4 says Evidence never
blocks enforcement while PR-09 and PR-04 require synchronous writes. Web
servers log asynchronously and alarm on failure; the PRD can choose that or
synchronous, but must choose.

### Deleting an API spec changes a running transducer

See the shortcut above. PRD §4 says Execution only runs an approved version,
which implies the version pins the specs and bindings it was approved with.
The PRD does not say so. Verdict: **requirement**, state that an approved
version is immutable including its api specs; then **rewrite** the delete
to restrict while any version references the spec.

### Outbound TLS can be relaxed by configuration

`Action` merges `Application.get_env(:actuator, :req_options)` into every
request. It exists so tests can plug `Req.Test`, but in prod it can also
disable TLS verification, which NFR-05 forbids. Verdict: **rewrite**, small:
restrict the override to test, or whitelist the keys it may set.

### Telemetry events

`Telemetry` emits fired, failed, accepted, rejected. NFR-06 adds
reversed, contained, approval-pending, journal-write-failed. Contained,
reversed, and approval-pending are places a request reaches in the net,
and the fired event already names the transition that got it there.
Verdict: **requirement**, express those three as "request reached place X"
over existing events; journal-write-failed is new and is a **rewrite** with
the journal.

## Design system gaps

The admin UI is built on [imsmith/gos-ui](https://github.com/imsmith/gos-ui),
the Phoenix consumer of the GRID·OPS design system
([imsmith/design-system](https://github.com/imsmith/design-system)). What is
left is what gos-ui or the manual does not carry yet. Each is a **system**
item: it belongs upstream, and `core_components.ex` holds the local stand-in
until then.

### Components gos-ui has CSS for but no HEEx component

File drop (`ds-drop`), code block and copy button (`ds-code`, `ds-copy`),
progress bar. `core_components.ex` has `file_drop/1` and `code_block/1` on
those classes; the copy button's two-second swap is a colocated hook there.
Upgrade: move them into gos-ui, with `file_drop` taking an `UploadConfig`.

### gos-ui's table takes a list, its button only renders a `<button>`

The index pages need a DOM id per row and a LiveView stream, and most buttons
navigate. `core_components.ex` redefines `table/1` (stream-aware, row ids,
an empty-state row) and `button/1` (renders `<.link>` when given `navigate`,
`href`, or `patch`). Upgrade: stream support and `navigate` upstream, then
delete the local copies.

### Form fields wrap gos-ui markup by hand

gos-ui's `input`, `textarea`, `select`, `checkbox` do not take a
`Phoenix.HTML.FormField`. `core_components.ex` `input/1` renders the same
`ds-field` anatomy from a field. Upgrade: a `field` attr upstream.

### Layout utilities are Tailwind's

Flex, grid, and gaps use Tailwind classes on the 8px steps that coincide with
the system's scale (`gap-2` = `space-1`, `gap-4` = `space-2`, `mb-6` =
`space-3`). Colors, type, radii, and components are the system's. Upgrade:
gos-ui layout primitives, or stay here; the values agree.

### One theme per deployment, no switch

`config :actuator, theme: :tron, mode: :dark` sets `data-theme` and
`data-mode` on `<html>`. There is no in-page switch and light mode is not
exercised. Upgrade: `<.theme_switch>` with a session-backed preference once
anyone wants it.

### The net diagram is not in the catalog

`NetDiagram` draws on chrome roles: `text`/`border`/`surface` for structure,
the token count in `accent`, an enabled transition as `accent` fill with
glow, a bound one outlined in `accent`. The manual has no net or graph
component. Upgrade: a catalog entry once this shape has settled.

### Drag-over has no tint

The file drop promotes its edge on hover and focus from CSS; LiveView's
`phx-drop-target` adds no class on drag-over, so the `ds-drop--over` tint
never shows. Upgrade: a small hook that toggles the class.

### Events live in the LiveView

The transducer page keeps the last 50 journal events in an assign and shows
them in `<.log_view>`. Upgrade: the journal store (see PRD deviations).

## Open

- Hierarchical nets, reversal, timed transitions are not in `cpn-spec 1.0`
  (tracked in `ex_cpn`).
- No audit journal; `ExCpn.Instance` journal events are not persisted.
