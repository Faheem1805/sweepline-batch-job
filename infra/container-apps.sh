#!/usr/bin/env bash
# Creates the Container Apps environment and the event-driven job.
#
# Prerequisites (created in the Portal, see NOTES.md Phase 4):
#   resource group, storage account + queues + results container, container registry with the image,
#   Log Analytics workspace, user-assigned identity id-sweepline with AcrPull and the two Storage Data roles.
#
#   bash infra/container-apps.sh            # uses the image tag below
#   TAG=abc1234 bash infra/container-apps.sh
set -euo pipefail

# Defaults are the original deployment; infra/deploy.sh overrides them through the environment.
RG="${RG:-rg-sweepline}"
LOCATION="${LOCATION:-uaenorth}"
ENV_NAME="${ENV_NAME:-cae-sweepline}"
JOB_NAME="${JOB_NAME:-job-sweepline-worker}"
STORAGE="${STORAGE:-stsweeplinefa01}"
ACR="${ACR:-acrsweeplinefa01}"
WORKSPACE="${WORKSPACE:-log-sweepline}"
IDENTITY="${IDENTITY:-id-sweepline}"
TAG="${TAG:-998f9a6}"

# --scale-rule-identity (keyless scaling) is in the containerapp extension, not the core CLI.
az extension add --name containerapp --upgrade --only-show-errors

echo "Looking up existing resources..."
WORKSPACE_ID=$(az monitor log-analytics workspace show -g "$RG" -n "$WORKSPACE" --query customerId -o tsv)
WORKSPACE_KEY=$(az monitor log-analytics workspace get-shared-keys -g "$RG" -n "$WORKSPACE" --query primarySharedKey -o tsv)
IDENTITY_ID=$(az identity show -g "$RG" -n "$IDENTITY" --query id -o tsv)
IDENTITY_CLIENT_ID=$(az identity show -g "$RG" -n "$IDENTITY" --query clientId -o tsv)
LOGIN_SERVER=$(az acr show -g "$RG" -n "$ACR" --query loginServer -o tsv)

# Stop now if any lookup came back empty (the lesson from $POP and $LOGIN_SERVER).
for v in WORKSPACE_ID WORKSPACE_KEY IDENTITY_ID IDENTITY_CLIENT_ID LOGIN_SERVER; do
  [ -n "${!v}" ] || { echo "ERROR: $v is empty"; exit 1; }
done
echo "  workspace: $WORKSPACE_ID"
echo "  identity:  $IDENTITY (client id $IDENTITY_CLIENT_ID)"
echo "  image:     $LOGIN_SERVER/sweepline-worker:$TAG"

# New environments can default to "Express" mode, which does not support jobs, so set the mode explicitly.
EXISTING_MODE=$(az containerapp env show -g "$RG" -n "$ENV_NAME" --query properties.environmentMode -o tsv 2>/dev/null || true)
if [ "$EXISTING_MODE" = "Express" ]; then
  echo "ERROR: $ENV_NAME already exists in Express mode, which can't run jobs. Delete it first:"
  echo "  az containerapp env delete -g $RG -n $ENV_NAME --yes"
  exit 1
fi

if [ -n "$EXISTING_MODE" ]; then
  echo "Environment $ENV_NAME already exists ($EXISTING_MODE mode), reusing it."
else
echo "Creating environment $ENV_NAME (workload profiles mode, Consumption only)..."
az containerapp env create -g "$RG" -n "$ENV_NAME" -l "$LOCATION" \
  --environment-mode WorkloadProfiles \
  --enable-workload-profiles true \
  --logs-destination log-analytics \
  --logs-workspace-id "$WORKSPACE_ID" \
  --logs-workspace-key "$WORKSPACE_KEY" \
  --tags project=sweepline-batch \
  --only-show-errors -o none
fi

MODE=$(az containerapp env show -g "$RG" -n "$ENV_NAME" --query properties.environmentMode -o tsv)
echo "  environment mode: $MODE"
[ "$MODE" != "Express" ] || { echo "ERROR: environment was created in Express mode; jobs are not supported there"; exit 1; }

# KEYLESS_SCALE=0 leaves out --scale-rule-identity (a Preview flag) to isolate API errors.
SCALE_AUTH=(--scale-rule-identity "$IDENTITY_ID")
[ "${KEYLESS_SCALE:-1}" = "1" ] || SCALE_AUTH=()

echo "Creating job $JOB_NAME..."
create_job() {
# Every Azure access uses id-sweepline: pulling the image, reading the queue length (scale rule),
# and the worker's own queue/blob calls (AZURE_CLIENT_ID). No keys or connection strings anywhere.
az containerapp job create -g "$RG" -n "$JOB_NAME" \
  --environment "$ENV_NAME" \
  --workload-profile-name Consumption \
  --trigger-type Event \
  --replica-timeout 900 \
  --replica-retry-limit 0 \
  --replica-completion-count 1 \
  --parallelism 1 \
  --polling-interval 30 \
  --min-executions 0 \
  --max-executions 10 \
  --scale-rule-name queue \
  --scale-rule-type azure-queue \
  --scale-rule-metadata "accountName=$STORAGE" "queueName=sim-jobs" "queueLength=1" \
  "${SCALE_AUTH[@]}" \
  --mi-user-assigned "$IDENTITY_ID" \
  --registry-server "$LOGIN_SERVER" \
  --registry-identity "$IDENTITY_ID" \
  --image "$LOGIN_SERVER/sweepline-worker:$TAG" \
  --cpu 1 --memory 2Gi \
  --env-vars "STORAGE_ACCOUNT=$STORAGE" "AZURE_CLIENT_ID=$IDENTITY_CLIENT_ID" "SIM_TIMEOUT_SECONDS=600" \
  --tags project=sweepline-batch \
  --only-show-errors -o none
}
# Job creation once failed with a transient InternalServerError, so retry once.
create_job || { echo "  job creation failed, retrying in 20 s..."; sleep 20; create_job; }

echo "Done. Job state:"
az containerapp job show -g "$RG" -n "$JOB_NAME" \
  --query "{state:properties.provisioningState, trigger:properties.configuration.triggerType, image:properties.template.containers[0].image}" -o table
