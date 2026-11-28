/**
 * The worker: one run of this file = one job execution = one queue message.
 *
 *   1. claim one message (hidden from other workers while we work on it)
 *   2. too many attempts already? move it to the poison queue
 *   3. check it is a valid job; if not, move it to the poison queue (retrying can't fix it)
 *   4. result already stored? (a duplicate, or a retry after a late crash) delete the message, done
 *   5. run the simulation, renewing the claim while it runs
 *   6. upload the result, create-only, under a name fixed by the job
 *   7. delete the message, only now that the result is safely stored
 *
 * If anything fails in 5–7, the message is NOT deleted. It is hidden for a back-off delay
 * (30 s, 60 s, 120 s...) and then reappears for another execution to retry.
 *
 * Run locally (Azurite running, SIM_DIR pointing at a SweepLine checkout with npm ci done):
 *   export AZURE_STORAGE_CONNECTION_STRING="UseDevelopmentStorage=true"
 *   export SIM_DIR=~/projects/SweepLine
 *   npm run worker
 */
import type { DequeuedMessageItem } from '@azure/storage-queue';
import { parseJob, resultBlobName, type Job } from './cases';
import { Lease } from './lease';
import { SIM_REF, runSimulation } from './simulation';
import { describeError, ensureStorage, log, poisonQueue, queue, results } from './storage';

/** How long a claimed message stays hidden; renewed every third of this while the job runs. */
const VISIBILITY_TIMEOUT_SECONDS = Number(process.env.VISIBILITY_TIMEOUT_SECONDS ?? 300);
/** Attempts before a message is given up on (the design decision in NOTES.md). */
const MAX_ATTEMPTS = Number(process.env.MAX_ATTEMPTS ?? 3);
/** First retry delay; doubles on each further attempt. */
const RETRY_BASE_SECONDS = Number(process.env.RETRY_BASE_SECONDS ?? 30);
/** Fault injection is for the failure tests only; never set this in normal use. */
const ALLOW_FAULTS = process.env.ALLOW_FAULTS === '1';

/** Moves a message to the poison queue with the reason attached, then removes the original. */
async function sendToPoison(message: DequeuedMessageItem, reason: string) {
  await poisonQueue.sendMessage(
    JSON.stringify({
      reason,
      originalText: message.messageText,
      messageId: message.messageId,
      attempts: message.dequeueCount,
      poisonedAt: new Date().toISOString(),
    }),
  );
  await queue.deleteMessage(message.messageId, message.popReceipt);
  log('poisoned', { id: message.messageId, attempt: message.dequeueCount, reason });
}

async function main(): Promise<number> {
  await ensureStorage();

  // 1. Claim one message
  const response = await queue.receiveMessages({ numberOfMessages: 1, visibilityTimeout: VISIBILITY_TIMEOUT_SECONDS });
  const message = response.receivedMessageItems[0];
  if (!message) {
    log('queue_empty');
    return 0;
  }
  const attempt = message.dequeueCount;
  log('claimed', { id: message.messageId, attempt, text: message.messageText });

  // 2. Retry budget used up: park it for a person to look at, instead of looping forever
  if (attempt > MAX_ATTEMPTS) {
    await sendToPoison(message, `failed ${MAX_ATTEMPTS} attempts`);
    return 0;
  }

  // 3. Validate. A bad message fails the same way every time, so don't retry it.
  let job: Job;
  try {
    job = parseJob(message.messageText, ALLOW_FAULTS);
  } catch (error) {
    await sendToPoison(message, `invalid: ${(error as Error).message}`);
    return 0;
  }

  const blobName = resultBlobName(SIM_REF, job);
  const blob = results.getBlockBlobClient(blobName);
  const context = { id: message.messageId, attempt, case: job.case, seed: job.seed, blob: blobName };

  // 4. Already done? Skip the work.
  if (await blob.exists()) {
    await queue.deleteMessage(message.messageId, message.popReceipt);
    log('duplicate_skipped', context);
    return 0;
  }

  const lease = new Lease(queue, message, VISIBILITY_TIMEOUT_SECONDS);
  lease.start();
  const started = Date.now();
  try {
    if (job.inject === 'crash') throw new Error('injected crash');

    // 5. Run the simulation
    log('running', context);
    const result = await runSimulation(job);
    const durationMs = Date.now() - started;

    // 6. Upload, create-only: "If-None-Match: *" means "only if no blob with this name exists yet"
    if (job.inject === 'fail-upload-once' && attempt === 1) throw new Error('injected upload failure');
    try {
      await blob.upload(result, result.length, {
        conditions: { ifNoneMatch: '*' },
        blobHTTPHeaders: { blobContentType: 'application/json' },
        metadata: { simref: SIM_REF, attempt: String(attempt), durationms: String(durationMs) },
      });
      log('uploaded', { ...context, durationMs, bytes: result.length });
    } catch (error) {
      // 409 = another execution stored this exact result first (two copies of one job ran at once).
      // The result is identical, so this counts as done.
      if ((error as { statusCode?: number }).statusCode !== 409) throw error;
      log('already_stored', { ...context, durationMs });
    }

    if (job.inject === 'crash-after-upload' && attempt === 1) {
      lease.stop();
      log('injected_crash_after_upload', context);
      return 1; // the message stays: when it comes back, step 4 must recognise the job as done
    }

    // 7. The result is safe, so the message can go
    await lease.delete();
    log('completed', { ...context, durationMs });
    return 0;
  } catch (error) {
    // Leave the message in the queue, hidden for a back-off delay, then it comes back for a retry.
    lease.stop();
    const retryInSeconds = RETRY_BASE_SECONDS * 2 ** (attempt - 1);
    await lease.hideFor(retryInSeconds);
    log('failed', { ...context, ...describeError(error), retryInSeconds, durationMs: Date.now() - started });
    return 1;
  } finally {
    lease.stop();
  }
}

main().then(
  (exitCode) => process.exit(exitCode),
  (error) => {
    // Something failed before a message was claimed (e.g. storage unreachable).
    log('fatal', describeError(error));
    process.exit(1);
  },
);
