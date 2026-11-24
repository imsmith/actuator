# Writing transducers

A transducer turns one HTTP request into one call on some other API, with a
Coloured Petri Net deciding how. This guide is for the person writing that
net. It assumes you have Actuator running and can reach `/admin`, and it
assumes nothing about Petri nets.

## What a transducer is

Every `POST /t/<name>` becomes a job. A worker picks the job up, starts a
fresh copy of your net, puts the request body on the net's *entry place* as
a single token, and lets the net run. Transitions fire while they can. A
transition you have *bound* to an API operation makes that call when it
fires. When nothing can fire any more, the job has succeeded and its result
is the final marking. If a bound call fails, the job fails with that call's
status. Then the net is thrown away.

Three consequences shape everything below:

- **One token per job.** Your net never sees two requests at once. There is
  no queue inside the net; the queue is outside it, in the jobs table.
- **The net must end.** A job finishes when no transition is enabled. A net
  that can always fire something never finishes, and holds a worker forever.
- **The net does not retry.** A failed call is a failed job, reported to the
  caller as that call's status. Deciding whether to try again is the
  caller's business, not the net's.

## The notation

Nets are written in `cpn-spec 1.0`, a small Tcl-flavoured format that
ex_cpn parses. Tcl's rules for words apply: whitespace separates words,
`{braces}` and `"quotes"` group words that contain whitespace, `#` starts a
comment, and a newline or `;` ends a statement. Nothing is substituted; a
`$` is just a character the parser later interprets inside arcs and guards.

The smallest useful net is one place in, one place out, one transition
between them:

```tcl
cpn-spec 1.0
place inbox -type home:request
place done  -type home:request
transition handle {
  in  {inbox r}
  out {done $r}
}
```

Read it as: a request arrives on `inbox`; `handle` consumes it, calling it
`r`; `handle` produces `r` unchanged on `done`. Bind `handle` to an API
operation and this is a complete transducer.

### Places

```text
place <name> -type <prefix>:<node>
```

A place holds tokens. The type names a YANG node. If the net has no
`yang import`, the type is not checked and serves as documentation; write
whatever reads well, such as `home:request`. If the net does import a
module, every type must resolve to a top-level node, typedef, or grouping
of a stored module, and the form will tell you when one does not.

### Tokens

A token is a map with string keys. The request body is the first token:
`{"device": "lamp-1", "state": "on"}` arrives as exactly that map. Guards
read its fields with `$var(field)`.

`init` seeds a place before the request arrives. Its value is a Tcl dict,
so every value is a string:

```tcl
cpn-spec 1.0
place config -type home:config
place inbox  -type home:request
place done   -type home:request
init config {room den limit 3}
transition handle {
  in  {inbox r} {config c}
  out {done $r}
}
```

Here `handle` needs a token on both `inbox` and `config`, so it fires once
per request and consumes the config token doing so. That is the whole
point: a join across places is how a net says "this needs two things".

### Transitions

A transition has up to five parts, in any order:

| Part | Form | Meaning |
| --- | --- | --- |
| `in` | `{place var} ...` | Consume one token from each place, binding it to `var` |
| `out` | `{place $var}` or `{place {k v ...}}` | Produce the bound token, or a literal dict, on each place |
| `guard` | `{local <expr>}` | Fire only when the expression is true for the binding |
| `priority` | integer | Higher fires first when several are enabled; default 0 |
| `label` | string | Shown in the admin UI; no other effect |

A transition is *enabled* when every `in` place has a token and the guard
holds for some choice of those tokens. Firing removes the chosen tokens and
adds the `out` tokens. With one request token and no `init`, this means
each transition along the request's path fires exactly once.

Do not write a transition with `out` but no `in`. It is always enabled, so
the job never ends. The validator allows it because other hosts of ex_cpn
use it; a transducer cannot.

### Guards

A `local` guard is a Tcl `expr` subset evaluated inside the library, over
the variables the transition bound. It supports `$var`, `$var(field)`,
numbers, `"strings"`, parentheses, `!` and unary `-`, `* / %`, `+ -`,
`< > <= >=`, `== != eq ne`, `&&`, `||`. Use `eq` and `ne` for strings. A
field the token does not have is `nil`, and no comparison with `nil` is
true, so a guard on a missing field is simply false.

```tcl
cpn-spec 1.0
place inbox   -type home:request
place lights  -type home:request
place other   -type home:request
transition route-lights {
  in    {inbox r}
  guard {local {$r(kind) eq "light"}}
  out   {lights $r}
}
transition route-other {
  in    {inbox r}
  guard {local {$r(kind) ne "light"}}
  out   {other $r}
}
```

Two transitions share an input place and partition it with complementary
guards. That is routing. Note that a request without `kind` matches
neither guard and stays on `inbox`; the job then ends with the token where
it started, which is a success with nothing done. If that is wrong for your
case, add a third transition with no guard and a lower priority to catch
the rest.

The other three guard targets, `shell`, `http`, and `retry`, exist for
hosts that evaluate them. Actuator does not, so a transition carrying one
never fires. Leave them out of a transducer.

### Priority and fairness

When more than one transition is enabled, the highest `priority` fires.
Within a priority, source order decides, rotated so that the transition
after the one that just fired goes next. With one token per job this rarely
matters, but it is what makes a catch-all with `priority -1` lose to the
guarded routes above it.

## Binding a transition to an API

Writing the net is half the job. On the transducer's admin page, each
transition can be bound to one operation of a stored OpenAPI spec. When a
bound transition fires, the token bound by its first `in` arc is the
request:

- `{param}` segments in the operation's path are filled from token keys of
  the same name, and those keys are removed from the token.
- The remaining keys go in the query string for GET, DELETE, HEAD and
  OPTIONS, and in the JSON body otherwise.
- The spec's auth header, if any, is sent as `Authorization`.

On a 2xx response the token, merged with `"status"` and `"response"` (the
decoded body), lands on every `out` place. The net continues from there. On
anything else the job fails: a downstream 4xx or 5xx becomes the job's
code, a timeout is 504, any other transport failure is 502. Nothing after
the failed transition fires.

An unbound transition just moves tokens as its arcs say. Use unbound
transitions for routing and reshaping, bound ones for the calls.

## The entry place

The request lands on the transducer's entry place. When you create a
transducer without naming one, Actuator picks the first place the net
consumes but never produces and does not seed with `init`. In every example
above that is `inbox`, including the one with a `config` place, because
`config` is seeded. A net where every place is produced or seeded has no
obvious entry, and the form asks you to name one.

## A worked example: the lamp

The repository ships a pretend lamp server, `demo/lamp.tcl`, with an
OpenAPI spec exposing `setState` as `PUT /devices/{id}/state`. A transducer
that turns a request into a lamp change:

```tcl
cpn-spec 1.0
place inbox -type lamp:request
place done  -type lamp:response
transition set-state {
  in    {inbox r}
  out   {done $r}
  label "Set a lamp on or off"
}
```

Save this as `lights.cpn.tcl` and drop it on the new-transducer form. The
name comes from the filename, the entry place is `inbox`, and it is created
enabled. On its page, bind `set-state` to `lamp:setState`. Then:

```sh
curl -X POST http://localhost:$PORT/t/lights \
  -H "Content-Type: application/json" \
  -d '{"id": "lamp-2", "state": "on"}'
```

`id` fills `{id}` in the path, `state` goes in the body, the lamp replies
200, and the job succeeds with a token on `done` carrying `status` and the
lamp's `response`. Poll the `href` in the 202 reply to see it.

To refuse anything but `on` and `off` before calling the lamp, guard the
transition and let bad requests end on `inbox`:

```tcl
cpn-spec 1.0
place inbox -type lamp:request
place done  -type lamp:response
transition set-state {
  in    {inbox r}
  guard {local {$r(state) eq "on" || $r(state) eq "off"}}
  out   {done $r}
}
```

A request with `"state": "dim"` matches no transition. The job succeeds
with the token still on `inbox` and nothing called. If you would rather
the caller learned about it, route such requests to a transition bound to
an operation that will refuse them, and the refusal becomes the job's code.

## Checking a net

The form parses and validates on every keystroke and shows errors next to
the source. The validator reports:

- an unknown place in an arc or an `init`
- a duplicate place or transition name
- a `local` guard that does not parse
- a `retry` guard naming a transition that does not exist
- as warnings, a place no transition touches and a transition with neither
  `in` nor `out`

It does not catch the two mistakes that matter most to a transducer: a
transition with no `in`, which never lets the job end, and a net whose
entry place is not where you think. Read the diagram on the transducer's
page; the entry place should be the one with nothing flowing into it.

## Reference

Everything `cpn-spec 1.0` accepts, in one place:

```text
cpn-spec 1.0
yang import <module> ...
place <name> -type <prefix>:<node>
init <place> {<key> <value> ...}
transition <name> {
  in       {<place> <var>} ...
  out      {<place> $<var>} | {<place> {<key> <value> ...}} ...
  guard    {local <expr>}
  priority <integer>
  label    "<text>"
}
```

Hierarchical nets, timed transitions, and compensation are not in
`cpn-spec 1.0`. If a design needs them, that is a spec decision first.
