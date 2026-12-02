#!/usr/bin/env bash
# mayhem/test.sh — run the known-answer self-test of the gpt4all backend C API (built by build.sh
# with upstream's normal flags) and report CTRF counts.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SRC:=/mayhem}"
cd "$SRC"

emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

T="$SRC/mayhem/build/test/llmodel_selftest"
[ -x "$T" ] || { echo "missing $T — run mayhem/build.sh first" >&2; emit_ctrf llmodel_selftest 0 1; exit 1; }

EXPECTED=11   # number of checks llmodel_selftest.cpp makes
out="$(cd "$SRC/mayhem/build/test" && "$T" "$SRC/gpt4all-backend/deps/llama.cpp-mainline/models/ggml-vocab-llama-spm.gguf" 2>/dev/null)"
rc=$?
echo "$out" | grep -E '^(PASS|FAIL) '
passed=$(echo "$out" | grep -c '^PASS ' || true)
failed=$(echo "$out" | grep -c '^FAIL ' || true)
# checks that never reported (crash, early exit, neutered binary) count as failures
missing=$(( EXPECTED - passed - failed ))
[ "$missing" -gt 0 ] && failed=$(( failed + missing ))
[ "$rc" -ne 0 ] && [ "$failed" -eq 0 ] && failed=1
emit_ctrf llmodel_selftest "$passed" "$failed"
