/**
 * Small helpers for the failure tests (and handy by hand):
 *   send '<json>'          put a message on the job queue
 *   depth                  messages in the job queue, including hidden (claimed) ones
 *   visible                messages another worker could claim right now
 *   poison                 messages in the poison queue
 *   exists <case> <seed>   "yes" if that result is stored
 *   count <case>           how many results are stored for a case
 *   attempt <case> <seed>  which attempt stored the result
 *   hash <case> <seed>     sha256 of a stored result
 */
import { createHash } from 'node:crypto';
import { resultBlobName } from '../src/cases';
import { SIM_REF } from '../src/simulation';
import { ensureStorage, config, poisonQueue, queue, results } from '../src/storage';

const [command, a, b] = process.argv.slice(2);
await ensureStorage();
const blobFor = (c: string, s: string) => results.getBlockBlobClient(resultBlobName(SIM_REF, { case: c, seed: Number(s) }));

switch (command) {
  case 'send':
    await queue.sendMessage(a);
    break;
  case 'depth':
    console.log((await queue.getProperties()).approximateMessagesCount);
    break;
  case 'visible':
    console.log((await queue.peekMessages({ numberOfMessages: 32 })).peekedMessageItems.length);
    break;
  case 'poison':
    console.log((await poisonQueue.getProperties()).approximateMessagesCount);
    break;
  case 'exists':
    console.log((await blobFor(a, b).exists()) ? 'yes' : 'no');
    break;
  case 'attempt':
    console.log((await blobFor(a, b).getProperties()).metadata?.attempt);
    break;
  case 'hash':
    console.log(createHash('sha256').update(await blobFor(a, b).downloadToBuffer()).digest('hex'));
    break;
  case 'count': {
    let n = 0;
    for await (const _ of results.listBlobsFlat({ prefix: `${SIM_REF.slice(0, 7)}/${a.replace(/:/g, '-')}/` })) n++;
    console.log(n);
    break;
  }
  default:
    console.error(`unknown command: ${command} (queue: ${config.queueName})`);
    process.exit(1);
}
