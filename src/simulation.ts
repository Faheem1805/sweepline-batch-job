/**
 * Runs one SweepLine simulation case as a child process and returns its JSON result.
 *
 * SIM_DIR is the SweepLine checkout: /app/sim inside the container, or your local copy
 * (e.g. ~/projects/SweepLine) when testing on the laptop.
 */
import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Job } from './cases';

export const SIM_DIR = process.env.SIM_DIR ?? '/app/sim';

/** The SweepLine commit being run. Set by the Dockerfile; read from the checkout's git otherwise. */
export const SIM_REF =
  process.env.SIM_REF ?? execFileSync('git', ['-C', SIM_DIR, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();

/** Stop a run that hangs. Must stay below the job's replica timeout in Azure. */
const TIMEOUT_SECONDS = Number(process.env.SIM_TIMEOUT_SECONDS ?? 900);

export async function runSimulation(job: Job): Promise<Buffer> {
  const workDir = mkdtempSync(join(tmpdir(), 'sim-'));
  const outFile = join(workDir, 'result.json');
  try {
    await new Promise<void>((resolve, reject) => {
      const child = spawn(
        process.execPath, // the same `node` that is running this worker
        ['--import', 'tsx', 'scripts/study-case.ts', `case=${job.case}`, `seed=${job.seed}`, `out=${outFile}`],
        { cwd: SIM_DIR, stdio: ['ignore', 'inherit', 'inherit'] },
      );
      const timer = setTimeout(() => {
        child.kill('SIGKILL');
        reject(new Error(`simulation timed out after ${TIMEOUT_SECONDS} s`));
      }, TIMEOUT_SECONDS * 1000);
      child.on('error', reject);
      child.on('exit', (code) => {
        clearTimeout(timer);
        if (code === 0) resolve();
        else reject(new Error(`simulation exited with code ${code}`));
      });
    });
    return readFileSync(outFile);
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
}
