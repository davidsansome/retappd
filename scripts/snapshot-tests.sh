#!/usr/bin/env bash
set -euo pipefail

# Run or record Retappd visual snapshot diff tests on isolated ephemeral iOS simulators.
#
# Usage:
#   scripts/snapshot-tests.sh [--record] [--platform all|iphone|ipad] \
#     [--only-testing <TestClass[/testMethod]>]... [--derived-data PATH] [--result-dir PATH] \
#     [--cloned-source-packages PATH] [--no-template] [--verbose]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT="$REPO_ROOT/Retappd.xcodeproj"
SCHEME="SnapshotTests"

# Pin exact simulator runtime matching GitHub Actions `xcode-27` to prevent local vs. CI drift.
IOS_RUNTIME="${SNAPSHOT_IOS_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-0}"

RECORD=0
VERBOSE=0
PLATFORM="all"
DERIVED_DATA="${DERIVED_DATA:-$REPO_ROOT/.build/snapshot-derived-data}"
RESULT_DIR=""
CLONED_SOURCE_PACKAGES="${CLONED_SOURCE_PACKAGES:-}"
ONLY_TESTING=()
HAS_ONLY_TESTING_FILTER=0
# Reuse pre-migrated APFS-cloned template simulators locally; on ephemeral single-use CI VMs,
# creating once directly avoids the extra shutdown+clone step.
USE_TEMPLATE=1
if [[ -n "${CI:-}" ]]; then
  USE_TEMPLATE=0
fi
TEMPLATE_LOCK_DIR="${HOME}/Library/Caches/retappd-sim-templates"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --record)
      RECORD=1
      shift
      ;;
    --platform)
      [[ $# -ge 2 ]] || { echo "Missing value for --platform" >&2; exit 2; }
      PLATFORM="$2"
      shift 2
      ;;
    --only-testing)
      [[ $# -ge 2 ]] || { echo "Missing value for --only-testing" >&2; exit 2; }
      spec="$2"
      if [[ "$spec" != "$SCHEME" && "$spec" != "$SCHEME/"* ]]; then
        spec="$SCHEME/$spec"
      fi
      ONLY_TESTING+=("-only-testing:$spec")
      HAS_ONLY_TESTING_FILTER=1
      shift 2
      ;;
    --derived-data)
      [[ $# -ge 2 ]] || { echo "Missing value for --derived-data" >&2; exit 2; }
      DERIVED_DATA="$2"
      shift 2
      ;;
    --result-dir)
      [[ $# -ge 2 ]] || { echo "Missing value for --result-dir" >&2; exit 2; }
      RESULT_DIR="$2"
      shift 2
      ;;
    --cloned-source-packages)
      [[ $# -ge 2 ]] || { echo "Missing value for --cloned-source-packages" >&2; exit 2; }
      CLONED_SOURCE_PACKAGES="$2"
      shift 2
      ;;
    --no-template)
      USE_TEMPLATE=0
      shift
      ;;
    -v|--verbose)
      VERBOSE=1
      shift
      ;;
    -h|--help)
      sed -n '4,9p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

case "$PLATFORM" in
  all|iphone|ipad) ;;
  *)
    echo "Unsupported --platform '$PLATFORM'. Expected: all, iphone, or ipad." >&2
    exit 2
    ;;
esac

if [[ ${#ONLY_TESTING[@]} -eq 0 ]]; then
  ONLY_TESTING=("-only-testing:$SCHEME")
fi

SPM_ARGS=()
if [[ -n "$CLONED_SOURCE_PACKAGES" ]]; then
  SPM_ARGS+=(-clonedSourcePackagesDirPath "$CLONED_SOURCE_PACKAGES")
fi

SIM_STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/retappd-snap.XXXXXX")"
BG_BOOT_PIDS=()
IOS_XCTESTRUN=""
TEMP_LOG_DIR=""
LOG_DIR=""

cleanup() {
  local pid udid
  for pid in ${BG_BOOT_PIDS[@]+"${BG_BOOT_PIDS[@]}"}; do
    [[ -n "$pid" ]] || continue
    pkill -P "$pid" >/dev/null 2>&1 || true
    kill "$pid" >/dev/null 2>&1 || true
    wait "$pid" >/dev/null 2>&1 || true
  done
  if [[ -f "$SIM_STATE_DIR/all.udids" ]]; then
    while IFS= read -r udid; do
      [[ -n "$udid" ]] || continue
      xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
      xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    done < "$SIM_STATE_DIR/all.udids"
  fi
  rm -rf "$SIM_STATE_DIR"
  if [[ -n "$TEMP_LOG_DIR" && -d "$TEMP_LOG_DIR" ]]; then
    rm -rf "$TEMP_LOG_DIR"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$VERBOSE" == "0" ]]; then
  if [[ -n "$RESULT_DIR" ]]; then
    LOG_DIR="$RESULT_DIR/logs"
    mkdir -p "$LOG_DIR"
  else
    TEMP_LOG_DIR="$(mktemp -d)"
    LOG_DIR="$TEMP_LOG_DIR"
  fi
fi

dump_failure_log() {
  local kind="$1"
  local label="$2"
  local log_file="$3"
  [[ -s "$log_file" ]] || return 0

  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::group::Full ${kind} log (${label})"
    cat "$log_file"
    echo "::endgroup::"
  fi

  if [[ "$kind" == "build" ]]; then
    python3 - "$log_file" <<'PY' >&2
import re, sys

with open(sys.argv[1], errors="replace") as f:
    lines = f.readlines()

error_idx = [
    i for i, l in enumerate(lines)
    if re.search(r"(^|\s)(error:|xcodebuild: error:|\*\* TEST BUILD FAILED \*\*|The following build commands failed:)", l)
]

if error_idx:
    keep = set()
    for i in error_idx:
        if "The following build commands failed:" in lines[i]:
            keep.update(range(i, len(lines)))
        else:
            keep.update(range(max(0, i - 1), min(len(lines), i + 4)))
    excerpt = [lines[i] for i in sorted(keep)]
    if len(excerpt) > 120:
        excerpt = excerpt[:120] + [f"... ({len(excerpt) - 120} more error lines truncated)\n"]
    sys.stdout.writelines(excerpt)
else:
    sys.stdout.writelines(lines[-80:])
PY
  else
    # For test failures, filtered output already printed failing test cases and error lines.
    # Only print the tail when no test-level error was emitted (e.g. simulator or test host crash).
    if ! grep -Eq "(Test Case '.*' failed|:[0-9]+:[[:space:]]*error:|failed -)" "$log_file"; then
      tail -n 80 "$log_file" >&2
    fi
  fi

  if [[ -n "$RESULT_DIR" ]]; then
    echo "==> Full ${kind} log saved to $log_file" >&2
  fi
}

filter_test_output() {
  python3 -u -c '
import re, sys

sys.stdin.reconfigure(errors="replace")
sys.stdout.reconfigure(errors="replace")

pattern = re.compile(
    r"^(Test Suite \x27.+\x27 (passed|failed)|"
    r"Test Case \x27.+\x27 (passed|failed)|"
    r"\s+Executed \d+ test|"
    r"\*\* TEST .+\*\*|"
    r"Testing failed:|"
    r"Failing tests:|"
    r"\t.+\(\)$|"
    r".*xcodebuild: error:|"
    r".*:\d+:\s*error:|"
    r".*\bfailed\s*-)"
)
for line in sys.stdin:
    if pattern.search(line):
        sys.stdout.write(line)
        sys.stdout.flush()
'
}

run_xcodebuild_build() {
  local label="$1"
  local log_name="$2"
  shift 2

  echo "==> Building SnapshotTests for $label"
  if [[ "$VERBOSE" == "1" ]]; then
    xcodebuild build-for-testing "$@"
    return $?
  fi

  local build_log="$LOG_DIR/$log_name"
  local start_ts=$SECONDS
  local had_errexit=0
  [[ $- == *e* ]] && had_errexit=1
  set +e
  xcodebuild build-for-testing -quiet "$@" >"$build_log" 2>&1
  local status=$?
  (( had_errexit )) && set -e
  local elapsed=$((SECONDS - start_ts))

  if [[ "$status" -eq 0 ]]; then
    echo "==> Built SnapshotTests for $label (${elapsed}s)"
  else
    echo "==> Build failed for $label (exit=$status, ${elapsed}s)" >&2
    dump_failure_log "build" "$label" "$build_log" || true
  fi
  return "$status"
}

run_xcodebuild_test() {
  local tag="$1"
  shift

  echo "==> Running SnapshotTests for $tag (record=$RECORD, filter=${ONLY_TESTING[*]})"
  local had_errexit=0
  [[ $- == *e* ]] && had_errexit=1
  if [[ "$VERBOSE" == "1" ]]; then
    set +e
    TEST_RUNNER_SNAPSHOT_RECORD="$RECORD" \
    TEST_RUNNER_SNAPSHOT_DEVICE_TAG="$tag" \
    xcodebuild test-without-building "$@"
    local status=$?
    (( had_errexit )) && set -e
    return "$status"
  fi

  local test_log="$LOG_DIR/test-${tag}.log"
  set +e
  TEST_RUNNER_SNAPSHOT_RECORD="$RECORD" \
  TEST_RUNNER_SNAPSHOT_DEVICE_TAG="$tag" \
  xcodebuild test-without-building "$@" 2>&1 | tee "$test_log" | filter_test_output
  local status="${PIPESTATUS[0]}"
  (( had_errexit )) && set -e

  if [[ "$status" -ne 0 && "$RECORD" == "0" ]]; then
    dump_failure_log "test" "$tag" "$test_log" || true
  fi
  return "$status"
}

resolve_device_for_pinned_runtime() {
  local runtime="$1"
  shift
  xcrun simctl list runtimes available -j | python3 -c '
import json, sys
runtime_id = sys.argv[1]
candidates = sys.argv[2:]
data = json.load(sys.stdin)
rt = next((r for r in data.get("runtimes", []) if r.get("identifier") == runtime_id and r.get("isAvailable")), None)
if rt is None:
    installed = [r.get("identifier") for r in data.get("runtimes", []) if r.get("isAvailable") and "iOS" in r.get("name", "")]
    sys.stderr.write(
        f"Pinned iOS simulator runtime {runtime_id!r} is not installed.\n"
        f"Available iOS runtimes: {installed}\n"
        f"Install the pinned runtime (Xcode -> Settings -> Components, or `xcodebuild -downloadPlatform iOS`),\n"
        f"or override temporarily with SNAPSHOT_IOS_RUNTIME=<runtime-id>.\n"
    )
    sys.exit(1)
supported = {d.get("identifier") for d in rt.get("supportedDeviceTypes", [])}
for c in candidates:
    if c in supported:
        print(c)
        sys.exit(0)
sys.stderr.write(f"None of {candidates} are supported by runtime {runtime_id}.\n")
sys.exit(1)
' "$runtime" "$@"
}

# Prints ONLY the new simulator's UDID to stdout (all progress logs go to stderr) so callers can
# capture it cleanly with `udid="$(create_or_clone_sim ...)"`.
create_or_clone_sim() {
  local plat="$1"
  local sim_name="$2"
  local device_type="$3"
  local runtime="$4"

  if [[ "$USE_TEMPLATE" == "0" ]]; then
    echo "==> Creating simulator $sim_name ($device_type / $runtime)" >&2
    xcrun simctl create "$sim_name" "$device_type" "$runtime"
    return $?
  fi

  local short_runtime="${runtime##*.}"
  local template_name="retappd-snap-template-${plat}-${short_runtime}"
  mkdir -p "$TEMPLATE_LOCK_DIR"

  python3 - "$template_name" "$sim_name" "$device_type" "$runtime" "$TEMPLATE_LOCK_DIR" <<'PY'
import fcntl
import json
import os
import subprocess
import sys
import time

template_name, clone_name, device_type, runtime, lock_dir = sys.argv[1:6]
lock_path = os.path.join(lock_dir, f"{template_name}.lock")


def run(cmd, capture=False):
    if capture:
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=sys.stderr, text=True, check=True)
        return res.stdout.strip()
    subprocess.run(cmd, stdout=sys.stderr, stderr=sys.stderr, check=True)
    return ""


def find_template():
    raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"], text=True)
    data = json.loads(raw)
    for dev in data.get("devices", {}).get(runtime, []):
        if dev.get("isAvailable", True) and dev.get("name") == template_name:
            return dev["udid"], dev.get("state", "")
    return None, None


def ensure_shutdown(udid):
    subprocess.run(["xcrun", "simctl", "shutdown", udid], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(120):
        _, st = find_template()
        if st == "Shutdown":
            return
        time.sleep(0.5)
    raise RuntimeError(f"Template simulator {udid} did not reach Shutdown state")


with open(lock_path, "w") as lock_file:
    fcntl.flock(lock_file, fcntl.LOCK_EX)

    template_udid, state = find_template()
    if not template_udid:
        print(
            f"==> Creating & migrating template simulator {template_name} ({device_type} / {runtime})",
            file=sys.stderr,
        )
        template_udid = run(["xcrun", "simctl", "create", template_name, device_type, runtime], capture=True)
        try:
            run(["xcrun", "simctl", "boot", template_udid])
            subprocess.run(["xcrun", "simctl", "bootstatus", template_udid, "-b"], stdout=subprocess.DEVNULL, stderr=sys.stderr, check=True)
            ensure_shutdown(template_udid)
        except BaseException:
            subprocess.run(["xcrun", "simctl", "shutdown", template_udid], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            subprocess.run(["xcrun", "simctl", "delete", template_udid], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            raise
    elif state != "Shutdown":
        ensure_shutdown(template_udid)

    print(f"==> Cloning simulator {clone_name} from template {template_name}", file=sys.stderr)
    clone_udid = run(["xcrun", "simctl", "clone", template_udid, clone_name], capture=True)
    print(clone_udid)
PY
}

boot_sim() {
  local udid="$1"
  xcrun simctl boot "$udid" || return 1
  xcrun simctl bootstatus "$udid" -b >/dev/null || return 1
}

find_xctestrun() {
  local platform_glob="$1"
  local matches=()
  shopt -s nullglob
  matches=("$DERIVED_DATA/Build/Products/${SCHEME}_${platform_glob}"*.xctestrun)
  shopt -u nullglob
  if [[ ${#matches[@]} -eq 0 ]]; then
    echo "Error: no .xctestrun matching '${SCHEME}_${platform_glob}*.xctestrun' in $DERIVED_DATA/Build/Products" >&2
    return 1
  fi
  # If multiple exist, pick the most recently modified one.
  local newest="${matches[0]}"
  local f
  for f in "${matches[@]}"; do
    if [[ "$f" -nt "$newest" ]]; then
      newest="$f"
    fi
  done
  printf '%s\n' "$newest"
}

prepare_sim() {
  local plat="$1"
  local tag="$2"
  local runtime="$3"
  shift 3

  local device_type
  device_type="$(resolve_device_for_pinned_runtime "$runtime" "$@")" || return 1

  local sim_name="Retappd Snapshots ${tag} $$"
  local udid
  udid="$(create_or_clone_sim "$plat" "$sim_name" "$device_type" "$runtime")" || return 1
  echo "$udid" >> "$SIM_STATE_DIR/all.udids"

  if ! boot_sim "$udid"; then
    echo "==> Boot failed for $tag ($udid); deleting and retrying once..." >&2
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    udid="$(create_or_clone_sim "$plat" "${sim_name}-retry" "$device_type" "$runtime")" || return 1
    echo "$udid" >> "$SIM_STATE_DIR/all.udids"
    boot_sim "$udid" || return 1
  fi

  echo "$udid" > "$SIM_STATE_DIR/${tag}.udid"
  touch "$SIM_STATE_DIR/${tag}.ready"
  echo "==> Simulator $tag ($udid) is booted and ready" >&2
}

wait_for_sim_ready() {
  local tag="$1"
  local pid="$2"
  while [[ ! -f "$SIM_STATE_DIR/${tag}.ready" ]]; do
    if [[ -f "$SIM_STATE_DIR/${tag}.failed" ]] || ! kill -0 "$pid" 2>/dev/null; then
      [[ -f "$SIM_STATE_DIR/${tag}.ready" ]] && return 0
      return 1
    fi
    sleep 0.5
  done
}

build_ios_sim() {
  [[ -n "$IOS_XCTESTRUN" ]] && return 0

  echo "==> Generating Retappd.xcodeproj via xcodegen..."
  (cd "$REPO_ROOT" && xcodegen generate) || return 1

  rm -f "$DERIVED_DATA/Build/Products/${SCHEME}_iphonesimulator"*.xctestrun
  run_xcodebuild_build "iOS Simulator" "build-ios.log" \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -destination "generic/platform=iOS Simulator" \
    -derivedDataPath "$DERIVED_DATA" \
    ${SPM_ARGS[@]+"${SPM_ARGS[@]}"} \
    CODE_SIGNING_ALLOWED=NO || return 1
  IOS_XCTESTRUN="$(find_xctestrun "iphonesimulator")" || return 1
}

run_sim_tests() {
  local tag="$1"
  local udid="$2"

  local extra_args=()
  if [[ -n "$RESULT_DIR" ]]; then
    mkdir -p "$RESULT_DIR"
    local result_bundle="${RESULT_DIR}/SnapshotTests-${tag}.xcresult"
    rm -rf "$result_bundle"
    extra_args+=(-resultBundlePath "$result_bundle")
  fi

  local status=0
  run_xcodebuild_test "$tag" \
    -xctestrun "$IOS_XCTESTRUN" \
    -destination "platform=iOS Simulator,id=$udid" \
    "${ONLY_TESTING[@]}" \
    ${extra_args[@]+"${extra_args[@]}"} || status=$?

  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  xcrun simctl delete "$udid" >/dev/null 2>&1 || true

  if [[ "$RECORD" == "1" ]]; then
    echo "==> Recorded goldens for $tag (xcodebuild exit=$status; expected non-zero in record mode)"
    return 0
  fi
  return "$status"
}

run_sim_platform() {
  local plat="$1"
  local tag="$2"
  shift 2

  # Overlap simulator creation/boot with xcodegen + build-for-testing.
  (
    prepare_sim "$plat" "$tag" "$IOS_RUNTIME" "$@" || touch "$SIM_STATE_DIR/${tag}.failed"
  ) &
  local boot_pid=$!
  BG_BOOT_PIDS+=("$boot_pid")

  build_ios_sim || return 1

  if ! wait_for_sim_ready "$tag" "$boot_pid"; then
    echo "Error: failed to prepare simulator for $tag" >&2
    return 1
  fi
  wait "$boot_pid" 2>/dev/null || true
  local udid
  udid="$(cat "$SIM_STATE_DIR/${tag}.udid")"
  run_sim_tests "$tag" "$udid"
}

run_ios_all() {
  local status=0

  # Pipeline simulator boots one at a time in the background while building, keeping at most
  # 1 simulator booting and at most 2 simulators booted concurrently.
  (
    prepare_sim "iphone" "iPhone" "$IOS_RUNTIME" \
      "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro" || touch "$SIM_STATE_DIR/iPhone.failed"
    prepare_sim "ipad" "iPad" "$IOS_RUNTIME" \
      "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB" \
      "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB" || touch "$SIM_STATE_DIR/iPad.failed"
  ) &
  local boot_queue_pid=$!
  BG_BOOT_PIDS+=("$boot_queue_pid")

  build_ios_sim || return 1

  # Run iPhone tests as soon as iPhone is ready, then shut down & delete iPhone immediately.
  if wait_for_sim_ready "iPhone" "$boot_queue_pid"; then
    local iphone_udid
    iphone_udid="$(cat "$SIM_STATE_DIR/iPhone.udid")"
    run_sim_tests "iPhone" "$iphone_udid" || status=1
  else
    echo "Error: failed to prepare simulator for iPhone" >&2
    status=1
  fi

  # Wait for iPad boot (already underway) and run iPad tests.
  if wait_for_sim_ready "iPad" "$boot_queue_pid"; then
    local ipad_udid
    ipad_udid="$(cat "$SIM_STATE_DIR/iPad.udid")"
    run_sim_tests "iPad" "$ipad_udid" || status=1
  else
    echo "Error: failed to prepare simulator for iPad" >&2
    status=1
  fi
  wait "$boot_queue_pid" 2>/dev/null || true

  return "$status"
}

SNAPSHOT_PRE_RUN_FP=""
if [[ "$RECORD" -eq 0 && "$PLATFORM" == "all" && "$HAS_ONLY_TESTING_FILTER" -eq 0 && -x "${SCRIPT_DIR}/hooks/snapshot-gate.py" ]]; then
  SNAPSHOT_PRE_RUN_FP="$("${SCRIPT_DIR}/hooks/snapshot-gate.py" --print-fingerprint "$REPO_ROOT" || true)"
fi

overall=0
case "$PLATFORM" in
  all)
    run_ios_all || overall=$?
    ;;
  iphone)
    run_sim_platform "iphone" "iPhone" \
      "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro" || overall=$?
    ;;
  ipad)
    run_sim_platform "ipad" "iPad" \
      "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB" \
      "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB" || overall=$?
    ;;
esac

if [[ "$overall" -eq 0 && -n "$SNAPSHOT_PRE_RUN_FP" ]]; then
  "${SCRIPT_DIR}/hooks/snapshot-gate.py" --write-stamp "$REPO_ROOT" --expected "$SNAPSHOT_PRE_RUN_FP" || true
fi

exit "$overall"
