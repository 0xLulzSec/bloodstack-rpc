# bloodstack-rpc

Typed server functions (RPC) in pure Blood. Define a procedure once — a
name, an input schema, an output schema, an auth requirement, and a
handler — and get runtime validation on the server plus generated,
typed client stubs for JavaScript and Blood from the same registry, so
the two sides cannot drift apart.

No dependencies, no FFI: the JSON codec, the validator, and both code
generators are plain Blood in this package.

## Install

Vendor the package next to yours (or add it from its Git repository)
and declare it in `package.blood`:

```blood
Package {
    name: "my_app"
    deps: [
        Dep { name: "bloodstack_rpc", source: .Path { path: "../bloodstack-rpc" }, caps: [.Stdio] }
    ]
}
```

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
    ).describe("Add two integers."))
    r
}
```

Dispatch a request document and get an envelope document back — wire
`handle` to whatever transport you already have (an HTTP route body, a
socket line, a queue message):

```blood
let r = build_registry()
let ctx = bloodstack_rpc.Ctx.anonymous()
r.handle("{\"method\":\"math.add\",\"params\":{\"a\":2,\"b\":3},\"id\":1}", ctx)
// {"ok":true,"result":{"sum":5},"id":1}
```

`blood run` in this package runs a demo with three procedures, a batch
request, a denied call, and both generated stubs printed.

## Procedures and handlers

A handler is a plain function
`fn(Value, Ctx) -> Result<Value, RpcError>`. Blood stored function
values cannot capture, so shared state belongs in application globals
or is rebuilt per call; per-request data travels in `Ctx`.

Registration is explicit and checked: names use letters, digits, `_`,
`-`, and `.` (no leading or trailing dot, at most 128 bytes), and
registering the same name twice is an error, never a silent replace.
`Registry.add` is the one-call form for a public procedure;
`procedure(...).describe(...).require_auth()` /
`.require_role("admin")` build the fuller form.

## Schemas

| Constructor | Accepts |
| --- | --- |
| `s_any()` | any value |
| `s_bool()` | `true` / `false` |
| `s_int()`, `s_int_range(min, max)`, `s_int_min`, `s_int_max` | integers only |
| `s_float()`, `s_float_range(min, max)` | floats; integers promote |
| `s_text()`, `s_text_len(min, max)` | text; lengths count characters |
| `s_enum(["demo", "live"])` | one of the listed text values |
| `s_list(items)`, `s_list_len(items, min, max)` | lists of `items` |
| `s_object([field(...), opt_field(...)])` | objects; extra fields pass through |
| `s_object_strict([...])` | objects; undeclared fields are rejected |
| `s_optional(inner)` | absent field, `null`, or `inner` |
| `s_nullable(inner)` | `null` or `inner`; the field itself must be present |

Validation collects every problem instead of stopping at the first,
each with a path:

```
$.user.tags[2]: expected text, got int
$.age: -2 is below the minimum 0
$.name: required field is absent
```

Inputs are validated before the handler runs and outputs after it
returns, so a handler that answers with the wrong shape is caught at
the boundary instead of leaking to clients. `validate` and `is_valid`
are public for use outside dispatch, and `schema_value` renders a
schema as a `Value` for introspection or another generator.

## Envelope and error codes

Every call answers with one envelope:

```json
{"ok":true,"result":{"sum":5}}
{"ok":false,"error":{"code":"invalid_input","message":"...","details":["$.a: expected int, got text"]}}
```

When the request carried an `id`, the envelope echoes it. Codes the
dispatcher itself produces:

| Code | Meaning |
| --- | --- |
| `bad_request` | the request JSON or its shape was not usable |
| `not_found` | no procedure with that name |
| `invalid_input` | the input failed its schema; `details` lists each path |
| `invalid_output` | the handler result failed its schema |
| `unauthorized` | the procedure needs a signed-in caller |
| `forbidden` | the caller lacks the required role, or the auth hook denied the call |

Handlers return `RpcError` with any code they like; `err_handler`
builds the conventional `handler_error`, and `rpc_error` /
`rpc_error_details` build custom ones.

## Auth

`Ctx` carries the caller: `Ctx.anonymous()`, or
`Ctx.user("ana", ["admin"])`, plus free-form metadata via
`with_meta`. Procedures are public by default;
`.require_auth()` demands a signed-in caller and
`.require_role("admin")` demands a role.

For cross-cutting policy — rate limits, tenant checks, audit logging, a
global sign-in rule — install one registry-wide hook. It runs before
every call with the procedure name and the context; returning an error
denies the call with that error:

```blood
fn hook(name: str, ctx: bloodstack_rpc.Ctx)
    -> Result<(), bloodstack_rpc.RpcError> {
    if name == "admin.stats" && !ctx.has_role("admin") {
        .Err(bloodstack_rpc.err_forbidden("admins only"))
    } else {
        .Ok(())
    }
}

r.set_auth_hook(hook)
```

## Request handling

`Registry.handle(request_json, ctx)` accepts
`{"method":"math.add","params":{...},"id":1}`. `params` defaults to
`null` when absent. A top-level array is a batch: each element is
handled in order and the answer is an array of envelopes; an empty
batch is a `bad_request`. Lower-level entry points are
`Registry.call(name, input_value, ctx)` (returns an `Envelope`) and
`Registry.call_json(name, input_json, ctx)`.

`Registry.describe()` returns every procedure with its description,
auth requirement, and input/output schemas as a `Value` — serve it
from an introspection procedure if clients should discover the API at
runtime.

## JavaScript client

`gen_js_client(registry)` (or `gen_js_client_at(registry, url)`)
generates an ES module with JSDoc types per procedure and a
fetch-based client. Procedure names become camelCase methods
(`math.add` → `mathAdd`); failures throw an `RpcError` carrying
`code`, `message`, and `details`.

```js
import { createClient } from "./client.mjs";

const client = createClient({ url: "/rpc" });
const { sum } = await client.mathAdd({ a: 2, b: 3 });
```

Options: `url` (default `"/rpc"`), `fetch` (default
`globalThis.fetch`), and extra `headers` merged into every request —
the place for an authorization header.

## Blood client

`gen_blood_client(registry, "my_client")` generates typed structs for
object schemas (nested objects included), conversions both ways, and a
`Client` over a caller-supplied transport function
`fn(str) -> Result<str, str>` — HTTP, a socket, or an in-process call
to `Registry.handle` all fit:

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
request; the stub checks the shape of responses and enum membership,
and range/length constraints stay enforced by the server.

## JSON codec

`decode` / `encode` work on the `Value` type (`Null`, `Bool`, `Int`,
`Float`, `Text`, `List`, `Object`, keys in insertion order) and are
usable on their own. Decoding follows RFC 8259, including `\uXXXX`
surrogate pairs; a whole number decodes as `Int` when it fits in an
i64 and as `Float` otherwise; duplicate keys keep the last value;
nesting past 128 levels is rejected; errors carry the byte offset.
Encoding is compact, passes non-ASCII through as UTF-8, and writes a
non-finite float as `null` — `encode_checked` rejects those instead.
`encode_pretty` indents with two spaces for logs.

## Limits

- Handlers and the auth hook are plain functions without captures.
- No streaming, subscriptions, or file uploads: one request document,
  one envelope document (batches included).
- The JavaScript stub carries types as JSDoc only; it does not
  validate at runtime.
- Generated Blood struct and method names derive from procedure and
  field names; two names that shape to the same identifier (for
  example `a.b` and `a_b`) collide in the stub — rename one.
- Schemas have no pattern, format, or custom-validator hooks yet;
  check those inside the handler and return `err_handler`.

## Development

```sh
blood test   # 39 tests: codec, schemas, dispatch, auth, codegen
cd examples && blood run    # demo dispatch plus both generated stubs
blood lint
```

## License

MIT. See [LICENSE](LICENSE).
