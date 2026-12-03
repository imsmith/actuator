# Actuator

Actuator is a project to make it easy to control a system remotely, using a generic
transducer that converts HTTPS requests into changes to an API endpoint.  This permits building systems that can have a relatively simple API that abstracts away the complexity of the system or systems being controlled.

## What exists today

The prototype is a Phoenix 1.8 app on SQLite with one admin user. The action
model is the part that runs; YANG modules are stored and place types resolve
against them, but request bodies are not yet checked against them. Gherkin
and Anemos are not wired in yet.

```text
HTTPS request ──▶ POST /t/<name> ──▶ job row (queued) ──▶ 202 + job id
                                          │
                       Actuator.Jobs.Worker claims the oldest queued job
                                          │ one token on the entry place of a
                                          │ fresh ExCpn.Instance, which dies with the job
                       bound? ──▶ Actuator.Transducers.Action ──▶ Req ──▶ third-party API
                                          │ 2xx: response merged into the token
                                          │ else: job fails with that status
                       GET /t/<name>/jobs/<id> ──▶ status, code, result
```

* **Definitions** are `cpn-spec 1.0` nets, stored with a name and an entry
  place and validated with [`ex_cpn`](https://github.com/imsmith/ex_cpn) on
  every change. Dropping a `.cpn.tcl` file on the new-transducer form creates
  one: the name comes from the filename and the entry place is the place the
  net reads but never writes. `Actuator.Transducers`.
* **Jobs** are the queue. A request is a row; `:workers` (default 4) claim
  rows one at a time and run each in its own `ExCpn.Instance`, so no process
  holds a backlog. The outcome code follows the downstream request: `200`
  with the final marking, the downstream status when it refused, `504` when
  the downstream request timed out, `502` on any other transport failure.
  `Actuator.Jobs`.
* **Listener** `POST /t/<name>` queues the JSON body as a job and replies
  `202` with the job id and `href`. `GET /t/<name>/jobs/<id>` reports it.
  Status changes also broadcast on PubSub topic `jobs:<name>`.
  `ActuatorWeb.TransducerController`.
* **API specs** are OpenAPI 3 documents, JSON or YAML, with a base URL and an
  optional auth header. `Actuator.ApiSpecs`.
* **YANG modules** are stored as given, name and prefix read from the source.
  A net that says `yang import home` must have `home` stored, and every
  `place -type hm:request` must name a top-level node, typedef, or grouping
  of it. A net with no imports is not checked. `Actuator.YangModules`.
* **Bindings** attach one transition to one operation. When it fires, the
  consumed token becomes the request and the response becomes the produced
  token. `Actuator.Transducers.Action`.
* **Admin UI** under `/admin`: transducers with their live job list, API specs with their operations, YANG modules, bindings, and the
  listener API doc. Every source form takes a pasted document or a dropped
  file. Built on [gos-ui](https://github.com/imsmith/gos-ui), the Phoenix
  consumer of the GRID·OPS design system; one theme per deployment via
  `config :actuator, theme: :tron, mode: :dark`.
* **Published listener API** at `GET /t/openapi.json`.
* **Telemetry** events for fired, failed, accepted, rejected, with counters on
  LiveDashboard. `Actuator.Transducers.Telemetry`.

## Running it

```sh
mix setup
mix phx.server
```

Then:

* Authoring: `/admin/authoring` on the port the log shows.
* Listener: `/t/<name>` on the same port. No authentication anywhere; the
  network in front of the service decides who reaches it.

## Demo: author a policy, drive a lamp

`demo/lamp.tcl` is a pretend device with an HTTP API and an OpenAPI spec, so
there is something real to drive. In one terminal:

```sh
tclsh demo/lamp.tcl        # http://localhost:4100, prints every state change
```

Open `/admin/authoring`. The page starts with a policy document already in
the editor:

````markdown
# Lights

When the SOC says a lamp should change, set it.

```trigger
device: device-id
state: lamp-state
```

```action set
fire lamp setState
id: $device
```
````

The right-hand card is the projection, re-derived on every keystroke: the
policy statement, the trigger request a caller must send, the YANG data
model, the action model as a net and as cpn-spec text, the templates each
action fires with their slot bindings, the simulated run with the request
each step would send, and the diagnostics. Change `lamp-state` to
`lamp-stat` and watch the diagnostics tab count up; change it back.

Type a name, `lights`, and press Accept. The YANG module, the `lamp` API
spec from the catalog, the transducer and its bindings are created, and the
page moves to the transducer. Now a listener request changes the lamp, and
the lamp says so:

```sh
curl -X POST http://localhost:$PORT/t/lights \
  -H "Content-Type: application/json" \
  -d '{"device": "lamp-2", "state": "on"}'
# lamp terminal:  14:03:21  lamp-2: off -> on
```

The `device` field fills the `{id}` path slot, `state` fills the body slot,
and the lamp's response lands on `done` with the token.

The catalog is the `catalog/` directory: `specs/` holds OpenAPI 3 documents
named by file stem, `terms/` holds YANG modules whose typedefs are the
vocabulary, `actions/` holds reusable action blocks. Drop a spec file in
`catalog/specs/` and press Reload catalog; its operations are available to
`fire`. [Writing transducers](guides/writing-transducers.md) explains the
cpn-spec notation the action model is generated in.

## Model: preparing an order to ship

[The shipping net](demo/shipping.cpn.tcl) models two independent pieces of
work. Address approval and a stock reservation can arrive in either order.
The net allows label creation once it has both receipts for the order.

An address refusal or a deadline closes that path. If a stock request is
still outstanding, the net waits for its result. It asks for a release if
stock was reserved and reaches `corrected` only when the release is confirmed
or there was no reservation to release.

Run `mix test test/actuator/transducers/shipping_net_test.exs` to try those
cases. The tests supply service replies and the deadline as tokens. The
model ends at readiness to create a label and makes no HTTP calls.

## Configuration

| Setting | Dev and test | Prod |
|---|---|---|
| Database | `actuator_dev.db` beside the project | `DATABASE_PATH` |
| Outbound HTTP options | `Req.Test` stub in test | none |

## Development

The endpoint binds every interface on a port the OS assigns; nothing in the
app or its config pins an interface, host, or port. In dev,
[busybody-client](https://github.com/imsmith/busybody-client) reads the bound
port and registers `actuator` with the Busybody directory on `localhost:5150`,
so look it up there rather than guessing. `PORT=4000 mix phx.server` pins a
port on purpose; `PHX_HOST` overrides the hostname in generated URLs.

```sh
mix precommit   # compile --warnings-as-errors, unused deps, format, test
mix quality     # credo --strict, sobelow --skip --exit, dialyzer
mix docs
```

Sobelow runs with `--skip` so that `# sobelow_skip` comments in the source
apply; each one states why.

Known shortcuts and their upgrade paths are in [ISSUES.md](ISSUES.md).

## License

AGPL-3.0-only.
