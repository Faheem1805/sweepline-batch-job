#!/usr/bin/env bash
# Deploys the whole SweepLine batch system from scratch:
#   resource group, storage (queues + results container), container registry + image,
#   Log Analytics, managed identity + least-privilege roles, Container Apps environment + job,
#   then a smoke test that runs one real job end to end.
#
#   SUFFIX=fa03 LOCATION=uaenorth bash infra/deploy.sh
#
# Student subscriptions allow ONE Container Apps environment in the whole subscription and only a
# few regions; the pre-flight step checks both before creating anything.
#
# Run from the repo root in WSL, logged in with `az login`, with Docker running.
# Storage keys are turned OFF: every data access uses Microsoft Entra ID (managed identity for the
# job, your own login for submitting jobs).
set -euo pipefail
cd "$(dirname "$0")/.."   # Docker builds from the repo root

SUFFIX="${SUFFIX:?set SUFFIX to a short unique string, e.g. fa02 (storage and registry names are global)}"
export RG="${RG:-rg-sweepline-$SUFFIX}"
export LOCATION="${LOCATION:-uaenorth}"
export STORAGE="stsweepline$SUFFIX"
export ACR="acrsweepline$SUFFIX"
export WORKSPACE="log-sweepline-$SUFFIX"
export IDENTITY="id-sweepline-$SUFFIX"
export ENV_NAME="cae-sweepline-$SUFFIX"
export JOB_NAME="job-sweepline-$SUFFIX"
export TAG="${TAG:-$(git rev-parse --short HEAD)}"
SIM_REF="${SIM_REF:-dab316d3e4ae80fd096c95afefe9ecd24e99bb9b}"
TAGS="project=sweepline-batch"
SMOKE_TEST="${SMOKE_TEST:-1}"

step() { echo; echo "== $*"; }
SUB_ID=$(az account show --query id -o tsv)
ME=$(az ad signed-in-user show --query id -o tsv)
echo "Subscription $SUB_ID, resource group $RG in $LOCATION, image tag $TAG"

step "0/9 Pre-flight checks (nothing is created yet)"
docker info >/dev/null 2>&1 || { echo "ERROR: Docker is not running"; exit 1; }

# a) Region allowed? Student subscriptions only allow a few regions (policy sys.regionrestriction).
ALLOWED=$(az rest --method get -o tsv \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Authorization/policyAssignments/sys.regionrestriction?api-version=2023-04-01" \
  --query "properties.parameters.listOfAllowedLocations.value" 2>/dev/null | tr '\t' '\n' || true)
if [ -n "$ALLOWED" ]; then
  if ! grep -qx "$LOCATION" <<< "$ALLOWED"; then
    echo "ERROR: $LOCATION is not allowed on this subscription. Allowed regions:"
    sed 's/^/  /' <<< "$ALLOWED"
    exit 1
  fi
  echo "  region $LOCATION is allowed by the subscription's region policy"
else
  echo "  (no region policy found on this subscription; skipping that check)"
fi

# b) Resource group must not already exist in a different region (a group can't change region).
RG_LOC=$(az group show -n "$RG" --query location -o tsv 2>/dev/null || true)
if [ -n "$RG_LOC" ] && [ "$RG_LOC" != "$LOCATION" ]; then
  echo "ERROR: resource group $RG already exists in $RG_LOC. Delete it (az group delete -n $RG --yes) or set RG=another-name"
  exit 1
fi

# c) A free Container Apps environment slot. Student subscriptions allow ONE environment in the
#    whole subscription (MaxNumberOfEnvironmentsInSubExceeded), on top of a per-region quota.
#    The per-region usages API doesn't show the subscription-wide limit, so count environments directly.
MAX_ENVS="${MAX_ENVS:-1}"
if az containerapp env show -g "$RG" -n "$ENV_NAME" -o none 2>/dev/null; then
  echo "  environment $ENV_NAME already exists in $RG; it will be reused"
else
  EXISTING_ENVS=$(az containerapp env list --query "[].[name, resourceGroup, location]" -o tsv) \
    || { echo "ERROR: could not list Container Apps environments (is 'az login' still valid?)"; exit 1; }
  ENV_COUNT=$(grep -c . <<< "$EXISTING_ENVS" || true)
  echo "  Container Apps environments in this subscription: $ENV_COUNT (limit $MAX_ENVS; set MAX_ENVS if yours is higher)"
  if [ "$ENV_COUNT" -ge "$MAX_ENVS" ]; then
    echo "ERROR: no free environment slot. Existing (name, resource group, region):"
    sed 's/^/  /' <<< "$EXISTING_ENVS"
    echo "Delete one (an environment being deleted still counts until it's gone), or reuse it."
    exit 1
  fi
  #  ...and the per-region quota. "[?...].[usage, limit]" is a list of rows, so tsv prints ONE line.
  QUOTA=$(az rest --method get -o tsv \
    --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.App/locations/$LOCATION/usages?api-version=2024-03-01" \
    --query "value[?name.value=='ManagedEnvironmentCount'].[usage, limit]")
  read -r ENV_USED ENV_LIMIT <<< "$(tr '\t' ' ' <<< "$QUOTA")"
  if ! [[ "$ENV_USED" =~ ^[0-9]+$ && "$ENV_LIMIT" =~ ^[0-9]+$ ]]; then
    echo "ERROR: could not read the Container Apps quota for $LOCATION (got: '$QUOTA')"
    exit 1
  fi
  echo "  Container Apps environments in $LOCATION: $ENV_USED of $ENV_LIMIT used"
  if [ "$ENV_USED" -ge "$ENV_LIMIT" ]; then
    echo "ERROR: no free Container Apps environment slot in $LOCATION. Pick another allowed region."
    exit 1
  fi
fi

# d) Globally unique names still free (or already ours from an earlier run).
[ "$(az storage account check-name -n "$STORAGE" --query nameAvailable -o tsv)" = "true" ] \
  || az storage account show -g "$RG" -n "$STORAGE" -o none 2>/dev/null \
  || { echo "ERROR: storage name $STORAGE is taken; choose another SUFFIX"; exit 1; }
[ "$(az acr check-name -n "$ACR" --query nameAvailable -o tsv)" = "true" ] \
  || az acr show -g "$RG" -n "$ACR" -o none 2>/dev/null \
  || { echo "ERROR: registry name $ACR is taken; choose another SUFFIX"; exit 1; }
echo "  Docker running, region allowed, quota free, names available"

step "1/9 Resource providers"
for ns in Microsoft.App Microsoft.OperationalInsights Microsoft.ContainerRegistry Microsoft.Storage Microsoft.ManagedIdentity; do
  az provider register --namespace "$ns" -o none
done

step "2/9 Resource group"
az group create -n "$RG" -l "$LOCATION" --tags "$TAGS" -o none

step "3/9 Storage account (LRS, HTTPS only, no anonymous access, no shared keys)"
az storage account create -g "$RG" -n "$STORAGE" -l "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 --https-only true --min-tls-version TLS1_2 \
  --allow-blob-public-access false --allow-shared-key-access false \
  --tags "$TAGS" -o none
STORAGE_ID=$(az storage account show -g "$RG" -n "$STORAGE" --query id -o tsv)
# Queues and container through Azure Resource Manager (control plane), so no storage keys are needed.
for q in sim-jobs sim-jobs-poison; do
  az rest --method put -o none \
    --url "https://management.azure.com$STORAGE_ID/queueServices/default/queues/$q?api-version=2023-05-01" \
    --body '{}'
done
az storage container-rm create --storage-account "$STORAGE" -g "$RG" -n results --public-access off -o none

step "4/9 Container registry (Basic, Tenant Reuse DNS label, admin user off)"
ACR_FLAGS=()
ACR_HELP=$(az acr create --help 2>/dev/null)
grep -q -- "--dnl-scope" <<< "$ACR_HELP" && ACR_FLAGS+=(--dnl-scope TenantReuse) \
  || echo "  (this az version has no --dnl-scope; run 'az upgrade' for subdomain-takeover protection)"
grep -q -- "--role-assignment-mode" <<< "$ACR_HELP" && ACR_FLAGS+=(--role-assignment-mode rbac)
az acr create -g "$RG" -n "$ACR" -l "$LOCATION" --sku Basic --admin-enabled false \
  "${ACR_FLAGS[@]}" --tags "$TAGS" -o none
ACR_ID=$(az acr show -g "$RG" -n "$ACR" --query id -o tsv)
LOGIN_SERVER=$(az acr show -g "$RG" -n "$ACR" --query loginServer -o tsv)

step "5/9 Build and push image $LOGIN_SERVER/sweepline-worker:$TAG"
az acr login -n "$ACR" -g "$RG"
docker build --build-arg SIM_REF="$SIM_REF" -t "$LOGIN_SERVER/sweepline-worker:$TAG" .
docker push "$LOGIN_SERVER/sweepline-worker:$TAG"

step "6/9 Log Analytics workspace (0.1 GB/day cap)"
az monitor log-analytics workspace create -g "$RG" -n "$WORKSPACE" -l "$LOCATION" \
  --quota 0.1 --retention-time 30 --tags "$TAGS" -o none

step "7/9 Managed identity and least-privilege roles"
az identity create -g "$RG" -n "$IDENTITY" -l "$LOCATION" --tags "$TAGS" -o none
PRINCIPAL=$(az identity show -g "$RG" -n "$IDENTITY" --query principalId -o tsv)
assign() {  # role, scope, principal, type
  az role assignment create --role "$1" --scope "$2" \
    --assignee-object-id "$3" --assignee-principal-type "$4" -o none --only-show-errors
}
assign "AcrPull"                        "$ACR_ID"     "$PRINCIPAL" ServicePrincipal
assign "Storage Queue Data Contributor" "$STORAGE_ID" "$PRINCIPAL" ServicePrincipal
assign "Storage Blob Data Contributor"  "$STORAGE_ID" "$PRINCIPAL" ServicePrincipal
# You (the deployer) can submit jobs and read results with --auth-mode login, since keys are off.
assign "Storage Queue Data Contributor" "$STORAGE_ID" "$ME" User
assign "Storage Blob Data Reader"       "$STORAGE_ID" "$ME" User
echo "Waiting 60 s for role assignments to take effect..."
sleep 60

step "8/9 Container Apps environment and job"
bash "$(dirname "$0")/container-apps.sh"

if [ "$SMOKE_TEST" = "1" ]; then
  step "9/9 Smoke test: one real job end to end"
  az storage message put --account-name "$STORAGE" --auth-mode login --queue-name sim-jobs \
    --content '{"case":"reference","seed":1000}' -o none --only-show-errors
  BLOB="${SIM_REF:0:7}/reference/1000.json"
  echo "  queued reference/1000; waiting for results/$BLOB (first run includes the image pull)..."
  for i in $(seq 1 48); do
    EXISTS=$(az storage blob exists --account-name "$STORAGE" --auth-mode login -c results -n "$BLOB" \
               --query exists -o tsv --only-show-errors 2>/dev/null || true)
    if [ "$EXISTS" = "true" ]; then
      echo "PASS: result stored at results/$BLOB after ~$((i * 10)) s"
      break
    fi
    if [ "$i" = 48 ]; then
      echo "FAIL: no result after 8 minutes. Check: az containerapp job execution list -g $RG -n $JOB_NAME -o table"
      exit 1
    fi
    sleep 10
  done
fi

echo
echo "Deployed. Delete everything with:  az group delete -n $RG --yes"
