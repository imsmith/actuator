# Actuator — Market Requirements Document

Detection-to-containment: closing the loop from SIEM/SOAR into the network.

| | |
|---|---|
| Status | Draft 0.1, 2026-11-16 |
| Owner | Ian Smith |
| Scope | Market problem, buyer, requirements. Not a design. |
| Sources | Second-brain vault, cited inline as `[V:n]`, listed in §13 |

## 1. The incident

It is 02:10 on a Saturday. Microsoft Sentinel raises a high-severity incident: a build host in the payments VPC is resolving a domain registered nine days ago and pushing 40 MB/hour to it over TLS. The on-call analyst sees it. The analyst can disable the user in Entra ID with one playbook click. The analyst cannot touch the egress firewall, the cloud network controller, or the DNS resolver. Those belong to the network team, on another P&L, behind a change ticket. The playbook stops at the edge of the SIEM vendor's own estate.

So the analyst pages someone. That person has to work out whether quarantining the VPC will break the Monday payroll run, which nobody can answer at 02:10. The safe-looking choice is to wait, and the bytes keep leaving while they do.

That pause is the market. Turning it all off is the best response, but they don't do that because they believe it costs more than continued data exfil — this is the true vulnerability being exploited `[V:1]`. Attackers are not exploiting a missing detection. They are exploiting the cost, delay and political risk of acting on a detection that already fired.  Reducing these coordination costs is the reason why companies exist in the modern sense, but all too often the information technology meant to help is accelerating and amplifying their growth.  Nowhere is this more evident than in the domain of cybersecurity. 

A 40-hour staffed week covers 24% of the 168 hours in a week. The other 76% is nights and weekends, and that is where a human-gated response loop is at its slowest. Cybersecurity teams lack the leverage to demand interoperability as a top-tier functional requirement from their vendors, or to extend that demand to other consumers of technology within the firm, keeping information in silos and systems interconnected operationally but isolated administratively.

## 2. Thesis

The detection half of security and the enforcement half of security are sold by different vendors with different control planes, policy grammars, and log formats. Nobody owns the link between them. The gap between detection and containment exists precisely where these systems fit together when they don't have the orchestration, choreography, and improvisation to manifest business policy into reality `[V:2]`.

Actuator sits in that gap. A SIEM detection or SOAR event sends a message that arrives as an HTTPS request. Actuator follows a workflow whose transitions are bound to operations that transform policy intent into invocations of third-party APIs.  The policy is described internally by structured, standardized data and action models derived mechanically from policy authored by humans using a constrained vocabulary within an administrative interface. Those third-party APIs are firewalls, cloud network controllers, DNS resolvers and proxies. The action model within Actuator controls sequencing and atomicity of complicated API interactions: either every step of the containment succeeds, or the completed steps are reversed.

Humans exercise discretion when they *author* the workflow, and again when they decide what happens after containment. The step from verdict to enforcement is mechanical. Exceptions to the rule, come from the rule makers, not the rule enforcers" `[V:3]`.

## 3. Why the gap persists

Every adjacent category can see the gap, and each has a structural reason not to close it.

| Category | What it does | Why it stops short |
|---|---|---|
| SIEM / XDR | Correlates telemetry into detections | Downstream of enforcement; correlation, not control. It reconstructs reality from data exhaust of the infrastructure. |
| SOAR | Runs playbooks on alerts | It assumes the remediation target is well defined. Playbooks are vendor-scoped. |
| Firewall / SSE vendors | Enforce their own policy grammar | Vendors build appliances, not circuits. Each box is an island with its own control plane. None will orchestrate a competitor's. |
| Hyperscaler native controls | Security groups, NACLs, route tables, DNS firewall | A neutral cross-cloud layer breaks product silos and reduces SKU differentiation. |
| General workflow engines (n8n etc.) | Event-to-API glue | Doesn't reconcile at all. It's purely reactive. No atomicity, no reversal, no notion of drift. |

## 4. Why the network is the enforcement point

- **The chokepoint is unavoidable.** All cybersecurity is fraud facilitated by trespass, which is only possible over the network. The attacker can vary payload, identity and timing. The attacker cannot avoid traversing a network path.
- **It acts before the logs are flattened.** The network is where intent first collides with reality.
- **It is reachable by API.** Every major firewall, cloud network controller and DNS service now exposes an HTTP API with an OpenAPI or equivalent description. Configuration is comprehensible into something you can quickly, programmatically abstract to a common denominator.
- **Disconnection is the outcome.** A disconnected adversary is a defeated adversary.

## 5. Why buyers pay

### 5.1 Precision makes the "turn it off" decision cheap

The buyer already knows how to stop exfiltration: pull the plug. They don't, because blunt containment costs more than they believe the breach does. Precise, scoped, reversible containment changes that arithmetic. It is the difference between surgery and amputation. The product is a smaller cost of acting, not better detection.

The litmus test for every feature: *Does this help us make a correct, bounded decision faster under stress — and undo it safely if wrong?*

### 5.2 They are not buying detection

Explicitly out of scope for the buyer: 'AI-powered' anything, massive SOC teams, perfect detection, total prevention, zero false positives. What they pay for: *Fast, scoped, reversible control; provable outcomes; predictable behavior under stress.*

### 5.3 Evidence is a deliverable

After an incident, the CISO answers to the board, the regulator and the insurer. If the evidence is "screenshots or Slack archaeology," the response has already failed. The internal workflow representation is a Colored Petri Net.  Petri nets are a form of mathematical description of a distributed system that provides a stepwise process with an exact mathematical definition for the semantics of the flow of work through the process.  In Actuator, those semantics are defined in the data model as part of the authoring process, tying the action of the workflow to a formal vocabulary to define meaning and in turn to a statement of the business policy that has been converted to configuration. As a result, a Petri-net run is a timeline of how policy was applied to the network: every message received, every token, every transition, every API call with its request, response and before/after state. That turns 'we think we stopped it' into an audit trail of the automation that proves what was done and what was (or wasn't) stopped.  And, unlike a LLM, a Petri net is deterministic and can be comprehended by a human and used to diagnose failures in intent or expectation as they arise because its internal logic and connections are always accessible as both text and in a standard, graphical form.

### 5.4 Governance budget, not security budget

Security is a subset of policy, and policy is a subset of governance. We have products that pay you back for governance. Actuator turns a written policy ("a compromised build host is isolated from egress within N minutes") into an executable, tested, audited mechanism. That is a governance control, and it can be bought from that budget.

### 5.5 It names the number

The cybersecurity industry can't prove prevention, so it sells vocabulary. The questions to an Actuator buyer are: "How many bytes will you let be exfiltrated this year? How many minutes of downtime because of incident response? How many minutes of unauthorized access before detection?". Actuator makes one of those numbers measurable and contractable: **MTTC, mean time to containment:**  The number of seconds it takes between the detection of an incident by the SIEM and the correct, safe, and reversible disconnection of the actors in that incident from the network to stop the spread of the threat and cutoff command and control and exfiltration paths.  Detection without isolation is a vanity metric.

### 5.6 Complexity priced in dollars

Each additional vendor console in the response path multiplies incident cost. Complexity is the most important factor in any decision point, and for business that must be presented in units of dollars, and the industry isn't pricing it, which is why it's interesting and an opportunity. GAAP standards cannot adequately differentiate between the true cost of operations and the costs imposed on operations by coordination efforts between sites, across timezones, or with contractors, vendors, or suppliers; friction between systems or system components; or stress of high-pressure decision-making, and that means they can never be part of the normal reporting on, and subsequent optimization of, operational expense.  Or the incentives we use to change behavior.  Or in reports to investors.  The principle design rule that follows from that reality: *Build systems to be minimally complex in maximal stress situations.*

### 5.7 Buying signals

The fertile-ground test is at least two of these:

- They can't confidently see data leaving.
- They detect more than they prevent.
- They have felt audit, breach, board or regulator pressure.
- Their tools are too noisy / too static / too hard to manage.
- They admit detection exists but prevention is weak, brittle, or political.

## 6. The agentic world and the Containment Era

### 6.1 Agents make old things faster

Nothing about agents is new, but what they do is make old things faster. An agent calls the same APIs, opens the same sockets and reads the same files a human operator did. When a human was in that loop, the human *was* the control circuit whose judgement played a critical role in the response to threats. The adoption of SOAR and CNAPP systems, and the speed of agentic attackers removed the human, and nothing replaced them. Containment has to become an explicit, enforceable, auditable runtime function, because the judgment that used to sit in the critical path of incident response is too slow, or gone, or both.

This works in both directions. Attackers run agents, and defenders deploy agents that become workloads in need of containment. Either way, the decision to isolate arrives at machine speed, and a human approving each enforcement action at that speed is the same theater as a human in a loop running agentic coders at machine speed.

### 6.2 The era sequence

Aviatrix's April 2026 Containment Era whitepaper reads security history as a sequence of answers to one tactical question: where does the enforcement point go?

1. **Perimeter Era.** Enforce at the edge. It ended when traffic stopped respecting the edge.
2. **Detection Era.** Assume the edge leaks, and find the bad thing. The question is "Can we detect it?"
3. **Containment Era.** Assume some code in the estate is already compromised, and detection may never flag it. The question becomes "What can it reach?"

The proof event is **the Cascade**: TeamPCP's campaign through Trivy, Checkmarx KICS, LiteLLM, Telnyx and CanisterWorm, across five package registries in twelve days. Each step arrived through a trusted update channel. Trusted code does not look suspicious. The Cascade forces **the Fork**: keep spending primarily on detection, or build the containment that limits the damage when detection misses.  Detection always misses.

These eras exist inside a **Governance Eon**. Each era is a different answer to whether identity, policy and context fit together. Point-in-time **Chokepoint Compliance** gives way to continuous **Containment Governance**.

### 6.3 Where Actuator sits relative to that frame

The end state is preventive: zero-trust code inspection at the local terminus of the software supply chain, default-deny egress at every workload built into the operating system, one policy propagated everywhere and uniformly enforced in the operating system, blast radius as the primary metric for go/no-go deployment decisions, risk mitigation prioritized over profit or growth maximization. In that frame, SIEM, SOAR, CNAPP, and EDR/XDR all belong to the outgoing detection thesis, and detection is an event logger, documenting what happened after the damage is done, conforming to the structural reality that the network is the last line of defense.  Secure Information Systems aren't a fantasy, they are a choice.  We have had the technology for decades, but we choose not to deploy it because it is expensive and intrusive, and we got away with it because the operational tempo of threat actors was slow.

Actuator does not claim to be the Containment Era's enforcement layer. It fills a specific set of gaps that may never close:

- **Most systems are not default-deny.** An incident detection that fires today has to be able to narrow what is reachable from that blast radius today, using whatever enforcement points exist, across vendor boundaries and internal organizations.
- **Detection still fires, and its findings are wasted.** Every detection is the signal to shrink the allowed set of places that threat can reach.  Response is not a single event, it is a continuous response to changing conditions.  Actuator turns each detection into a tightening of what the compromised workload can reach. It is the on-demand answer to the question "What can it reach?", driven by the evidence the detection stack continues to produce.
- **Default-deny policy drifts toward permissive.** Exceptions accumulate. Every exception makes the system less trustworthy.  Every complicated requirement makes the system less trustworthy.  Every hidden thing makes the system less trustworthy.  Every process hurdle makes the system less trustworthy.  When the system isn't trusted, people circumvent it. Plain interfaces that do one thing, functionality that's close at hand, openness about how it works, and flat processes build trust.   Trust is how a default-deny estate stays default-deny. 

Actuator does not compete with the SIEM's detection ability, and it does not compete with the SOAR's response capability. It lets the SIEM's detections and the SOAR's responses change what the fabric permits, simply, easily, and openly.

### 6.4 Tempo

The threat space has a faster OODA loop than the governing institutions and is mutating faster than the regulatory observation loop can close. Compliance is a point-in-time snapshot, and every Cascade victim was, almost certainly, in compliance with something. Containment has to be built by the operators and the platform providers, not waited for from the regulators. The buyer cannot wait for a mandate, and the first mandates (EU Cyber Resilience Act, federal procurement, cyber-insurance underwriting) are already moving toward continuous evidence.

### 6.5 Asymmetric automation is what makes it safe

The design that makes automated enforcement acceptable to a risk-averse buyer comes from the semantic supply-chain work:

- **Tightening is automatic.** Removing a permission cannot grant new access. Automated tightening is safe to do continuously.
- **Relaxing needs corroboration.** Restoring access requires several independent sources to agree. Single-source observations should not drive relaxation.
- **Emergency restoration is a first-class operation.** Revert to the last known-good baseline in one action.

This answers the buyer's main objection ("automation will break production"): automation only moves in the safe direction, and every move it makes is reversible.

### 6.6 The economics just flipped

Problems that were genuinely unaffordable to solve two years ago are now unaffordable not to solve. This is not a gradual shift. It is a discontinuity. Cheap model-assisted analysis means every organization now produces more high-confidence detections than its humans can act on. *The bottleneck has moved from finding to acting.*

## 7. Buyers and users

| Role | Who | What they say | What they need from Actuator |
|---|---|---|---|
| Economic buyer | CISO, sometimes CIO or Risk | "Who answers to the board?" | MTTC as a reportable number; evidence for regulators and insurers |
| Champion | Security leader "tired of alerts with no control" | "We detect it and then file a ticket." | Detections that end in enforcement without a cross-team page |
| Gatekeeper | Network / platform engineering lead | "Who approves blocking traffic in real time?" | Scoped, reversible, pre-approved actions on their gear, authored with them |
| Operator | SOC / IR analyst under cognitive overload — will mis-click, overreact, hesitate | "When did this get so complicated?" | One decision, not a coordination exercise |
| Auditor | Internal audit, insurer, regulator | "Why isn't there a record being made in real-time?" | A replayable record of what was decided, by which rule, with which effect |

The deciding question in discovery is **"Who must approve blocking data movement in real time?"**. If the answer is a meeting, the deal depends on moving that approval to authoring time.

Competition is mostly not other products. It is inaction and existing tools, and DIY scripts glued to SOAR webhooks.

## 8. Market requirements

Priority: **M** must for first paying customer, **S** should, **C** could. "Traces to" links each requirement to the vault argument it answers.

| ID | Requirement | Pri | Traces to |
|---|---|---|---|
| MR-01 | Accept a detection from any SIEM/SOAR as an authenticated HTTPS request, with no SIEM-side plugin required | M | §3, §6.2 |
| MR-02 | Drive any enforcement point whose API is described by an OpenAPI document supplied at runtime; no vendor-specific code in the core | M | §3, §4 |
| MR-03 | Execute multi-step containment atomically: all steps succeed, or completed steps are reversed | M | §5.1, P-04 |
| MR-04 | Every enforcement action is reversible within a declared time box without manual repair | M | P-04 |
| MR-05 | Scope every action to a declared blast radius (workload, VPC, account, identity) and refuse actions outside it | M | P-03, §5.1 |
| MR-06 | Tightening actions run without human approval; relaxing actions require N independent corroborating signals or an authorized human | M | §6.5 |
| MR-07 | Emergency restoration to the last known-good baseline as a single operation by an authorized human | S | §6.5 |
| MR-08 | Record a tamper-evident journal of every token, transition and API exchange, with before/after state, exportable for IR, audit and regulators | M | §5.3 |
| MR-09 | Report MTTC per workflow and per detection class | M | §5.5 |
| MR-10 | Keep enforcing when the SIEM, SOAR or IdP is down; inbound integrations are loose, and nothing on the action path depends on them | M | §5.3 |
| MR-11 | Dry-run any workflow against a detection and show the actions and blast radius it would produce, before it is enabled | M | §7 gatekeeper, P-05 |
| MR-12 | Fail in documented, testable ways: an action that cannot complete yields an explicit error state, never a hang or partial silent change | M | P-05 |
| MR-13 | Change workflows and API bindings through auditable configuration without restarting in-flight containments | S | P-06 |
| MR-14 | Keep outbound credentials for enforcement points out of the workflow store; resolve them at call time from a secrets broker | M | §7 gatekeeper |
| MR-15 | Idempotent handling of duplicate detections (SIEMs re-fire) | M | MR-03 |
| MR-16 | Executable acceptance tests (Gherkin) shipped with each workflow, runnable against stubs in CI | S | P-07 |
| MR-17 | Validate inbound detection payloads against a declared schema before accepting them | S | MR-01 |
| MR-18 | Graduated containment modes (rate-limit, then isolate, then quarantine) with explicit entry and exit criteria | S | P-02 |
| MR-19 | Self-hostable, single-node deployment with no external database | S | buyer control of the action path |
| MR-20 | Contain AI agent workloads by identity and egress, using the same workflows as for any other workload | C | §6.1 |
| MR-21 | Author policy in an iterative environment that takes informal input and reflects back a well-formed policy statement, the data elements that model it and the actions that enforce it, until the author accepts it | M | §2, §5.3 |

## 9. Objections and answers

| Objection | Answer | Requirement |
|---|---|---|
| "Automated blocking will take down production." | Tightening is scoped to a declared blast radius, previewed in dry-run, reversible in bounded time. Relaxation needs corroboration. | MR-04, 05, 06, 11 |
| "Our SOAR already does this." | It runs playbooks for its own vendor's estate. Ask it to isolate a VPC in the other cloud through the network team's controller and roll back if step three fails. | MR-02, 03 |
| "The network team won't give the SOC write access." | They don't. They author and approve the workflows. The SOC triggers them. Discretion moves to authoring time. | §2, MR-11 |
| "We'll wait for the regulation." | Regulation lags the threat loop. The Cascade victims were compliant. | §6.4 |
| "Another tool adds complexity." | It removes consoles from the incident path. The measure is consoles touched per containment, before and after. | §5.6 |
| "AWS support won't help with your custom daemon at 3 a.m." | Actuator calls the provider's own APIs. The resulting state is native config that the provider can support. | MR-02 |

## 10. Success metrics

No targets yet. The candidate targets are unsourced (§12). These are the measures to agree with a design partner:

- **MTTC**: time from detection received to containment confirmed by the enforcement point's own API.
- **Consoles touched per containment**: before and after.
- **Rolled-back false containments**: actions later judged wrong that were not reversed within the declared bound. Target zero.
- **Detections with no bound workflow**: coverage gap, as a share of high-severity detection classes.
- **Evidence assembly time**: from incident close to auditor-ready record.

## 11. Fit of the current prototype

| Requirement | State today |
|---|---|
| MR-01 inbound HTTPS | Built: `POST /t/<name>`, single shared bearer token |
| MR-02 OpenAPI-defined actions | Built: stored specs, transition-to-operation bindings, Req-backed calls |
| MR-03 atomicity / reversal | Not built; `cpn-spec 1.0` has no reversal (tracked in `ex_cpn`) |
| MR-08 journal | Live journal events in the admin UI; not persisted or tamper-evident |
| MR-13 change without dropping in-flight | Not met; restart drops tokens (ISSUES.md) |
| MR-14 credentials broker | Not met; `auth_header` stored in plaintext (ISSUES.md) |
| MR-17 payload validation | Not met; YANG type recorded but not enforced |
| MR-16 Gherkin | Not wired |
| MR-06 tighten/relax asymmetry | Not built; candidate is rules inside function blocks |
| MR-19 self-hosted single node | Met: Phoenix on SQLite |

The prototype covers the plumbing: listener, net, binding, outbound call. The things buyers pay for in §5 (atomicity, reversibility, scoping, evidence) are how we demonstrate value, and are built on-top of this platform.
