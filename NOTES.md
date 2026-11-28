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

### Step 3 (next): the worker

The container must fetch its own job from the queue instead of taking `-e CASE=...`: claim a message, validate it, skip if the result exists, run, upload create-only, delete the message. Tested locally against Azurite before any Azure resources are created.
