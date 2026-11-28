#!/usr/bin/env bash
# The failure tests from the project brief, run locally against Azurite.
# Each `worker` call stands in for one Container Apps Job execution.
#
#   Azurite must be running (docker run --rm -p 10000:10000 -p 10001:10001 mcr.microsoft.com/azure-storage/azurite)
#   SIM_DIR=~/projects/SweepLine bash scripts/failure-tests.sh
#
# Takes about 8 minutes: several real simulation runs of ~1 minute each.
set -uo pipefail
cd "$(dirname "$0")/.."

: "${SIM_DIR:?set SIM_DIR to a SweepLine checkout with npm ci done}"
export SIM_DIR AZURE_STORAGE_CONNECTION_STRING="${AZURE_STORAGE_CONNECTION_STRING:-UseDevelopmentStorage=true}"
# Short timings so the test doesn't wait minutes for retries. Normal values: 300 s and 30 s.
export ALLOW_FAULTS=1 MAX_ATTEMPTS=3 RETRY_BASE_SECONDS=2 VISIBILITY_TIMEOUT_SECONDS=20

LOG=test-run.log; : > "$LOG"
q() { node --import tsx scripts/inspect.ts "$@"; }
worker() { node --import tsx src/worker.ts 2>/dev/null | tee -a "$LOG" | grep -v '"event":"lease_renewed"' | sed 's/^/    /'; }
events() { grep -c "\"event\":\"$1\"" "$LOG"; }
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then echo "  PASS  $1"; PASS=$((PASS+1)); else echo "  FAIL  $1 (expected $3, got $2)"; FAIL=$((FAIL+1)); fi; }

echo "Clearing queues and results..."
node --import tsx -e "import {queue,poisonQueue,results,ensureStorage} from './src/storage.ts'; await ensureStorage(); await queue.clearMessages(); await poisonQueue.clearMessages(); for await (const b of results.listBlobsFlat()) await results.deleteBlob(b.name);"

echo; echo "1. A successful simulation"
q send '{"case":"reference","seed":1000}'; worker
check "result stored"                 "$(q exists reference 1000)" yes
check "same hash as the laptop"       "$(q hash reference 1000 | cut -c1-8)" 62c35700
check "queue empty"                   "$(q depth)" 0

echo; echo "2. Repeated submission of the same case"
q send '{"case":"reference","seed":1000}'; worker
check "skipped without re-running"    "$(events duplicate_skipped)" 1
check "still exactly one result"      "$(q count reference)" 1

echo; echo "3. An invalid simulation request"
q send '{"case":"nonsense","seed":1}'; worker
check "sent to poison queue"          "$(q poison)" 1
check "not retried"                   "$(q depth)" 0

echo; echo "4. A container failure on every attempt"
q send '{"case":"storm","seed":1,"inject":"crash"}'
for wait in 3 5 9 0; do worker; sleep $wait; done
check "three failed attempts"         "$(events failed)" 3
check "then poisoned, not looped"     "$(q poison)" 2

echo; echo "5. A temporary Blob upload failure, then a successful retry"
q send '{"case":"storm","seed":1000,"inject":"fail-upload-once"}'
worker; sleep 3; worker
check "result stored"                 "$(q exists storm 1000)" yes
check "stored by attempt 2"           "$(q attempt storm 1000)" 2

echo; echo "6. Crash after the upload, before the delete (at-least-once redelivery)"
q send '{"case":"storm","seed":8919,"inject":"crash-after-upload"}'
worker; echo "    ...waiting for the message to reappear"; sleep 21; worker
check "redelivery recognised as done" "$(events duplicate_skipped)" 2
check "one result for that job"       "$(q count storm)" 2

echo; echo "7. A run longer than the visibility timeout (20 s here)"
q send '{"case":"moon","seed":1000}'
worker & sleep 30
check "still hidden mid-run"          "$(q visible)" 0
wait
check "lease was renewed"             "$( [ "$(events lease_renewed)" -ge 2 ] && echo yes)" yes
check "completed once"                "$(q count moon)" 1

echo; echo "8. Several jobs at once, including the same job twice"
q send '{"case":"deep","seed":1000}'; q send '{"case":"reference","seed":5000}'; q send '{"case":"reference","seed":5000}'
worker & worker & worker & wait
check "all handled"                   "$(q depth)" 0
check "deep stored"                   "$(q exists deep 1000)" yes
check "the race kept one result"      "$(q count reference)" 2

echo; echo "$PASS passed, $FAIL failed. Full log: $LOG"
[ "$FAIL" = 0 ]
