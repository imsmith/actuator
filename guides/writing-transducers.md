# Writing transducers

A transducer runs a workflow when Actuator receives an HTTP request. The
workflow can route the request, call one or more APIs, or finish without
making a call. This guide assumes Actuator is running and you can open
`/admin`.

## What happens to a request

`POST /t/<name>` queues a job and returns `202` with a link to check its
result. A worker starts a fresh copy of your workflow for that job. It
puts the request data in the place you chose for incoming requests, then
runs steps until none can run or an API call fails.

The file format calls the workflow a *net*, a step a *transition*, and
each item of data a *token*. When a step runs, it *fires*. It takes tokens
from its input places and puts tokens in its output places. The final
*marking* is the list of tokens left in each place.

Jobs do not share tokens. One job can still make several calls, and a
later failure leaves earlier calls' effects in place. A failed call ends
the job without a retry. Recovery can requeue an interrupted job, so a
call may be repeated after a worker failure.

## Your first net

Write the file in `cpn-spec 1.0`. Spaces separate words. Braces and quotes
keep text together. A newline or semicolon separates statements. Use
`#` at the start of a statement for a comment. Actuator reads the file
as data. It does not run it as a Tcl script.

```tcl
cpn-spec 1.0
place inbox -type home:request
place done  -type home:request
transition handle {
  in  {inbox r}
  out {done $r}
}
```

`handle` takes one token from `inbox` and calls it `r`. The `out` line puts
that same token on `done`. As written, this workflow makes no API calls.
To make a call, save the transducer and use its admin page to bind
`handle` to an operation.

### Places

```text
place <name> -type <prefix>:<node>
```

A place holds tokens. Give each place a type name. Without any
`yang import` lines, a name like `home:request` documents what you intend
to put there. With imports, each type must name a top-level node, typedef,
or grouping in a stored YANG module. The form checks those names. The
listener currently accepts request data without checking it against the
YANG type.

### Tokens

A token holds named fields. A request such as
`{"device": "lamp-1", "state": "on"}` supplies those two fields. If the
step calls the token `r`, a condition can read its state with `$r(state)`.

`init` puts one token in a place at the start of each job. Write it as
key-value pairs. Here `limit` starts as the string `"3"`.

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

Here `handle` needs a token from both `inbox` and `config`. Running it
uses up both tokens and puts the request on `done`. The next job starts
with a fresh config token.

### When a step runs

Put each input on the same `in` line, and each output on the same `out`
line. Use a different variable name for each input.

| Keyword | What to write | What it does |
| --- | --- | --- |
| `in` | `{place var} ...` | Takes one token from each listed place and gives it a name |
| `out` | `{place $var}` or `{place {k v ...}}` | Copies an input token or writes a token with fixed field values |
| `guard` | `{local {expression}}` | Requires the expression to be true before the step can run |
| `priority` | Integer | Runs higher-priority steps first. The default is 0 |
| `label` | Text | Gives the step a description in the admin UI |

A step can run when it has all its inputs and its condition is true.
Several steps can compete for the same token. One step can also put
copies on several output places, allowing more steps to run.

Start with a path that leads from the entry place to an output no step
reads. An unconditional step with no inputs can run forever. A step that
puts the same token back on its own input can also run forever. If you
need a loop, identify what changes on every pass and what eventually
stops it. The worker waits for the job to finish.

### Adding a condition

A `guard` is a condition on whether a step can run. Actuator evaluates
`local` guards using a subset of Tcl expressions. Use `$r(kind)` to read
a field and `eq` or `ne` to compare strings. The evaluator also supports
numbers, double-quoted strings, parentheses, `!`, unary `-`, `* / %`,
`+ -`, `< > <= >=`, `== !=`, `&&`, and `||`.

Missing fields and JSON `null` behave the same here. For example,
`$r(kind) eq "light"` is false and `$r(kind) ne "light"` is true for both.
Use scalar values in string comparisons. Comparing an object directly
can raise an error.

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

Both steps read from `inbox`. A request with `"kind": "light"` goes to
`lights`. A different string, a missing field, or `null` goes to `other`.
If those cases must go to different places, write and test a separate
condition for each case you care about.

Use `local` in Actuator. The format also accepts `shell`, `http`, and
`retry` guards, which Actuator does not evaluate.

### Choosing between steps

If several steps can run, the highest priority wins. For tied
priorities, the engine starts with file order and rotates that order
after each firing. Give an unconditional fallback a lower priority
than the steps it should follow. For example, use `priority -1` when the
other steps use the default of 0.

## Binding a transition to an API

On the transducer page, choose an operation from a saved OpenAPI document.
The operation uses the token from the **first** input on the step's `in`
line. If the step also reads a config token, put the request input first.

- Keys named in the operation's path, such as `id` in `/devices/{id}/state`,
  fill those parts of the URL.
- The remaining keys go in the query string for GET, DELETE, HEAD, and
  OPTIONS. Other methods send them as JSON.
- If the API spec has an authorization header, Actuator sends it with
  the call.

On a successful call, Actuator keeps the original token fields, including
the path keys, and sets `status` and `response` from the reply. It puts a
copy of that token on every listed output place. For a bound step,
the output expressions do not change what gets copied.

A downstream HTTP error becomes the job's `code`. A timeout becomes
`504` and other transport failures become `502`. The job stops at that
step.

## The entry place

The entry place receives the request. If you leave the field blank,
Actuator selects the first place in file order that a step reads, no step
writes, and no `init` fills. In the config example it picks `inbox`
because `config` already gets a token at startup. If there are several
candidates or none, name the entry place explicitly.

## A worked example: the lamp

Start the demo server with `tclsh demo/lamp.tcl`. In the admin UI, add
an API spec named `lamp` using the document returned by
`curl http://localhost:4100/openapi.json`. It exposes `setState` as
`PUT /devices/{id}/state`.

Use this source for the transducer.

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

On the new-transducer form, enter `lights` as the name and paste the source.
Leave the entry place blank to use `inbox`. Keep the transducer enabled
and save it. On its page, bind `set-state` to `lamp:setState`. Set `PORT`
to the port where you opened Actuator's admin UI, then send a request.

```sh
curl -X POST http://localhost:$PORT/t/lights \
  -H "Content-Type: application/json" \
  -d '{"id": "lamp-2", "state": "on"}'
```

`id` fills the path and `state` goes in the JSON body. Use the `href` in
the `202` response to check the job. When it finishes, look for
`status: "succeeded"`, `code: 200`, and one token under
`result.marking.done` with the lamp's reply in `response`.

To call the lamp only for `on` and `off`, add a condition to the step.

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

Send `"state": "dim"` to try the other path. The job still reports
`succeeded` because the workflow stopped without an error. The token is
still on `inbox`, `done` is empty, and the lamp received no call. If the
caller needs an explicit refusal, give it a result it can check. For
example, use a lower-priority step to put a fixed error token in an
output place and have the caller check that place.

## Checking a net

The form checks for unknown places, duplicate place or transition names,
and invalid guard syntax. It also checks that the entry place exists.
Those checks cannot tell whether the workflow does what you meant. For
example, the validator accepts `out {done $rr}` even if the input is
named `r`. The misspelling produces an empty token.

Before binding to a live API, try the workflow against a test endpoint.

- Send a valid request. Check where the tokens end up and which calls
  were made, including how many times each call ran.
- Send a request with a missing field and one with an unexpected value.
  Confirm that each goes where you intended and makes only the calls
  you intended.
- Make the downstream API fail. Poll the job and check its reported
  code. If the workflow makes several calls, check which earlier calls
  already took effect.

Check that each case finishes. A `202` tells you the request entered
the queue. The job result tells you whether it finished and what it left
behind.

## Reference

Common forms for an Actuator transducer.

```text
cpn-spec 1.0
yang import <module> ...
place <name> -type <prefix>:<node>
init <place> {<key> <value> ...}
transition <name> {
  in       {<place> <var>} ...
  out      {<place> $<var>} ...
  guard    {local {<expr>}}
  priority <integer>
  label    "<text>"
}
```

For a fixed output token, write `out {done {status rejected}}`.
