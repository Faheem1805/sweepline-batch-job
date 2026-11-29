# SweepLine Azure Batch: Phase 1 Notes

Phase 1 goal: understand the workload before designing the cloud system around it.

## Why this project

This is my third cloud project. The first two (UniPath on Azure, and UniPath on Azure with Terraform) were VM-based: one long-running server, deployed, backed up and rebuilt. This one is different on purpose. It is **serverless and event-driven**: no VM to manage, containers start only when there is work, and the system has to stay correct when jobs fail or run twice.

New skills this project adds:

| Area | New for me |
|---|---|
| Compute | Azure Container Apps Jobs (event-triggered, scale to zero) |
| Images | Azure Container Registry, building and pushing images |
| Messaging | Azure Storage Queues, visibility timeouts, poison messages |
| Reliability | Retries, idempotency under at-least-once delivery |
| Identity | Managed identity + RBAC data roles instead of keys |
| Monitoring | Log Analytics and KQL queries over job logs |

## Environment

- Windows with WSL Ubuntu, Docker Desktop (WSL integration), Azure CLI
- WSL resources: about 7.6 GB RAM visible
- CPU cores visible to WSL: **12** (confirmed: `git` reports "using up to 12 threads"; `top` showed one busy process as 8.3% of total CPU)
- Project paths: `~/projects/SweepLine` (simulation) and `~/projects/sweepline-batch-job` (this repo)
  - Moved off `/mnt/c`, where every file access goes through the Windows file bridge. Copying `node_modules` from there took minutes; `rsync` without it took 2 s, and `npm ci` in `~` took 15 s.

## The workload

The simulation entrypoint is `scripts/study-case.ts`:

```bash
node --import tsx scripts/study-case.ts case=<case> seed=<seed> out=<file.json>
```

### 1. Inputs

| Input | Meaning | Valid values |
|---|---|---|
| `case` | Which scenario to simulate | `reference`, `single`, `moon`, `deep`, `fouled`, `storm`, `tide`, `tear`, `tearSingle`, `tearBusy`, `tearBusySingle`, `leak10`, `leak10Single`, `pumps`, `debris`, `overload` |
| | Sensitivity runs | `sens:<param>:<low\|high>`, where param is `slide`, `leak`, `snag`, `swim` or `flow` |
| `seed` | Random seed for the bloom | Any integer |
| `out` | Where to write the result | A file path |

Each run simulates 3 hours of plant time, with and without SweepLine, for the same bloom.

The existing local batch runner, `scripts/study-all.sh`, runs 28 cases 15 at a time with `xargs -P 15`. That is the job this project moves to Azure.

### 2. Output

- One JSON file per run
- Size: **4.0 KB** (`ls -lh ref.json`)
- Fields: the case name, the seed, the "with" and "without SweepLine" screen loads, the amount collected and released, and a time series.

What this means for Azure: results are tiny, so storage cost is negligible. 10,000 results is about 40 MB in Blob Storage.

### 3. Run time and resources

| Measure | Result |
|---|---|
| Wall-clock time per case | **2 min 38 s** (`real 2m37.776s`), run from `/mnt/c` |
| `user` vs `real` time | 2m39s vs 2m38s, nearly equal, so the job is **single-threaded** |
| CPU in `top` | One `node` process at **100%**, so it uses **1 core** |
| Memory in `top` | About **104 MB** resident (RES 106096 KB) |

What this means for Azure: each job container needs only about **1 vCPU and 0.5 to 1 GB of RAM**. Parallelism comes from running many containers, not from making one container bigger.

### 4. Determinism

**Confirmed deterministic.** The same input run twice gave byte-identical files:

```
62c35700287b66b8b947ae229874e1bf6a47ed92bcd51a9506dfa0c41de728be  ref.json
62c35700287b66b8b947ae229874e1bf6a47ed92bcd51a9506dfa0c41de728be  ref2.json
```

The same hash also came out on a different Linux machine, so the result depends only on `case` and `seed`, not on the machine. A container in Azure should produce exactly this hash for `reference` / `1000`. That gives a ready-made test that the cloud version is correct.

Why it matters: if the same input always produces the same bytes, a retried or duplicated job cannot produce a *conflicting* result. At worst it produces an identical copy, which the storage layer can then refuse to write twice.

### 5. Bad input

```
TypeError: Cannot read properties of undefined (reading 'over')
    at scripts/study-case.ts:130:5
exit code: 1
```

What happened: the script looks up the case name in its table of scenarios, gets nothing back, then crashes trying to read its settings. It does not say "unknown case". It just fails with a generic error.

What this means for the design:
- **Retrying can never fix it.** The same input will crash the same way every time.
- **The exit code doesn't tell us why.** A bad case exits with `1`, the same code a real crash or a timeout would give. The worker can't look at the exit code and decide whether to retry.
- **So the worker must validate the message before running the simulation**, against the list of valid cases above. Invalid messages go straight to a **poison queue** with the reason attached. Only failures *after* validation (crashes, timeouts, storage errors) get retried.

Two kinds of failure:

| Kind | Example | Action |
|---|---|---|
| Permanent | Unknown case, missing seed, not valid JSON | Poison queue immediately, no retry |
| Transient | Container killed, Blob upload error, timeout | Retry with a limit; poison after N attempts |

## Local cost estimate

Target study: 14 scenarios × 200 seeds = **2,800 runs** at **66 s** each (the container time, see Phase 3).

```
cpu time   = 2,800 × 66 s            = 184,800 s ≈ 51 CPU-hours
laptop     = 184,800 s ÷ 10 parallel ≈ 18,480 s  ≈ 5.1 hours   (laptop unusable meanwhile)
cloud      = 2,800 ÷ 100 containers  = 28 waves × 66 s ≈ 31 minutes
```

So the study goes from about **5 hours** on the laptop to about **half an hour** in the cloud, while the laptop stays free. The cloud bill is for the same 51 CPU-hours either way: more containers make it faster, not more expensive.

10 parallel = 12 cores minus 2 left for the system. Azure vCPUs may be slower than the laptop's, so the cloud figure is re-measured in Phase 4.

## Design (Phase 2)

### 1. Queue message

A message carries only what identifies the job:

```json
{ "case": "storm", "seed": 1000 }
```

The output location is **not** in the message. If the submitter chose the path, two jobs could write to the same file, or a bad message could write anywhere in storage. The worker decides the path with a fixed rule (below).

### 2. Result naming (idempotency key)

```
results/<sim-version>/<case>/<seed>.json      e.g. results/dab316d/storm/1000.json
```

- `case` + `seed` makes each result unique.
- The simulation is deterministic, so the same job always produces the same file under the same name. A retried or duplicated job cannot create a second, different result.
- `sim-version` is the SweepLine commit the image was built from, so results from a newer simulation never mix with old ones.
- The upload is **create-only**: if the blob already exists, the write is refused and the job counts as already done.

### 3. Failures and retries

| Kind | Example | Action |
|---|---|---|
| Permanent | Unknown case, missing seed, not valid JSON | Poison queue immediately, no retry |
| Transient | Container killed, Blob upload error, timeout | Retry, up to **3 attempts**, then poison queue |

Why 3 attempts: a transient fault (a restart, a network blip) normally clears on the first retry. If a job fails three times in a row, it is probably not transient, and each extra attempt wastes about 158 s of compute. The worker checks the message's dequeue count: on the 4th delivery it moves the message to the poison queue with the reason attached.

### 4. Visibility timeout

- Starting value: **300 s**.
- A run took 158 s on the laptop. On a smaller Azure container (for example 0.5 vCPU) it could take about twice as long, so 200 s would leave too little headroom.
- While the simulation runs, the worker **renews the timeout about every 60 s**, so a slow run never makes the message reappear mid-job.
- If the timeout did expire, a second container would run the same job. The result would still be correct (create-only upload with the same name), but the compute would be paid twice. Renewing prevents that waste.

To confirm in Phase 4: the run time inside the real Azure container, and the job's replica timeout (it must be longer than the slowest run).

## Container (Phase 3)

### Step 1: an image that runs one case

`Dockerfile` builds `node:22-slim` + git, fetches SweepLine at the pinned commit `dab316d`, runs `npm ci`, and runs one case taken from environment variables:

```bash
docker build -t sweepline-sim .
docker run --rm -e CASE=reference -e SEED=1000 -v "$PWD/out:/out" sweepline-sim
```

| Check | Result |
|---|---|
| Output | `out/reference-1000.json` |
| Hash | `62c35700…728be`, **identical** to the laptop run and to a run on another machine |
| Run time | **66 s** (`real 1m6.4s`) |

Why 66 s and not the 158 s measured in Phase 1: the Phase 1 runs were from `/mnt/c`. The simulation loads hundreds of TypeScript files through `tsx` at start-up, and every file read crossed the Windows file bridge. Inside the container the code is on Linux's own filesystem.

Note on `time docker run`: `user` and `sys` (0.03 s) only measure the `docker` command waiting, not the container's work, which runs in a separate process. Only `real` is meaningful here.

Design points:
- `ARG SIM_REF` (build time only) pins the simulation version; it is copied into `ENV SIM_REF` so the running container knows its version for result naming.
- `ENV CASE` / `SEED` are how Container Apps will pass settings in.
- Cleaning the apt cache in the same `RUN` keeps that image layer small.

### Step 2: how a Storage Queue behaves (tested locally)

Tested with the Azure CLI against **Azurite**, Microsoft's Azure Storage emulator, running in Docker on ports 10000 (Blob) and 10001 (Queue). No Azure account needed.

```bash
docker run --rm -p 10000:10000 -p 10001:10001 mcr.microsoft.com/azure-storage/azurite
export AZURE_STORAGE_CONNECTION_STRING="UseDevelopmentStorage=true"
az storage queue create --name sim-jobs
az storage message put  --queue-name sim-jobs --content '{"case":"storm","seed":1000}'
```

| Step | `dequeueCount` | What happened |
|---|---|---|
| `put`, then `peek` twice | 0 | `peek` only looks: the message stays visible and is not claimed |
| `get --visibility-timeout 30` | 1 | Claimed. Returns a `popReceipt` (the key needed to delete it) and hides it until `timeNextVisible` |
| `peek` straight after | `[]` | Invisible to everyone else while claimed |
| `peek` after 31 s | 1 | **Back in the queue**: what a worker crash looks like. Ready to retry |
| `get` again | 2 | Attempt counter goes up on every claim: the worker uses this for the 3-attempt limit |
| `delete` with the current `popReceipt` | | Gone for good; the other message in the queue was untouched |

Findings that shape the worker:
- **Delete only after the result is safely stored.** Until the delete, a crash just means the message comes back.
- **`get` returned the oldest message first**, but Storage Queues only promise roughly first-in, first-out. Fine here: every job is independent.
- **Messages expire after 7 days by default** (`expirationTime`), silently, with no error and no poison queue. Workers drain the queue in minutes, but a paused system would lose jobs. Use `--time-to-live -1` if jobs may wait longer.
- **The pop receipt changes on every claim.** A slow worker whose timeout ran out can no longer delete a message another worker has since claimed. The worker must use its *latest* receipt after extending the timeout.

Tooling lessons:
- The **Windows** Azure CLI was being run from WSL (`which az` showed a `/mnt/c/...` path). Windows programs don't see Linux environment variables, so the connection string was ignored. Installed the Linux CLI in Ubuntu (`/usr/bin/az`).
- `--query "[].[id,popReceipt]" -o tsv` prints both values on one line, so `read ID POP` can split them. `[0].[id,popReceipt]` prints them on separate lines and leaves `POP` empty. Always `echo` variables before using them.

### Step 3: the worker

`src/worker.ts`: one run = one job execution = one queue message.

1. Claim one message, hidden from other workers for 300 s
2. More than 3 attempts already? Move it to the poison queue
3. Invalid (not JSON, unknown case, bad seed, extra fields)? Poison queue straight away
4. Result already stored? Delete the message and stop, without re-running
5. Run the simulation, renewing the claim every 100 s while it runs (`src/lease.ts`)
6. Upload create-only (`If-None-Match: *`); a 409 means another execution stored the identical result first
7. Delete the message, with the latest pop receipt

Any failure in 5–7 leaves the message in the queue, hidden for 30 s, then 60 s, then 120 s, so it comes back for a retry.

Supporting files: `src/cases.ts` (valid cases, message parsing, result naming), `src/simulation.ts` (runs the simulation as a child process, 15-minute timeout), `src/storage.ts` (connection by connection string locally or managed identity in Azure, JSON logging).

**Failure tests:** `scripts/failure-tests.sh` runs every scenario from the brief against Azurite with the real simulation. **19 of 19 checks pass** (output in `docs/local-failure-tests.md`):

| # | Scenario | Outcome |
|---|---|---|
| 1 | Normal job | Stored, same hash as the laptop |
| 2 | Same job submitted again | Skipped without re-running |
| 3 | Invalid request | Poison queue, never retried |
| 4 | Crash on every attempt | 3 failures with growing waits, poisoned on the 4th delivery |
| 5 | Upload fails once | Stored by attempt 2 |
| 6 | Crash after upload, before delete | Redelivery recognised as done; one result |
| 7 | Run longer than the visibility timeout | Claim renewed; no second worker started it |
| 8 | Three jobs at once, two identical | Both copies ran; one upload won, the other got 409; one result |

Test 8 shows why both safeguards are needed: the "already stored?" check saves compute, but two workers can pass it at the same moment, so the create-only upload is what actually guarantees one result.

Fault injection (`"inject": "crash"` etc. in a message) is only accepted when `ALLOW_FAULTS=1`, so it can't be triggered in normal use.

### Step 4: the worker in the image

The Dockerfile now installs the simulation in `/app/sim` and the worker in `/app/worker`, and the container runs the worker instead of taking `CASE`/`SEED`.

- Package files are copied before the code, so changing only `.ts` files reuses the cached `npm ci` layer (rebuild in seconds)
- `npm ci --omit=dev` leaves TypeScript out of the image; `tsx` is a runtime dependency
- Runs as the non-root `node` user

**Tested** against Azurite from inside the container:

```
claimed → running → uploaded (68 s, 4,043 bytes) → completed
dab316d/storm/4242.json
```

No `lease_renewed` lines: with a 300 s timeout the claim is renewed every 100 s, and this run finished in 68 s. Renewal was proven separately in failure test 7, with a 20 s timeout.

Problems hit on the way:
- **Inside a container, `127.0.0.1` is the container itself.** The worker reaches Azurite on the host through `host.docker.internal`.
- **403 `AuthenticationFailed`:** the Azurite account key in the connection string was wrong (typed from memory). Clocks were checked first, since a clock more than 15 minutes off gives the same error. Fix: copy keys from the source, never by hand. In Azure this whole class of error goes away with managed identity.
- The worker now logs Azure's status and error code (`"status":403,"azureCode":"AuthenticationFailed"`), not just "Unexpected status code".

**Phase 3 complete.**

## Azure (Phase 4)

Region: **UAE North** (West Europe was not accepting new customers for storage). Every resource is in `rg-sweepline`, tagged `project = sweepline-batch`. Budget: $10/month on the subscription, alerts at 25% and 50% (actual).

| Resource | Name | Notes |
|---|---|---|
| Storage account | `stsweeplinefa01` | StorageV2, **LRS** (results can be regenerated, so geo-redundancy isn't needed), HTTPS only, no anonymous access. Queues `sim-jobs`, `sim-jobs-poison`; container `results` (private) |
| Container registry | `acrsweeplinefa01` | Basic. Domain name label scope **Tenant Reuse** (`…-ggeehxfeduh4chbb.azurecr.io`) to prevent subdomain takeover after deletion. Admin user off. Image `sweepline-worker:998f9a6` (tagged with the git commit, not `latest`) |
| Log Analytics | `log-sweepline` | Daily cap 0.1 GB as a cost safety net |
| Managed identity | `id-sweepline` | User-assigned, so it exists (with permissions) before the job does |
| Environment | `cae-sweepline` | **WorkloadProfiles** mode, Consumption profile only |
| Job | `job-sweepline-worker` | Event trigger, polling 30 s, 0–10 executions, 1 vCPU / 2 Gi, replica timeout 900 s, platform retries **0** (the queue does the retries) |

Created with `infra/container-apps.sh` (environment and job); everything else in the Portal.

### Identity and permissions (least privilege)

| Role | On | Lets the job |
|---|---|---|
| AcrPull | the registry | pull the image, nothing else |
| Storage Queue Data Contributor | the storage account | claim, update and delete messages; scale rule reads queue length |
| Storage Blob Data Contributor | the storage account | check for and upload results |

`id-sweepline` is used for **all three** kinds of access: image pull (`--registry-identity`), the KEDA scale rule (`--scale-rule-identity`) and the worker itself (`AZURE_CLIENT_ID`). There are no keys, passwords or connection strings in the job. (Microsoft's tutorial uses a connection string for the scale rule.)

Data-plane vs control-plane: "Data" roles work with contents (messages, blobs). Plain Contributor could delete the storage account but couldn't read a message. Side effect: my own Owner account can't read the result blobs, because it has no data role.

### First run in Azure

```
20:57:30  claimed    attempt 1  {"case":"reference","seed":1000}
20:57:30  running    → dab316d/reference/1000.json
20:58:30  uploaded   60.2 s, 4,080 bytes
20:58:30  completed
```

Queued → running in ~22 s (30 s polling + container start). 60 s per run on 1 vCPU, the same as the laptop, so the cost estimate stands. Output size matches the local run of the same job.

### Problems hit, and fixes

| Problem | Cause | Fix |
|---|---|---|
| "Region not accepting new customers" | West Europe at capacity for this subscription type | Moved to UAE North; check region for every resource type first |
| Storage created as RA-GRS | Changing region in the Portal reset redundancy to its default | Changed to LRS in place; check Review + create every time |
| `invalid reference format` on `docker build` | `az` had a saved default resource group (`trial1`), so `az acr show` found nothing and `$LOGIN_SERVER` was empty | `az config unset defaults.group`; always pass `-g` |
| Role search empty / roles on wrong thing | Had created identities named after resources and opened IAM on the identity | One identity; assign roles on the **target** resource's IAM |
| ACR roles | Registries can be in ABAC mode, where AcrPull is ignored | Checked Properties → mode was RBAC, so AcrPull is right |
| Job deployment failed: "environment-level managed identity not supported on express environments" | The Portal defaulted the registry login to the environment's system identity, and new environments defaulted to **Express** mode | Used the CLI with `--registry-identity id-sweepline` |
| "Job resources are not supported on express environments" | `--enable-workload-profiles` still produced `environmentMode: Express`. Found by reading the resource's properties | `--environment-mode WorkloadProfiles` (containerapp extension); the script now refuses to continue on an Express environment |
| `InternalServerError` creating the job | Transient (same request succeeded on retry) | Retry; script made safe to rerun |

## Failure tests in Azure (Phase 6)

All run on 2026-11-29 against the live job. Timings and events come from the worker's own log lines in Log Analytics (`ContainerAppConsoleLogs_CL`).

### 1. Scale-out: 10 jobs at once
Queued `storm` seeds 2001–2010. All 10 succeeded, each in its own container.

| UTC | Event | Running at once |
|---|---|---|
| 09:48:00 | 1 claimed (first poll) | 1 |
| 09:48:30–39 | 7 claimed (second poll) | 8 |
| 09:48:59–49:00 | 1 done, 2 claimed (third poll) | 9 |
| 09:50:10 | last one done | 0 |

- Sum of run times: **631 s** (10.5 min) if run one after another
- Wall clock, first claim to last completion: **2 min 10 s** → **~4.9× faster**, up to 9 containers at once
- Run time per job unchanged under load: 58–74 s (mean ~63 s)

Why not 10×: queuing 10 messages one `az` command at a time took ~20 s, so the 30 s polls saw them in three waves (1, 7, 2). The overhead is fixed per batch (~30–60 s), not per job, so for thousands of jobs the speedup approaches the concurrency limit (`max-executions = 10`). Raising that limit is the lever for a bigger study.

### 2. Duplicate and invalid requests

| Message | Outcome | Time |
|---|---|---|
| `storm / 2001` (already done) | `duplicate_skipped`, no simulation | 15 ms |
| `{"case":"nonsense","seed":1}` | poisoned: `unknown case: "nonsense"` | 14 ms |
| `hello` | poisoned: `message is not valid JSON` | 14 ms |
| `{"case":"storm","seed":1,"out":"/x"}` | poisoned: `unknown field(s): out` | 16 ms |

All on attempt 1: bad input is never retried. The poison queue keeps each message with its reason for a person to inspect.

### 3. Crashes and retries (fault injection, `ALLOW_FAULTS=1` only during the test)

**3001, crash on every attempt:** failed at 11:24:09, 11:25:09, 11:26:09 (back-off 30 s, 60 s, 120 s), then **poisoned on the 4th delivery** at 11:28:10 with "failed 3 attempts". Observed gaps (60, 60, 121 s) are longer than the back-off because a hidden message is only picked up at the next 30 s poll plus container start.

**3002, upload fails once:** attempt 1 ran (62 s) and the upload failed; attempt 2 ran and **uploaded** at 11:27:12. No job lost.

**3003, crash after upload, before delete:** attempt 1 stored the result at 11:25:19 and died without deleting the message. The message reappeared at 11:29:47 when its 300 s visibility timeout ran out; attempt 2 found the result and logged **`duplicate_skipped`**. One result, no second simulation. This is the at-least-once case from the brief.

### Observation: executions that find nothing
8 executions logged `queue_empty` during these tests. The scale rule counts messages at each poll, but a new container starts ~20–30 s later, by which time another execution may have claimed the message. The worker exits cleanly (code 0, under a second), so the cost is a few seconds of compute. Normal for event-driven jobs, and the reason the worker checks for an empty queue first.

### Executions marked "Failed"
Deliberate crashes exit with code 1, so Azure shows those executions as Failed. Platform retries are 0, so the **queue** (visibility timeout + back-off + dequeue count) does all retrying, in one place.

## Deploy script (Phase 7)

`infra/deploy.sh` rebuilds the whole system in a new resource group, then runs a smoke test. Dry-run with fake `az`/`docker` commands before the real run: the happy path and four failure paths (blocked region, resource-group region clash, full region, unreadable quota) all behave as intended, and every failure stops before creating anything.

Platform limits found while writing it:

| Limit | Found how | Script behaviour |
|---|---|---|
| **Allowed regions policy** (`sys.regionrestriction`): only `germanywestcentral`, `denmarkeast`, `uaenorth`, `italynorth`, `polandcentral`. A separate policy blocks West Europe. Not shown by `az policy assignment list` on day one | First real run was refused in North Europe (`RequestDisallowedByAzure`); found with a Resource Graph query on `policyresources` | Reads the policy and refuses a disallowed region up front |
| **One Container Apps environment per region** (`ManagedEnvironmentCount` limit 1) | Read the `Microsoft.App/locations/<region>/usages` API | Checks for a free slot up front |
| **One Container Apps environment in the whole subscription** (`MaxNumberOfEnvironmentsInSubExceeded`). The per-region API showed 0 of 1 in Germany West Central, but creation still failed | The second real run, at step 8, after steps 1–7 had succeeded | Counts every environment in the subscription first. To redeploy, both old resource groups were deleted and the scripted deployment became the only one |
| A resource group can't change region | The failed North Europe run left an empty `rg-sweepline-fa02` there | Refuses to continue if the group exists elsewhere |
| `--query "[0].[a, b]" -o tsv` prints two lines, so `read` gets one value | Quota line printed `0 of  used` (blank limit). Same mistake as the `$POP` bug on day one | Uses `[?…].[a, b]` (a list of rows: one line) and validates both numbers |

### Verification run (29 November 2026)

`SUFFIX=fa03 LOCATION=uaenorth bash infra/deploy.sh`, starting with no Container Apps environment anywhere in the subscription:

- Pre-flight passed. Steps 1–7 created the resource group, storage (shared keys off), registry, image, Log Analytics workspace, identity and roles.
- Step 8: the environment was created in WorkloadProfiles mode. **Job creation returned `InternalServerError` (a transient Azure 500), and the script's retry after 20 s succeeded.** The same kind of 500 happened during the Portal build, which is why the retry was written.
- Step 9 smoke test: queued `reference/1000`; **PASS**, with `results/dab316d/reference/1000.json` stored after about 120 s. That includes the first-ever image pull and container cold start.
- Afterwards, `rg-sweepline-fa03` contains exactly six resources: storage, registry, workspace, identity, environment and job.

The original Portal-built system had already been deleted to free the subscription's single environment slot, so this scripted deployment is now the only, live one.
