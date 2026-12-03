# Actuator — Product Requirements Document

Release 1: policy to containment, with undo, against any OpenAPI-described infrastructure.

| | |
|---|---|
| Status | Draft 0.2, 2026-12-02 |
| Owner | Ian Smith |
| Derives from | [mrd.md](mrd.md), requirements MR-01..MR-21 |
| Scope | What Release 1 does and how its success is tested. Not an implementation plan. |


## 1. Minimum Viable Functionality

1. A human authors a policy
2. The authoring environment is independent of the transducer such that, while they can be colocated they can also be deployed on different systems.  When colocated, there should be an automatic configuration of the connection.  When deployed on different systems, the authoring environment must be configured with connection information and credentials so it can login to the transducer.
3. The authoring environment has:
  A. A catalog of standard or open data elements that are used to rapidly compose data models in support of the author's needs.
  B. A catalog of standard or open actions that are used to rapidly compose action models in support of the author's needs.
  C. A catalog of standard or open API specifications that can be used to interact with infrastructure as code in support of the author's needs.
  D. A catalog of standard or open scenarios that are used to rapidly compose test scenarios in support of the author's needs.
  E. A catalog of standard or open graphical elements and icons that are used to rapidly compose architectural and engineering drawings and context maps in support of the author's needs.
  F. The facility to maintain these catalogs with version control over time using remote repositories.
  G. The facility to add individual items and repositories of locally created items in each of these categories. 
4. The authoring environment provides immediate, real-time feedback showing the formal representation of that policy and the modeled or simulated result of its execution:
  A. What the request to trigger looks like.
  B. How that request is read, processed, and transformed into a set of steps that result in a policy enforcement action.
  C. How those steps become outgoing requests to infrastructure as code.
  D. How all-or-nothing strategy application of changes to heterogeneous infrastructure surfaces is assured and restoration of the starting configuration state is accomplished if failure to apply the new state everywhere occurs.
5. Generates the artifacts used for configuring a workflow and makes them available for version control and archival purposes to the author.
6. Applies the policy transformation workflow to live systems, locally or remote, without service interruption or defect.
7. Audits the entire process from authoring to deployment to invocation to containment using industry standard, immutable telemetry and event records.

## 2 Goals

- **G1.** An author with no Elixir and no Petri-net background produces a working transducer in the authoring environment, and the environment is good enough that they would show it to someone. This is the critical path. If it is merely functional, Release 1 has failed.
- **G2.** One real containment runs end to end against infrastructure Actuator has no code for: detection in, enforcement points changed, containment confirmed, journaled, MTTC reported.
- **G3.** One forced failure on the same transducer leaves the enforcement points exactly as they were before the run.
- **G4.** One successful containment is restored by an authorized human after the fact, and the journal shows both the containment and the restoration.


## 3. Ubiquitous language

One term per concept, used the same way in UI, API, docs and code. Where the code uses a different name today, the code moves to the term below.

| Term | Meaning | Code today |
|---|---|---|
| **Actuator** | The runtime. One instance accepts messages, runs transducers, journals, and reports. | the Phoenix app |
| **Authoring environment** | The separate deployable in which policy is written, simulated and packaged. Logs in to an Actuator instance over the channel to deploy. Colocated or remote. | none |
| **Channel** | The authenticated connection between an authoring environment and an Actuator instance. Auto-configured when colocated, configured with address and credential when remote. Independent of who is at the terminal. | none |
| **Policy** | What a human wants to be true of the network, stated in the authoring environment. The source of everything below. | none |
| **Policy statement** | The well-formed restatement of a policy that the authoring environment reflects back and the author accepts. | none |
| **Vocabulary** | The set of terms a policy statement, data model and template are built from. Each term has one canonical form (a YANG typedef) chosen as the superset of what any API wants: an address always carries its netmask. Malleable until the version is deployed; the author adds terms at will. | none |
| **Client** | What importing an API spec generates: one template per operation. | none |
| **Template** | An operation's request with every required input as a slot named by a vocabulary term, and its response as the vocabulary terms a token gains. Derived from the spec; only the slot-to-term binding is authored. | none |
| **Catalog** | A version-controlled collection of standard or open items the author composes from: data elements, actions, API specs, scenarios, drawing elements. Backed by remote repositories; extended with local items. | none |
| **Data model** | The YANG modules that type every message, token and recorded state a transducer handles. Composed from the data element catalog. | `YangModule` |
| **Action model** | The Colored Petri Net that sequences a transducer's actions. Composed from the action catalog. Owns ordering and atomicity. | definition `source` |
| **Scenario** | A Gherkin feature that states what a transducer must do. Composed from the scenario catalog. A transducer's scenarios and its dry run are the acceptance criteria of the authoring environment's output. | none |
| **Drawing** | An architectural or engineering drawing or context map, composed from the drawing element catalog, that explains a transducer. An artifact of authoring. | `NetDiagram` renders the net only |
| **Artifact** | A file the authoring environment generates for a transducer version: data model, action model, bindings, scope, scenarios, drawings. Kept by the author under version control. | none |
| **Transducer** | A discrete workflow deployed into an Actuator instance: a listener, a data model, an action model, bindings, a scope, a time budget and its scenarios. One per policy. | `Transducer` |
| **Deployment** | Sending a transducer version over the channel to an Actuator instance and enabling it, with in-flight runs finishing on the version they started on. | `Instances.restart/1` drops tokens |
| **Caller** | Whatever system in the SOC posts to a listener. SIEM, SOAR, CNAPP; Actuator does not care which. Identified by its credential. | none |
| **Detection** | A caller's message asserting that something needs containing. Has a detection id and a subject. | listener request body |
| **Detection id** | The caller's own identifier for the detection. The idempotency key and the key the journal is read by. | none |
| **Subject** | What the detection is about: one or more of workload, segment, account, identity. | none |
| **Listener** | The HTTPS endpoint `POST /t/<transducer>` that accepts detections and containment confirmations. | controller |
| **Run** | Everything that happens for one detection id in one transducer, from acceptance to a terminal state. Today's job. | `Job` |
| **Action** | A transition that fires a template. Firing it fills the template from the token and calls the enforcement point. | `Binding`, `Action` |
| **Infrastructure as code** | Any compute, connectivity or storage that can be configured and remotely administered programmatically. | none |
| **Enforcement point** | Infrastructure as code whose HTTP API is described by an OpenAPI 3 document and whose configuration changes what traffic is allowed: network appliance, application, cloud provider, cluster. | `ApiSpec` |
| **Operation** | One OpenAPI operation on an enforcement point. | operation in `ApiSpec` |
| **Effect** | An action's declared direction: `tighten`, `relax`, `observe`. | none |
| **Snapshot** | A reusable action from the catalog that reads an enforcement point's configuration and records it durably before a change. Composed into every action model that changes something. | none |
| **Before-state** | What a snapshot recorded. Written back by reversal and restoration. | none |
| **Reversal** | Writing the before-states of completed actions back, in reverse order, when a run cannot complete. Distributed configuration undo. | none |
| **Restoration** | The same write-back, applied to a run that completed, on the decision of a principal with the `restore` capability. | none |
| **Scope** | The bound a transducer may act within, expressed as policy labels on infrastructure. An action whose target does not carry the label is refused. | none |
| **Policy label** | A tag or label of the form `p-<uuid>`, lower case, generated per policy by the authoring environment and valid on AWS, Azure, GCP and Kubernetes. Applied by the owner to the infrastructure a policy may touch. | none |
| **Label decoder** | The registry that maps a policy label to its human-readable description and policy id. | none |
| **Time budget** | The declared maximum for a run from acceptance to a terminal state, and for each action from send to response. Nothing waits past it. | none |
| **Terminal state** | One of `contained`, `reversed`, `failed`, `rejected`, `pending_approval`, `restored`. | job status |
| **Containment confirmation** | A message from a caller, posted to the same listener and distinguished by type, stating that the threat handled by a run id is contained. Ends the MTTC clock. | none |
| **Journal** | The append-only, content-addressed record of every event from authoring through deployment, invocation and containment, including before-states, requests and responses. | in-memory telemetry |
| **MTTC** | Mean time to containment: detection accepted to containment confirmation, averaged over `contained` runs. | none |
| **Corroboration** | Independent callers that must agree before a `relax` action may proceed. | none |
| **Dry run** | Executing an action model against a detection with every operation answered from recorded or declared responses, nothing sent. Part of the authoring environment's feedback and of a version's acceptance. | none |
| **Principal** | A named user holding capabilities (§7). | none |


## 4. Bounded contexts

Two deployables. The authoring environment and Actuator may run on one host or two, and the channel between them is the only coupling.

```text
  author                                                  caller (SIEM / SOAR / CNAPP)
    |  policy, in their words                                 |  detection, confirmation (HTTPS)
    v                                                         v
+=======================================+          +=====================================================+
|        AUTHORING ENVIRONMENT          |          |                      ACTUATOR                       |
|                                       |          |                                                     |
|  +-----------+   +-----------------+  | channel  |  +---------+   +-----------+   +-----------------+  |
|  | Catalogs  |-->| Session         |  |  deploy  |  | Intake  |-->| Execution |-->| Enforcement edge|--+--> enforcement
|  | data,     |   | REPL, statement,|--+----------+->| listener|   | runs,     |   | before-state,   |  |    point APIs
|  | actions,  |   | models, dry run,|  |  version |  | auth,   |   | reversal, |   | scope, secrets, |  |
|  | specs,    |   | drawings        |  |          |  | schema, |   | restore,  |   | time budget     |  |
|  | scenarios,|   +-----------------+  |          |  | dedupe  |   | approvals |   +-----------------+  |
|  | drawing   |   | Artifacts       |  |          |  +---------+   +-----------+                        |
|  | elements  |   | files for VCS   |  |          |       |              |                   |          |
|  +-----------+   +-----------------+  |          |       +--------------+-------------------+          |
|        |                 |            |          |                      v                               |
|        +-------- journal events ------+----------+-------->  +------------------+                      |
|                                       |          |           |     Evidence     |                      |
+=======================================+          |           | journal, MTTC,   |                      |
                                                   |           | export           |                      |
                                                   |           +------------------+                      |
                                                   +=====================================================+
```

- **Catalogs** hold the standard and open items the author composes from, each a version-controlled repository with local additions. They know nothing about any Actuator instance.
- **Session** is the REPL. It turns policy into a policy statement, a data model, an action model, scenarios and drawings, and shows the simulated run at every step. It owns the vocabulary.
- **Artifacts** are the files a session yields for a version, written where the author's version control can take them.
- **Channel** carries a version to an Actuator instance and the instance's journal events back. It authenticates the environment, not the person.
- **Intake** accepts or rejects a message and hands Execution a token. It knows nothing about enforcement points.
- **Execution** owns the run's state and the decisions to reverse or restore. It knows actions, effects and before-states but not HTTP.
- **Enforcement edge** turns an action into an HTTP call. It owns snapshots, policy label checking, secrets resolution and the time budget. It is the only context that talks to the outside.
- **Evidence** is written to by every context in both deployables and read by none of them during a run. If it cannot write, no new run starts (PR-09).

## 5. Users and jobs

| Persona (MRD §7) | Job in Release 1 | Requirements |
|---|---|---|
| Gatekeeper, network lead | Author a policy, label the infrastructure it may touch, watch it become a transducer with its scenarios and drawings, dry-run it, approve it, deploy it | PR-01, 03, 11, 14, 16, 17, 18, 19 |
| Operator, SOC analyst | Wire the caller to the listener; watch runs; approve relaxations | PR-02, 08, 13 |
| Authorized restorer | Decide a completed containment should be undone, and undo it | PR-05 |
| Champion, security lead | Read MTTC and coverage | PR-10 |
| Auditor | Export the record from authoring to containment and verify it was not altered | PR-09, PR-20 |
| Economic buyer, CISO | Consume MTTC in board and insurer reporting | PR-10 |

## 6. Functional requirements

Each requirement names the MRD requirement it answers and its acceptance scenarios. Scenarios use the language in §3.

### PR-01 Authoring session — MR-21, MR-11

The authoring environment has a session. The author types policy as they would say it, poorly formed or framed. The session answers like a REPL, immediately and on every change, by parsing and composing from the catalogs, with no language model in the loop (D2): a policy statement in the vocabulary; the data elements it needs, drawn from the catalog; the actions it needs, drawn from the catalog and bound to operations in catalog API specs; and the simulated run (§1.4): the trigger request, how it is read and transformed into steps, the outgoing requests each step would send, and the all-or-nothing and restore path if any step fails. The author edits any of these or rephrases, and the session answers again.

The session derives backwards from the API (D3). The spec's templates fix what each action must supply; from that the session derives what the action model must carry, what the data model must define, and what the trigger request must contain, and shows all four. So the session guides the author to add the API spec as early as possible, and treats every part as in motion: a change to any one re-derives the others, and the vocabulary stays open to new terms until the version is deployed. Everything the session holds is one dependency graph, re-derived on every edit. The net is shown as text and as the standard graphical form at every step. When the author accepts, the session yields a transducer version and its artifacts (PR-17). Nothing is deployed until approved and sent over the channel (PR-14, PR-19).

```gherkin
Feature: Authoring session

  Scenario: Reflect a policy back as a statement, data, actions and a simulated run
    Given the catalog holds an API spec for a firewall with operations to read, block and unblock a workload's egress
    When an author types "if the SIEM says a build host is compromised, cut its egress and tell me"
    Then the session shows a policy statement in the vocabulary
    And it lists the data elements it needs: a detection with a subject workload, an egress rule, a block receipt
    And it lists the actions it needs: a snapshot of the egress rule, a tighten action on the block operation, a notification
    And it shows the trigger request a caller would send
    And it shows the request each action would send and the before-state write-back if the block fails
    And it shows the net as text and as a diagram

  Scenario: Refine until accepted
    Given a session that has reflected a policy back
    When the author changes the subject from "build host" to "any workload in account prod-build"
    Then the policy statement, the data elements, the scope and the simulated trigger request change to match
    And nothing is stored as a transducer version until the author accepts

  Scenario: Derive backwards from the API
    Given a session whose policy names a firewall whose spec is not yet in the catalog
    Then the session asks for the spec before anything else
    When the author adds the spec
    Then the block operation's template shows slots for source address and action
    And the data model gains the terms those slots need
    And the trigger request shows the fields the caller must send to fill them

  Scenario: Extend the vocabulary mid-session
    Given a template slot that no vocabulary term fits
    When the author adds a term with its canonical form
    Then the slot binds to it and the data model, trigger request and drawings re-derive
    And the term is available to the rest of the session

  Scenario: Acceptance yields a version and its artifacts
    Given a session the author accepts
    Then a draft transducer version exists with its data model, action model, bindings, scope and scenarios
    And its artifacts are written for the author's version control
    And the version is not deployed
```

### PR-02 Authenticated intake from any caller — MR-01, MR-17

The listener accepts a message only with a credential issued for that transducer, and only if the body validates against the transducer's data model. Detections and containment confirmations arrive on the same path and are told apart by type. Accepted detections get `202` and a run id. Rejected ones get `401` or `422` with the validation errors and are journaled as `rejected`. A transducer that is not deployed returns `404`. The listener has a bounded request size and a bounded queue. A full queue returns `503` with `Retry-After` and never drops silently. *Intake exists today without the credential, the schema check or the queue bound.*

```gherkin
Feature: Intake

  Scenario: Accept a valid detection
    Given a deployed transducer "egress-isolate" with a data model
    And a credential issued for "egress-isolate" to caller "sentinel"
    When a detection that matches the data model is posted with that credential
    Then the response status is 202
    And the response contains a run id
    And the journal records the run as accepted from caller "sentinel"

  Scenario: Reject a detection that fails the data model
    Given a deployed transducer "egress-isolate" with a data model
    When a detection missing its subject is posted
    Then the response status is 422
    And the response lists the violations
    And no action fires

  Scenario: Reject a credential issued for another transducer
    Given a credential issued for "dns-sinkhole"
    When a detection is posted to "egress-isolate" with that credential
    Then the response status is 401
```

### PR-03 Generated clients, no vendor code — MR-02

Importing an OpenAPI 3 document generates its client: one template per operation, with each required input as a slot and the response schema as the terms a token gains. Slots are bound to vocabulary terms once, when the spec enters the catalog, and that binding is the only authored part; a slot with no fitting term is a prompt to extend the vocabulary (PR-01). A template narrows from a term's canonical form when the API wants less and never has to supply what it was not given. An action fires a template: the token fills the slots and the call is sent. Adding an enforcement point means importing its document, with no code change and no restart of other transducers. *Today the token is the request, by key name.*

```gherkin
Feature: Generated clients

  Scenario: Import yields a client
    Given an OpenAPI 3 document with operation PUT /rules/{ruleId} taking source and action
    When it is imported
    Then a template exists for the operation with slots ruleId, source and action
    And the slots are unbound until a term fits each

  Scenario: Canonical form narrows to what the API wants
    Given the term address has canonical form CIDR
    And a template slot bound to address on an API that takes a bare IPv4
    When a token carries 10.4.2.17/32
    Then the request carries 10.4.2.17

  Scenario: A new enforcement point without a code change
    Given a document for an enforcement point Actuator has never driven
    When an author composes an action that fires one of its templates
    And an approver enables the version
    Then a detection causes that operation to be called with the filled template
```

### PR-04 Before-state and reversal — MR-03, MR-04, MR-12

Every `tighten` or `relax` action is preceded in the action model by a snapshot: a reusable action from the catalog that reads the configuration about to change and records it durably as the before-state. The snapshot is part of the model, not a runtime hook, and the session composes it in (D1). If the run cannot complete within its time budget, or an action fails, Execution sets each completed action's target back to its before-state, in reverse order, and the run ends `reversed`. If a set itself fails after its declared retries, the run ends `failed`, the journal names each action whose change is still in effect with the before-state it should hold, and the operator is notified. A run never ends with an unrecorded change. A model in which a change is not preceded by its snapshot cannot be approved (PR-14).

```gherkin
Feature: Reversal

  Scenario: All actions succeed
    Given a version with tighten actions "block-egress" then "sinkhole-dns"
    When a detection is accepted
    Then both snapshots are journaled before their changes are sent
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

Every transducer carries a policy label, generated with the policy (D4). The owner applies that label to the infrastructure the policy may touch, as a tag on AWS, Azure or GCP and as a label on Kubernetes. Before the enforcement edge sends an action's change, it reads the target's labels from the snapshot and refuses the call if the policy label is absent or the target is outside the detection's subject. A refused action fails the run, which triggers reversal. Scope is checked at the edge on every call. The label decoder maps any label back to its description and policy id, for operators and for the owner labelling their estate.

```gherkin
Feature: Scope

  Scenario: Refuse an action whose target lacks the policy label
    Given transducer "egress-isolate" carries policy label "p-3f9a..."
    And a detection whose subject is a workload that does not carry "p-3f9a..."
    When the action "block-egress" would target that workload
    Then the call is not sent
    And the run ends reversed
    And the journal records a scope refusal

  Scenario: Allow an action on labelled infrastructure
    Given transducer "egress-isolate" carries policy label "p-3f9a..."
    And a detection whose subject is workload "build-07" which carries "p-3f9a..."
    When the action "block-egress" targets workload "build-07"
    Then the call is sent

  Scenario: Decode a label
    Given policy label "p-3f9a..." was generated for "egress-isolate"
    When an operator asks the label decoder for "p-3f9a..."
    Then it answers with the policy's description and id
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

### PR-09 Immutable journal and export — MR-08

Every event is appended to the journal before the next event in its run proceeds: acceptance, token placement, before-state, firing, request, response, reversal, restoration, refusal, approval, confirmation, terminal state. Events are `Comn.Events.EventStruct` records, content-addressed through `Comn.Merkel`, each carrying the address of its predecessor and the detection id, so the chain is the content. Request and response bodies and before-states are stored; credentials are not. The journal is queryable as of any instant and never updated in place. Export produces one run's or one window's events in a standard interchange format (D8) with a verifier that recomputes the chain. If the journal cannot be written, the listener returns `503` and no new run starts.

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

  Scenario: Read the journal as of an instant
    Given a run that was contained at 02:14 and restored at 09:30
    When the journal is read as of 08:00
    Then the run's state is contained and the restoration is absent

  Scenario: No credentials in the journal
    Given an API spec whose credential is resolved from the secrets broker
    When an action on that enforcement point fires
    Then the journal entry for the request contains no credential value
```

### PR-10 MTTC and coverage reporting — MR-09

The MTTC clock starts when a detection is accepted and stops when a caller posts a containment confirmation to the same listener path, typed as a confirmation and carrying the run id Actuator issued at acceptance (D5). Actuator never asks the caller; the caller tells it (MR-10). MTTC per transducer and per detection class is computed from the journal over `contained` runs that received a confirmation. A run with no confirmation reports no time and says so. Also reported per transducer: run counts by terminal state, and p50 and p95 time to containment. Available in the admin UI and as JSON.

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

An author or approver runs any version against a sample detection with no operation sent. Each operation answers from a declared or recorded response. The result shows every action that would fire, its rendered request, its target, the scope verdict, and the reversal path if a chosen action is made to fail. A dry run is the simulated run the authoring session shows continuously (PR-01), recorded. A version is accepted by the authoring environment only when a dry run has passed and its scenarios (PR-16) pass against stubs, and it cannot be approved without both.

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

  Scenario: Acceptance requires a dry run and passing scenarios
    Given a draft version with no recorded dry run
    When the author tries to accept it
    Then acceptance is refused
    And the refusal says a dry run and its scenarios are required
```

### PR-12 Independence from callers — MR-10

Nothing on the run path calls the caller, the SOAR or the IdP. Once a detection is accepted, the run completes or reverses even if every caller is down. Containment confirmations arrive at the listener; Actuator never polls for them. Notifications to the operator are fire-and-forget and never block a run. Nothing on the run path calls the authoring environment either; a disconnected channel stops deployments, not runs.

```gherkin
Feature: Independence from callers

  Scenario: The caller goes down mid-run
    Given a run that has been accepted
    When the caller that posted it becomes unreachable
    Then the run still reaches a terminal state

  Scenario: The authoring environment goes down mid-run
    Given a run that has been accepted
    When the channel to the authoring environment is lost
    Then the run still reaches a terminal state
```

### PR-13 Run visibility for operators

The admin UI lists runs with live state, the current marking, the action in flight, pending approvals and terminal states. A run links to its journal entries and, when `contained`, offers restoration to principals who hold the capability. *Partly exists: job list and live marking.*

### PR-14 Versioned authoring with separation of duties — MR-13, MR-16

Transducers are versioned. Every accepted authoring session creates a draft version and never touches a deployed version. Approving a version requires a principal with `approve` who is not its author, a recorded dry run and passing scenarios (PR-11, PR-16), and a snapshot before every `tighten` and `relax` action (PR-04). Deploying an approved version (PR-19) lets in-flight runs finish on the version they started on.

```gherkin
Feature: Versioned authoring

  Scenario: Separation of duties
    Given a draft version authored by "alice"
    When "alice" tries to approve it
    Then approval is refused

  Scenario: No approval without a snapshot
    Given a draft version with a tighten action not preceded by a snapshot
    When an approver tries to enable it
    Then approval is refused
    And the refusal names the action
```

### PR-15 Credentials resolved at call time — MR-14

API specs reference a secret by name. The enforcement edge resolves it from the secrets broker (`Comn.Secrets`) for each call and never writes it to the database, the journal, logs or telemetry. The channel credential (PR-19) is held the same way.

```gherkin
Feature: Credentials out of the store

  Scenario: Store a spec without a credential value
    Given an API spec whose authentication references secret "fw-prod-token"
    Then the stored spec contains the reference and not the value
```

### PR-16 Catalogs — MR-21, MR-02, MR-16

The authoring environment holds five catalogs: data elements, actions, API specifications, scenarios and drawing elements. Each is a version-controlled repository that the environment can fetch and update from a remote. Each can be extended with individual local items and with whole local repositories. The session composes from the catalogs (PR-01). Standard and open items ship with the environment; the API spec catalog is seeded from the OpenAPI documents in the author's own corpus, with no vendor favoured (D6). The scenario catalog holds Gherkin features; a transducer's scenarios are composed from it and run against stubs as part of acceptance (PR-11).

```gherkin
Feature: Catalogs

  Scenario: Compose from the standard catalog
    Given the data element catalog holds "workload", "account" and "egress-rule"
    When an author's policy mentions a workload in an account
    Then the session's data model is composed from those elements

  Scenario: Add a local item
    Given an author has written a YANG grouping for their firewall's rule shape
    When they add it to the data element catalog as a local item
    Then the next session can compose from it
    And the standard items are unchanged

  Scenario: Track a remote repository
    Given the API spec catalog tracks a remote repository
    When the remote gains a new OpenAPI document
    And the author updates the catalog
    Then the new document's operations are available to bind

  Scenario: Scenarios are part of acceptance
    Given a draft version whose scenarios include "a later action fails and the network is put back"
    When the author accepts the version
    Then that scenario is run against stubs
    And acceptance is refused if it fails
```

### PR-17 Artifacts for version control — MR-21

An accepted version yields its artifacts as files: data model, action model, bindings, policy label, time budget, scenarios and drawings, with a manifest naming the version and the catalog items and revisions it was composed from. They are written to a directory the author names, so their own version control can take them. A version can be reconstructed from its artifacts alone.

```gherkin
Feature: Artifacts

  Scenario: Accepted version yields its files
    Given a session the author accepts
    Then a directory holds the data model, action model, bindings, scope, scenarios, drawings and a manifest
    And the manifest names each catalog item and revision used

  Scenario: Round trip
    Given a version's artifacts committed to the author's repository
    When they are loaded into a fresh authoring environment
    Then the same version is reconstructed and its dry run gives the same result
```

### PR-18 Drawings — MR-21

The session composes architectural and engineering drawings and context maps from the drawing element catalog: at minimum, the net itself in the standard graphical form, and a context map placing the transducer between its callers and its enforcement points. Drawings are regenerated as the session changes and are among the version's artifacts (PR-17).

```gherkin
Feature: Drawings

  Scenario: The context map follows the session
    Given a session whose policy names one caller and one firewall
    When the author adds a DNS sinkhole action
    Then the context map shows the DNS resolver as a second enforcement point

  Scenario: Drawings ship with the version
    Given an accepted version
    Then its artifacts include the net diagram and the context map
```

### PR-19 Channel and deployment — MR-13

The authoring environment logs in to an Actuator instance over HTTPS (D9), an authenticated channel that is independent of who is at the terminal. When the two are colocated, the channel is configured automatically. When they are not, the environment is configured with the instance's address and a channel credential. Deploying sends an approved version over the channel. The instance starts accepting new detections on the new version, lets runs in flight finish on their own version, and retires the old version when it is quiescent. No run is interrupted and no token is dropped. The instance's journal events flow back over the same channel so the environment can show runs of what it deployed.

```gherkin
Feature: Channel and deployment

  Scenario: Colocated, no configuration
    Given an authoring environment and an Actuator instance started on one host
    Then the environment is connected to the instance without configuration

  Scenario: Remote, configured
    Given an Actuator instance on another host
    When the environment is configured with its address and a channel credential
    Then the environment can deploy to it

  Scenario: Deploy without disturbing in-flight runs
    Given version 3 of "egress-isolate" is deployed and has a run in flight
    When version 4 is approved and deployed
    Then the in-flight run completes on version 3
    And new detections run on version 4
    And version 3 is retired once no run remains on it
```

### PR-20 Audit from authoring to containment — MR-08

Every step in the life of a transducer is journaled with the same record type as a run: the session's accepted policy statement, the catalog items and revisions it was composed from, the dry run and scenario results, the approval and who gave it, the deployment and to which instance, and then every run. Authoring events are journaled in the environment and carried over the channel so that one export can show, for a detection id, the policy that caused the containment and who approved it.

```gherkin
Feature: Audit across both deployables

  Scenario: From a detection back to its policy
    Given a contained run for detection id "INC-4471" on version 4 of "egress-isolate"
    When an auditor exports the run with its lineage
    Then the export includes version 4's policy statement, its catalog revisions, its dry run, its approval and its deployment
    And the chain verifier reports the export intact
```

## 7. Principals, callers and the channel

- **Caller credentials.** One or more per transducer. Each identifies a caller, which is how corroboration independence is counted.
- **Channel credential.** One per authoring environment per Actuator instance. Identifies the environment, not the person. Held in the secrets broker.
- **Principals.** Named users holding capabilities: `author`, `approve`, `approve_relax`, `restore`. A principal cannot approve their own version. `restore` is granted explicitly and never by default. Principals are known to both deployables; a deployment carries the approving principal with the version.
- The prototype's absence of authentication ends with Release 1.

## 8. Non-functional requirements

| ID | Requirement |
|---|---|
| NFR-01 | **Overhead budget.** Actuator's own time from acceptance to first action sent is under 250 ms at p95 on the reference node, excluding enforcement point latency. Measured from the journal. |
| NFR-02 | **Bounded everything.** Every run and every action has a time budget. Every retry has a declared maximum. Every queue has a capacity. Every request body has a size limit. No unbounded loop on the run path. |
| NFR-03 | **Restart recovery.** After a crash, every run not in a terminal state is resumed from the journal or reversed. No run is lost silently. |
| NFR-04 | **Two deployables, one node each.** The authoring environment and Actuator are each one OTP release on SQLite with no external database or broker, each shipped as a minimal Debian-based container image run under Podman, and both can run on one host. |
| NFR-05 | **Transport.** TLS on the listener and on the channel. Outbound TLS verification is on and cannot be turned off per spec in production builds. |
| NFR-06 | **Telemetry.** `:telemetry` events for accepted, rejected, fired, failed, reversed, restored, contained, confirmed, approval-pending, deployed, journal-write-failed. The payload of every OpenTelemetry message is the same `EventStruct` record the journal stores (D8). |
| NFR-07 | **Legibility.** Every net is viewable as text and as the standard graphical form, in the authoring session, in the artifacts and on the run page, from the same source. |
| NFR-08 | **Feedback latency.** The authoring session answers a change within one second for a policy of Release 1 size. The author never waits on the environment. |
| NFR-09 | **Licensing.** AGPL-3.0-only. SPDX SBOM produced on every release of each deployable. |

## 9. Release slicing

Each slice ships alone, behind the previous one. The order puts the demonstrations of value first, and within them the one on the critical path.

| Slice | Contents | Why here |
|---|---|---|
| S1 | PR-01 session, PR-16 catalogs (data, actions, specs), NFR-07, NFR-08 | The critical path. Everything else is plumbing if this does not land. |
| S2 | PR-04 snapshot and reversal, PR-15 credentials | The core claim: undo. Needs credentials to touch real enforcement points. |
| S3 | PR-09 journal, PR-10 MTTC, NFR-03 recovery | The record that proves S2 happened, and the number the buyer reports. |
| S4 | PR-19 channel and deployment, PR-17 artifacts, §7 principals | Two deployables talking, versions moving between them without dropping runs. |
| S5 | PR-11 dry run as acceptance, PR-16 scenarios, PR-14 approval, PR-18 drawings | What the gatekeeper signs off with. |
| S6 | PR-02 intake, PR-07 idempotency, PR-06 policy labels and decoder, PR-20 lineage audit | Safe to put in front of a real caller, and auditable end to end. |
| S7 | PR-05 restoration, PR-08 relax gate, PR-13 run views | Completes the loop. |

## 10. Decisions needed

| ID | Decision | Options | Blocks | Decision |
|---|---|---|---|---|
| D1 | Before-state and reversal in the action model | (a) `cpn-spec 1.1` adds a per-transition `before` read and a reversal path the runtime follows. (b) Convention: the session generates the observe transition and the reversal transitions into the net. (b) needs no spec change and keeps the net honest; (a) keeps the author from forgetting. | S2 | Before a change, the system MUST perform a snapshot of the configuration state, record that to durable record, then, if the change fails, use it to SET the configuration state.  This doesn't require a specification change... looking up the existing state and recording it is not "before" the action model, it's part of the action model.  We ought to understand this set of steps as a reusable action that can be used for composing larger models. |
| D2 | Model assistance in the authoring session | Whether a language model may sit inside the session (never the run path). If yes, which, and how its proposals are constrained to the vocabulary and catalogs. If no, PR-01 is a parser plus catalog composition and the bar for "remarkable" moves. | S1 | we *could* embed a language model in the author interface, however I'mm not convinced that it's necessary to achieve the targeted functionality. |
| D3 | Request mapping syntax for actions (PR-03) | Expression language in `cpn-spec 1.1` arc inscriptions, or a mapping declared on the binding. | S2 | This seems contrived and jargon-y.  Come see me to discuss. **Settled 2026-12-02:** neither. Importing a spec generates a client of templates, one per operation, with slots named in the vocabulary; the slot-to-term binding is the only authored part and lives with the spec in the catalog. The session derives backwards from the templates to the action model, data model and trigger request. Vocabulary terms carry a canonical superset form (address with netmask) that templates narrow. No cpn-spec change. |
| D4 | Scope selector model (PR-06) | How targets are resolved from a request: declared JSONPath per operation, or tags on the spec's parameters. | S6 | The only actual mechanism for doing this in heterogeneous environments is to use tags/labels.  Assume that we will need to generate multi-platform labels to assist authors to prepare their environments for this kind of automated policy enforcement.  (p-<uuid>.to_lower) appears to be sufficiently inside the constraints of AWS, Azure, GCP, and k8s.  Registering these labels to a decoder service that matches them to a human readable description and policy identifier seems obvious. |
| D5 | Containment confirmation message | Its shape, which callers may send it, and whether it is its own listener route or a message type on the detection route. | S3 | it seems like this has to come from the SOC, it should reference the original job id we issued when they requested action, and the system should have the ability to comprehend this message by type, allowing it to use the same url path. |
| D6 | First enforcement points and standard catalog contents for the design partner | Which two APIs, and which data elements, actions and scenarios ship as the standard set. The APIs must expose a read of what they write, which PR-04 needs. | S1, G2 | you're hallucinating the design partner, because there isn't one and I've never said there was. We want this to work with any openapi specification.   you can use the openapi specs found in ~/github/api-specifications if you need examples. |
| D7 | First caller for the design partner | Which SOC system posts, and whether it can post a confirmation. | S3, G2 | there is no design partner. the sender is irrelevant as long as they have a valid credential and a well formed request. |
| D8 | Journal record and store | Bar: `Comn.Event` records in a store with Datomic-style as-of reads. Recommendation: `Comn.Events.EventStruct` as the record, `Comn.Merkel` content addressing for the chain, an append-only fact table in SQLite with transaction time for as-of queries, CloudEvents 1.0 as the export format and OpenTelemetry for NFR-06. Alternative: an external immutable store, which breaks NFR-04. | S3 | EventStruct as the record, with content addressing is fine.  It should be universal -- the payload of OTEL messages as well as audit messages. |
| D9 | Channel protocol | HTTPS against an Actuator deployment API with the channel credential, or NATS through `Comn.Events.NATS`, which already carries `EventStruct` and would give the journal backflow for free but adds a broker. | S4 | HTTPS is sufficient. |
| D10 | Catalog repository format | Git repositories with one directory per catalog, items as files in their native formats (YANG, cpn-spec, OpenAPI JSON or YAML, Gherkin, SVG), manifest in edn. Or a single repository with five directories. | S1 | a single repo with five directories. |

## 11. Release 1 acceptance

Release 1 is done when all of the following hold:

1. Every scenario in §6 passes, run by a real Gherkin runner against Req stubs in CI.
2. An author who has not seen the code produces a transducer in the authoring environment from a one-sentence policy, with its scenarios and drawings, and its artifacts are committed to a repository and reconstruct the same version.
3. That version is deployed over the channel from an authoring environment on a different host to an Actuator instance with a run in flight, and the run finishes on its own version.
4. One containment has run against two real enforcement points described only by OpenAPI documents Actuator has no code for. It produced a `contained` run, a containment confirmation, an export that verifies from policy statement to terminal state, and an MTTC figure.
5. One forced failure on the same transducer produced a `reversed` run, and a read of each enforcement point matched its journaled before-state.
6. One restoration of a `contained` run by a principal with `restore`, journaled with the decision.
7. `mix precommit` and `mix quality` are clean in both deployables.
