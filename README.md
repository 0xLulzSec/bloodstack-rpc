# bloodstack-rpc

Typed server functions (RPC) in pure Blood. Define a procedure once — a
name, an input schema, an output schema, an auth requirement, and a
handler — and get runtime validation on the server plus generated,
typed client stubs for JavaScript, TypeScript, Python, and Blood
from the same registry.
Stubs are stamped with the wire protocol version and a schema hash of
the registry, so a stale stub is detected instead of drifting
silently.

No dependencies, no FFI: the JSON codec, the validator, and both code
generators are plain Blood in this package.

Defaults fail closed: a procedure requires a signed-in caller, counts
as a mutation, and has strict object schemas until `.public()` /
`.query()` / `s_object_open(...)` say otherwise, and body size, batch
size, error-detail count, and call rate are bounded out of the box
(see [Resource limits](#resource-limits-and-rate-limiting)).

## Install

No release tag exists yet for this package (local development version 0.2.1), so there is no pinned `blood pkg add github:…@vX.Y.Z` install to copy today. Clone the repository next to your project, vendor it, and declare it as a path dependency in `package.blood`:

```blood
Package {
    name: "my_app"
    deps: [
        Dep { name: "bloodstack_rpc", source: .Path { path: "../bloodstack-rpc" }, caps: [] }
    ]
}
```

Path dependencies must be workspace members: put a `workspace.blood`
at the common ancestor of your project and the clone, declaring both
(a bare `../bloodstack-rpc` path dependency without it is refused by the
toolchain):

```blood
Workspace {
    members: ["my_app", "bloodstack-rpc"]
    toolchain: "0.0.29"
}
```

That is, `my_app/` (your project; replace `my_app` with its directory name)
sits next to `bloodstack-rpc/` under that ancestor, and the `Dep` above goes in
`my_app/package.blood`. If your layout differs, adjust the member names
and the `Dep` path together so both still resolve to workspace members.

The `.Stdio` grant covers the demo program in `main.blood`; the library
itself needs no host access.

## Quick start

```blood
namespace my_app

fn add(input: bloodstack_rpc.Value, _ctx: bloodstack_rpc.Ctx)
    -> Result<bloodstack_rpc.Value, bloodstack_rpc.RpcError> {
    let a = (input.get("a") ?? bloodstack_rpc.v_int(0)).as_int() ?? 0
    let b = (input.get("b") ?? bloodstack_rpc.v_int(0)).as_int() ?? 0
    let out = bloodstack_rpc.v_obj()
    out.set("sum", bloodstack_rpc.v_int(a + b))
    .Ok(out)
}

pub fn build_registry() -> bloodstack_rpc.Registry {
    let r = bloodstack_rpc.Registry.new()
    let _ = r.register(bloodstack_rpc.procedure(
        "math.add",
        bloodstack_rpc.s_object_strict([
            bloodstack_rpc.field("a", bloodstack_rpc.s_int()),
            bloodstack_rpc.field("b", bloodstack_rpc.s_int()),
        ]),
        bloodstack_rpc.s_object([bloodstack_rpc.field("sum", bloodstack_rpc.s_int())]),
        add,
    ).describe("Add two integers.").public().query())
    r
}
```

Dispatch a request document and get an envelope document back. The
context carries the request time for the rate limiter:

```blood
let r = build_registry()
let ctx = bloodstack_rpc.Ctx.anonymous().with_now_ms(now_ms)
r.handle("{\"v\":1,\"method\":\"math.add\",\"params\":{\"a\":2,\"b\":3},\"id\":1}", ctx)
// {"v":1,"ok":true,"result":{"sum":5},"id":1}
```

For HTTP, wire `Registry.handle_http` instead of passing a bare body:
it enforces the method, content-type, and CSRF rules a body alone
cannot express (see [HTTP transport and CSRF](#http-transport-and-csrf)).
`handle` remains for non-HTTP transports (a socket line, a queue
message) where the caller is already trusted or authenticated by the
channel.

`blood run` in this package runs a demo with three procedures, a batch
request, a denied call, and the generated stubs printed.

## Procedures and handlers

A handler is a plain function
`fn(Value, Ctx) -> Result<Value, RpcError>`. Blood stored function
values cannot capture, so capture is explicit: `procedure_with_state`
binds a `Value` the dispatcher clones into every call (see
[Streaming, subscriptions, and uploads](#streaming-subscriptions-and-uploads));
per-request data travels in `Ctx`.

Registration is explicit and checked: names start with a letter or
`_`, use letters, digits, `_`, `-`, and `.` (no empty segment, at
most 128 bytes; `__proto__`/`constructor`/`prototype` are reserved),
and registering the same name twice is an error, never a silent
replace. The auth requirement, rate-limit cost, procedure version,
and both schemas are validated at registration too — inverted
ranges, empty or duplicated enums, duplicated or stub-colliding
field names, and required-but-optional fields all fail at startup.
`.version(n)` and `.deprecated()` carry procedure lifecycle metadata
into `describe` and the generated stubs.

A procedure **requires a signed-in caller by default** and counts as a
**mutation** by default; forgetting a builder fails closed, never
open. `Registry.add` is the one-call form with those defaults,
`Registry.add_public` is the explicit public form, and
`procedure(...).describe(...).public().query()` /
`.require_role("admin")` / `.require_any_role([...])` /
`.require_all_roles([...])` / `.with_cost(5)` build the fuller form.

## Schemas

| Constructor | Accepts |
| --- | --- |
| `s_any()` | any value |
| `s_bool()` | `true` / `false` |
| `s_int()`, `s_int_range(min, max)`, `s_int_min`, `s_int_max` | integers only, enforced within the JS safe-integer range ±9007199254740991 (validation rejects wider values and registration rejects wider declared bounds; use `s_int64()` beyond that) |
| `s_int64()`, `s_int64_range(min, max)` | full-range i64 as a canonical decimal string on the wire (`i64` in Blood, `string` in JS) |
| `s_float()`, `s_float_range(min, max)` | finite floats; integers promote; NaN/±Inf are rejected |
| `s_text()`, `s_text_len(min, max)` | text (100,000 chars by default); lengths count characters |
| `s_enum(["demo", "live"])` | one of the listed text values |
| `s_list(items)`, `s_list_len(items, min, max)` | lists of `items` (100,000 by default) |
| `s_object([field(...), opt_field(...)])` | objects, **strict by default**: undeclared fields are rejected |
| `s_object_strict([...])` | same as `s_object`, for explicitness |
| `s_object_open([...])` | objects; undeclared input fields pass through (output extras are still pruned) |
| `s_optional(inner)` | absent field, `null`, or `inner` (object fields only, via `opt_field`) |
| `s_nullable(inner)` | `null` or `inner`; the field itself must be present |
| `s_custom("name", "revision", check)` | server-side custom check (pattern/format/...); clients treat it as `any`/`unknown`; the mandatory revision is hashed (the function cannot be), so bump it when the check changes |

Validation collects problems with a path each, capped at 50 by
default (`validate_capped` takes an explicit cap; checking stops at
the cap and a truncation marker is appended, so a hostile value
cannot amplify the error response):

```
$.user.tags[2]: expected text, got int
$.age: -2 is below the minimum 0
$.name: required field is absent
```

Inputs are validated before the handler runs and outputs after it
returns, so a handler that answers with the wrong shape is caught at
the boundary instead of leaking to clients: an output failure is a
generic `internal` error with no schema details, and undeclared
output fields are pruned even for open object schemas. Validation
messages never echo the caller's enum value, the allowed set, or an
undeclared field name. `validate` and `is_valid`
are public for use outside dispatch, and `schema_value` renders a
schema as a `Value` for introspection or another generator.

## Envelope and error codes

Every call answers with one envelope:

```json
{"v":1,"ok":true,"result":{"sum":5}}
{"v":1,"ok":false,"error":{"code":"invalid_input","message":"...","details":["$.a: expected int, got text"]}}
```

When the request carried an `id` — an integer, or text of at most
128 bytes — the envelope echoes it; any other `id` is a
`bad_request` and is never echoed. Codes the dispatcher itself
produces:

| Code | Meaning |
| --- | --- |
| `bad_request` | the request JSON or its shape was not usable |
| `payload_too_large` | the body exceeded `max_body_bytes` |
| `not_found` | no procedure with that name |
| `invalid_input` | the input failed its schema; `details` lists each path (capped) |
| `version_unsupported` | unknown wire version or a mismatched `schema_hash` |
| `idempotency_conflict` | an idempotency key was reused with different params |
| `idempotency_in_progress` | a shared store reports the key already executing on another instance |
| `unauthorized` | the procedure needs a signed-in caller |
| `forbidden` | the caller lacks the required role(s), or an auth hook denied the call |
| `rate_limited` | the caller exceeded the rate limit; `retry_after_ms` says when to retry |
| `internal` | a server-side failure, masked: output failed its checks, an internal error, or misconfiguration |

The dispatcher codes above are reserved: a handler or hook returning
one (a spoofed `unauthorized`, say) is normalized to `handler_error`
or a generic `forbidden`. Internal errors are masked at the wire
step itself (`RpcError.to_value`), so even a hand-built
`envelope_err(err_internal(...))` cannot leak its message, and
public error text has control/bidi characters stripped before it
can reach a client log. For sensitive APIs,
`Registry.set_minimal_error_details(true)` closes the probing
oracle: `invalid_input` carries one generic detail (no field,
bound, or custom-check name) and an unknown procedure answers
exactly like a guarded one, so names, auth tiers, and schema
bounds cannot be mapped by probing. Handlers return expected domain failures
with their own code — `err_handler` builds the conventional
`handler_error`, `rpc_error` / `rpc_error_details` build custom
public ones, and their messages are sent to the client (capped), so
never put secrets in them. Anything internal goes through
`err_internal` / `rpc_error_internal` and reaches the client only as
`internal` / "internal error"; log the real cause server-side.

## Auth

`Ctx` carries the caller: `Ctx.anonymous()`, or
`Ctx.user("ana", ["admin"])`, plus free-form metadata via
`with_meta`, the request time via `with_now_ms`, the remote
address via `with_remote_addr` (used to bucket anonymous rate
limits), and a host-verified per-caller scope via
`with_caller_scope` (a session/device/API-key id that tells
anonymous callers sharing one address — NAT — apart for rate
buckets and idempotency scopes; never copy it from request
params or an unauthenticated header). Build `Ctx` only from credentials the host has verified — a
checked session or token — never from request params, which the
caller controls. An empty or whitespace-only principal is not signed
in, and an empty role never matches.

Procedures require a signed-in caller by default; `.public()` is the
explicit opt-out, `.require_role("admin")` demands one role, and
`.require_any_role` / `.require_all_roles` demand one-of / all-of a
role list. Auth is checked after the rate limiter and hooks, before
input validation and before the handler runs; `forbidden` responses
do not name the required role.

For cross-cutting policy — tenant checks, audit logging, a global
sign-in rule — install registry-wide hooks with `add_auth_hook`
(they compose in registration order; `set_auth_hook` replaces them).
Hooks run before every call, including calls to unknown procedures,
so probing is visible to audit checks; returning an error denies the
call — a hook may deny as `unauthorized`/`forbidden` with a public
message, anything else is normalized to a generic `forbidden`, and
internal hook errors are masked:

```blood
fn hook(name: str, ctx: bloodstack_rpc.Ctx)
    -> Result<(), bloodstack_rpc.RpcError> {
    if name == "admin.stats" && !ctx.has_role("admin") {
        .Err(bloodstack_rpc.err_forbidden("admins only"))
    } else {
        .Ok(())
    }
}

r.add_auth_hook(hook)
```

## Request handling

`Registry.handle(request_json, ctx)` accepts
`{"v":1,"method":"math.add","params":{...},"id":1}`. `v` may be
omitted by pre-versioning callers (read as 1); any other version, an
unknown request field, or a `schema_hash` that does not match
`Registry.schema_hash()` is rejected with `version_unsupported` /
`bad_request` instead of being silently misread. `params` defaults
to `null` when absent. A mutation may carry an `idempotency_key`
(1–128 chars of letters, digits, `_-. :`): the first execution's
envelope is stored per caller + procedure + key for
`idempotency_ttl_ms` (24 h by default, bounded in record count and
total bytes), a replay with the same params (compared canonically,
so object key order does not matter) returns it without re-running
the handler, and the same key with different params is an
`idempotency_conflict` (HTTP 409). Queries reject keys — they are
already safe to retry. The caller must be identifiable (signed-in
principal or `with_remote_addr`): address-less anonymous callers
cannot be told apart, so their keys are rejected rather than
replaying one caller's envelope to another; callers sharing one
address (NAT) share a scope only when the host gives them no
`with_caller_scope` — distinct scopes execute and replay
independently. A concurrent duplicate under a shared store
answers `idempotency_in_progress` (HTTP 409) instead of
executing twice.
A top-level array is a batch: each element is handled in order (each
consumes rate-limit quota) and the answer is an array of per-item
envelopes; a batch is not atomic, and each item reports its own
outcome. An empty batch is a `bad_request`, and a batch over
`max_batch_items` is rejected whole without executing any item. The
total batch answer is hard-capped by `max_batch_response_bytes`:
an answer that would cross it is replaced by `payload_too_large`
(its handler already ran — batch mutations should carry
idempotency keys, whose stored envelope a retry replays) and
remaining items are not executed, so a small batch cannot
amplify into an unbounded response. Only the fixed-size
per-item error envelopes owed to remaining items can sit past
the cap. Requests rejected before dispatch (undecodable
body, malformed shape, bad version, schema-hash mismatch,
empty/oversized batch) are charged one rate-limit unit, so
malformed probing is not free; auth hooks run for well-formed
requests including unknown names, but not for shape rejections.
Lower-level entry points are `Registry.call(name, input_value, ctx)`
(returns an `Envelope`) and `Registry.call_json(name, input_json,
ctx)`. Dispatch takes the registry mutably, because rate-limit state
lives in it.

`Registry.describe(ctx)` returns the wire version, the schema hash,
and every procedure with its description, auth requirement, kind,
cost, version, deprecation flag, and input/output schemas as a
`Value`. That is a complete map of the API, including role
names, so it is gated: only a signed-in caller with the `admin` role
may read it. Do not serve it from a public procedure.

## HTTP transport and CSRF

Wire HTTP through `Registry.handle_http(request, ctx, policy,
now_ms)`, which returns an `HttpResponse` (status, body,
`retry_after_seconds` for the `Retry-After` header). Before any
handler runs it enforces:

- **Size** — bodies over `max_body_bytes` get 413, before decoding.
- **Method** — mutations and batches require POST; only procedures
  explicitly marked `.query()` may use GET (405 otherwise). Unknown
  names count as mutations.
- **Content type** — POST requires `application/json` (parameters
  such as `; charset=utf-8` allowed), which defeats the classic
  cross-site `text/plain` simple-request CSRF (415 otherwise).
- **CSRF** — with a cookie policy (`http_policy_cookie(origins)`), a
  mutation — and a GET query, which a cross-site page can trigger
  with the victim's cookie attached — must prove it is not a
  cross-site form post: if the policy
  carries an expected token (`with_csrf_token`), the `x-csrf-token`
  header must match it; otherwise the `x-bloodstack-rpc` custom
  header (always sent by the generated JS client), an allowlisted
  `Origin`, or `Sec-Fetch-Site: same-origin` must be present. Failure
  is 403 `csrf_failed`, no handler runs, and no rate quota is
  charged. With bearer-token auth
  (`http_policy_bearer()`) there is no ambient cookie, so no CSRF
  proof is needed; the method and content-type rules still apply.

Envelope codes map to HTTP status (401/403/404/405/409/413/415/422/
426/429/500; batches answer 200 with per-item envelopes). The host still
owns building `Ctx` from verified credentials, the session cookie
flags (`SameSite=Lax` or stricter, `HttpOnly; Secure`), CORS
response headers for allowlisted origins, and TLS.

## Resource limits and rate limiting

`Limits.default()` bounds every dispatch, and
`Registry.set_limits` installs a validated custom set:

| Limit | Default | Effect |
| --- | --- | --- |
| `max_body_bytes` | 1 MiB | larger bodies rejected before decoding |
| `max_batch_items` | 50 | larger batches rejected whole |
| `max_details` | 50 | validation problems reported per call |
| `max_id_bytes` | 128 | request `id` text size |
| `max_value_nodes` | 100,000 | input/output size in nodes (text counts bytes) |
| `rate_max_cost` | 600 | procedure cost per caller per window |
| `rate_window_ms` | 60,000 | rate-limit window |
| `idempotency_ttl_ms` | 86,400,000 | how long an idempotency record is kept |
| `max_idempotency_records` | 10,000 | stored idempotency records (oldest evicted) |
| `max_batch_response_bytes` | 4 MiB | hard cap on total batch answer size; the crossing answer is replaced by `payload_too_large`, later items answer it unexecuted |
| `rate_sliding_window` | `false` | weighted sliding-window rate limiting instead of fixed windows |
| `max_idempotency_store_bytes` | 32 MiB | total idempotency store size (oldest evicted; a larger single answer is not stored) |

The rate limiter is on by default. It charges each call's cost
(`.with_cost(n)`, default 1) against both a per-caller bucket and a
per-caller+procedure bucket — batch items and unknown-name probing
included, so rotating names does not evade it — and answers
`rate_limited` with `retry_after_ms` when a bucket is full. Callers
are keyed by principal, else by remote address, else one shared
anonymous bucket, so set `with_remote_addr` for anonymous traffic.
Identities are normalized (principal trimmed, address trimmed and
lowercased) so whitespace/case variants cannot mint fresh buckets.
The bucket table is hard-capped (32,768 buckets): a call needing a
new bucket while it is full of current-window buckets is denied
`rate_limited` until the window turns, and live buckets are never
evicted early. Method, content-type, and CSRF rejections are
deliberately not charged — they can be triggered cross-site with a
victim's cookie, and charging them would let an attacker burn the
victim's quota. The default window is fixed, so a caller can burst
up to twice `rate_max_cost` across a window boundary; set
`rate_sliding_window: true` for the weighted sliding-window
counter (previous window weighted by the fraction still in the
trailing window), which denies that boundary burst at O(1)
memory per bucket — an approximation, exact for evenly spread
calls.

Rate limiting needs a clock: stamp each request with
`ctx.with_now_ms(...)` (`handle_http` does it from its `now_ms`
argument). Dispatch without a clock while rate limiting is enabled
fails closed with `internal`; set `rate_max_cost` to 0 in the limits
to disable rate limiting explicitly, for in-process callers that do
not need it.

## JavaScript client

`gen_js_client(registry)` (or `gen_js_client_at(registry, url)`)
returns `Result<str, RpcError>`: generation fails hard when two
procedures shape to the same method/typedef name instead of emitting
ambiguous code, and descriptions are flattened to one safe comment
line so registry metadata cannot inject code into the stub. The ES
module carries JSDoc types per procedure, `PROTOCOL_VERSION` and
`SCHEMA_HASH` stamps, and a fetch-based client. Procedure names
become camelCase methods (`math.add` → `mathAdd`); failures throw an
`RpcError` carrying `code`, `message`, `details`, the HTTP `status`,
and `retryAfterMs`.

```js
import { createClient } from "./client.mjs";

const client = createClient({ url: "/rpc" });
const { sum } = await client.mathAdd({ a: 2, b: 3 });
```

Options: `url` (default `"/rpc"`), `fetch` (default
`globalThis.fetch`), extra `headers` merged into every request (the
place for an authorization header), `csrfToken` (sent as
`x-csrf-token` for cookie-authenticated servers), `credentials`
(default `"same-origin"`), `timeoutMs` (default 30,000; 0 disables),
`validateInput` (default true), `validateOutput` (default false, so
a newer server enum value does not break an older client unless you
ask), and `allowUnsafeIntegers` (default false). The client always
sends `content-type: application/json` and the `x-bloodstack-rpc`
custom header; neither those nor `x-csrf-token` can be overridden
through `headers` in any casing.

Each call sends `v`, an incrementing `id` (the response id must
match), and validates its input against the embedded schema before
fetching — including safe-integer checks for `s_int` and canonical
text for `s_int64`. Integers beyond the JS safe range in params or
in the raw response text are rejected with a pointer to `s_int64`
instead of being silently rounded. Per call,
`client.mathAdd(params, { timeoutMs, signal, idempotencyKey, id })`
overrides the timeout, links an `AbortSignal`, and attaches an
idempotency key to a mutation. Timeouts throw code `timeout`,
caller aborts `aborted`, and network failures, non-JSON bodies, and
malformed envelopes throw a structured `transport_error` with the
HTTP status — never a raw `SyntaxError`.

## Blood client

`gen_blood_client(registry, "my_client")` returns
`Result<str, RpcError>` — an invalid namespace, stub identifier
collisions, and a struct hint reused for two different schemas all
fail generation instead of emitting broken code. It generates typed
structs for object schemas (nested objects included), conversions
both ways, `protocol_version()` / `schema_hash()` stamps, and a
`Client` over a caller-supplied transport function
`fn(str) -> Result<str, str>` — HTTP, a socket, or an in-process call
to `Registry.handle` all fit. The transport owns any timeout: the
stub is synchronous and cannot interrupt it.

```blood
let client = my_client.Client.new(my_transport)
match client.math_add(my_client.MathAddInput { a: 2, b: 3 }) {
    .Ok(out) => out.sum,
    .Err(e) => 0, // e.code, e.message, e.details
}
```

The package using the generated file needs a dep on `bloodstack_rpc`.
Field names that are not plain identifiers are made safe in the struct
(`display-name` becomes `display_name`, `type` becomes `type_`) while
the wire name stays exact. Absent optional fields are omitted from the
request. Each procedure also gets a `Client.<name>_with(c, input,
idempotency_key)` form. Requests carry `v` and `id`; responses are
checked for protocol version, matching id, shape, enum membership,
int/int64/float ranges, text/list lengths, finite floats, and
strict-object fields.

## Multi-instance deployments

Rate buckets and idempotency records live in the registry, so N
instances behind a load balancer would each grant the full rate
limit and a replay routed elsewhere would re-execute. Install a
shared store with `Registry.set_shared_store(SharedStore { ... })`:
host-supplied plain functions (`consume_rate`, `idem_peek`,
`idem_claim`, `idem_complete`, `idem_release`) that must each be
atomic in the backend (Redis Lua, a database transaction) and
fail closed on backend errors. The claim step is what makes a
concurrent duplicate on another instance answer
`idempotency_in_progress` instead of executing; claims must
expire on a short lease so a crashed instance cannot wedge a
key. Install the store before serving traffic — local state is
not migrated.

## TypeScript declarations

`gen_ts_client(registry)` returns declarations for the JS stub:
`PROTOCOL_VERSION`/`SCHEMA_HASH` literal stamps, `RpcError`,
`RpcClientOptions`/`RpcCallOptions`, a typed input/output alias
per procedure (`s_int64` is `string`, enums are literal unions,
`s_custom`/`s_any` are `unknown`, non-identifier fields are
quoted), and an `RpcClient` interface with the same camelCase
methods. Save it beside the JS stub with the same basename
(`.d.ts`, or `.d.mts` next to an `.mjs` stub). The same
collision and `then`-method checks as the JS stub apply.

## Python client

`gen_python_client(registry)` returns a Python 3.11+,
standard-library-only client: `TypedDict` input/output types
(`s_int64` is `str`, enums are `Literal` unions, optional fields
are `NotRequired`, `s_custom`/`s_any` are `Any`), an `RpcError`
exception, runtime input validation against the embedded
schemas (output validation opt-in; `bool` is not an `int`,
duplicate response keys and non-finite constants are rejected),
protocol/schema-hash stamps, and a `Client` over a
caller-supplied transport `Callable[[str], str]`. The stub's
`http_transport(url, headers=..., csrf_token=..., timeout=...)`
covers HTTP with the CSRF header rules and returns error
envelopes instead of losing them to an HTTP exception.
Procedure names become snake_case methods (Python keywords gain
a trailing `_`), each taking an optional `idempotency_key=`.

## Streaming, subscriptions, and uploads

Beyond one request → one envelope, the same registry carries three
long-lived procedure kinds, sharing the unary name space (a name
registers once, in one kind only), auth defaults, rate limiter,
auth hooks, schemas, minimal-error masking, `describe`, and the
schema hash. Opening any session requires `ctx.with_now_ms(...)`
(the session deadline clock) and fails closed without one. Sessions
are owned by the caller identity that opened them: only that caller
may pull, poll, feed, finish, or cancel, auth is re-checked on
every operation (a revoked role closes the session), and every
session is bounded by `StreamLimits` (`Registry.set_stream_limits`):
chunk bytes (64 KiB), stream chunks (1024) and total bytes (4 MiB),
upload bytes (16 MiB) and chunks (4096), live sessions (256 total,
32 per caller), subscriber queue (128 events / 1 MiB), session
lifetime (5 minutes), and operations per session (100,000). The
host owns the socket and moves frames between its transport and
these calls; `stream_frame_json` / `parse_stream_frame` and
`upload_chunk_frame_json` / `parse_upload_chunk_frame` provide a
strict one-JSON-object-per-frame (NDJSON-friendly) framing —
exact field sets, duplicate keys rejected, bounded sequences,
size checked before decoding.

**Streaming response** is pull-based, which is the backpressure
contract: a producer `fn(Value, Ctx, u64) -> Result<StreamStep, RpcError>`
answers `StreamStep.Chunk(value)`, `.Pending`, or `.End` for chunk
`seq`, and is never called without a credit.

```blood
let _ = r.register_stream(stream_procedure(
    "jobs.watch", s_object([]), s_object([field("n", s_int())]), producer,
).public())
let id = r.open_stream("jobs.watch", v_obj(), ctx)   // 16 credits
r.stream_next(id, ctx)   // Chunk / Pending / Backpressure / End
r.stream_grant(id, ctx, 16)
r.stream_cancel(id, ctx)
```

Each chunk is schema-validated and pruned before delivery; a chunk
that fails its schema, crosses the chunk/total caps, or a producer
error closes the session fail-closed, so an endless producer hits
the caps and a `Pending`-only producer hits the deadline or the
operation cap. `Pending` consumes neither credit nor sequence.

**Subscriptions** invert the flow: an authorizer runs once at
`subscribe` (after auth and input validation), then trusted host
code publishes events with `r.publish(name, event, now_ms)` —
publishing is never a wire operation, but events are still
schema-validated, pruned, and size-capped before entering any
queue. Subscribers drain with `subscription_poll(id, ctx, max)`. A
subscriber whose queue cannot hold an event is terminated as a
slow consumer (counted in the `PublishReport`) instead of buffering
without bound or silently dropping, which the subscriber would
read as truth. Subscribers needing different filters register
different procedure names; publish delivers to every live
subscriber of the name.

**Uploads** are chunked and assembled server-side:
`open_upload(name, meta, declared_bytes, ctx)`, then
`upload_chunk(id, seq, data_b64, ctx)` in sequence, then
`finish_upload(id, ctx)`. Chunks are canonical base64
(`base64_encode` / `base64_decode_strict`: no whitespace or
URL-safe alphabet, padding only at the end, non-canonical trailing
bits rejected), size-checked on the encoded text before decoding.
An identical duplicate chunk is acknowledged without appending
(safe retry); a conflicting duplicate, corrupt or empty framing, or
crossing the declared/total cap closes the session and the
uploader `fn(Value, Ctx, Vec<u8>) -> Result<Value, RpcError>` never
runs. A sequence gap is rejected with the session intact. Finishing
short of the declared size is `upload_incomplete`; a finish cannot
be replayed.

**Handler capture.** Blood stored function values cannot close
over locals, so capture is explicit: `procedure_with_state(name,
input, output, state, handler)` (or `.capture(state, handler)` on a
built procedure) binds a `Value` the dispatcher clones into every
call as the handler's extra argument. The
`stream_procedure_with_state` / `subscription_procedure_with_state`
/ `upload_procedure_with_state` constructors do the same for
producers, authorizers, and uploaders. Captured state is size- and
finiteness-checked at registration, is never sent to clients or
folded into `describe`/the schema hash, and mutations inside a
handler do not persist back — it is configuration/tenant context,
not a shared mutable cell.

Generated JS/TS/Blood/Python stubs cover unary procedures only; a
registry that also carries stream procedures fails generation
instead of emitting a stub that silently omits them (the schema
hash covers stream procedures, so a stale stub handshake fails
closed too).

## JSON codec

`decode` / `encode` work on the `Value` type (`Null`, `Bool`, `Int`,
`Float`, `Text`, `List`, `Object`, keys in insertion order) and are
usable on their own. Decoding follows RFC 8259, including `\uXXXX`
surrogate pairs; a whole number must fit in an i64 (a larger integer
is rejected, never silently rounded into a `Float` — carry it as
`s_int64` text), a float literal overflowing to infinity (`1e999`)
is rejected, duplicate object keys are rejected so a document cannot
be read two ways, and nesting past 128 levels is rejected; errors
carry the byte offset, never the offending content. Encoding is
compact and passes non-ASCII through as UTF-8; plain `encode` writes
a non-finite float as `null`, while `encode_checked` — used for
every envelope — rejects those instead. `encode_pretty` indents
with two spaces for logs.

## Limits

- Server handlers still speak `Value -> Value` (captured state is a
  cloned `Value`, not a typed closure or a shared mutable cell);
  typing lives in the schemas and the generated stubs. Auth hooks
  remain plain functions without captures.
- Streaming, subscription, and upload sessions live in this
  registry process: the host owns the socket/framing transport, and
  sessions do not survive a restart or span instances (the shared
  store covers rate limits and idempotency, not sessions).
  Generated stubs cover unary procedures only and fail closed when
  stream procedures are present.
- `s_custom` checks run only on the server; generated clients treat
  the value as `any`/`unknown`. The check function cannot be
  hashed, so the mandatory revision is the drift signal — forget
  to bump it and the schema hash will not notice a changed check.
  There is no built-in pattern/format library.
- The shared store is an interface, not a backend: atomicity,
  claim leases, and fail-closed behaviour on backend errors are
  the host implementation's contract (see `SharedStore`).
- Compatibility policy: adding an optional input field or a new
  procedure is safe for old stubs; removing/renaming a field,
  tightening a range, or adding an enum value (for clients with
  output validation on) is breaking — bump the procedure
  `.version(n)`, mark the old one `.deprecated()`, and regenerate.
  The schema hash changes on any surface change, so a handshake that
  sends it fails closed on drift of any kind.

## Development

```sh
blood test --release   # 135 tests: codec, schemas, dispatch, auth, CSRF, limits, versioning, idempotency, codegen, streaming, subscriptions, uploads, framing, capture
cd examples && blood run    # demo dispatch plus the generated stubs
blood lint
```

Requires Blood toolchain 0.0.29, pinned in `workspace.blood` and CI.
Blood is pre-alpha; APIs may change with the language.

## License

MIT. See [LICENSE](LICENSE).
