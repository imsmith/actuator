# Actuator — Product Requirements Document

Release 1: policy to containment, with undo, for a first design partner.

| | |
|---|---|
| Status | Draft 0.2, 2026-12-02 |
| Owner | Ian Smith |
| Derives from | [mrd.md](mrd.md), requirements MR-01..MR-21 |
| Scope | What Release 1 does and how its success is tested. Not an implementation plan. |

Draft 0.1 described a SOC product with the platform as an afterthought. Draft 0.2 follows the MRD's §11: the platform exists, and Release 1 is the set of demonstrations of value built on top of it. Each demonstration is a requirement here.

## 1. Release 1 in one paragraph

A human writes policy in the authoring environment, in their own words. Actuator reflects back a well-formed policy statement, the vocabulary and data elements that model it, and the actions that enforce it, and the author refines that until it says what they mean. The result is a transducer: a data model, an action model (a Colored Petri Net), and bindings to operations on enforcement points described by their own OpenAPI documents. Some system in the SOC posts a detection to the transducer's listener. The net runs the actions. Every action that changes configuration records the configuration it found before it changed it. If the run cannot complete, Actuator writes those recorded states back, in reverse order, so the network is as it was. If the run completes and someone with the authority decides later that it should not have, they restore the same way. Every message, token, firing and API exchange goes into a tamper-evident journal that produces the timeline and the MTTC figure. Relaxing access never happens on a single signal.

## 2. Goals and non-goals

### 2.1 Goals

- **G1.** An author with no Elixir and no Petri-net background produces a working transducer in the authoring environment, and the environment is good enough that they would show it to someone. This is the critical path. If it is merely functional, Release 1 has failed.
- **G2.** A design partner runs one real containment end to end: detection in, enforcement points changed, containment confirmed, journaled, MTTC reported.
- **G3.** One forced failure on the same transducer leaves the enforcement points exactly as they were before the run.
- **G4.** One successful containment is restored by an authorized human after the fact, and the journal shows both the containment and the restoration.

### 2.2 Non-goals for Release 1

- **Detection.** Actuator never decides whether something is malicious. It acts on detections it is given.
- **Vendor connectors.** No vendor-specific code. If an enforcement point has no usable OpenAPI document, the partner supplies or writes one.
- **Multi-tenant RBAC.** Release 1 has named principals with capabilities (§7). Tenancy comes later.
- **The actuator-agent** on hosts. Release 1 drives third-party APIs only.
- **Clustering and HA.** Single node, SQLite. Durability comes from the journal and restart recovery.
- **Automated relaxation.** Release 1 implements the corroboration gate (PR-08), but relaxation always ends in a human approval.
- **Graduated containment modes (MR-18), agent workloads (MR-20).** Release 2.

## 3. Ubiquitous language

One term per concept, used the same way in UI, API, docs and code. Where the code uses a different name today, the code moves to the term below.

| Term | Meaning | Code today |
|---|---|---|
| **Policy** | What a human wants to be true of the network, stated in the authoring environment. The source of everything below. | none |
| **Policy statement** | The well-formed restatement of a policy that the authoring environment reflects back and the author accepts. | none |
| **Vocabulary** | The constrained set of terms a policy statement is built from. Shared by the authoring environment, the data model and the journal. | none |
| **Data model** | The YANG modules that type every message, token and recorded state a transducer handles. Derived from the policy statement. | `YangModule` |
| **Action model** | The Colored Petri Net that sequences a transducer's actions. Derived from the policy statement. Owns ordering and atomicity. | definition `source` |
| **Transducer** | The deployable package: a listener, a data model, an action model, bindings, a scope and a time budget. One per policy. | `Transducer` |
| **Caller** | Whatever system in the SOC posts to a listener. SIEM, SOAR, CNAPP; Actuator does not care which. Identified by its credential. | none |
| **Detection** | A caller's message asserting that something needs containing. Has a detection id and a subject. | listener request body |
| **Detection id** | The caller's own identifier for the detection. The idempotency key and the key the journal is read by. | none |
| **Subject** | What the detection is about: one or more of workload, segment, account, identity. | none |
| **Listener** | The HTTPS endpoint `POST /t/<transducer>` that accepts detections and containment confirmations. | controller |
| **Run** | Everything that happens for one detection id in one transducer, from acceptance to a terminal state. Today's job. | `Job` |
| **Action** | A transition bound to an operation. Firing it calls the enforcement point. | `Binding`, `Action` |
| **Enforcement point** | A firewall, cloud network controller, DNS resolver, proxy, or any API that changes what traffic is allowed. Described by an API spec. | `ApiSpec` |
| **Operation** | One OpenAPI operation on an enforcement point. | operation in `ApiSpec` |
| **Effect** | An action's declared direction: `tighten`, `relax`, `observe`. | none |
| **Before-state** | The configuration an action read from the enforcement point immediately before changing it. Recorded in the journal. | none |
| **Reversal** | Writing the before-states of completed actions back, in reverse order, when a run cannot complete. Distributed configuration undo. | none |
| **Restoration** | The same write-back, applied to a run that completed, on the decision of a principal with the `restore` capability. | none |
| **Scope** | The bound a transducer may act within, as selectors over subjects. An action whose target falls outside is refused. | none |
| **Time budget** | The declared maximum for a run from acceptance to a terminal state, and for each action from send to response. Nothing waits past it. | none |
| **Terminal state** | One of `contained`, `reversed`, `failed`, `rejected`, `pending_approval`, `restored`. | job status |
| **Containment confirmation** | A message from a caller stating that the threat named by a detection id is contained. Ends the MTTC clock. | none |
| **Journal** | The append-only, hash-chained record of every run event, including before-states, requests and responses. | in-memory telemetry |
| **MTTC** | Mean time to containment: detection accepted to containment confirmation, averaged over `contained` runs. | none |
| **Corroboration** | Independent callers that must agree before a `relax` action may proceed. | none |
| **Dry run** | Executing an action model against a detection with every operation answered from recorded or declared responses, nothing sent. | none |
| **Principal** | A named user of the admin UI, holding capabilities (§7). | none |

"Playbook", "rule", "compensation" and "MTTI" are not used.

## 4. Bounded contexts

```text
    author                              caller (SIEM / SOAR / CNAPP)
      |  policy, in their words            |  detection, confirmation (HTTPS)
      v                                    v
+-------------+                     +-------------+     +----------------+     +------------------+
|  Authoring  |  transducer version |   Intake    | --> |   Execution    | --> | Enforcement edge |--> enforcement
| REPL, vocab,| ------------------> | listener,   |     | runs, reversal,|     | before-state,    |    point APIs
| data model, |                     | auth, schema|     | restoration,   |     | scope, secrets,  |
| action model|                     | idempotency |     | approvals      |     | time budget      |
+-------------+                     +-------------+     +----------------+     +------------------+
      |                                    |                   |                        |
      +------------------------------------+-------------------+------------------------+
                                           v
                                   +---------------+
                                   |   Evidence    |
                                   | journal, MTTC,|
                                   | export        |
                                   +---------------+
```

- **Authoring** turns policy into a transducer version and owns the vocabulary. Execution only ever runs an approved version.
- **Intake** accepts or rejects a message and hands Execution a token. It knows nothing about enforcement points.
- **Execution** owns the run's state and the decisions to reverse or restore. It knows actions, effects and before-states but not HTTP.
- **Enforcement edge** turns an action into an HTTP call. It owns before-state reads, scope checking, secrets resolution and the time budget. It is the only context that talks to the outside.
- **Evidence** is written to by all four and read by none of them during a run. If it cannot write, no new run starts (PR-09).

## 5. Users and jobs

| Persona (MRD §7) | Job in Release 1 | Requirements |
|---|---|---|
| Gatekeeper, network lead | Author a policy, see it become a transducer, dry-run it, approve it | PR-01, 03, 06, 11, 14 |
| Operator, SOC analyst | Wire the caller to the listener; watch runs; approve relaxations | PR-02, 08, 13 |
| Authorized restorer | Decide a completed containment should be undone, and undo it | PR-05 |
| Champion, security lead | Read MTTC and coverage | PR-10 |
| Auditor | Export a run's timeline and verify it was not altered | PR-09 |
| Economic buyer, CISO | Consume MTTC in board and insurer reporting | PR-10 |

## 6. Functional requirements

Each requirement names the MRD requirement it answers and its acceptance scenarios. Scenarios use the language in §3.

### PR-01 Authoring environment — MR-21, MR-11

The admin UI has an authoring session. The author types policy as they would say it, poorly formed or framed. The environment answers like a REPL: a policy statement in the vocabulary, the data elements that must be modeled to represent it, and the actions that must be modeled to enforce it. The author edits any of the three, or rephrases, and the environment answers again. When the author accepts, the session yields a transducer version: YANG modules, a cpn-spec net, and bindings to be filled in against stored API specs. The environment shows the net in both text and the standard graphical form at every step. Nothing the environment proposes is live until approved (PR-14).

```gherkin
Feature: Authoring

  Scenario: Reflect a policy back as a statement, data and actions
    Given the stored API spec for a firewall with operations to block and unblock a workload's egress
    When an author types "if the SIEM says a build host is compromised, cut its egress and tell me"
    Then the session shows a policy statement in the vocabulary
    And it lists the data elements it needs: a detection with a subject workload, a block receipt
    And it lists the actions it needs: a tighten action on the block operation, a notification
    And it shows the net as text and as a diagram

  Scenario: Refine until accepted
    Given a session that has reflected a policy back
    When the author changes the subject from "build host" to "any workload in account prod-build"
    Then the policy statement, the data elements and the scope change to match
    And nothing is stored as a transducer version until the author accepts

  Scenario: Acceptance yields a version
    Given a session the author accepts
    Then a draft transducer version exists with its YANG modules, net and unbound actions
    And the version is not enabled
```

### PR-02 Authenticated intake from any caller — MR-01, MR-17

The listener accepts a message only with a credential issued for that transducer, and only if the body validates against the transducer's data model. Accepted detections get `202` and a run id. Rejected ones get `401` or `422` with the validation errors and are journaled as `rejected`. A transducer that is not enabled returns `404`. The listener has a bounded request size and a bounded queue. A full queue returns `503` with `Retry-After` and never drops silently. *Intake exists today without the credential, the schema check or the queue bound.*

```gherkin
Feature: Intake

  Scenario: Accept a valid detection
    Given an enabled transducer "egress-isolate" with a data model
    And a credential issued for "egress-isolate" to caller "sentinel"
    When a detection that matches the data model is posted with that credential
    Then the response status is 202
    And the response contains a run id
    And the journal records the run as accepted from caller "sentinel"

  Scenario: Reject a detection that fails the data model
    Given an enabled transducer "egress-isolate" with a data model
    When a detection missing its subject is posted
    Then the response status is 422
    And the response lists the violations
    And no action fires

  Scenario: Reject a credential issued for another transducer
    Given a credential issued for "dns-sinkhole"
    When a detection is posted to "egress-isolate" with that credential
    Then the response status is 401
```

### PR-03 Actions bound to OpenAPI operations, no vendor code — MR-02

Any operation in a stored API spec can be bound to a transition as an action. The action's request is built from the consumed token by a declared mapping, and the response is merged into the produced token. Adding an enforcement point means storing its spec and binding actions, with no code change and no restart of other transducers. *Exists today, except for the declared request mapping.*

```gherkin
Feature: Actions bound to enforcement point operations

  Scenario: A new enforcement point without a code change
    Given an API spec for an enforcement point Actuator has never driven
    When an author binds an action in a draft version to one of its operations
    And an approver enables the version
    Then a detection causes that operation to be called with the mapped request
```

### PR-04 Before-state and reversal — MR-03, MR-04, MR-12

Every `tighten` or `relax` action declares the `observe` operation that reads the configuration it is about to change. Before the edge sends the change, it sends the read and journals the result as the action's before-state. If the run cannot complete within its time budget, or an action fails, Execution writes the before-states of every completed action back, in reverse order, and the run ends `reversed`. If a write-back itself fails after its declared retries, the run ends `failed`, the journal names each action whose change is still in effect with the before-state it should hold, and the operator is notified. A run never ends with an unrecorded change. An action with no before-state read cannot be approved (PR-14).

Depends on D1.

```gherkin
Feature: Reversal

  Scenario: All actions succeed
    Given a version with tighten actions "block-egress" then "sinkhole-dns"
    When a detection is accepted
    Then both before-states are journaled before their changes are sent
    And both actions fire in order
    And the run ends contained

  Scenario: A later action fails and the network is put back
    Given a version with tighten actions "block-egress" then "sinkhole-dns"
    And the enforcement point for "sinkhole-dns" returns an error
    When a detection is accepted
    Then the before-state of "block-egress" is written back
    And the run ends reversed
    And a read of the firewall matches the journaled before-state

  Scenario: The time budget expires
    Given a version whose run time budget is 90 seconds
    And the enforcement point for "sinkhole-dns" never answers
    When a detection is accepted
    Then at 90 seconds the before-state of "block-egress" is written back
    And the run ends reversed

  Scenario: A write-back fails
    Given a run in which "block-egress" succeeded and "sinkhole-dns" failed
    And writing back the before-state of "block-egress" fails after its declared retries
    Then the run ends failed
    And the journal names "block-egress" as still in effect with the state it should hold
    And the operator is notified
```

### PR-05 Restoration of a completed run — MR-07

A principal with the `restore` capability can restore any `contained` run. Restoration writes back the before-states of that run's actions, in reverse order, exactly as reversal does, and the run ends `restored`. The journal records who decided, when, and the reason they typed. Restoration is a single operation from the operator's view. It is not available to any principal without the capability, and the capability is not granted by default to authors or approvers.

```gherkin
Feature: Restoration

  Scenario: An authorized human undoes a successful containment
    Given a contained run for detection id "INC-4471"
    And principal "dana" holds the restore capability
    When "dana" restores the run with reason "false positive confirmed by the owner"
    Then the before-states of its actions are written back in reverse order
    And the run ends restored
    And the journal records the decision, the principal and the reason

  Scenario: Restoration is refused without the capability
    Given a contained run
    And principal "alice" is an author and approver without the restore capability
    When "alice" tries to restore the run
    Then restoration is refused
```

### PR-06 Scope enforcement — MR-05

Every transducer declares a scope, derived from the policy statement. Before the enforcement edge sends an action's change, it resolves the action's target from the request and refuses the call if the target is outside the transducer's scope or outside the detection's subject. A refused action fails the run, which triggers reversal. Scope is checked at the edge on every call.

```gherkin
Feature: Scope

  Scenario: Refuse an action whose target is outside scope
    Given transducer "egress-isolate" is scoped to account "prod-payments"
    And a detection whose subject is a workload in account "prod-ledger"
    When the action "block-egress" would target account "prod-ledger"
    Then the call is not sent
    And the run ends reversed
    And the journal records a scope refusal

  Scenario: Allow an action inside scope
    Given transducer "egress-isolate" is scoped to account "prod-payments"
    And a detection whose subject is workload "build-07" in account "prod-payments"
    When the action "block-egress" targets workload "build-07"
    Then the call is sent
```

### PR-07 Idempotent detections — MR-15

A detection whose detection id already has a run in the same transducer within the dedupe window gets `200` and the existing run id, and starts nothing. The window is declared per transducer.

```gherkin
Feature: Duplicate detections

  Scenario: A caller re-fires the same incident
    Given a run exists for detection id "INC-4471" in "egress-isolate"
    When a detection with id "INC-4471" is posted within the dedupe window
    Then the response status is 200
    And the response contains the existing run id
    And no action fires
```

### PR-08 Tighten freely, relax on corroboration and approval — MR-06

Actions with effect `tighten` or `observe` fire without approval. A run that reaches a `relax` action pauses in `pending_approval` until at least N independent callers (N declared per transducer, minimum 2) have posted agreeing signals and a principal with the `approve_relax` capability approves. Callers are independent when their credentials differ. Pending relaxations expire at the end of the time budget and end `rejected`.

```gherkin
Feature: Asymmetric automation

  Scenario: Tightening needs no approval
    Given a version whose only effects are tighten and observe
    When a detection is accepted
    Then the run reaches contained without any approval

  Scenario: One caller is not corroboration
    Given a transducer requiring 2 corroborating callers for relax actions
    And a run paused at relax action "restore-egress"
    When one caller posts a corroborating signal
    And an approver approves
    Then "restore-egress" does not fire

  Scenario: Relaxing proceeds when both conditions hold
    Given a transducer requiring 2 corroborating callers for relax actions
    And a run paused at relax action "restore-egress"
    When two callers with different credentials post corroborating signals
    And an approver approves
    Then "restore-egress" fires
```

### PR-09 Tamper-evident journal and export — MR-08

Every run event is appended to the journal in SQLite before the next event in that run proceeds: acceptance, token placement, before-state, firing, request, response, reversal, restoration, refusal, approval, confirmation, terminal state. Each entry carries the hash of the previous entry and the detection id. Request and response bodies and before-states are stored; credentials are not. Export produces one run's or one time window's entries with a verifier that recomputes the chain. If the journal cannot be written, the listener returns `503` and no new run starts.

```gherkin
Feature: Evidence

  Scenario: Export a verifiable run timeline
    Given a contained run for detection id "INC-4471"
    When an auditor exports the run
    Then the export contains every action's before-state, request, response and timestamp
    And the chain verifier reports the export intact

  Scenario: Detect an altered entry
    Given an exported run
    When any entry in the export is changed
    Then the chain verifier reports the export altered at that entry

  Scenario: No credentials in the journal
    Given an API spec whose credential is resolved from the secrets broker
    When an action on that enforcement point fires
    Then the journal entry for the request contains no credential value
```

### PR-10 MTTC and coverage reporting — MR-09

The MTTC clock starts when a detection is accepted and stops when a caller posts a containment confirmation carrying the same detection id. Actuator never asks the caller; the caller tells it (MR-10). MTTC per transducer and per detection class is computed from the journal over `contained` runs that received a confirmation. A run with no confirmation reports no time and says so. Also reported per transducer: run counts by terminal state, and p50 and p95 time to containment. Available in the admin UI and as JSON.

Depends on D5.

```gherkin
Feature: Mean time to containment

  Scenario: Report MTTC from confirmed runs
    Given three contained runs confirmed 40, 60 and 80 seconds after acceptance
    When the MTTC for the transducer is requested
    Then the MTTC is 60 seconds

  Scenario: No confirmation, no time
    Given a contained run with no containment confirmation
    When the MTTC for the transducer is requested
    Then that run is excluded and reported as unconfirmed
```

### PR-11 Dry run — MR-11

An author or approver runs any version against a sample detection with no operation sent. Each operation answers from a declared or recorded response. The result shows every action that would fire, its rendered request, its target, the scope verdict, and the reversal path if a chosen action is made to fail. Approval of a version requires at least one recorded dry run of that version.

```gherkin
Feature: Dry run

  Scenario: Preview a version's effect
    Given a draft version and a sample detection
    When an author dry-runs the version
    Then the result lists each action that would fire with its request and target
    And no request is sent to any enforcement point

  Scenario: Preview reversal
    Given a draft version and a sample detection
    When an author dry-runs it with action "sinkhole-dns" set to fail
    Then the result shows the before-state write-back of each earlier action

  Scenario: Approval requires a dry run
    Given a draft version with no recorded dry run
    When an approver tries to enable it
    Then approval is refused
```

### PR-12 Independence from callers — MR-10

Nothing on the run path calls the caller, the SOAR or the IdP. Once a detection is accepted, the run completes or reverses even if every caller is down. Containment confirmations arrive at the listener; Actuator never polls for them. Notifications to the operator are fire-and-forget and never block a run.

```gherkin
Feature: Independence from callers

  Scenario: The caller goes down mid-run
    Given a run that has been accepted
    When the caller that posted it becomes unreachable
    Then the run still reaches a terminal state
```

### PR-13 Run visibility for operators

The admin UI lists runs with live state, the current marking, the action in flight, pending approvals and terminal states. A run links to its journal entries and, when `contained`, offers restoration to principals who hold the capability. *Partly exists: job list and live marking.*

### PR-14 Versioned authoring with separation of duties — MR-13, MR-16

Transducers are versioned. Every authoring session that is accepted creates a draft version and never touches the running version. Enabling a version requires a principal with `approve` who is not its author, a recorded dry run (PR-11), a before-state read on every `tighten` and `relax` action (PR-04), and passing scenarios if the version ships any (MR-16). Swapping versions lets in-flight runs finish on the old version.

```gherkin
Feature: Versioned authoring

  Scenario: Edit without disturbing in-flight runs
    Given version 3 of "egress-isolate" is enabled and has a run in flight
    When version 4 is approved and enabled
    Then the in-flight run completes on version 3
    And new detections run on version 4

  Scenario: Separation of duties
    Given a draft version authored by "alice"
    When "alice" tries to approve it
    Then approval is refused

  Scenario: No approval without a before-state read
    Given a draft version with a tighten action that declares no observe operation
    When an approver tries to enable it
    Then approval is refused
    And the refusal names the action
```

### PR-15 Credentials resolved at call time — MR-14

API specs reference a secret by name. The enforcement edge resolves it from the secrets broker (`Comn.Secrets`) for each call and never writes it to the database, the journal, logs or telemetry.

```gherkin
Feature: Credentials out of the store

  Scenario: Store a spec without a credential value
    Given an API spec whose authentication references secret "fw-prod-token"
    Then the stored spec contains the reference and not the value
```

## 7. Principals and capabilities

- **Caller credentials.** One or more per transducer. Each identifies a caller, which is how corroboration independence is counted.
- **Principals.** Named admin-UI users holding capabilities: `author`, `approve`, `approve_relax`, `restore`. A principal cannot approve their own version. `restore` is granted explicitly and never by default.
- The prototype's absence of authentication ends with Release 1.

## 8. Non-functional requirements

| ID | Requirement |
|---|---|
| NFR-01 | **Overhead budget.** Actuator's own time from acceptance to first action sent is under 250 ms at p95 on the reference node, excluding enforcement point latency. Measured from the journal. |
| NFR-02 | **Bounded everything.** Every run and every action has a time budget. Every retry has a declared maximum. Every queue has a capacity. Every request body has a size limit. No unbounded loop on the run path. |
| NFR-03 | **Restart recovery.** After a crash, every run not in a terminal state is resumed from the journal or reversed. No run is lost silently. |
| NFR-04 | **Single node.** One OTP release, SQLite, no external database or broker. Alpine-based container image, run under Podman. |
| NFR-05 | **Transport.** TLS on the listener. Outbound TLS verification is on and cannot be turned off per spec in production builds. |
| NFR-06 | **Telemetry.** `:telemetry` events for accepted, rejected, fired, failed, reversed, restored, contained, confirmed, approval-pending, journal-write-failed. |
| NFR-07 | **Legibility.** Every net is viewable as text and as the standard graphical form, in the authoring environment and on the run page, from the same source. |
| NFR-08 | **Licensing.** AGPL-3.0-only. SPDX SBOM produced on every release. |

## 9. Release slicing

Each slice ships alone, behind the previous one. The order puts the demonstrations of value first, and within them the one on the critical path.

| Slice | Contents | Why here |
|---|---|---|
| S1 | PR-01 authoring environment, with the vocabulary and NFR-07 | The critical path. Everything else is plumbing if this does not land. |
| S2 | PR-04 before-state and reversal, PR-15 credentials | The core claim: undo. Needs credentials to touch real enforcement points. |
| S3 | PR-09 journal, PR-10 MTTC, NFR-03 recovery | The record that proves S2 happened, and the number the buyer reports. |
| S4 | PR-02 intake, PR-07 idempotency, PR-06 scope | Makes automated firing safe to enable in front of a real caller. |
| S5 | PR-11 dry run, PR-14 versioning and approval, §7 principals | What the gatekeeper signs off with. |
| S6 | PR-05 restoration, PR-08 relax gate, PR-13 run views | Completes the loop. |

## 10. Decisions needed

| ID | Decision | Options | Blocks |
|---|---|---|---|
| D1 | Before-state and reversal in the action model | (a) `cpn-spec 1.1` adds a per-transition `before` read and a reversal path the runtime follows. (b) Convention: the author writes the observe transition and the reversal transitions by hand, and the authoring environment generates them. (b) needs no spec change and keeps the net honest; (a) keeps the author from forgetting. | S2 |
| D2 | Model assistance in the authoring environment | Whether a language model may sit inside the authoring loop (never the run path). If yes, which, and how its proposals are constrained to the vocabulary. If no, PR-01 is a parser plus templates and the bar for "remarkable" moves. | S1 |
| D3 | Request mapping syntax for actions (PR-03) | Expression language in `cpn-spec 1.1` arc inscriptions, or a mapping declared on the binding. | S2 |
| D4 | Scope selector model (PR-06) | How targets are resolved from a request: declared JSONPath per operation, or tags on the spec's parameters. | S4 |
| D5 | Containment confirmation message | Its shape, which callers may send it, and whether it is its own listener route or a message type on the detection route. | S3 |
| D6 | First enforcement points for the design partner | Which two APIs. The pair determines whether their OpenAPI documents expose a read of what they write, which PR-04 needs. | G2 |
| D7 | First caller for the design partner | Which SOC system posts, and whether it can post a confirmation. | S3, G2 |

## 11. Release 1 acceptance

Release 1 is done when all of the following hold:

1. Every scenario in §6 passes, run by a real Gherkin runner against Req stubs in CI.
2. An author who has not seen the code produces a transducer in the authoring environment from a one-sentence policy, and it runs.
3. One design-partner containment has run against real enforcement points. It produced a `contained` run, a containment confirmation, an exported journal that verifies, and an MTTC figure.
4. One forced failure on the same transducer produced a `reversed` run, and a read of each enforcement point matched its journaled before-state.
5. One restoration of a `contained` run by a principal with `restore`, journaled with the decision.
6. `mix precommit` and `mix quality` are clean.
