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

_Diagram to come._

```
Submit cases → Azure Storage Queue → Container Apps Job (Docker image from ACR) → Blob Storage
                       ↑ retry / poison queue                ↓
                                     Log Analytics (KQL)
```

| Service | Role |
|---|---|
| Azure Container Registry | Stores the worker image |
| Azure Container Apps Jobs | Runs one container per queued job, scaling on queue length |
| Azure Storage Queue | Holds pending jobs; failed ones reappear for retry |
| Azure Blob Storage | Stores each result under a deterministic name |
| Managed identity + RBAC | One user-assigned identity for image pull, scale rule and worker: no keys anywhere |
| Log Analytics | Job logs, failures and run times |

Infrastructure is built and explored in the Azure Portal first, with every step screenshotted in [docs/](docs/). It is then codified as an Azure CLI script ([infra/deploy.sh](infra/deploy.sh)) and verified by redeploying from scratch into a separate resource group.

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

_To be filled in._

## Project phases

- [x] 1. Workload analysis
- [x] 2. Design
- [x] 3. Worker and container, tested locally
- [x] 4. Azure resources (Portal + CLI script for the environment and job)
- [x] 5. Queue trigger and managed identity (keyless end to end)
- [x] 6. Failure tests (locally and in Azure)
- [ ] 7. Documentation and cost report
