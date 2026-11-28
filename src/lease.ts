/**
 * Keeps a claimed message hidden while the worker is busy with it.
 *
 * A claim hides the message for VISIBILITY_TIMEOUT seconds. A slow run could outlast that, and the
 * message would reappear for a second worker to start the same job. So while the simulation runs,
 * the lease pushes the timeout back every third of the timeout.
 *
 * Every update returns a NEW pop receipt and the old one stops working, so the worker must always
 * use `lease.popReceipt` (the latest) to delete the message.
 */
import type { DequeuedMessageItem, QueueClient } from '@azure/storage-queue';
import { log } from './storage';

export class Lease {
  popReceipt: string;
  private timer?: NodeJS.Timeout;

  constructor(
    private readonly queue: QueueClient,
    private readonly message: DequeuedMessageItem,
    private readonly timeoutSeconds: number,
  ) {
    this.popReceipt = message.popReceipt;
  }

  /** Start renewing in the background. */
  start() {
    const everyMs = Math.max(10, Math.floor(this.timeoutSeconds / 3)) * 1000;
    this.timer = setInterval(() => void this.hideFor(this.timeoutSeconds), everyMs);
  }

  stop() {
    clearInterval(this.timer);
  }

  /** Hide the message for `seconds` from now. Used to renew, and to set the wait before a retry. */
  async hideFor(seconds: number) {
    try {
      const reply = await this.queue.updateMessage(this.message.messageId, this.popReceipt, undefined, seconds);
      this.popReceipt = reply.popReceipt!;
      log('lease_renewed', { id: this.message.messageId, hiddenFor: seconds });
    } catch (error) {
      // Most likely another worker now holds the message. Our delete will fail too, which is correct.
      log('lease_lost', { id: this.message.messageId, error: String(error) });
    }
  }

  /** Remove the message for good, with the latest pop receipt. */
  async delete() {
    this.stop();
    await this.queue.deleteMessage(this.message.messageId, this.popReceipt);
  }
}
