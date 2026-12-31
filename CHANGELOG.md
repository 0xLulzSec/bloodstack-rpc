# Changelog

## Unreleased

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
