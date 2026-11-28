/**
 * The worker: one run of this file = one job execution = one queue message.
 *
 * STEP 1 (yours): the same as your CLI experiment, in code.
 *   1. receive one message, hiding it for 30 seconds
 *   2. if there is none, log "queue_empty" and stop
 *   3. log what you got: its id, dequeueCount and text
 *   4. delete it, using its id and popReceipt
 *   5. log "deleted"
 *
 * Useful calls on `queue` (it's a QueueClient from @azure/storage-queue):
 *   await queue.receiveMessages({ numberOfMessages: 1, visibilityTimeout: 30 })
 *       → returns { receivedMessageItems: [...] }; each item has
 *         messageId, popReceipt, dequeueCount, messageText
 *   await queue.deleteMessage(messageId, popReceipt)
 *
 * Run it (Azurite running, connection string exported):
 *   npm run worker
 */
import { ensureStorage, log, queue } from './storage';

async function main() {
  await ensureStorage();

  // TODO step 1: your code here

  log('done');
}

main().catch((error) => {
  log('fatal', { error: String(error) });
  process.exit(1);
});
