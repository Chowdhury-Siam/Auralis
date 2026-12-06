import {spawnSync} from 'node:child_process';
import {mkdtempSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const directory = mkdtempSync(join(tmpdir(), 'auralis-worker-tests-'));
try {
  const result = spawnSync(process.execPath, ['--test', 'test/*.test.mjs'], {
    cwd: fileURLToPath(new URL('../', import.meta.url)),
    env: {...process.env, AURALIS_TEST_DB_DIR: directory},
    stdio: 'inherit',
  });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
} finally {
  // libSQL can hold native SQLite file handles until the test process exits.
  rmSync(directory, {recursive: true, force: true, maxRetries: 5});
}
