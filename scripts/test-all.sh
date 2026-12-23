#!/usr/bin/env bash
# The pre-merge gate: every app target's tests, on the destinations each suite assumes.
# There is no CI; run this before merging anything that touches the shared surface
# (MovieTime/Core, MovieTime/App and the MovieTime/UI files project.yml lists).
#
#   scripts/test-all.sh            # everything (~15-25 min)
#   scripts/test-all.sh --quick    # unit tests + builds, no UI tests
#   scripts/test-all.sh --only FinletTests,FinletTVTests
#
# Steps are skipped (not failed) when their scheme/target no longer exists in project.yml,
# so the script survives target retirements. Logs: build/test-all/<step>.log
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

QUICK=0
ONLY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --quick) QUICK=1 ;;
    --only) ONLY="$2"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

# OS is pinned because two runtimes are installed side by side: the iOS 16
# app (MovieTime) is tested on the 26.5 simulators, the fork (deployment
# target 27.0) can only run on the 27.0 ones, and a bare device
# name matches both.
IPAD='platform=iOS Simulator,name=iPad Pro 11-inch (M5),OS=26.5'
IPHONE='platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0'
TV='platform=tvOS Simulator,name=Apple TV 4K (3rd generation),OS=27.0'
MOCK_PORT=8097
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"
LOGDIR="$ROOT/build/test-all"
mkdir -p "$LOGDIR"

has_target() { grep -qE "^  $1:\$" project.yml; }
wanted() { [[ -z "$ONLY" ]] || [[ ",$ONLY," == *",$1,"* ]]; }

MOCK_PID=""
start_mock() {
  [[ -n "$MOCK_PID" ]] && return
  python3 scripts/mock_jellyfin.py --port "$MOCK_PORT" --host 127.0.0.1 >"$LOGDIR/mock.log" 2>&1 &
  MOCK_PID=$!
  for _ in $(seq 1 50); do
    curl -sf "$MOCK_URL/System/Info/Public" >/dev/null 2>&1 && return
    sleep 0.2
  done
  echo "mock server did not start; see $LOGDIR/mock.log" >&2
}
trap '[[ -n "$MOCK_PID" ]] && kill "$MOCK_PID" 2>/dev/null' EXIT

echo "Regenerating the project (xcodegen)…"
xcodegen generate --quiet || { echo "xcodegen failed" >&2; exit 1; }

RESULTS=()
FAILED=0

# run <name> <needs-target> <needs-mock 0|1> <ui 0|1> -- <xcodebuild args…>
run() {
  local name="$1" target="$2" mock="$3" ui="$4"; shift 5
  if ! wanted "$name"; then return; fi
  if ! has_target "$target"; then RESULTS+=("SKIP  $name (no $target target)"); return; fi
  if [[ $QUICK == 1 && $ui == 1 ]]; then RESULTS+=("SKIP  $name (--quick)"); return; fi
  local env=()
  if [[ $mock == 1 ]]; then start_mock; env=(env "TEST_RUNNER_MT_MOCK_URL=$MOCK_URL"); fi
  echo "▶ $name"
  local start=$SECONDS log="$LOGDIR/$name.log"
  if ${env[@]+"${env[@]}"} xcodebuild -project MovieTime.xcodeproj "$@" >"$log" 2>&1; then
    local summary
    summary=$(grep -E 'Executed [0-9]+ tests?' "$log" | tail -1 | sed -E 's/^[[:space:]]+//')
    RESULTS+=("PASS  $name  $((SECONDS-start))s  ${summary:-build ok}")
  else
    FAILED=1
    local summary
    summary=$(grep -E 'Executed [0-9]+ tests?|error:|\*\* (TEST|BUILD) FAILED' "$log" | tail -2 | tr '\n' ' ')
    RESULTS+=("FAIL  $name  $((SECONDS-start))s  $summary  (log: $log)")
  fi
}

# Shipping app. iPad destination: DeviceProfileTests asserts "Finlet iPad".
run MovieTimeTests  MovieTime 0 0 -- -scheme MovieTime -destination "$IPAD" test -only-testing:MovieTimeTests
ui_classes=()
for c in IPadScrollUITests MockPlaybackUITests; do
  [[ -f "MovieTimeUITests/$c.swift" ]] && ui_classes+=("-only-testing:MovieTimeUITests/$c")
done
if [[ ${#ui_classes[@]} -gt 0 ]]; then
  run MovieTimeUITests MovieTime 1 1 -- -scheme MovieTime -destination "$IPAD" test "${ui_classes[@]}"
fi

# The iOS 27 / tvOS 27 apps.
run FinletTests     Finlet   0 0 -- -scheme Finlet -destination "$IPHONE" test -only-testing:FinletTests
run FinletTVTests   FinletTV 0 0 -- -scheme FinletTV -destination "$TV" test -only-testing:FinletTVTests
run FinletTVUITests FinletTV 1 1 -- -scheme FinletTV -destination "$TV" test -only-testing:FinletTVUITests

echo
echo "== test-all  $(git rev-parse --short HEAD 2>/dev/null)  $(date
 '+%Y-%m-%d %H:%M')"
printf '%s\n' "${RESULTS[@]}"
exit $FAILED
