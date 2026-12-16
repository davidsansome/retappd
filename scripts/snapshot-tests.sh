#!/usr/bin/env bash
# Runs Retappd visual snapshot diff tests on isolated ephemeral iOS simulators.
#
# Usage:
#   scripts/snapshot-tests.sh [--record] [--platform all|iphone|ipad] [--no-template]
#                             [--derived-data PATH] [--result-dir PATH]
#                             [--only-testing TestClass[/testMethod]]...

set -euo pipefail

RECORD=0
PLATFORM="all"
DERIVED_DATA=""
RESULT_DIR=""
USE_TEMPLATE=1
if [[ -n "${CI:-}" ]]; then
  USE_TEMPLATE=0
fi
ONLY_TESTING=()

# Pin exact simulator runtime matching GitHub Actions `xcode-27` to prevent local vs. CI drift.
IOS_RUNTIME="${SNAPSHOT_IOS_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --record)
      RECORD=1
      shift
      ;;
    --no-template)
      USE_TEMPLATE=0
      shift
      ;;
    --platform)
      [[ $# -ge 2 ]] || { echo "Missing value for --platform" >&2; exit 2; }
      PLATFORM="$2"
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
    --only-testing)
      [[ $# -ge 2 ]] || { echo "Missing value for --only-testing" >&2; exit 2; }
      ONLY_TESTING+=("$2")
      shift 2
      ;;
    -h|--help)
      sed -n '2,8p' "$0"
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

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

if [[ -z "$DERIVED_DATA" ]]; then
  DERIVED_DATA="${REPO_ROOT}/.build/snapshot-derived-data"
fi

echo "==> Generating Retappd.xcodeproj via xcodegen..."
xcodegen generate

ONLY_TESTING_ARGS=()
if [[ ${#ONLY_TESTING[@]} -eq 0 ]]; then
  ONLY_TESTING_ARGS+=("-only-testing:SnapshotTests")
else
  for spec in "${ONLY_TESTING[@]}"; do
    if [[ "$spec" == SnapshotTests || "$spec" == SnapshotTests/* ]]; then
      ONLY_TESTING_ARGS+=("-only-testing:${spec}")
    else
      ONLY_TESTING_ARGS+=("-only-testing:SnapshotTests/${spec}")
    fi
  done
fi

CREATED_UDIDS=()

cleanup() {
  local udid
  for udid in ${CREATED_UDIDS[@]+"${CREATED_UDIDS[@]}"}; do
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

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

# Creates (or reuses) a shut-down, pre-migrated template simulator under a kernel flock and
# APFS-clones an ephemeral simulator from it. Prints the new clone's UDID to stdout.
clone_from_template() {
  local template_name="$1"
  local device_type="$2"
  local runtime="$3"
  local ephemeral_name="$4"
  local lock_dir="${HOME}/Library/Caches/retappd-sim-templates"
  mkdir -p "$lock_dir"
  local lock_file="${lock_dir}/${template_name}.lock"

  python3 - "$lock_file" "$template_name" "$device_type" "$runtime" "$ephemeral_name" <<'PY'
import fcntl, json, subprocess, sys, time

lock_file, template_name, device_type, runtime, ephemeral_name = sys.argv[1:6]

def simctl(*args, capture=True):
    return subprocess.run(
        ["xcrun", "simctl", *args],
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else sys.stderr,
        stderr=sys.stderr,
    )

def find_device(name, runtime_id):
    out = simctl("list", "devices", "-j").stdout
    data = json.loads(out)
    for dev in data.get("devices", {}).get(runtime_id, []):
        if dev.get("name") == name and dev.get("isAvailable", True):
            return dev
    return None

def wait_shutdown(udid, runtime_id, timeout=60):
    deadline = time.time() + timeout
    while time.time() < deadline:
        out = simctl("list", "devices", "-j").stdout
        data = json.loads(out)
        for dev in data.get("devices", {}).get(runtime_id, []):
            if dev.get("udid") == udid and dev.get("state") == "Shutdown":
                return
        time.sleep(0.5)
    raise RuntimeError(f"Timed out waiting for template {udid} to reach Shutdown state")

with open(lock_file, "w") as lf:
    fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
    dev = find_device(template_name, runtime)
    if dev is None:
        sys.stderr.write(f"==> Creating pre-migrated template simulator '{template_name}' (one-time)...\n")
        template_udid = simctl("create", template_name, device_type, runtime).stdout.strip()
        try:
            simctl("boot", template_udid, capture=False)
            simctl("bootstatus", template_udid, "-b", capture=False)
            simctl("shutdown", template_udid, capture=False)
            wait_shutdown(template_udid, runtime)
        except BaseException:
            subprocess.run(["xcrun", "simctl", "shutdown", template_udid], stderr=subprocess.DEVNULL)
            subprocess.run(["xcrun", "simctl", "delete", template_udid], stderr=subprocess.DEVNULL)
            raise
    else:
        template_udid = dev["udid"]
        if dev.get("state") != "Shutdown":
            subprocess.run(["xcrun", "simctl", "shutdown", template_udid], stderr=subprocess.DEVNULL)
            wait_shutdown(template_udid, runtime)

    clone_udid = simctl("clone", template_udid, ephemeral_name).stdout.strip()
    print(clone_udid)
PY
}

provision_and_boot_simulator() {
  local plat="$1"
  local tag="$2"
  local device_type="$3"
  local runtime="$4"
  local runtime_short="${runtime##*.}"
  local template_name="retappd-snap-template-${plat}-${runtime_short}"
  local sim_name="Retappd Snapshots ${tag} $$"

  local attempt udid
  for attempt in 1 2; do
    if [[ "$USE_TEMPLATE" -eq 1 ]]; then
      echo "==> [${tag}] Cloning ephemeral simulator from template (${template_name})..." >&2
      udid="$(clone_from_template "$template_name" "$device_type" "$runtime" "$sim_name")" || return 1
    else
      echo "==> [${tag}] Creating ephemeral simulator (${device_type} on ${runtime})..." >&2
      udid="$(xcrun simctl create "$sim_name" "$device_type" "$runtime")" || return 1
    fi
    if xcrun simctl boot "$udid" >&2 && xcrun simctl bootstatus "$udid" -b >&2; then
      echo "$udid"
      return 0
    fi

    echo "==> [${tag}] Simulator boot failed (attempt ${attempt}); deleting stuck simulator..." >&2
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    if [[ "$attempt" -eq 2 ]]; then
      return 1
    fi
  done
  return 1
}

SIM_BUILT=0

run_platform() {
  local plat="$1"
  local tag=""
  local device_type=""

  if [[ "$plat" == "iphone" ]]; then
    tag="iPhone"
    device_type="$(resolve_device_for_pinned_runtime "$IOS_RUNTIME" \
      "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro")" || return 1
  else
    tag="iPad"
    device_type="$(resolve_device_for_pinned_runtime "$IOS_RUNTIME" \
      "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB" \
      "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB")" || return 1
  fi

  local udid
  udid="$(provision_and_boot_simulator "$plat" "$tag" "$device_type" "$IOS_RUNTIME")" || return 1
  CREATED_UDIDS+=("$udid")

  local extra_args=()
  if [[ -n "$RESULT_DIR" ]]; then
    mkdir -p "$RESULT_DIR"
    local result_bundle="${RESULT_DIR}/SnapshotTests-${tag}.xcresult"
    rm -rf "$result_bundle"
    extra_args+=("-resultBundlePath" "$result_bundle")
  fi

  if [[ "$SIM_BUILT" -eq 0 ]]; then
    echo "==> [${tag}] Building SnapshotTests (shared iOS Simulator build)..."
    xcodebuild build-for-testing \
      -project Retappd.xcodeproj \
      -scheme SnapshotTests \
      -destination "platform=iOS Simulator,id=${udid}" \
      -derivedDataPath "$DERIVED_DATA" \
      CODE_SIGNING_ALLOWED=NO \
      -quiet || return 1
    SIM_BUILT=1
  else
    echo "==> [${tag}] Reusing iOS Simulator build from earlier platform..."
  fi

  echo "==> [${tag}] Running SnapshotTests (record=${RECORD})..."
  local test_status=0
  if [[ "$RECORD" -eq 1 ]]; then
    TEST_RUNNER_SNAPSHOT_RECORD=1 \
    TEST_RUNNER_SNAPSHOT_DEVICE_TAG="$tag" \
    xcodebuild test-without-building \
      -project Retappd.xcodeproj \
      -scheme SnapshotTests \
      -destination "platform=iOS Simulator,id=${udid}" \
      -derivedDataPath "$DERIVED_DATA" \
      ${ONLY_TESTING_ARGS[@]+"${ONLY_TESTING_ARGS[@]}"} \
      ${extra_args[@]+"${extra_args[@]}"} || test_status=$?
    echo "==> [${tag}] Record pass finished (exit ${test_status}; non-zero is expected when new goldens are written)."
  else
    TEST_RUNNER_SNAPSHOT_DEVICE_TAG="$tag" \
    xcodebuild test-without-building \
      -project Retappd.xcodeproj \
      -scheme SnapshotTests \
      -destination "platform=iOS Simulator,id=${udid}" \
      -derivedDataPath "$DERIVED_DATA" \
      ${ONLY_TESTING_ARGS[@]+"${ONLY_TESTING_ARGS[@]}"} \
      ${extra_args[@]+"${extra_args[@]}"} || return 1
  fi

  return 0
}

SNAPSHOT_PRE_RUN_FP=""
if [[ "$RECORD" -eq 0 && "$PLATFORM" == "all" && ${#ONLY_TESTING[@]} -eq 0 && -x "${SCRIPT_DIR}/hooks/snapshot-gate.py" ]]; then
  SNAPSHOT_PRE_RUN_FP="$("${SCRIPT_DIR}/hooks/snapshot-gate.py" --print-fingerprint "$REPO_ROOT" || true)"
fi

overall=0
if [[ "$PLATFORM" == "all" || "$PLATFORM" == "iphone" ]]; then
  run_platform "iphone" || overall=1
fi
if [[ "$PLATFORM" == "all" || "$PLATFORM" == "ipad" ]]; then
  run_platform "ipad" || overall=1
fi

if [[ "$overall" -eq 0 && -n "$SNAPSHOT_PRE_RUN_FP" ]]; then
  "${SCRIPT_DIR}/hooks/snapshot-gate.py" --write-stamp "$REPO_ROOT" --expected "$SNAPSHOT_PRE_RUN_FP" || true
fi

exit "$overall"
