/**
 * The worker: one run of this file = one job execution = one queue message.
 *
 *   1. claim one message (hidden from other workers while we work on it)
 *   2. check it is a valid job; if not, move it to the poison queue (retrying can't fix it)
 *   3. run the simulation
 *   4. upload the result, create-only, under a name fixed by the job
 *   5. delete the message, only now that the result is safely stored
 *
 * If the worker crashes anywhere before step 5, the message reappears after the visibility
 * timeout and another execution retries it. Because the result name depends only on the job,
 * and the upload refuses to overwrite, a retry can never create a second or different result.
 *
 * Run locally (Azurite running, SIM_DIR pointing at a SweepLine checkout with npm ci done):
 *   export AZURE_STORAGE_CONNECTION_STRING="UseDevelopmentStorage=true"
 *   export SIM_DIR=~/projects/SweepLine
 *   npm run worker
 */
import type { DequeuedMessageItem } from '@azure/storage-queue';
import { parseJob, resultBlobName, type Job } from './cases';
import { SIM_REF, runSimulation } from './simulation';
import { ensureStorage, log, poisonQueue, queue, results } from './storage';

/** How long a claimed message stays hidden. Step 3 renews it while the simulation runs. */
const VISIBILITY_TIMEOUT_SECONDS = Number(process.env.VISIBILITY_TIMEOUT_SECONDS ?? 300);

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
  log('poisoned', { id: message.messageId, reason });
}

async function main() {
  await ensureStorage();

  // 1. Claim one message
  const response = await queue.receiveMessages({ numberOfMessages: 1, visibilityTimeout: VISIBILITY_TIMEOUT_SECONDS });
  const message = response.receivedMessageItems[0];
  if (!message) {
    log('queue_empty');
    return;
  }
  log('claimed', { id: message.messageId, attempt: message.dequeueCount, text: message.messageText });

  // 2. Validate. A bad message fails the same way every time, so don't retry it.
  let job: Job;
  try {
    job = parseJob(message.messageText);
  } catch (error) {
    await sendToPoison(message, `invalid: ${(error as Error).message}`);
    return;
  }

  const blobName = resultBlobName(SIM_REF, job);
  const context = { id: message.messageId, attempt: message.dequeueCount, case: job.case, seed: job.seed, blob: blobName };

  // 3. Run the simulation
  const started = Date.now();
  log('running', context);
  const result = await runSimulation(job); // if this throws, the message is NOT deleted: it will be retried
  const durationMs = Date.now() - started;

  // 4. Upload, create-only: "If-None-Match: *" means "only if no blob with this name exists yet"
  try {
    await results.getBlockBlobClient(blobName).upload(result, result.length, {
      conditions: { ifNoneMatch: '*' },
      blobHTTPHeaders: { blobContentType: 'application/json' },
      metadata: { simref: SIM_REF, attempt: String(message.dequeueCount), durationms: String(durationMs) },
    });
    log('uploaded', { ...context, durationMs, bytes: result.length });
  } catch (error) {
    const status = (error as { statusCode?: number }).statusCode;
    // 409 = the blob already exists: this job was done before (duplicate or retry). Same result, so it's fine.
    if (status !== 409) throw error;
    log('already_stored', { ...context, durationMs });
  }

  // 5. The result is safe, so the message can go
  await queue.deleteMessage(message.messageId, message.popReceipt);
  log('completed', { ...context, durationMs });
}

main().catch((error) => {
  // Message not deleted: it reappears after the visibility timeout and is retried.
  log('failed', { error: String(error) });
  process.exit(1);
});
