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
