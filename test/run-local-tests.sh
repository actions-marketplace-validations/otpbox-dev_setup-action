#!/usr/bin/env bash
# Exercises scripts/verify.sh + scripts/report.mjs against test/mock-server.mjs, without
# touching the real OTPBox API. Run from the github-action directory:
#
#   bash test/run-local-tests.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
action_dir="$(cd "$here/.." && pwd)"
failures=0

start_mock() {
  local mode="$1"
  local log_file="$2"
  node "$here/mock-server.mjs" 0 "$mode" > "$log_file" 2>&1 &
  local pid=$!
  local port=""
  for _ in $(seq 1 50); do
    if [ -s "$log_file" ]; then
      port="$(grep -o 'MOCK_LISTENING [0-9]*' "$log_file" | awk '{print $2}')"
      [ -n "$port" ] && break
    fi
    sleep 0.1
  done
  if [ -z "$port" ]; then
    echo "  mock server for mode '$mode' never reported a port" >&2
    kill "$pid" 2>/dev/null
    return 1
  fi
  echo "$pid $port"
}

run_case() {
  local name="$1" mode="$2" api_key="$3" min_remaining="$4" expect_exit="$5"
  shift 5
  echo "== $name =="

  local mock_log; mock_log="$(mktemp)"
  local started; started="$(start_mock "$mode" "$mock_log")" || { failures=$((failures + 1)); return; }
  local pid="${started% *}" port="${started#* }"

  local env_file out_file summary_file
  env_file="$(mktemp)"; out_file="$(mktemp)"; summary_file="$(mktemp)"

  GITHUB_ACTION_PATH="$action_dir" \
  GITHUB_ENV="$env_file" \
  GITHUB_OUTPUT="$out_file" \
  GITHUB_STEP_SUMMARY="$summary_file" \
  OTPBOX_INPUT_API_KEY="$api_key" \
  OTPBOX_INPUT_BASE_URL="http://127.0.0.1:$port" \
  OTPBOX_INPUT_MIN_REMAINING="$min_remaining" \
  bash "$action_dir/scripts/verify.sh" > "$out_file.log" 2>&1
  local actual_exit=$?

  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null

  local ok=1
  if [ "$actual_exit" -ne "$expect_exit" ]; then
    echo "  FAIL: exit code was $actual_exit, expected $expect_exit"
    ok=0
  fi
  for pattern in "$@"; do
    if ! grep -qF "$pattern" "$out_file.log"; then
      echo "  FAIL: output did not contain: $pattern"
      ok=0
    fi
  done
  if [ "$ok" -eq 1 ]; then
    echo "  PASS"
  else
    echo "  ---- captured output ----"
    sed 's/^/  | /' "$out_file.log"
    echo "  --------------------------"
    failures=$((failures + 1))
  fi

  rm -f "$env_file" "$out_file" "$out_file.log" "$summary_file" "$mock_log"
}

# 1. Success path: key verified, outputs/summary written, exits 0.
run_case "success" "ok" "good-key" "" 0 \
  "otpbox/setup: key verified. Plan free, 12/200 requests used"

# 2. 401 invalid key: fails clearly.
run_case "unauthorized (401)" "unauthorized" "bad-key" "" 1 \
  "::error::otpbox/setup: the API key was rejected (HTTP 401 invalid_key)"

# 3. 403 insufficient scope.
run_case "forbidden (403)" "forbidden" "good-key" "" 1 \
  "::error::otpbox/setup: this key is missing a required scope (HTTP 403 insufficient_scope, required: inbox:read)"

# 4. 429 quota exceeded.
run_case "quota exceeded (429)" "quota-exceeded" "good-key" "" 1 \
  "::error::otpbox/setup: this key's monthly request quota is exhausted (HTTP 429 quota_exceeded, 200/200 used)"

# 5. Low remaining quota vs. min-remaining threshold: succeeds at the HTTP layer but fails the job.
run_case "low quota below min-remaining" "ok-low-quota" "good-key" "10" 1 \
  "otpbox/setup: key verified. Plan free, 196/200 requests used" \
  "::error::otpbox/setup: remaining quota (4) is below the min-remaining threshold (10)"

# 6. Remaining quota above the threshold: passes.
run_case "quota above min-remaining" "ok" "good-key" "5" 0 \
  "otpbox/setup: key verified. Plan free, 12/200 requests used"

# 7. Unlimited plan: min-remaining check is skipped rather than failing.
run_case "unlimited plan skips min-remaining" "ok-unlimited" "good-key" "1000" 0 \
  "no fixed quota (unlimited) - skipping the check"

# 8. Empty api-key input: fails before any network call, with a friendly message.
echo "== empty api-key input =="
env_file="$(mktemp)"; out_file="$(mktemp)"; summary_file="$(mktemp)"
GITHUB_ACTION_PATH="$action_dir" GITHUB_ENV="$env_file" GITHUB_OUTPUT="$out_file" GITHUB_STEP_SUMMARY="$summary_file" \
  OTPBOX_INPUT_API_KEY="" OTPBOX_INPUT_BASE_URL="http://127.0.0.1:1" OTPBOX_INPUT_MIN_REMAINING="" \
  bash "$action_dir/scripts/verify.sh" > "$out_file.log" 2>&1
actual_exit=$?
if [ "$actual_exit" -eq 1 ] && grep -qF "::error::otpbox/setup: the api-key input is empty" "$out_file.log"; then
  echo "  PASS"
else
  echo "  FAIL (exit=$actual_exit)"; sed 's/^/  | /' "$out_file.log"
  failures=$((failures + 1))
fi
rm -f "$env_file" "$out_file" "$out_file.log" "$summary_file"

# 9. GitHub evaluates ${{ ... }} anywhere in a manifest's descriptions and refuses to load the whole action if it
#    names a context that isn't available there (secrets, env, ...). Only `value:` lines may use expressions.
echo "== action.yml has no expressions in descriptions =="
if grep -nE '^[[:space:]]*(description|name|author|default):.*${{' "$action_dir/action.yml"; then
  echo "  FAIL: GitHub would refuse to load action.yml"
  failures=$((failures + 1))
else
  echo "  PASS"
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "All local tests passed."
  exit 0
else
  echo "$failures test(s) failed."
  exit 1
fi
