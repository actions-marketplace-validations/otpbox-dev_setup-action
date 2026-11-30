#!/usr/bin/env bash
# otpbox/setup - verifies an OTPBox API key against GET /api/v1/usage, exports
# OTPBOX_API_KEY for later steps, and reports the remaining monthly quota.
#
# Reads its input from environment variables (set by action.yml's composite step):
#   OTPBOX_INPUT_API_KEY     - required
#   OTPBOX_INPUT_BASE_URL    - optional, default https://otpbox.io
#   OTPBOX_INPUT_MIN_REMAINING - optional; fails the job if remaining quota is below it
#
# The JSON parsing, quota math, outputs and step summary are done by report.mjs (Node ships
# on every GitHub-hosted runner; this script never needs jq).
set -euo pipefail

api_key="${OTPBOX_INPUT_API_KEY:-}"
base_url="${OTPBOX_INPUT_BASE_URL:-https://otpbox.io}"
min_remaining="${OTPBOX_INPUT_MIN_REMAINING:-}"

# Mask the key in the log as early as possible - before anything else can print it.
if [ -n "$api_key" ]; then
  echo "::add-mask::$api_key"
fi

if [ -z "$api_key" ]; then
  echo "::error::otpbox/setup: the api-key input is empty. Pass it from a secret, e.g. api-key: \${{ secrets.OTPBOX_KEY }}."
  exit 1
fi

# Strip a trailing slash so "$base_url/api/v1/usage" never ends up with a double slash.
base_url="${base_url%/}"

body_file="$(mktemp)"
trap 'rm -f "$body_file"' EXIT

set +e
http_status=$(curl -sS --max-time 30 -o "$body_file" -w '%{http_code}' \
  -H "Authorization: Bearer $api_key" \
  -H "User-Agent: otpbox-setup-action" \
  "$base_url/api/v1/usage")
curl_exit=$?
set -e

if [ "$curl_exit" -ne 0 ]; then
  echo "::error::otpbox/setup: could not reach $base_url/api/v1/usage (curl exit code $curl_exit). Check base-url and that this runner has network access."
  exit 1
fi

# Export OTPBOX_API_KEY for later steps in the job regardless of the check below - if the key
# turns out to be bad, this step already fails the job, but a workflow that (unusually) ignores
# that failure still gets a consistent env var name to use.
echo "OTPBOX_API_KEY=$api_key" >> "$GITHUB_ENV"

node "$GITHUB_ACTION_PATH/scripts/report.mjs" "$http_status" "$body_file" "$min_remaining"
