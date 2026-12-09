#!/usr/bin/env bash
# LoadFocus load test gate for CI (curl + jq, no CLI needed).
#
# Triggers a saved LoadFocus test through the public API, waits for the run
# to finish, then reads the server-side pass/fail verdict and exits non-zero
# when a threshold is breached or when configured thresholds cannot be
# evaluated. Thresholds live with the test (set in the LoadFocus UI, or via
# PUT /api/v1/<type>/thresholds), so the gate logic stays out of your CI.
#
# Endpoints used (all under https://loadfocus.com):
#   GET  /api/v1/<type>/                 latest run per saved test
#   POST /api/v1/<type>/newtest/execute  trigger a run of a saved test
#   GET  /api/v1/<type>/state            poll run state until "finished"
#   GET  /api/v1/<type>/verdict          server-side pass/fail verdict
# where <type> is loadtests (cloud), jmetertests, or k6tests.
# Auth is the "loadfocus-auth" header, plus an optional "team-id" header.
#
# Requirements: bash, curl, jq.
#
# Environment variables:
#   LOADFOCUS_API_KEY    (required) API key, sent as the loadfocus-auth header
#   LOADFOCUS_TEST_NAME  (required) name of the saved test to run
#   LOADFOCUS_TEAM_ID    (optional) team id, sent as the team-id header
#   LOADFOCUS_TEST_TYPE  (optional) loadtests | jmetertests | k6tests (default: jmetertests)
#   LOADFOCUS_BASE_URL   (optional) default: https://loadfocus.com
#   LOADFOCUS_TIMEOUT    (optional) max seconds to wait for the run (default: 1800)
set -euo pipefail

: "${LOADFOCUS_API_KEY:?LOADFOCUS_API_KEY is required}"
TEST_NAME="${LOADFOCUS_TEST_NAME:?LOADFOCUS_TEST_NAME is required}"
TEST_TYPE="${LOADFOCUS_TEST_TYPE:-jmetertests}"
BASE_URL="${LOADFOCUS_BASE_URL:-https://loadfocus.com}"
TIMEOUT="${LOADFOCUS_TIMEOUT:-1800}"

API="${BASE_URL}/api/v1/${TEST_TYPE}"
AUTH=(-H "loadfocus-auth: ${LOADFOCUS_API_KEY}" -H "Accept: application/json")
if [ -n "${LOADFOCUS_TEAM_ID:-}" ]; then
  AUTH+=(-H "team-id: ${LOADFOCUS_TEAM_ID}")
fi
ENC_NAME="$(jq -rn --arg v "$TEST_NAME" '$v|@uri')"

# Newest run id for the named test (the list endpoint returns one row per test).
latest_run_id() {
  curl -sS "${AUTH[@]}" "${API}/" \
    | jq -r --arg name "$TEST_NAME" \
        '[.[]? | select(.testrunname == $name) | (.testrunid | tostring | tonumber? // 0)] | max // 0' \
    || echo 0
}

prev_id="$(latest_run_id)"

echo "Triggering LoadFocus test \"${TEST_NAME}\" (${TEST_TYPE})..."
# testrunname is sent in both the query string and the form body: cloud tests
# read the query string, jmeter/k6 tests read the form body. The test must
# already exist (saved in the LoadFocus UI); this runs it, it does not create it.
curl -sS -f -X POST "${API}/newtest/execute?testrunname=${ENC_NAME}" "${AUTH[@]}" \
  --data-urlencode "testrunname=${TEST_NAME}" > /dev/null

deadline=$(( $(date +%s) + TIMEOUT ))

# Wait for the new run id to appear (run ids are assigned asynchronously).
run_id=0
while [ "$(date +%s)" -lt "$deadline" ]; do
  run_id="$(latest_run_id)"
  if [ "$run_id" -gt "$prev_id" ]; then break; fi
  sleep 5
done
if [ "$run_id" -le "$prev_id" ]; then
  echo "ERROR: no new run appeared for \"${TEST_NAME}\"" >&2
  exit 1
fi
echo "Evaluating run #${run_id}."

# Poll the run state until it finishes.
state=""
while [ "$(date +%s)" -lt "$deadline" ]; do
  state="$(curl -sS "${AUTH[@]}" "${API}/state?testrunname=${ENC_NAME}&testrunid=${run_id}" \
    | jq -r '.state // .teststate // "running"' 2>/dev/null || echo running)"
  case "$state" in
    finished)
      break ;;
    aborted|error|failed|finished_failed_to_run)
      echo "ERROR: run #${run_id} ended in state \"${state}\" before producing results" >&2
      exit 1 ;;
  esac
  echo "  run #${run_id} state: ${state}"
  sleep 10
done
if [ "$state" != "finished" ]; then
  echo "ERROR: timed out after ${TIMEOUT}s waiting for run #${run_id} to finish" >&2
  exit 1
fi

# Read the server-side verdict (evaluated against the test's saved thresholds).
verdict_json="$(curl -sS -f "${AUTH[@]}" "${API}/verdict?testrunname=${ENC_NAME}&testrunid=${run_id}")"
echo "$verdict_json" | jq '{verdict, metrics, checks}'

verdict="$(echo "$verdict_json" | jq -r '.verdict // "none"')"
enabled="$(echo "$verdict_json" | jq -r '.enabled')"
metrics_available="$(echo "$verdict_json" | jq -r '.metricsAvailable')"
unevaluated="$(echo "$verdict_json" | jq -r '(.unevaluated // []) | length')"

if [ "$verdict" = "fail" ]; then
  echo "Load test gate FAILED: one or more thresholds were breached." >&2
  exit 1
fi
# Fail closed: thresholds are configured but could not be evaluated.
if [ "$enabled" = "true" ] && { [ "$metrics_available" != "true" ] || [ "$unevaluated" -gt 0 ]; }; then
  echo "Load test gate FAILED: configured thresholds could not be evaluated for this run." >&2
  exit 1
fi
if [ "$verdict" = "pass" ]; then
  echo "Load test gate PASSED: all thresholds met."
else
  echo "No pass/fail thresholds configured for this test, nothing to gate."
fi
