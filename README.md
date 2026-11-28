# SweepLine Batch on Azure

Event-driven batch processing on Microsoft Azure. Simulation jobs are submitted to a queue, run in containers that start only when there is work, and write their results to cloud storage. The system stays correct when jobs fail, retry or arrive twice.

> Status: in progress. Phases 1–2 done; Phase 3 (container) under way.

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
| Managed identity + RBAC | Access to the queue and storage without keys |
| Log Analytics | Job logs, failures and run times |

Infrastructure is built and explored in the Azure Portal first, with every step screenshotted in [docs/](docs/). It is then codified as an Azure CLI script ([infra/deploy.sh](infra/deploy.sh)) and verified by redeploying from scratch into a separate resource group.

## Reliability

_To be filled in: retries, poison queue, idempotency under at-least-once delivery, and the failure tests._

## Cost

_To be filled in._

## Project phases

- [x] 1. Workload analysis
- [x] 2. Design
- [ ] 3. Worker and container, tested locally
- [ ] 4. Azure resources (Portal, then CLI script verified by redeploy)
- [ ] 5. Queue trigger and managed identity
- [ ] 6. Failure tests
- [ ] 7. Documentation and cost report
