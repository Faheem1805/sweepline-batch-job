/**
 * The simulation cases SweepLine's scripts/study-case.ts accepts, at the pinned commit (dab316d).
 * Anything else makes the simulation crash with exit code 1 (see NOTES.md, Phase 1, "Bad input"),
 * so the worker checks messages against this list before running anything.
 */

/** Scenario names. */
export const SCENARIOS = [
  'reference', 'single', 'moon', 'deep', 'fouled', 'storm', 'tide',
  'tear', 'tearSingle', 'tearBusy', 'tearBusySingle',
  'leak10', 'leak10Single', 'pumps', 'debris', 'overload',
] as const;

/** Sensitivity runs are written sens:<parameter>:<low|high>, e.g. sens:swim:high. */
export const SENSITIVITY_PARAMS = ['slide', 'leak', 'snag', 'swim', 'flow'] as const;

const SENSITIVITY_PATTERN = new RegExp(`^sens:(${SENSITIVITY_PARAMS.join('|')}):(low|high)$`);

/** True if the simulation knows this case name. */
export function isValidCase(name: unknown): name is string {
  return (
    typeof name === 'string' &&
    ((SCENARIOS as readonly string[]).includes(name) || SENSITIVITY_PATTERN.test(name))
  );
}

/**
 * Faults the worker can fake, for the failure tests only (accepted only when ALLOW_FAULTS=1):
 *   crash               fail every attempt, before the simulation runs → ends in the poison queue
 *   fail-upload-once    the first attempt's upload fails; the retry succeeds
 *   crash-after-upload  the first attempt stores the result, then dies before deleting the message
 */
export const FAULTS = ['crash', 'fail-upload-once', 'crash-after-upload'] as const;
export type Fault = (typeof FAULTS)[number];

/** One simulation job, as carried in a queue message: { "case": "storm", "seed": 1000 } */
export interface Job {
  case: string;
  seed: number;
  inject?: Fault;
}

/**
 * Turns a queue message's text into a Job, or throws an Error saying what is wrong with it.
 * Only `case` and `seed` are allowed: the worker, not the sender, decides where results go.
 */
export function parseJob(text: string, allowFaults = false): Job {
  let data: unknown;
  try {
    data = JSON.parse(text);
  } catch {
    throw new Error('message is not valid JSON');
  }
  if (typeof data !== 'object' || data === null || Array.isArray(data)) {
    throw new Error('message must be a JSON object');
  }
  const fields = data as Record<string, unknown>;

  const allowed = allowFaults ? ['case', 'seed', 'inject'] : ['case', 'seed'];
  const unknownFields = Object.keys(fields).filter((key) => !allowed.includes(key));
  if (unknownFields.length > 0) throw new Error(`unknown field(s): ${unknownFields.join(', ')}`);

  if (!isValidCase(fields.case)) throw new Error(`unknown case: ${JSON.stringify(fields.case)}`);

  const seed = fields.seed;
  if (typeof seed !== 'number' || !Number.isInteger(seed) || seed < 0 || seed > 2_147_483_647) {
    throw new Error(`seed must be a whole number from 0 to 2147483647, got ${JSON.stringify(seed)}`);
  }
  if (fields.inject !== undefined && !(FAULTS as readonly string[]).includes(fields.inject as string)) {
    throw new Error(`unknown inject: ${JSON.stringify(fields.inject)}`);
  }
  return { case: fields.case, seed, ...(fields.inject ? { inject: fields.inject as Fault } : {}) };
}

/**
 * Where a job's result is stored, inside the results container: <sim-version>/<case>/<seed>.json
 * e.g. dab316d/storm/1000.json. The same job always gets the same name (the idempotency key),
 * and a new simulation version never overwrites old results.
 */
export function resultBlobName(simRef: string, job: Job): string {
  const safeCase = job.case.replace(/:/g, '-'); // sens:swim:high → sens-swim-high
  return `${simRef.slice(0, 7)}/${safeCase}/${job.seed}.json`;
}
