# Actuator: Usability and API Ergonomics (Forensic Review)

Scope: `lib/actuator_web/` (router, LiveViews, controllers, components,
layouts, plugs), `assets/`, the parts of `lib/actuator/` that shape the UI or
the API surface, `docs/prd.md`, `README.md`, `ISSUES.md`, `demo/`. The
vendored `deps/gos_ui` was read only to see what its components do for
accessibility and state. Nothing was run; every finding is from the source.
Line numbers are against commit `fc24a05`.

## 0. Summary

Actuator's UI is a small, well-built admin console. Most of its usability
problems come from the product, not the widgets: two governance models, two
deployable roles and two names for the same thing all show up on one
unexplained sidebar.

What works:

- The design-system discipline holds up. Every page uses the same shell,
  header, tables, empty states and state tags (glyph plus word, never colour
  alone).
- The authoring session (`/admin/authoring`) is a real REPL. It re-derives
  ten projections every 150 ms after typing stops, shows how long that took,
  and refuses Accept until the dry run and scenarios pass.
- Typed-name delete confirmation, live job lists over PubSub, a "connection
  lost" toast, and clear 4xx/5xx bodies on the listener.

What does not:

1. **The sidebar ignores the node's role.** Every node shows all seven
   sections. On an `authoring` or `runtime` node, half of them land on a bare
   404 page. On an authoring node, `/` itself is that 404.
2. **There are two ways to create and change a transducer, and they follow
   different rules.** Authoring goes through draft, approve by a second
   principal, then deploy over the channel. The runtime's "New transducer",
   "Edit" and "Bind" buttons deploy immediately as `system` and change
   deployed bindings in place. Nothing on screen says which is which.
3. **The Listener API page gives a curl command that cannot succeed.** It has
   no `Authorization` header and posts `{"example": "value"}`, which the data
   model rejects.
4. **Disabled controls don't say why.** Accept and "Approve the relax" are
   disabled with the reason only in a `title` tooltip, or with no reason at
   all. The restore card is hidden outright from a principal who lacks
   `restore`.
5. **Authoring work is never saved.** Navigating away resets the editor to
   the starting document.
6. **"Acting as" is a dropdown anyone can set to `system`.** `system` holds
   every capability. The approval and restore checks are honour-system, and
   the label does not say so.
7. **The UI says "job" in some places and "run" in others** for the same
   object. PRD §3 says "run".
8. **A transducer accepted but not yet deployed shows as "enabled"** on the
   runtime pages (in `both` role). The Listener API page and OpenAPI document
   advertise it, and "Queue a job" or "Bind" on it crashes the LiveView.

## 1. Application Structure

### 1.1 Routes

| Path | Module | Role gate | Notes |
|---|---|---|---|
| `GET /` | `PageController.home` | none | Redirects to `/admin/transducers` (`page_controller.ex:6`) |
| `/admin/authoring` | `AuthoringLive` | authoring | `router.ex:49-52` |
| `/admin/deployments` | `DeploymentsLive` | authoring | |
| `/admin/transducers[/new, /:id, /:id/edit]` | `TransducerLive.*` | runtime | `router.ex:59-63` |
| `/admin/runs[/:id]` | `RunsLive.*` | runtime | |
| `/admin/api_specs[/new, /:id, /:id/edit]` | `ApiSpecLive.*` | runtime | |
| `GET /admin/api_specs/:id/source` | `ApiSpecController.source` | runtime | Download for large specs; a plain `get` route inside a `live_session` scope (`router.ex:72`) |
| `/admin/yang_modules[/new, /:id, /:id/edit]` | `YangModuleLive.*` | runtime | |
| `/admin/listener` | `ListenerDocLive` | runtime | |
| `GET /t/openapi.json` | `ListenerSpecController.show` | runtime | No auth |
| `GET /t/:name/jobs/:id`, `.../journal`, `/t/:name/detections/:id/journal`, `/t/:name/mttc` | `TransducerController` | runtime | No auth (`router.ex:88-96`) |
| `POST /t/:name` | `TransducerController.actuate` | runtime + `CallerAuth` + `BodyLimit` | `router.ex:99-103` |
| `GET /labels/:label` | `LabelController.show` | both | No auth |
| `POST /channel/deploy`, `GET /channel/journal`, `GET /channel/versions` | `ChannelController` | runtime + `ChannelAuth` | `router.ex:116-129` |
| `/dev/dashboard`, `/dev/mailbox` | LiveDashboard, Swoosh | dev only | Swoosh mailbox is scaffold residue; no mail is sent |

The role gate is `ActuatorWeb.Plugs.Role` (`plugs/role.ex`). Over HTTP, a
route the node does not serve answers 404, as JSON or as a one-line HTML page
(`role.ex:45-55`). A live mount on the wrong role flashes an error and
redirects to `/` (`role.ex:29-43`).

### 1.2 Navigation

The shell (`components/layouts.ex:32-62`) has a skip link, the brand mark
"ACTUATOR", the current section label, a 12rem sidebar menu and the flash
toasts. The sidebar items are a fixed list (`layouts.ex:10-18`):

```text
Authoring      m-edit      /admin/authoring     (authoring role)
Deployments    m-send      /admin/deployments   (authoring role)
Transducers    m-hub       /admin/transducers   (runtime role)
Runs           m-run       /admin/runs          (runtime role)
API specs      m-external  /admin/api_specs     (runtime role)
YANG           m-tool      /admin/yang_modules  (runtime role)
Listener API   m-send      /admin/listener      (runtime role)
```

Screen graph:

```text
/ --redirect--> Transducers index --row click--> Transducer show --Edit--> Transducer form
                    |  New ------------------------------------------------> Transducer form (new)
                    |  Delete -> typed-name modal
Transducer show --job id--> Run show <--run id-- Runs index
Transducer show --"journal"--> /t/<name>/jobs/<id>/journal (raw JSON download, leaves the app)
API specs index --row--> API spec show --Edit--> API spec form ; show --Download--> source file
YANG index --row--> YANG show --Edit--> YANG form
Listener API --link--> /t/openapi.json (raw JSON)
Authoring --Accept--> Deployments (flash "Accepted ... as draft version N")
Deployments: Approve / Deploy in place; remote runs list (no links)
```

Structural observations:

- **The menu does not depend on the role** (`layouts.ex:64-67`). On a
  `runtime` node, Authoring and Deployments are dead links. On an `authoring`
  node, five of seven are, and `/` redirects to `/admin/transducers`, which
  that node 404s. An author who opens the root URL of the authoring
  deployable gets a bare `<h1>not served here: this node is authoring; the
  route belongs to runtime</h1>` page with no layout and no link back
  (`role.ex:49-53`).
- **The default landing page is chosen by role-blind code.** README "Running
  it" sends users to `/admin/authoring`, but `/` lands on Transducers.
- Deployments and Listener API share the icon `m-send` (`layouts.ex:12,17`).
- The menu label "YANG" does not match the page title "YANG modules"
  (`layouts.ex:16`, `yang_module_live/index.ex:12`).
- Breadcrumbs are inconsistent. Form and show pages for transducers, specs
  and YANG have them. Authoring has a one-item breadcrumb. Deployments, Runs
  and Run show have none; Run show uses an "All runs" ghost button instead
  (`runs_live/show.ex:110-112`).
- `DeploymentsLive` never sets `:page_title`, so the tab reads "Actuator"
  (compare `authoring_live.ex:52`).
- Run rows in Deployments' "Remote runs" are plain `<li>` text with no link to
  anything (`deployments_live.ex:210-217`).

## 2. Core Workflows

### 2.1 Author a transducer (authoring role)

1. Open `/admin/authoring`. The editor is pre-filled with a "Lights" policy
   (`authoring_live.ex:11-31`). This is unconditional: there is no draft
   store, no list of past sessions, and no way to load an existing version
   back into the editor.
2. Type in the left textarea. `phx-change="evaluate"` with
   `phx-debounce="150"` (`authoring_live.ex:130-139`) calls `Session.evaluate`
   and replaces `@projection`. The footer line shows `evaluated in N ms ·
   catalog <path>` and how many catalog files were skipped, but not which ones
   or why (`:141-144`).
3. Read the projection tabs (`:33-44`): Statement, Trigger, Data model, Action
   model, Templates, Simulation, Dry run, Scenarios, Drawings, Diagnostics.
   Diagnostics shows an error count. Scenarios shows `passed/total`
   (`:376-391`).
   - Trigger shows the sample body under "POST /t/&lt;name&gt; with"
     (`:162-163`) but not the bearer header the listener requires.
   - Dry run has a "Make an action fail" select (`:260-268`) that re-renders
     the stored preview. This is the one interactive simulator control.
   - Drawings injects server-built SVG with `Phoenix.HTML.raw` (`:317`).
   - Diagnostics are bare strings with no line or column and no link into the
     editor (`:320-325`).
4. "Reload catalog" (`:122-124`) re-reads `catalog/` and re-evaluates. There
   is no success flash. The only sign anything happened is that the skipped
   count or the projection changes.
5. Fill the footer form: Transducer name, "As principal" (a select of every
   principal, defaulting to the first alphabetically, `alice` with the seeds),
   and Artifacts directory (`:328-368`).
6. Press Accept. It is disabled while `blockers/1` is non-empty
   (`:403-413`). The reasons are joined into the button's `title`
   (`:364`) and shown nowhere else. README says the same: "Accept is
   disabled and its tooltip says…" (README "Demo: prove it before you ship
   it").
7. On success the page flashes "Accepted NAME as draft version N." and goes
   to `/admin/deployments` (`:88-92`). README says "the page moves to the
   transducer" (README "Demo: author a policy"), which is stale. On failure
   the first changeset error or reason is flashed and the user stays put
   (`:94-98`).

There is no check that the chosen principal holds `author`. `Session.accept`
takes `author:` as given. PRD §7 lists `author` as a capability.

### 2.2 Approve and deploy a version (authoring role)

1. `/admin/deployments` shows the channel line, either `Channel: URL (from
   file|config)` or `No channel: reason` (`deployments_live.ex:157-163`), then
   an "Acting as" select and a versions table (Transducer, Version, Status,
   Label, Author, Approved by).
2. Pick a principal and press Approve on a `draft` row (`:178-185`). The
   errors are mapped to readable flashes (`:39-63`): own version,
   capability missing, not draft, unverified with reasons, no snapshot.
3. Press Deploy on an `approved` row (`:187-195`). `Client.deploy` posts the
   bundle over the channel. Success flashes "Version N deployed." plus any
   secret names the instance lacks (`:65-80`). Errors are flashed verbatim
   from `Client`, for example `URL: refused (409): bob cannot approve on this
   instance`.
4. "Remote runs" is a flat list of `subject · transducer · topic (status) ·
   time`, pulled from the instance journal every 5 s (`:16`, `:90-93`).

Gaps:

- There is no confirmation before Deploy, which is the operation that
  changes production.
- There is no version detail: no statement, no diff against the deployed
  version, no artifacts, no dry-run or scenario record. The label is the only
  link to the policy, and it is not clickable.
- Neither rollback nor retire appears anywhere in the UI.
- The approver must also exist, with `approve`, in the runtime's separate
  principals table. The failure surfaces as a `409` text in a flash. Nothing
  in the UI explains that principals are per-database (they come from
  `priv/repo/seeds.exs:14-19`).
- The Deploy button sends `v.approved_by || ""` (`:66`), which is not the
  "Acting as" principal. That is correct, but invisible: the Acting-as
  selector looks like it applies to Deploy and does not.

### 2.3 Create or edit a transducer on the runtime (legacy path)

1. Transducers, then "New transducer", opens a form with Name, a file drop,
   Source, Entry place, Idempotency window (seconds), Corroborating callers
   (at least 2), and Enabled (`transducer_live/form.ex:30-54`).
2. **Dropping a file on the "new" form creates the transducer at once** if
   the changeset is valid, with no review step (`form.ex:104-118`,
   `:115`). The fieldset hint says so. `create_transducer` deploys version 1
   approved by `system` (`lib/actuator/transducers.ex:43-55`).
3. Editing source or entry place deploys a new version by `system`
   (`transducers.ex:63-88`). Editing the window or corroboration count
   changes no version.
4. On the transducer page, "Bind" and "Unbind" (`show.ex:153-192`) write to
   the **currently deployed version's** bindings (`transducers.ex:161-191`).
   The next run picks them up. Nothing is journaled from this page.

This path skips everything the authoring path enforces: the dry run,
scenarios, four-eyes approval and the channel. The two coexist in the same
sidebar in the dev `both` role (`config/config.exs:26`) with nothing to tell
them apart. ISSUES.md "Transducers are enabled on create, no versions, no
approval" describes this as a legacy shortcut, and it is still the most
reachable way to put a transducer into service.

### 2.4 Watch runs

- **Transducer page** (`/admin/transducers/:id`): Listener line, Entry type,
  Policy label, Bindings summary, four MTTC tiles (MTTC, p95, Confirmed,
  Unconfirmed), the net diagram, Jobs table (last 50), "Queue a job",
  Callers, Bindings table and source (`show.ex:28-195`). Live over PubSub
  `jobs:<name>` (`show.ex:203-204`, `:314-317`).
- **Runs index** (`/admin/runs`): the last 200 runs across all transducers,
  showing run id (link), transducer, version, caller, detection, state, in
  flight, gate `n/required · approver`, and finished (`runs_live/index.ex:43-67`).
  Live over PubSub `runs`. There is no filter, search, paging or sort. The
  200 cap is silent (`lib/actuator/jobs.ex:369-370`).
- **Run show** (`/admin/runs/:id`): key/value block, Acting as, relax gate
  card, restore card, and journal table (`runs_live/show.ex:114-195`).
  - It has no net diagram and no current marking. PRD NFR-07 says the net is
    viewable "on the run page", and PR-13 asks for "the current marking".
  - Journal rows show the raw ISO timestamp, the topic and `Jason.encode!` of
    the data (`:186-192`).
- "journal" on a transducer page job row is a plain `href` to the
  CloudEvents JSON (`show.ex:82-87`). It leaves the app and, with the
  `application/cloudevents-batch+json` content type, the browser downloads it
  rather than displaying it.

### 2.5 Approve a relax (runtime)

1. A run in `pending_approval` shows `Gate n/required` on the Runs index.
2. On Run show, the "Relax gate" card lists the corroborating callers and an
   "Approve the relax as NAME" button (`runs_live/show.ex:133-151`).
3. The button is `disabled` when the chosen principal lacks `approve_relax`
   (`:147`), with no text or tooltip saying why. Switching "Acting as" to a
   principal who holds the capability (for example `system`) enables it.
4. Clicking it approves immediately, with no confirmation (`:49-65`). Errors
   map to flashes: forbidden, already approved, wrong status.

Corroborations come only from callers over the API (section 10). There is no
UI way to corroborate, and no indication of which caller credentials exist
that could.

### 2.6 Restore a containment (runtime)

1. On a `contained` run, the Restore card appears **only if** the Acting-as
   principal holds `restore` (`runs_live/show.ex:153-174`). With the seeds,
   the default `alice` does not, so the operator sees no restore option and
   gets no hint that one exists.
2. Enter a reason and press "Restore as NAME". There is no confirmation,
   although this writes before-states back to live infrastructure
   (`:67-89`).
3. Success flashes and reloads. A partial failure flashes "Not restored;
   still in effect: ..." and reloads (`:83-87`).

The gate card shows its button disabled while the restore card disappears.
The same kind of control behaves two ways on one page.

### 2.7 Manage principals, callers, channels

- **Principals: no UI at all.** They are created by
  `priv/repo/seeds.exs:14-19` (`alice`, `bob`) and the migration (`system`,
  every capability). README's relax demo uses `carol` (`approve_relax`) and
  `dana` (`restore`), which no seed, page or mix task creates. A new user
  following the README cannot reproduce the demo without an IEx session.
- **Callers: on the transducer page** (`show.ex:112-151`). Type a name and
  press "Issue credential". The token shows once in a `<code>` element with
  "copy it now" (`:116-118`). There is no copy button, although
  `<.code_block>` has one. Pitfalls:
  - Issuing for an existing name **silently rotates** that caller's token,
    invalidating the old one (`lib/actuator/callers.ex:14-30`, "replacing any
    earlier one"). The form gives no warning.
  - Revoke has no confirmation and clears any token still on screen
    (`show.ex:253-260`).
  - Validation errors flash `inspect(changeset.errors)`, which is raw Elixir
    terms (`show.ex:249`).
- **Channel: read-only.** Deployments shows where the channel points or why
  it cannot (`deployments_live.ex:157-163`). The channel credential cannot be
  viewed, rotated or configured in the UI. Configuration is
  `ACTUATOR_CHANNEL_URL` and a secret name, or the channel file.
- **Secrets: only through the API spec form** (`api_spec_live/form.ex:55-77`).
  The Secret value is a password field. A blank value on edit keeps the
  stored secret (`lib/actuator/api_specs.ex:93-94`), but the form does not
  say so. The spec show page reports `held` or `not in the store`
  (`api_spec_live/show.ex:27-33`).

## 3. UI Components

### 3.1 Local components (`lib/actuator_web/components/core_components.ex`)

| Component | Lines | Attrs / slots | Notes |
|---|---|---|---|
| `button/1` | 23-56 | `variant` (`:primary :ghost :text :danger`), `size` (`:sm :md :lg`), `icon`, `type`, global `href navigate patch method disabled form name value phx-disable-with`; slot `inner_block` | Renders `<.link>` when navigating, else `<button>` |
| `input/1` | 66-188 | `id name label value type (checkbox hidden password select text textarea url) field errors checked prompt options`; global `autocomplete disabled placeholder readonly required rows spellcheck` | `aria-invalid` on error; errors shown only after `used_input?` |
| `field_errors/1` (private) | 190-199 | `errors` | Glyph `m-critical` with `label="Error"` plus text |
| `file_drop/1` | 209-249 | `upload` (required), `label`, `hint` | Real `<input type=file>` inside a `<label>`; progress bar; upload errors mapped to words |
| `code_block/1` | 257-299 | `id`, `title`, `code` | Copy button via colocated hook `.Copy`; glyph and word swap for 2 s |
| `header/1` | 304-322 | slots `inner_block`, `subtitle`, `actions` | `<h1>` sized as h3 |
| `state_tag/1` | 329-361 | `state` | Run statuses and lifecycle atoms to glyph and word; unknown falls back to `m-system` |
| `table/1` | 372-426 | `id rows row_id row_click density`; slots `col (label)`, `action`, `empty` | Stream-aware; empty row via `hidden only:table-row`; row click is `phx-click` on each `<td>` |
| `delete_modal/1` | 433-476 | `name consequence typed` | Typed-name gate on the Delete button; owner handles `confirm-name`, `cancel-delete`, `delete` |
| `translate_error/1`, `translate_errors/2` | 481-494 | | Gettext `errors` domain |

### 3.2 `ActuatorWeb.NetDiagram.net/1` (`components/net_diagram.ex`)

Attrs: `id`, `net` (`ExCpn.Net`), `marking`, `enabled` (transition names),
`bindings` (transition to label). It draws an SVG with places as circles and
token counts, transitions as bars, and arcs with arrowheads. Each node has a
`<title>`. The root is `role="img" aria-label="Petri net"` (`:37-38`). No
caller passes `enabled`, so the "enabled transition" glow
(`:124-125`) is never shown.

### 3.3 gos-ui components used (vendored, `deps/gos_ui/lib/gos_ui/components.ex`)

`sprite`, `mark`, `skip_link`, `app_shell`, `menu` (sidebar), `flash_toasts`,
`toast_stack`, `toast`, `modal` (through `delete_modal`), `card`
(`title`, `density`, `flush`, slots `actions`, `footer`), `tabs`,
`breadcrumb`, `key_value` (slot `item key=`), `stat_tile`, `state_panel`,
`tag`, `fieldset`. Theme attributes come from `GosUi.theme_attrs/2`
(`layouts.ex:77-82`). daisyUI is not used; Heroicons are not used (marks
come from the gos-ui sprite).

### 3.4 Hand-rolled markup outside the components

The transducer Jobs and Bindings tables, the API spec Operations table and
the Run journal table are written directly with `ds-table` classes
(`transducer_live/show.ex:64-97`, `:157-191`; `api_spec_live/show.ex:39-57`;
`runs_live/show.ex:176-195`). Several pages use inline `style="color:var(--muted)"`
rather than a component or token class. The Authoring textarea is raw markup,
not `<.input>` (`authoring_live.ex:131-139`).

## 4. State Management

| LiveView | Assigns | Streams | Subscriptions / timers | Persistence |
|---|---|---|---|---|
| `AuthoringLive` | `catalog source tab fail principals accept projection page_title` | none | none | None. `source` resets to `@starting_document` on every mount (`authoring_live.ex:54`). LiveView form recovery restores the textarea on reconnect only. |
| `DeploymentsLive` | `principals principal cursor runs versions channel pull_error` | none | `Process.send_after(:refresh, 5_000)` loop (`deployments_live.ex:21`, `:90-93`) | `runs` is an in-memory map that grows without bound for the life of the socket. `cursor` starts at 0 on every mount. |
| `TransducerLive.Index` | `page_title deleting typed` | `:transducers` | none | DB |
| `TransducerLive.Form` | `return_to transducer form page_title`, upload `:file` | none | none | DB on save; on "new", a dropped file saves at once |
| `TransducerLive.Show` | `transducer version jobs mttc inject caller_form callers token net transitions bindings operation_options page_title` | none (`jobs` is a list) | PubSub `jobs:<name>`; each event re-queries 50 jobs and the MTTC report (`show.ex:314-317`) | DB; `token` lives only in the socket |
| `RunsLive.Index` | `rows page_title` | none (list of 200) | PubSub `runs`; each event re-queries 200 jobs plus per-row gate and in-flight lookups (`runs_live/index.ex:15-30`) | DB |
| `RunsLive.Show` | `job entries corroborations gate in_flight principals principal restore page_title` | none | PubSub `jobs:<transducer>`, filtered to this job id | DB |
| `ApiSpecLive.*` | `api_spec form reading return_to`; index `deleting typed`; show `operations` | index `:api_specs` | `start_async(:read, ...)` for large uploads (`form.ex:147-150`) | DB, secrets store |
| `YangModuleLive.*` | `yang_module form return_to`; index `deleting typed`; show `nodes` | index `:yang_modules` | none | DB |
| `ListenerDocLive` | `base_url transducers page_title` | none | none | none |

Observations:

- **The project rule to use streams for collections is not followed** on the
  two pages that most need it, Runs index and transducer Jobs. Every job
  event on any transducer re-runs a 200-row query plus N per-row gate and
  in-flight queries for every connected Runs viewer. That is fine at demo
  scale and will thrash under a burst of detections.
- **The selected "Acting as" principal is per-socket and forgotten** on
  navigation. Its default is always the first principal by name.
- **DeploymentsLive does HTTP inside the LiveView process.** `Client.journal`
  runs synchronously on mount and every 5 s, with `receive_timeout: 15_000`
  (`lib/actuator/channel/client.ex:120`). When the instance is unreachable or
  slow, the page stops responding to clicks for up to 15 s per tick. The
  timer keeps polling even after an error.
- `load_channel/1` runs only on mount and on "Refresh"
  (`deployments_live.ex:30`, `:87`). A channel file that appears after the
  page loads stays "No channel" until the user presses Refresh.

## 5. Error Handling UX

### 5.1 What exists

- **Flash toasts** (`layouts.ex:55`, gos-ui `flash_toasts`). Info toasts
  auto-dismiss after 5 s with `role="status"`. Error toasts map to
  `:critical`: they persist, use `role="alert"` and `aria-live="assertive"`,
  and have a dismiss button.
- **A connection-lost toast**, shown on `phx-disconnected` and hidden on
  reconnect (`layouts.ex:56-68`).
- **Form errors inline** with glyph and message, after the field has been
  touched (`core_components.ex:84-93`, `:190-199`).
- **Upload errors** in plain words (`core_components.ex:239-249`).
- **Large API spec uploads** show a "Reading NAME (x MB)… the page stays
  live" status and disable Save until done (`api_spec_live/form.ex:46-50`,
  `:85`). A failed read flashes `inspect(reason)` (`:192-197`).
- **Domain errors** on approve, deploy, approve_relax and restore become
  plain-English flashes (`deployments_live.ex:39-63`,
  `runs_live/show.ex:49-89`). This is the best-handled area.

### 5.2 Failure modes and dead ends

- **Error pages are the Phoenix defaults.** `ErrorHTML.render/2` returns the
  bare status text, "Not Found" or "Internal Server Error", with no layout,
  navigation or explanation (`controllers/error_html.ex:21-23`). Every
  `get!` on a bad or deleted id lands there: `Transducers.get_transducer!`,
  `ApiSpecs.get_api_spec!`, `YangModules.get_yang_module!` and `Repo.get!(Job,
  id)` in Run show (`runs_live/show.ex:15`).
- **The role 404** is a one-line HTML document (`role.ex:49-53`).
- **Some handlers crash the LiveView instead of reporting.** Each of these
  ends in a reconnect that loses the flash, so the user sees the
  connection-lost toast, the page reloads, and they never learn why:
  - `{:ok, _} = Transducers.delete_transducer(t)` (`transducer_live/index.ex:96`),
    and the same pattern in the API spec and YANG deletes
    (`api_spec_live/index.ex:95`, `yang_module_live/index.ex:92`).
  - `{:ok, _} = ... Callers.revoke()` (`transducer_live/show.ex:254`).
  - `{:ok, _} = Transducers.unbind(binding)` (`show.ex:288`).
  - `Jobs.enqueue` from "Queue a job" raises `Journal.WriteError` when the
    journal is unavailable, or `"<name> has no deployed version"` for an
    accepted-but-undeployed transducer (`lib/actuator/jobs.ex:66-69`). The
    handler catches neither (`show.ex:296-311`).
  - "Bind" on a transducer with no current version calls
    `bind(nil, ...)`, a FunctionClauseError (`lib/actuator/transducers.ex:163-164`).
- **Duplicate detection in "Queue a job" is misreported.** `Jobs.enqueue/3`
  returns the existing job on a duplicate detection id
  (`lib/actuator/jobs.ex:45-48`). The page then flashes "Queued job N." for a
  job it did not queue.
- **Raw Elixir terms in flashes**: "Caller: [name: {"can't be blank",
  [validation: :required]}]" (`show.ex:249`) and "Could not bind: ..."
  (`show.ex:277`).
- **Remote-run errors are effectively unstyled.** `#pull-error` uses the class
  `text-error` (`deployments_live.ex:209`). That is a daisyUI-style name the
  app does not have; Tailwind v4 with no `error` colour generates nothing.
- **Deletes under-describe what they remove.** "Its jobs and bindings are
  removed" (`transducer_live/index.ex:63`). By FK cascade, deleting a
  transducer also deletes its versions, callers, snapshots and corroborations
  (`priv/repo/migrations/*create_snapshots.exs`, `*create_callers.exs`,
  `*create_transducer_versions.exs`, all `on_delete: :delete_all`).
  Snapshots are the before-states a later restore needs. Deleting a
  transducer with contained runs permanently removes the ability to restore
  them, and the modal does not say so.
- **Deleting an API spec changes deployed behaviour.** Deleted bindings mean
  deployed actions silently stop calling anything (ISSUES.md "Deleting an API
  spec silently drops its bindings"). The modal says "Every binding to its
  operations is removed" (`api_spec_live/index.ex:62`) but not that the
  affected transducers keep running, unbound.

## 6. Configuration and Settings

Nothing is configurable in the UI. Everything is app config or environment:

| Setting | Where | Effect on UX |
|---|---|---|
| `theme`, `mode` | `config :actuator, theme:, mode:` (`layouts.ex:77-82`) | One theme per deployment; no user switch (ISSUES.md "One theme per deployment") |
| Role | `ACTUATOR_ROLE` or release name (`config/runtime.exs:23-37`); dev default `:both` | Decides which pages work; the sidebar does not follow it |
| Channel | `Actuator.Channel` `file`, `url`, `credential_secret`, `insecure` | Shown read-only on Deployments |
| `upload_limit` | 64 MB (`config/config.exs:20`) | Shown in file-drop hints |
| `listener_body_limit`, `queue_capacity` | 1 MB, 1000 | 413 and 503 on the listener |
| `workers` | 4 | |
| Catalog and artifacts paths | `Actuator.Authoring` config | Catalog path shown under the editor; artifacts path pre-fills the Accept form |
| Per-transducer `dedupe_window_s`, `corroboration_n`, `enabled` | Transducer form | Editable on the runtime outside the version flow |
| Principals | Seeds and IEx only | No UI |

The topbar colour is hard-coded to the Tron accent `#00E5FF`
(`assets/js/app.js:38`), so it will not match a non-Tron theme.

## 7. Internationalization

- `ActuatorWeb.Gettext` exists and `CoreComponents` uses it, but the only
  `gettext/1` call in the web layer is the screen-reader "Actions" header
  (`core_components.ex:397`). Changeset errors pass through the `errors`
  domain (`:481-494`).
- `priv/gettext/` has only `errors.pot` and `en/LC_MESSAGES/errors.po` with
  the Ecto defaults. There is no `default.pot`.
- Every label, heading, flash, empty state, tooltip and API error string is
  hard-coded English in the templates and controllers. Flashes interpolate
  domain values into English sentences ("#{by} cannot approve their own
  version.").
- `<html lang="en">` is fixed (`layouts/root.html.heex:2`).
- Dates and times are printed raw: `finished_at` as `DateTime.to_string`
  (`runs_live/index.ex:61`), journal `timestamp` as an ISO string
  (`runs_live/show.ex:187`), and remote run `time` as received
  (`deployments_live.ex:215`). There is no local time zone, relative time or
  formatting.

The UI is not localizable without touching every template. For a single
operator audience that may be acceptable, but there is nothing to build on.

## 8. Real-time Updates

| Page | Mechanism | Staleness |
|---|---|---|
| Transducer show | PubSub `jobs:<name>`, `{:job, name, job}` from `Jobs.broadcast/1` (`lib/actuator/jobs.ex:660-663`) | Jobs and MTTC live; callers, bindings and version are not (another tab's changes are invisible) |
| Runs index | PubSub `runs` | Live |
| Run show | PubSub `jobs:<transducer>`, filtered to the job | Live, including gate counts |
| Deployments | 5 s polling of the remote journal over HTTP | Versions table is not refreshed by the timer; another approver's action is invisible until reload or the user's own action |
| Authoring | Server round-trip per debounced keystroke | Catalog changes need "Reload catalog" |
| Transducers, API specs, YANG indexes; Listener API | Mount-time only | Stale until navigation |
| All | `phx:page-loading-*` drives the topbar (`assets/js/app.js:39-40`); connection-lost toast; `longPollFallbackMs: 2500` | |

Ordering bug: Remote runs sorts by the subject string in descending order
(`deployments_live.ex:212`). `"jobs/9"` sorts before `"jobs/10"`, so the list
order is wrong from the tenth run on.

Catch-up lag: the first pull after mount asks for `after=0` with the
server's default limit of 500 (`channel_controller.ex:77`). On an instance
with a long journal, the remote-runs view needs N/500 ticks of 5 s to catch
up and shows old state in the meantime. There is no "catching up" indicator.

## 9. Accessibility

What is done right:

- There is a skip link to `#main`, and `<main id="main">` exists
  (`layouts.ex:35`; gos-ui `skip_link`, `app_shell`).
- The sidebar marks the current item with `aria-current="page"` (gos-ui
  `menu`).
- State tags pair a glyph with a word. Field errors pair a border, a glyph
  labelled "Error" and text. The copy feedback swaps glyph and word, not
  colour.
- Inputs have `<label for>` and `aria-invalid`. Table headers use
  `scope="col"`. The action column has a screen-reader-only "Actions" header.
- Modals use `role="alertdialog"`, `aria-modal`, `aria-labelledby`, focus
  moved in by `JS.focus_first`, Escape and click-away to cancel, and focus
  restored with `JS.pop_focus`.
- Error toasts use `role="alert"` with `aria-live="assertive"`. Info toasts
  use `role="status"`.
- The API spec "Reading…" line has `role="status"`.

Problems:

- **Clickable rows are mouse-only.** The `table/1` row click is a
  `phx-click` on each `<td>` (`core_components.ex:407`), with no link,
  `tabindex` or key handler. On the Transducers, API specs and YANG indexes,
  the name cell is plain text (`transducer_live/index.ex:27`,
  `api_spec_live/index.ex:26`, `yang_module_live/index.ex:26`). **A keyboard
  or screen-reader user cannot open a transducer, spec or module show page
  from its list.** Only Edit and Delete are reachable. Runs index does this
  correctly with a real `<.link>` (`runs_live/index.ex:45`).
- **Tabs are incomplete ARIA.** gos-ui `tabs` sets `role="tablist"`,
  `role="tab"` and `aria-selected`, but there is no `aria-controls`, no
  `role="tabpanel"` on the panels, and no arrow-key or Home/End handling
  (`deps/gos_ui/lib/gos_ui/components.ex:651-676`). Authoring's panels are
  `<section hidden>` with no relation to their tab
  (`authoring_live.ex:157-325`). With ten tabs, keyboard users must Tab
  through every one.
- **Disabled controls hide their reason.**
  - Accept: the reason is only in `title` on a disabled `<button>`
    (`authoring_live.ex:360-367`). Disabled buttons are skipped by keyboard
    focus, many browsers suppress their tooltip, and screen readers do not
    announce it. The single most important piece of feedback in the
    authoring flow, why the policy cannot be accepted, is unavailable to
    keyboard and AT users.
  - "Approve the relax": disabled with no reason at all
    (`runs_live/show.ex:147`).
- **Live regions are missing.** Projection updates, Diagnostics counts, the
  dry-run result, the gate counts and new job rows are re-rendered with no
  `aria-live`. A screen-reader user typing in the editor gets no signal that
  diagnostics changed.
- **The net diagram has a generic name.** `aria-label="Petri net"` is
  the same for every net (`net_diagram.ex:38`). Its content is available only
  through per-node `<title>` and visible text, and the textual form is on the
  page anyway, so this is a minor gap. The Drawings context map is raw SVG
  with no text alternative (`authoring_live.ex:317`).
- **Colour carries some meaning.** In the diagram, enabled versus bound
  versus idle transitions differ only by fill, stroke and glow
  (`net_diagram.ex:124-128`). Bound transitions also get a "⇄ label" text,
  and enabled ones get nothing, though no caller passes `enabled`.
  Secondary text uses `var(--muted)` inline in about 20 places. Its contrast
  depends on the theme and was not verified here.
- **ARIA misuse in the sidebar.** gos-ui `menu` gives `<ul>` the role
  `role="navigation"` inside an already-`<nav>` element (gos-ui `menu`,
  `app_shell`). That creates two navigation landmarks and removes list
  semantics.
- **Heading structure is flat.** Each page has one `<h1>`. Cards carry their
  titles in gos-ui markup, and only the Listener page uses `<h2>`
  (`listener_doc_live.ex:32`).
- **Copy fails silently off localhost.** `navigator.clipboard.writeText` is
  unavailable on plain-http origins other than `localhost`. The README's
  two-node demo uses `http://radon:4001` style URLs. The hook has no
  `.catch`, so the button does nothing and gives no feedback
  (`core_components.ex:283-293`).
- **The authoring textarea traps nothing**, which is good for a11y, but it
  also offers no line numbers. Diagnostics have no locations, so a
  screen-reader user cannot find an error in a 28-row textarea.

## 10. API Ergonomics

### 10.1 Listener: `POST /t/:name`

One path carries three message types, distinguished by the body:

| Body | Handler | Success | Errors |
|---|---|---|---|
| `{"type":"confirmation","job":N}` | `confirm/3` (`transducer_controller.ex:20-25`, `:150-166`) | `200 {status:"confirmed", job, confirmed_at}` | `400 {error}` no job; `404` no job; `409` already confirmed or not contained; `503` journal |
| `{"type":"corroboration","job":N}` | `corroborate/4` (`:27-41`, `:110-132`) | `200 {status:"corroborated", job, corroborations, required}` | `400`; `404`; `409 "the run is S, not pending approval"`; `503` |
| anything else | detection (`:43-108`) | `202 {status:"queued", job, transducer, place, href}` plus `Location` | `401`, `404`, `413`, `422 {error, violations:[{field,message}]}`, `200 {status:"duplicate", job, transducer, href}` plus `Location`, `503` plus `retry-after: 5` |

Good:

- 202 with `Location` and a pollable `href`.
- A duplicate answers 200 with the existing job, which makes retries
  idempotent.
- 422 lists every violation by field.
- 503 carries `retry-after`.
- Errors never echo SQL or values (`:169-174`).
- 401 says nothing about why, by design.

Problems:

1. **`type` and `name` are reserved silently.** A detection whose
   `type` is `"confirmation"` or `"corroboration"` is diverted. The data
   model, which rejects unknown fields
   (`lib/actuator/data_model.ex:46-49`), never says `type` is special.
   Worse, Phoenix merges path params into `params`, and the controller
   deletes `"name"` (`transducer_controller.ex:46`). A trigger field called
   `name` can never be received and always fails "is required".
2. **Query-string parameters become token fields.** `params` is query, body
   and path merged, so `POST /t/x?trace=1` is validated as if `trace` were in
   the body. It gets `422 trace is not in the data model` for a field the
   caller never put in the JSON.
3. **Error bodies come in three shapes:**
   - `{"error": "..."}` from the controllers and plugs;
   - `{"error": "...", "violations": [...]}` or `{"error": "...", "bindings": [...]}`;
   - `{"errors": {"detail": "Bad Request"}}` from `ErrorJSON`
     (`controllers/error_json.ex:17-19`) for malformed JSON
     (`Plug.Parsers.ParseError`), unknown routes such as `GET /t/x/foo`, and
     `415`/`406` from `:accepts`.

   A client has to handle both `error` and `errors.detail`.
4. **400 and 422 are used inconsistently.** A confirmation or corroboration
   without a job is 400. A deploy without a bundle is 422
   (`channel_controller.ex:68-72`). A detection that is not an object is 422.
5. **Channel deploy returns 409 for authorization.** The error is "approver
   lacks `approve`" (`channel_controller.ex:58`), which is a 403, not a
   conflict.
6. **The 404 vs 401 order lets anyone enumerate transducer names.**
   `CallerAuth` lets requests for unknown names through to a 404 and returns
   401 for known ones (`plugs/caller_auth.ex:19-32`). The PRD asks for 404 on
   "not deployed", and it gets that only for authenticated callers.
7. **Any credential on the transducer can confirm any run**, including runs
   another caller started. MTTC depends on that confirmation, and nothing in
   the docs states the trust model.
8. **The non-JSON body path is undocumented.** The listener's parser accepts
   urlencoded and multipart bodies (`endpoint.ex:79-93`), so form posts
   become string-valued tokens.
9. **`Location` is a relative path** (`/t/name/jobs/N`). That is valid but
   undocumented, and the OpenAPI `href` has no format.

### 10.2 Read endpoints

- `GET /t/:name/jobs/:id` returns `Job.view/1` (`lib/actuator/jobs/job.ex:42-62`):
  status, code, token, result, timestamps, caller, detection id, version,
  relax approver, restorer, pending transition and corroborations. A
  non-integer id is a 404 (`jobs.ex:130-135`).
- `.../journal` and `.../detections/:id/journal` return
  `application/cloudevents-batch+json`. `?lineage=true` must be exactly
  `"true"` (`transducer_controller.ex:188`).
- `GET /t/:name/mttc` works for any transducer, enabled or not.
- `GET /labels/:label` returns a flat JSON object or `404 {error}`.
- None of these require auth. README "Running it" says so explicitly, which
  is honest but easy to miss.

### 10.3 Channel API

`POST /channel/deploy`:

- 201 on a new deploy; 200 with `status` when the version is already
  deployed;
- 409 when the approver lacks `approve` (see above);
- 422 for a malformed bundle, a lineage error or a binding error;
- 503 when the journal cannot be written.

`GET /channel/journal?after&limit` returns a CloudEvents batch and an
`x-actuator-cursor` header. `limit` is clamped to 1..5000.

`GET /channel/versions` returns a JSON array.

None of it is in any machine-readable document. The only description is the
`@doc` strings and README prose.

### 10.4 Discoverability and documentation

- **`GET /t/openapi.json`** (`lib/actuator/transducers/listener_spec.ex`)
  documents only enabled transducers. Its contents are partly wrong:
  - The request schema is a free-form `additionalProperties: true` object
    titled with the YANG type (`:102-109`). The server knows the exact
    required fields and types (it returns them as 422 violations) but does
    not publish them. The module doc still points to ISSUES.md for the
    missing check (`:7-8`), which now exists.
  - The `Accepted` schema's `status` enum is `["queued"]` (`:275`).
    `duplicate` (200) and `corroborated` (200) are not modelled. The 200
    description mentions confirmation and duplicate and omits corroboration
    (`:144-147`). The 409 description covers only confirmation (`:150-153`).
  - The `Job` schema lists 9 of the 17 fields the endpoint returns
    (`:284-305` vs `job.ex:42-62`).
  - `/labels/{label}` is not in the document. It is only mentioned in a
    description sentence (`:308-316`).
  - The read endpoints carry no `security` and no statement that they are
    open.
- **The Listener API page** (`listener_doc_live.ex`):
  - The curl example from `ListenerSpec.curl/2` (`listener_spec.ex:81-84`)
    has **no `Authorization: Bearer` header** and posts `{"example":
    "value"}`. Every enabled transducer with a version has a data model, so
    this command answers 401 and, with a token, 422. The authoring session
    already computes the real sample body (`@projection.sample`); the doc
    page does not use it.
  - "Reply: 202 · job id and href to poll" (`:37`) omits 200 duplicate,
    401, 404, 409, 413, 422 and 503, and the confirmation and corroboration
    message types.
  - "Body: one token on ENTRY" is internal vocabulary: callers do not know
    what a token or a place is.
  - The page lists transducers with `enabled` set but no deployed version
    (`lib/actuator/transducers.ex:17` vs `get_enabled/1` at `:29-34`), which
    the listener 404s.
- **README is the real API manual.** It is accurate on the curl flags in the
  later demos, which include `authorization: Bearer`. The first three demos
  post without credentials ("Demo: author a policy", "Demo: reversal",
  "Demo: confirm, measure"), and those commands now answer 401. Its "the page
  moves to the transducer" after Accept is also stale (section 2.1).
- **ISSUES.md is partly stale.** "Listener token is the raw JSON body", "No
  credential per caller", "Admin has no principals" and "Events live in the
  LiveView … `<.log_view>`" no longer describe the code (the transducer page
  has no `log_view`). A new maintainer reading ISSUES.md gets a wrong picture
  of what is enforced.

## 11. Known UX Problems (ranked)

### 11.1 High

1. **The sidebar does not follow the node's role.** On a role-split
   deployment, half the sidebar 404s, and on the authoring node `/` 404s
   (section 1.2). Fix: filter `@sections` by `Actuator.role/0`, and send `/`
   to the role's home.
2. **The legacy runtime create, edit and bind path bypasses approval.** It
   sits next to the authoring path with no warning (section 2.3).
   "New transducer", "Edit" and "Bind" on a deployed version act as
   `system`, without a dry run, scenarios or a second principal. A new user
   cannot tell which path is real.
3. **The Listener API curl does not work** (no bearer, placeholder body), and
   the reply line is incomplete (section 10.4).
4. **Disabled Accept and Approve hide their reasons** in a tooltip or show
   none (sections 2.1, 2.5, 9).
5. **Authoring drafts are lost** on navigation or a new tab (section 4). One
   stray sidebar click discards the policy.
6. **"Acting as" is impersonation by dropdown.** `system` is selectable and
   holds every capability. The four-eyes rule on approval is enforced against
   a name the user picks. The UI presents this as "Acting as" rather than
   flagging it as an unauthenticated prototype affordance.
7. **An accepted-but-undeployed transducer looks enabled** on the runtime
   pages and the Listener doc, and "Queue a job" or "Bind" on it crash the
   LiveView (sections 5.2, 10.4).
8. **Transducer delete destroys restore capability** (snapshots) without
   saying so. API spec delete silently disarms deployed actions (section 5.2).

### 11.2 Medium

1. **The UI says "Jobs" on the transducer page and "Runs" on the runs pages**
   for the same object (`transducer_live/show.ex:64`, `:103`;
   `runs_live/index.ex:37`). The listener API says `job`. Elsewhere the UI
   says "definition" (`transducer_live/index.ex:13`, `form.ex:30`) for
   transducer, and "Net" or "Action model" for the same thing. PRD §3 asks
   for one term per concept.
2. **List pages cannot be opened from the keyboard** (section 9).
3. **The restore card is invisible, not disabled**, for principals without
   `restore`. The default principal `alice` never sees it (section 2.6).
4. **There is no confirmation on Deploy, Approve relax, Restore, Revoke or
   Unbind**, which are the operations with real-world effect. Only deletes
   are guarded.
5. **Issuing a caller credential with an existing name silently rotates
   it** (section 2.7).
6. **"Queue a job" bypasses** caller auth, data-model validation and the
   queue bound, records no caller, and misreports duplicates as "Queued"
   (`transducer_live/show.ex:296-311`).
7. **Run show lacks the net and the current marking** (NFR-07, PR-13).
8. **Deployments' remote runs** are unlinked, ordered wrongly past nine,
   unbounded in memory, and polled synchronously with a 15 s timeout
   (sections 4, 8).
9. **Principals cannot be managed** in the UI, and the README demo depends on
   principals nothing creates (section 2.7).
10. **Error pages are bare text**, and some failures crash the LiveView, so
    the user sees only "Connection lost" (section 5.2).

### 11.3 Low

1. A file dropped on "New transducer" is created and deployed instantly
   (`transducer_live/form.ex:115`).
2. The API error body comes in two shapes (`error` vs `errors.detail`), and
   400 vs 422 is inconsistent (section 10.1).
3. `type` and `name` are reserved in detection bodies, and query parameters
   leak into the token (section 10.1).
4. There is no feedback after "Reload catalog". Skipped catalog files are
   counted but not named.
5. Diagnostics have no source locations.
6. Timestamps are raw UTC strings everywhere.
7. Nav icon reuse (`m-send`), "YANG" vs "YANG modules", inconsistent
   breadcrumbs, and no Deployments page title.
8. `text-error` is not a defined class, so the remote pull error is
   unstyled.
9. Copy buttons fail silently on non-localhost http.
10. The topbar colour is hard-coded to the Tron accent.
11. Numeric fields on the transducer form ("Idempotency window",
    "Corroborating callers") are `type="text"` (`form.ex:47-52`).
12. Superseded API specs are renamed `NAME-<8 hex>`
    (`lib/actuator/api_specs.ex:68-80`). Without explanation, the API specs
    list collects these as unexplained near-duplicates.

## 12. Assessment

The widgets are careful and mostly accessible. Feedback in the authoring
loop is fast, and domain errors read as English. The listener API is
well-behaved at the HTTP level.

The usability debt is in the product's seams:

- **Roles.** The sidebar and root redirect ignore the node's role.
- **Governance paths.** The authoring path and the legacy runtime path have
  different rules on one screen.
- **Identity.** "Acting as" lets the user pick who they are.
- **Vocabulary.** "Job" and "run" name the same object.
- **Documentation surfaces.** The README, ISSUES.md, the OpenAPI document
  and the Listener page each describe a slightly different system.

A new operator following the in-app Listener doc would fail on the first
request. A new author following the README's first demo would get a 401. A
keyboard user cannot open a transducer from the list.
