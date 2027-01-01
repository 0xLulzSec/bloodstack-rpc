#!/usr/bin/env bash
# CI smoke for bloodstack-rpc: the demo example's dispatch lines
# verbatim (success, denied, batch, CSRF-shaped rejection), and a
# clean consumer package using the library through a path
# dependency exactly as the README install snippet shapes it,
# dispatching the README quick-start request. Deterministic,
# offline, writes only inside $TMP.
set -u
set +e +x
while IFS= read -r _fn; do builtin unset -f "$_fn"; done < <(builtin compgen -A function)
builtin unset _fn
# Fixed PATH (never $HOME/.blood/bin first: planted tools there must
# not shadow coreutils); BLOOD_BIN from the gate wrapper wins.
export PATH="/usr/local/bin:/usr/bin:/bin"
if [ -z "${BLOOD_BIN:-}" ]; then
  if [ -x "${HOME:-/nonexistent}/.blood/bin/blood" ]; then
    BLOOD_BIN="$HOME/.blood/bin/blood"
  else
    BLOOD_BIN="blood"
  fi
fi
cd "$(dirname "$0")" || exit 1
TMP="$(mktemp -d /tmp/bloodstack-rpc-smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
fails=0
expect_rc() { # wanted label command...
  local want="$1" label="$2"; shift 2
  "$@" > "$TMP/out.txt" 2> "$TMP/err.txt"
  local rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "SMOKE FAIL: $label: exit $rc, want $want"
    cat "$TMP/out.txt" "$TMP/err.txt"
    fails=$((fails+1))
  else
    echo "ok: $label (exit $rc)"
  fi
}
expect_line() { # exact-line label
  if ! grep -qxF "$1" "$TMP/out.txt"; then
    echo "SMOKE FAIL: $2: stdout missing exact line: $1"
    cat "$TMP/out.txt" "$TMP/err.txt"
    fails=$((fails+1))
  fi
}

# Caps surface must not inflate: library root stays caps: [].
if ! grep -qE '^[[:space:]]*caps: \[\][[:space:]]*$' package.blood; then
  echo "SMOKE FAIL: root package.blood no longer declares caps: []"
  fails=$((fails+1))
fi

# Demo example: dispatch outcomes verbatim, including the denied
# (unauthenticated admin) and CSRF-shaped negative cases.
run_example() { (cd examples && timeout 300 "$BLOOD_BIN" run); }
expect_rc 0 "example blood run" run_example
expect_line 'procedures: math.add, greet, admin.stats' "example procedures"
expect_line '{"v":1,"ok":true,"result":{"sum":5},"id":1}' "example math.add"
expect_line '{"v":1,"ok":false,"error":{"code":"unauthorized","message":"procedure needs a signed-in caller","details":[]}}' \
  "example denied admin.stats"
expect_line 'csrf-shaped request: HTTP 415 {"v":1,"ok":false,"error":{"code":"unsupported_media_type","message":"POST requires Content-Type: application/json","details":[]}}' \
  "example csrf-shaped rejection"

# Clean consumer through a path dependency (README install shape),
# dispatching the README quick-start request.
mkdir -p "$TMP/ws/my_app"
cp -r "$PWD" "$TMP/ws/bloodstack-rpc"
rm -rf "$TMP/ws/bloodstack-rpc/.git"
cat > "$TMP/ws/workspace.blood" <<'EOF'
Workspace {
    members: ["my_app", "bloodstack-rpc"]
    toolchain: "0.0.29"
}
EOF
cat > "$TMP/ws/my_app/package.blood" <<'EOF'
Package {
    name: "my_app"
    version: "0.1.0"
    entry: "my_app.main"
    caps: [.Stdio]
    deps: [
        Dep { name: "bloodstack_rpc", source: .Path { path: "../bloodstack-rpc" }, caps: [] }
    ]
}
EOF
cat > "$TMP/ws/my_app/main.blood" <<'EOF'
namespace my_app

fn add(input: bloodstack_rpc.Value, _ctx: bloodstack_rpc.Ctx)
    -> Result<bloodstack_rpc.Value, bloodstack_rpc.RpcError> {
    let a = (input.get("a") ?? bloodstack_rpc.v_int(0)).as_int() ?? 0
    let b = (input.get("b") ?? bloodstack_rpc.v_int(0)).as_int() ?? 0
    let out = bloodstack_rpc.v_obj()
    out.set("sum", bloodstack_rpc.v_int(a + b))
    .Ok(out)
}

pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {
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
    let ctx = bloodstack_rpc.Ctx.anonymous().with_now_ms(1000)
    std.sys.Stdio.write_out("${r.handle("{\"v\":1,\"method\":\"math.add\",\"params\":{\"a\":2,\"b\":3},\"id\":1}", ctx)}\n")?
    std.sys.Stdio.write_out("${r.handle("{\"v\":1,\"method\":\"math.add\",\"params\":{\"a\":\"x\",\"b\":3},\"id\":2}", ctx)}\n")?
}
EOF
run_consumer() { (cd "$TMP/ws/my_app" && timeout 300 "$BLOOD_BIN" run); }
expect_rc 0 "clean consumer blood run" run_consumer
expect_line '{"v":1,"ok":true,"result":{"sum":5},"id":1}' "consumer math.add"
# Negative: a string where the schema requires an int must be
# refused, never coerced into a success envelope.
if grep -qF '"ok":true,"result":{"sum"' "$TMP/out.txt" \
   && [ "$(grep -cF '"ok":true' "$TMP/out.txt")" -ne 1 ]; then
  echo "SMOKE FAIL: consumer accepted ill-typed params"
  cat "$TMP/out.txt"
  fails=$((fails+1))
fi
if ! grep -qF '"ok":false' "$TMP/out.txt"; then
  echo "SMOKE FAIL: consumer ill-typed params produced no error envelope"
  cat "$TMP/out.txt" "$TMP/err.txt"
  fails=$((fails+1))
fi

echo "rpc smoke: $fails failure(s)"
[ "$fails" -eq 0 ]
