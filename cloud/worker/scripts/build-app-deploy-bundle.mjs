import {spawnSync} from 'node:child_process';
import {mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const worker = fileURLToPath(new URL('../', import.meta.url));
const app = fileURLToPath(new URL('../../../', import.meta.url));
const pubspec = readFileSync(join(app, 'pubspec.yaml'), 'utf8');
const config = readFileSync(join(worker, 'wrangler.toml'), 'utf8');
const appVersion = /^version:\s*([\d.]+)\+/m.exec(pubspec)?.[1];
const workerVersion = /^AURALIS_WORKER_VERSION = "([\d.]+)"/m.exec(config)?.[1];
const date = /^compatibility_date = "(\d{4}-\d{2}-\d{2})"/m.exec(config)?.[1];
const migration = /^tag = "([a-z0-9-]+)"/m.exec(config)?.[1];
if (!appVersion || appVersion !== workerVersion || !date || !migration) {
  throw new Error('The Worker config must match the app version and provide runtime metadata.');
}

const out = mkdtempSync(join(tmpdir(), 'auralis-worker-'));
try {
  const result = spawnSync(process.execPath, [
    join(worker, 'node_modules', 'wrangler', 'bin', 'wrangler.js'),
    'deploy', '--dry-run', '--outdir', out,
  ], {cwd: worker, stdio: 'inherit', env: {...process.env, WRANGLER_SEND_METRICS: 'false'}});
  if (result.status !== 0) throw new Error('Wrangler could not bundle Auralis Sync.');
  const module = readFileSync(join(out, 'index.js'), 'utf8').replace(/^\/\/# sourceMappingURL=.*$/m, '');
  if (module.length < 10000 || !module.includes('auralis-sync') || !module.includes('SyncHub')) {
    throw new Error('The bundled Worker could not be verified.');
  }
  const target = join(app, 'assets', 'worker');
  mkdirSync(target, {recursive: true});
  const notices = readFileSync(join(worker, 'DEPENDENCY-LICENSES.txt'), 'utf8')
    .split(/\r?\n/).map((line) => `// ${line}`.trimEnd()).join('\n');
  writeFileSync(join(target, 'auralis_sync_worker.js'), `${notices}\n${module}`);
  writeFileSync(join(target, 'manifest.json'), JSON.stringify({
    version: appVersion, compatibilityDate: date, initialMigrationTag: migration,
  }, null, 2) + '\n');
} finally {
  rmSync(out, {recursive: true, force: true});
}
