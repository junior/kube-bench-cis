#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Offline tests for kube-bench-cis.sh. A fake curl serves fixture files, so nothing is
# downloaded and no cluster is used. The configmap tests need kubectl on the PATH.
#
# Usage: tests/run-tests.sh [bash-to-test [script [noshasum256]]]
#   noshasum256 hides sha256sum, to test the shasum fallback.
#
# ok and bad always succeed, so "test && ok || bad" is safe here (SC2015); the ls calls
# only count or list names the tests created (SC2012).
# shellcheck disable=SC2012,SC2015
set -u

BASH_UNDER_TEST=${1:-bash}
SCRIPT=${2:-$(cd "$(dirname "$0")/.." && pwd)/kube-bench-cis.sh}
MODE=${3:-}
T=$(mktemp -d "${TMPDIR:-/tmp}/kbc-t.XXXXXX")
pass=0 fail=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; }

# Repository copy with a test benchmark.
mkdir -p "$T/repo/benchmarks" "$T/fix/base" "$T/fix/b" "$T/bin" "$T/tmp" "$T/home"
cp "$SCRIPT" "$T/repo/kube-bench-cis.sh"
cat >"$T/fix/base/config.yaml" <<'EOF'
---
master:
  components: []
version_mapping:
  "1.35": "cis-2.0"
target_mapping:
  "cis-2.0":
    - "master"
    - "node"
EOF
printf -- '---\n## overrides\n' >"$T/fix/b/config.yaml"
printf 'node checks\n' >"$T/fix/b/node.yaml"
printf 'policies checks\n' >"$T/fix/b/policies.yaml"

sum() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi |
    awk '{ print $1 }'
}
write_pins() {
  cat >"$T/repo/benchmarks/test-bench.pins" <<EOF
# test
targets ${1:-node policies}

base $(sum "$T/fix/base/config.yaml") https://example.invalid/base/config.yaml
config.yaml $(sum "$T/fix/b/config.yaml") https://example.invalid/b/config.yaml
node.yaml $(sum "$T/fix/b/node.yaml") https://example.invalid/b/node.yaml
policies.yaml $(sum "$T/fix/b/policies.yaml") https://example.invalid/b/policies.yaml
EOF
}
write_pins

# Fake curl: checks the flags, then copies the fixture for the URL, or fails like curl -f.
cat >"$T/bin/curl" <<EOF
#!/bin/bash
out= url= proto=
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift ;;
    --proto) proto=\$2; shift ;;
    https://*) url=\$1 ;;
  esac
  shift
done
[ "\$proto" = "=https" ] || { echo "fake curl: missing --proto =https" >&2; exit 2; }
f="$T/fix/\${url#https://example.invalid/}"
[ -f "\$f" ] || exit 22
cp "\$f" "\$out"
EOF
chmod +x "$T/bin/curl"
HAVE_KUBECTL=
if k=$(command -v kubectl); then ln -s "$k" "$T/bin/kubectl"; HAVE_KUBECTL=1; fi
for t in awk sed tr cp mkdir mktemp rm ls basename dirname cat shasum env bash; do
  p=$(command -v "$t") && ln -sf "$p" "$T/bin/$t"
done
if [ "$MODE" != noshasum256 ] && s=$(command -v sha256sum); then ln -s "$s" "$T/bin/sha256sum"; fi

run() { # run <args...>: run the script; stdout to $T/out, stderr to $T/err, status to $rc
  env -i PATH="$T/bin" HOME="$T/home" KUBECONFIG="$T/home/no-kubeconfig" TMPDIR="$T/tmp/" \
    "$BASH_UNDER_TEST" "$T/repo/kube-bench-cis.sh" "$@" >"$T/out" 2>"$T/err"
  rc=$?
}
leftovers() { ls -A "$T/tmp" | wc -l | tr -d ' '; }

echo "== $BASH_UNDER_TEST, sha256 tool: $([ -e "$T/bin/sha256sum" ] && echo sha256sum || echo shasum)"

run list
[ $rc -eq 0 ] && [ "$(cat "$T/out")" = "$(printf 'test-bench\tnode policies')" ] && ok "list" || bad "list" "rc=$rc out=$(cat "$T/out")"

run
[ $rc -eq 2 ] && grep -q '^Usage:' "$T/err" && ok "no args: usage, exit 2" || bad "no args" "rc=$rc"
run help
[ $rc -eq 0 ] && grep -q '^Usage:' "$T/out" && ok "help: usage, exit 0" || bad "help" "rc=$rc"

run install test-bench "$T/cfg"
expected=$(cat <<'EOF'
---
master:
  components: []
version_mapping:
  "1.35": "cis-2.0"
target_mapping:
  "test-bench":
    - "node"
    - "policies"
  "cis-2.0":
    - "master"
    - "node"
EOF
)
if [ $rc -eq 0 ] && [ "$(cat "$T/cfg/config.yaml")" = "$expected" ] &&
  cmp -s "$T/cfg/test-bench/node.yaml" "$T/fix/b/node.yaml" &&
  cmp -s "$T/cfg/test-bench/policies.yaml" "$T/fix/b/policies.yaml" &&
  cmp -s "$T/cfg/test-bench/config.yaml" "$T/fix/b/config.yaml" &&
  [ "$(ls -A "$T/cfg" | tr '\n' ' ')" = "config.yaml test-bench " ] &&
  grep -q -- '--benchmark test-bench --targets node,policies' "$T/err" &&
  [ ! -s "$T/out" ] && [ "$(leftovers)" = 0 ]; then
  ok "install: config with the entry, three files, hint on stderr, temp dir removed"
else
  bad "install" "rc=$rc err=$(cat "$T/err")"
fi

run install test-bench "$T/cfg"
[ $rc -eq 1 ] && grep -q 'is not empty' "$T/err" && ok "install into a non-empty dir: refused" || bad "non-empty dir" "rc=$rc"

: >"$T/afile"
run install test-bench "$T/afile"
[ $rc -eq 1 ] && grep -q 'is not a directory' "$T/err" && ok "install onto a file: refused" || bad "onto a file" "rc=$rc"

printf 'tampered\n' >>"$T/fix/b/node.yaml"
run install test-bench "$T/cfg2"
[ $rc -eq 1 ] && grep -q 'SHA-256 mismatch for node.yaml' "$T/err" && [ ! -e "$T/cfg2" ] && [ "$(leftovers)" = 0 ] &&
  ok "wrong SHA-256: stops, writes nothing" || bad "sha mismatch" "rc=$rc err=$(cat "$T/err")"
printf 'node checks\n' >"$T/fix/b/node.yaml"

mv "$T/fix/b/policies.yaml" "$T/fix/b/policies.yaml.off"
run install test-bench "$T/cfg3"
[ $rc -eq 1 ] && grep -q 'download failed: https://example.invalid/b/policies.yaml' "$T/err" && [ ! -e "$T/cfg3" ] && [ "$(leftovers)" = 0 ] &&
  ok "failed download: stops, writes nothing" || bad "download failure" "rc=$rc err=$(cat "$T/err")"
mv "$T/fix/b/policies.yaml.off" "$T/fix/b/policies.yaml"

run install no-such-bench "$T/cfg4"
[ $rc -eq 1 ] && grep -q "unknown benchmark 'no-such-bench'" "$T/err" && ok "unknown benchmark: refused" || bad "unknown benchmark" "rc=$rc"
run install ../etc "$T/cfg4"
[ $rc -eq 1 ] && grep -q "not a benchmark name" "$T/err" && ok "benchmark name with a slash: refused" || bad "bad name" "rc=$rc"
run install .hidden "$T/cfg4"
[ $rc -eq 1 ] && grep -q "not a benchmark name" "$T/err" && ok "benchmark name starting with a dot: refused" || bad "dot name" "rc=$rc"

write_pins "node bogus"
run install test-bench "$T/cfg5"
[ $rc -eq 1 ] && grep -q "unknown kube-bench target 'bogus'" "$T/err" && [ ! -e "$T/cfg5" ] && ok "unknown target in pins: refused" || bad "unknown target" "rc=$rc"
write_pins

cp "$T/fix/base/config.yaml" "$T/base.keep"
printf -- '---\nmaster: {}\n' >"$T/fix/base/config.yaml"
write_pins
run install test-bench "$T/cfg6"
[ $rc -eq 1 ] && grep -q "could not add test-bench" "$T/err" && [ ! -e "$T/cfg6" ] && ok "base without target_mapping: refused" || bad "no target_mapping" "rc=$rc err=$(cat "$T/err")"
printf -- '---\ntarget_mapping:\n  "test-bench":\n    - "node"\n' >"$T/fix/base/config.yaml"
write_pins
run install test-bench "$T/cfg7"
[ $rc -eq 1 ] && grep -q "already maps test-bench" "$T/err" && [ ! -e "$T/cfg7" ] && ok "base already mapping the name: refused" || bad "already mapped" "rc=$rc err=$(cat "$T/err")"
cp "$T/base.keep" "$T/fix/base/config.yaml"
write_pins

if [ -n "$HAVE_KUBECTL" ]; then
  run configmap test-bench
  if [ $rc -eq 0 ] && grep -q '^kind: ConfigMap$' "$T/out" && grep -q '^  name: kube-bench-test-bench$' "$T/out" &&
    grep -q '^  namespace: kube-bench-cis$' "$T/out" &&
    [ "$(grep -cE '^  (config\.yaml|test-bench\.(config|node|policies)\.yaml): ' "$T/out")" = 4 ] &&
    grep -q '^        - "policies"$' "$T/out" && [ "$(leftovers)" = 0 ]; then
    ok "configmap: four keys, name and namespace, temp dir removed"
  else
    bad "configmap" "rc=$rc err=$(cat "$T/err") out=$(head -5 "$T/out")"
  fi
  rm "$T/bin/kubectl"
else
  printf 'skip configmap: kubectl is not on the PATH\n'
fi

run configmap test-bench
[ $rc -eq 1 ] && grep -q 'configmap needs kubectl' "$T/err" && ok "configmap without kubectl: refused" || bad "no kubectl" "rc=$rc"

echo "== $pass passed, $fail failed"
rm -rf "$T"
[ "$fail" -eq 0 ]
