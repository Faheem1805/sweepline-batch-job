# SweepLine Batch on Azure

Event-driven batch processing on Microsoft Azure. Simulation jobs are submitted to a queue, run in containers that start only when there is work, and write their results to cloud storage. The system stays correct when jobs fail, retry or arrive twice.

> Status: running in Azure, keyless, with every failure scenario from the brief tested on the live system. Remaining: architecture diagram, cost report and full deploy script.

## The workload

The jobs are runs of the [SweepLine](https://github.com/bilal-feroz/SweepLine) simulation, a digital twin of a jellyfish diversion system for a coastal plant's cooling intake. One run takes a scenario (`case`) and a random `seed`, simulates three hours, and writes a 4 KB JSON result.

| Measured locally | |
|---|---|
| Time per run | ~66 s (in the container) |
| CPU | 1 core (single-threaded) |
| Memory | ~104 MB |
| Output | 4 KB JSON |
| Deterministic | Yes: same `case` + `seed` gives byte-identical output |

A full study of 14 scenarios × 200 seeds is 2,800 runs, about 51 CPU-hours: roughly 5 hours on a laptop, or about 30 minutes on 100 parallel containers in Azure.

Details: [NOTES.md](NOTES.md).

## Architecture

```mermaid
flowchart LR
    U([Submit jobs<br/>az / script]) -->|"{case, seed}"| Q[(Storage Queue<br/>sim-jobs)]
    Q -.->|queue length<br/>every 30 s| S{{KEDA scale rule}}
    S -->|1 execution<br/>per message| J
    R[(Container Registry<br/>sweepline-worker:commit)] -->|image pull| J
    subgraph ENV [Container Apps environment · Consumption profile]
        J[Job execution<br/>worker + simulation<br/>1 vCPU / 2 GiB]
    end
    J -->|claim · renew · delete| Q
    J -->|invalid or 3 failures| P[(Poison queue<br/>sim-jobs-poison)]
    J -->|create-only upload| B[(Blob Storage<br/>results/sim-version/case/seed.json)]
    J -->|JSON log lines| L[(Log Analytics<br/>KQL)]
    I[/Managed identity<br/>id-sweepline/] -. AcrPull .-> R
    I -. Queue Data Contributor .-> Q
    I -. Blob Data Contributor .-> B
```

1. A job is a small queue message: `{"case": "storm", "seed": 1000}`.
2. Every 30 s the **KEDA scale rule** reads the queue length and starts one **job execution** per waiting message (up to 10 at once). With an empty queue, nothing runs and nothing is billed.
3. Each execution pulls the image, **claims one message**, validates it, runs the simulation, **uploads the result create-only**, and only then deletes the message.
4. **One user-assigned managed identity** (`id-sweepline`) is used for the image pull, the scale rule and the worker. There are no keys, passwords or connection strings anywhere.

| Service | Role |
|---|---|
| Azure Container Registry (Basic) | Stores the worker image, tagged with the git commit |
| Azure Container Apps Jobs (event-driven, Consumption) | Runs one container per queued job, scaling on queue length, scale to zero |
| Azure Storage Queue | Holds pending jobs; failed ones reappear for retry; a separate poison queue keeps bad ones |
| Azure Blob Storage | Stores each result under a deterministic name |
| User-assigned managed identity + RBAC | AcrPull and Storage Data roles only (least privilege) |
| Log Analytics | Structured worker logs, queried with KQL |

The first deployment was built in the Azure Portal (documented in [NOTES.md](NOTES.md#azure-phase-4)) and then codified as Azure CLI scripts.

## Deploy

```bash
az login
SUFFIX=fa03 LOCATION=uaenorth bash infra/deploy.sh   # SUFFIX makes storage/registry names globally unique
```

[`infra/deploy.sh`](infra/deploy.sh) creates everything from scratch: resource group, storage (queues and results container), registry, image build and push, Log Analytics, the managed identity with its three roles, then the Container Apps environment and job ([`infra/container-apps.sh`](infra/container-apps.sh)). It starts with **pre-flight checks** that stop before anything is created: Docker running, region allowed by the subscription's region policy, no resource-group region clash, a free Container Apps environment slot (student subscriptions allow one in the whole subscription), names available and finishes with a **smoke test** that queues one real job and waits for its result.

**Verified:** a from-scratch run in UAE North on 29 November 2026 created all six resources and passed the smoke test, with the result stored about 120 s after the job was queued. Azure returned a transient `InternalServerError` on job creation, and the script's built-in retry handled it. This scripted deployment is now the live system.

The scripted deployment goes one step further than the Portal one: **storage account keys are disabled**. Queues and the container are created through Azure Resource Manager, the job uses its managed identity, and you submit jobs with your own Microsoft Entra login:

```bash
az storage message put --account-name stsweeplinefa03 --auth-mode login \
  --queue-name sim-jobs --content '{"case":"storm","seed":1000}'
```

Remove everything with `az group delete -n rg-sweepline-fa03 --yes`.

## Reliability

Azure Storage Queues deliver each message **at least once**, so the worker is built to be safe when a job runs twice or fails part-way:

- **Idempotent results:** each result's name comes from the job (`<sim-version>/<case>/<seed>.json`), the simulation is deterministic, and the upload is create-only. A retry or duplicate can never produce a second or different result.
- **Delete last:** the message is removed only after the result is stored, so a crash at any point means a retry, never a lost job.
- **Retries with back-off:** transient failures retry after 30 s, 60 s, 120 s; after 3 attempts the message goes to a poison queue with the reason.
- **Invalid requests** go straight to the poison queue, without retrying.
- **Claim renewal:** long runs keep their message hidden, so a second worker doesn't start the same job.

All of this is covered by an automated failure-test script, passing 19 of 19 checks locally ([docs/local-failure-tests.md](docs/local-failure-tests.md)), and was repeated on the live Azure system:

| Test in Azure | Result |
|---|---|
| 10 jobs at once | All succeeded, up to 9 containers in parallel, **~4.9× faster** than one after another |
| Duplicate submission | Skipped in 15 ms, no second run |
| Invalid requests (3 kinds) | Poison queue on the first attempt, with the reason |
| Crash on every attempt | 3 attempts with 30/60/120 s back-off, then poison queue |
| Upload fails once | Succeeded on attempt 2 |
| Crash after upload, before delete | Redelivered ~5 min later, recognised as done, one result |

Details and timelines: [NOTES.md](NOTES.md#failure-tests-in-azure-phase-6).

## Cost

Prices are UAE North pay-as-you-go retail (Azure Retail Prices API, November 2026).

**Per job** (1 vCPU, 2 GiB, ~63 s):

| Meter | Rate | Per job |
|---|---|---|
| vCPU, active | $0.000024 per vCPU-second | 63 vCPU-s → $0.00151 |
| Memory | $0.000003 per GiB-second | 126 GiB-s → $0.00038 |
| **Total** | | **~$0.0019 per job, ~$1.89 per 1,000 jobs** |

Container Apps includes a monthly free grant of 180,000 vCPU-seconds and 360,000 GiB-seconds per subscription, which covers **~2,850 jobs a month at no cost**. The full 2,800-run study (14 scenarios × 200 seeds) fits inside it.

**Fixed costs** (whether or not jobs run):

| Item | Cost |
|---|---|
| Container Registry, Basic | $0.1666/day (~$5/month): the only fixed cost |
| Container Apps environment | $0: Consumption profile only, with no Dedicated profiles, VNet, private endpoints or maintenance windows, so no environment management fee |
| Storage, queues, Log Analytics | Cents: results are 4 KB each; Log Analytics has a 0.1 GB/day cap as a safety net |

**Actual spend so far:** about **$0.08** for the whole build and all tests (almost all of it the registry's daily fee). Compute stayed inside the free grant.

**Why 1 vCPU and not 0.5:** the simulation is single-threaded, so half a vCPU roughly doubles the run time. Cost per job is about the same either way, but results arrive twice as fast with 1 vCPU.

**Cost controls:** a $10/month budget with alerts, scale to zero, `max-executions` capping parallelism, and deleting the resource group (`rg-sweepline-fa03`) removes every resource at once.

## Project phases

- [x] 1. Workload analysis
- [x] 2. Design
- [x] 3. Worker and container, tested locally
- [x] 4. Azure resources (Portal + CLI script for the environment and job)
- [x] 5. Queue trigger and managed identity (keyless end to end)
- [x] 6. Failure tests (locally and in Azure)
- [x] 7. Documentation, cost report and a one-command deploy script, verified by a from-scratch redeploy
