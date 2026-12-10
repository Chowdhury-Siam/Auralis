import type {Client, Transaction} from '@libsql/client/web';

const tables = [
  'worker_state', 'users', 'devices', 'sessions', 'refresh_receipts',
  'rate_limits', 'sync_entities', 'sync_changes', 'processed_operations',
];

export async function readiness(db: Client): Promise<{schemaReady: boolean; missingTables: string[]}> {
  const result = await db.execute({
    sql: `SELECT name FROM sqlite_schema WHERE type = 'table'
      AND name IN (${tables.map(() => '?').join(', ')})`,
    args: tables,
  });
  const names = new Set(result.rows.map((row) => row.name));
  const missingTables = tables.filter((table) => !names.has(table));
  if (missingTables.length) return {schemaReady: false, missingTables};
  const version = await db.execute("SELECT value FROM worker_state WHERE key = 'auralis_sync_schema'");
  return {schemaReady: version.rows[0]?.value === '1', missingTables};
}

export async function write<T>(
  db: Client,
  operation: (transaction: Transaction) => Promise<T>,
): Promise<T> {
  // Enable acquisition retries only before running mutations. After a lost
  // commit response the caller can retry with its original operation IDs.
  let transaction: Transaction | undefined;
  for (let attempt = 0; ; attempt++) {
    try {
      transaction = await db.transaction('write');
      // The HTTP client starts the transaction on its first statement.
      await transaction.execute('SELECT 1');
      break;
    } catch (error) {
      transaction?.close();
      transaction = undefined;
      const code = (error as {code?: string})?.code;
      if (attempt >= 3 || (!code?.startsWith('SQLITE_BUSY') && !code?.startsWith('SQLITE_LOCKED'))) throw error;
      await new Promise((resolve) => setTimeout(resolve, 50 * 2 ** attempt));
    }
  }
  try {
    const result = await operation(transaction);
    await transaction.commit();
    return result;
  } finally {
    transaction.close();
  }
}
