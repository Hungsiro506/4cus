#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENT="$ROOT/agent"
BUILD="$ROOT/build"
MIN_TS_TESTS="${MIN_TS_TESTS:-160}"
MIN_SWIFT_TESTS="${MIN_SWIFT_TESTS:-308}"
MIN_SWIFT_COVERAGE="${MIN_SWIFT_COVERAGE:-0}"

if [ -s "$HOME/.nvm/nvm.sh" ] && ! command -v node >/dev/null 2>&1; then
  . "$HOME/.nvm/nvm.sh" >/dev/null 2>&1 || true
fi

usage() {
  cat <<USAGE
Usage: scripts/ci.sh <stage>

Stages:
  agent   Install, typecheck source and tests, run vitest, build the helper
  swift   Generate the project and run the Swift tests (needs the built helper)
  all     agent, then swift
  quick   agent without install, then swift
  live    Opt-in tests against the real model vendors (GEMINI_API_KEY, ANTHROPIC_API_KEY, OPENAI_API_KEY)

Environment:
  MIN_TS_TESTS, MIN_SWIFT_TESTS   Fail when fewer tests ran than this (default $MIN_TS_TESTS and $MIN_SWIFT_TESTS)
  MIN_SWIFT_COVERAGE              Fail when line coverage of the app target is below this percent (default off)
  ALLOW_SKIPS=1                   Do not fail when a Swift test is skipped
  REQUIRE_LIVE=1                  Fail the live stage when no vendor key is set
  SKIP_INSTALL=1                  Do not run npm ci
USAGE
}

log() { printf '\n== %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

stage_agent() {
  cd "$AGENT"
  if [ "${SKIP_INSTALL:-0}" != "1" ] && { [ "${CI:-}" = "true" ] || [ ! -d node_modules ]; }; then
    log "agent: npm ci"
    npm ci --no-audit --no-fund
  fi
  log "agent: typecheck source"
  npx tsc -p tsconfig.json --noEmit
  log "agent: typecheck tests"
  npx tsc -p tsconfig.test.json
  log "agent: vitest"
  mkdir -p .vitest
  rm -f .vitest/ci.json
  npx vitest run --reporter=default --reporter=json --outputFile.json=.vitest/ci.json
  node -e '
    const r = require("./.vitest/ci.json");
    const min = Number(process.argv[1]);
    console.log("vitest: " + r.numPassedTests + " passed, " + r.numFailedTests + " failed, " + r.numPendingTests + " skipped, " + r.numTodoTests + " todo");
    if (r.numFailedTests > 0) process.exit(1);
    if (r.numPendingTests > 0 || r.numTodoTests > 0) { console.error("skipped or todo tests are not allowed"); process.exit(1); }
    if (r.numPassedTests < min) { console.error("expected at least " + min + " tests"); process.exit(1); }
  ' "$MIN_TS_TESTS"
  log "agent: build"
  npm run build --silent
  [ -f dist/server.js ] || fail "agent/dist/server.js was not produced"
}

stage_swift() {
  cd "$ROOT"
  [ -f "$AGENT/dist/server.js" ] || fail "the helper is not built; run scripts/ci.sh agent first"
  local generator="${XCODEGEN:-}"
  if [ -z "$generator" ]; then
    if command -v xcodegen >/dev/null 2>&1; then generator="xcodegen"; else generator="/tmp/xcg/xcodegen/bin/xcodegen"; fi
  fi
  log "swift: xcodegen"
  "$generator" generate -q
  mkdir -p "$BUILD"
  rm -rf "$BUILD/results.xcresult"
  log "swift: xcodebuild test"
  set +e
  xcodebuild -project Fourcus.xcodeproj -scheme Fourcus -destination 'platform=macOS' \
    -derivedDataPath "$BUILD" -resultBundlePath "$BUILD/results.xcresult" -enableCodeCoverage YES test \
    >"$BUILD/xcodebuild.log" 2>&1
  local status=$?
  set -e
  grep -E "^/.*(error|warning):|Test Case.*(failed|skipped)|\*\* TEST" "$BUILD/xcodebuild.log" | tail -40 || true
  [ "$status" -eq 0 ] || fail "xcodebuild test exited with status $status (see build/xcodebuild.log)"

  local executed skipped
  executed="$(grep -E "Executed [0-9]+ tests" "$BUILD/xcodebuild.log" | tail -1 | sed -E 's/.*Executed ([0-9]+) tests.*/\1/')"
  skipped="$(grep -cE "Test Case .* skipped" "$BUILD/xcodebuild.log" || true)"
  echo "swift: executed ${executed:-0} tests, skipped ${skipped}"
  [ "${executed:-0}" -ge "$MIN_SWIFT_TESTS" ] || fail "expected at least $MIN_SWIFT_TESTS Swift tests, ran ${executed:-0}"
  if [ "$skipped" -gt 0 ] && [ "${ALLOW_SKIPS:-0}" != "1" ]; then
    grep -E "Test Case .* skipped" "$BUILD/xcodebuild.log" | head -10
    fail "$skipped Swift tests were skipped; the helper integration tests must run"
  fi

  local percent
  percent="$(xcrun xccov view --report --json "$BUILD/results.xcresult" 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("n/a"); raise SystemExit
for target in data.get("targets", []):
    if target.get("name", "").startswith("Fourcus.app"):
        print(round(target["lineCoverage"] * 100, 1)); break
else:
    print("n/a")
')"
  echo "swift: app line coverage ${percent}%"
  if [ "$percent" != "n/a" ] && awk "BEGIN { exit !($percent < $MIN_SWIFT_COVERAGE) }"; then
    fail "coverage ${percent}% is below ${MIN_SWIFT_COVERAGE}%"
  fi
}

stage_live() {
  cd "$AGENT"
  if [ -z "${GEMINI_API_KEY:-}${ANTHROPIC_API_KEY:-}${OPENAI_API_KEY:-}" ]; then
    if [ "${REQUIRE_LIVE:-0}" = "1" ]; then fail "no vendor key is set"; fi
    echo "live: no vendor key is set, nothing to run"
    return 0
  fi
  [ -d node_modules ] || npm ci --no-audit --no-fund
  log "live: model vendors"
  npm run test:live --silent
}

case "${1:-}" in
  agent) stage_agent ;;
  swift) stage_swift ;;
  all) stage_agent; stage_swift ;;
  quick) SKIP_INSTALL=1 stage_agent; stage_swift ;;
  live) stage_live ;;
  *) usage; exit 2 ;;
esac
log "done: ${1}"
