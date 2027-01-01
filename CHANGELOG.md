# Changelog

## Unreleased

- Streaming responses, subscriptions, and chunked uploads
  (`stream.blood`): pull-based producer with credit backpressure,
  host-published subscription queues with slow-consumer
  termination, and sequenced canonical-base64 upload assembly, all
  bounded by `StreamLimits` (chunk/total bytes, counts, sessions,
  queue, deadline, operations), owned per caller with auth
  re-checked per operation, and fail-closed on cap, framing, or
  sequence violations. Strict NDJSON frame codec for stream and
  upload-chunk frames. Handler capture via `procedure_with_state` /
  `Procedure.capture` and the `_with_state` stream constructors.
  `describe` and the schema hash cover stream procedures; stub
  generation fails closed instead of omitting them. Integrated
  `main` v0.2.1 (Blood 0.0.29) into the hardening branch.

- Audit 2026-12-31 (RPC-01..06 + Rumi P2): `s_int` now enforces the
  JS safe-integer range in validation, registration (`schema_problem`
  rejects wider declared bounds), and the generated Blood stub;
  `Value.as_float` refuses Int beyond ±9007199254740991 instead of
  rounding. Idempotency fingerprints are type-tagged, so Float 1.0
  and Int 1 (and -0.0 vs 0.0) no longer replay for each other —
  stored fingerprints from before this change will conflict once
  (fail-closed) rather than replay. `idem_order` compacts stale
  entries under expiry/replacement churn below the store caps, so
  it stays bounded with the live store. Duplicate case-variant
  headers (`X-CSRF-Token` + `x-csrf-token`) fail closed, header
  count is capped at 128, long procedure names fingerprint into
  their rate bucket, and no `to_str() ?? ""` fallback remains.
  CI actions are SHA-pinned on ubuntu-24.04.

## [0.2.1] - 2027-01-01

### Changed

- Workspace toolchain pin moved from Blood 0.0.28 to Blood 0.0.29; package patch version bumped for the 0.0.29 retest. SHA256SUMS regenerated (workflow file excluded; it is landed separately).

## [0.2.0] - 2027-01-01

- Audit fixes: UTF-8-boundary-safe slicing in codegen name shaping
  (`name_parts`/`snake_case`/`js_literal`), transport `ascii_lower`,
  and the rate-limiter bucket key (a >128-byte multi-byte procedure
  name no longer panics mid-codepoint). Generated JS strict-object
  validation uses a null-prototype declared set, so undeclared
  `constructor`/`toString`/`__proto__` fields no longer bypass it
  via `Object.prototype`, and the schema lookup is own-property
  only. `rpcUnsafeInText` is a linear scan (no per-token
  `slice(i).match`, no `BigInt` over unbounded digit runs), closing
  an O(N^2) DoS on large responses. Cookie-authenticated GET now
  requires a CSRF proof before decoding, so a cross-site GET riding
  the victim's cookie can neither execute a query nor burn the
  victim's rate quota; bearer GET is unchanged.

- Toolchain: Blood 0.0.28, pinned in `workspace.blood` and CI;
  package version remains 0.2.0 in `package.blood` (no release
  tag yet).
- Differential-review hardening r3: `Limits.rate_sliding_window`
  (weighted sliding-window counter) denies the fixed-window
  boundary burst; `Ctx.with_caller_scope` separates anonymous
  callers sharing one address (NAT) for rate buckets and
  idempotency scopes; the batch response cap is hard (the
  crossing answer is replaced by `payload_too_large`, not
  delivered past the budget); `Registry.set_shared_store` plugs
  an atomic multi-instance store for rate buckets and
  idempotency claim/replay (`idempotency_in_progress`, HTTP 409,
  for a concurrent duplicate); `gen_ts_client` emits TypeScript
  declarations for the JS stub and `gen_python_client` a typed
  Python 3.11+ client; internal errors are masked in
  `RpcError.to_value` itself, public error text has control/bidi
  characters stripped, and `Registry.set_minimal_error_details`
  closes the schema/existence oracle in error answers.
  Breaking: `s_custom(name, revision, check)` -- the revision is
  mandatory and hashed, since the check function cannot be, so
  bumping it is how a changed check moves the schema hash;
  `Schema.Custom` gains the `revision` field; adding
  `Limits.rate_sliding_window` breaks exhaustive `Limits { ... }`
  literals (build from `Limits.default()`); a batch item whose
  answer crosses `max_batch_response_bytes` now answers
  `payload_too_large` instead of delivering the oversized
  answer (its handler already ran -- use idempotency keys in
  batches); schema hashes change where `s_custom` is used.

- Differential-review hardening (breaking): pre-dispatch rejections
  (undecodable body, malformed shape, bad version, schema-hash
  mismatch, empty/oversized batch) are rate-limit charged instead
  of free; batch answers are capped by the new
  `Limits.max_batch_response_bytes` (4 MiB, later items answer
  `payload_too_large` unexecuted); idempotency keys require an
  identified caller (principal or remote address), params compare
  canonically (key order irrelevant), the store is byte-bounded by
  the new `Limits.max_idempotency_store_bytes` (32 MiB), and a
  record stored without a clock expires once a clock appears;
  `schema_hash` uses a ~120-bit fingerprint, ignores registration
  and role-list order, and is cached on the dispatch path (hash
  values change: regenerate stubs); JS typedefs escape enum/field
  metadata so `*/`, `</script>`, and U+2028/U+2029 cannot break out
  of generated comments; rate identities are normalized
  (trim/lowercase) and the bucket table is hard-capped. Adding the
  two `Limits` fields breaks exhaustive `Limits { ... }` literals;
  build limits from `Limits.default()` and mutate fields.

- Error-leak closure (breaking): handler output that fails its
  schema/size/non-finite checks is a generic masked `internal`, never
  `invalid_output` with schema details; `err_internal` /
  `rpc_error_internal` are masked, dispatcher codes are reserved
  (handler/hook spoofing is normalized), public messages/details are
  capped, and `not_found`/enum/strict-field errors no longer echo
  caller-controlled names or the allowed set.
- Strict objects by default (breaking): `s_object` rejects undeclared
  fields; `s_object_open` is the explicit opt-out, and undeclared
  output fields are pruned even then. Text/list schemas carry default
  length caps.
- Wire versioning: requests carry `v` (omitted reads as 1), unknown
  request fields are rejected, envelopes carry `v`, procedures have
  `.version(n)` / `.deprecated()`, and `Registry.schema_hash()` plus
  stub stamps detect drift (`schema_hash` handshake fails closed
  with `version_unsupported`, HTTP 426).
- Codegen hardening (breaking): `gen_js_client` / `gen_blood_client`
  return `Result` and fail on identifier collisions, struct-hint
  reuse with a different schema, and invalid namespaces;
  descriptions cannot escape their comment and non-identifier fields
  are quoted in JS typedefs.
- Float/i64 exactness: NaN/±Inf are rejected in schemas (including
  `s_any`), inputs, and outputs; envelopes encode via the checked
  path; JSON integers beyond i64 and `1e999` are rejected instead of
  rounding; `s_int64` carries the full i64 range as canonical text.
- Schema registration validation: inverted/non-finite ranges, empty
  or duplicated enums, duplicated/colliding field names,
  required-but-optional fields, and nested optional/nullable wrappers
  fail at startup. `s_custom` adds server-side custom checks.
- Client timeout/idempotency: server-side idempotency keys for
  mutations (stored envelope replay, `idempotency_conflict` on param
  mismatch, TTL + capacity bounds); the JS client gains timeout/abort,
  request ids, structured transport errors, runtime input validation,
  and unsafe-integer detection; the Blood client gains `_with`
  idempotency forms and range/length/strict response checks.
- JSON duplicate object keys are rejected.
- Secure defaults (breaking): procedures require a signed-in caller and
  count as mutations until `.public()` / `.query()` say otherwise;
  `Registry.add` keeps those defaults and `Registry.add_public` is the
  explicit public form. `Registry.describe(ctx)` is admin-only.
  Dispatch (`call`, `call_json`, `handle`, `handle_http`) takes the
  registry mutably for rate-limit state.
- HTTP transport contract (`handle_http`): POST-only mutations,
  GET only for `.query()` procedures, `application/json` required,
  CSRF proof for cookie-authenticated mutations (token, custom
  header, allowlisted Origin, or `Sec-Fetch-Site: same-origin`), and
  envelope-code to HTTP-status mapping with `Retry-After`.
- Resource limits on by default (`Limits`): 1 MiB body, 50-item
  batches rejected whole, 50 validation details, 128-byte request
  ids, 100k input/output nodes, and a 600-cost-per-minute rate limit
  per caller and per caller+procedure (batch items and unknown-name
  probing included) answering `rate_limited` with `retry_after_ms`.
  Rate limiting needs `ctx.with_now_ms(...)` and fails closed without
  a clock; `rate_max_cost: 0` disables it explicitly.
- Auth hardening: empty principal/role never authenticate,
  `.require_any_role` / `.require_all_roles`, auth and cost validated
  at registration, hooks compose via `add_auth_hook` and also run for
  unknown procedures, `forbidden` no longer names the required role.
- JS client: `csrfToken` and `credentials` options, always sends the
  `x-bloodstack-rpc` header, and custom headers can no longer
  override `content-type` or the CSRF headers.

- Library shape for registry listing (bloodbank): removed `entry` from the
  library manifest, declared `caps: []` (smallest true set; see manifest),
  moved the example program to the `examples/` workspace member, and pinned
  the toolchain in `workspace.blood`.

## 0.1.0

- Typed procedure registry with name and duplicate checks.
- Schema validation for inputs and outputs: primitives with ranges and
  length limits, enums, lists, objects (open or strict), optional and
  nullable fields; every problem is reported with its path.
- JSON codec for the `Value` type: full RFC 8259 decoding with
  surrogate pairs and a nesting limit, compact and pretty encoding.
- Error envelope with stable dispatcher codes, request `id` echo, and
  batch requests.
- Auth requirements per procedure (public, signed-in, role) plus one
  registry-wide auth hook.
- Client stub generation: a JavaScript ES module with JSDoc types and
  a fetch client, and a typed Blood client over a caller-supplied
  transport.
- Registry introspection via `Registry.describe()`.
