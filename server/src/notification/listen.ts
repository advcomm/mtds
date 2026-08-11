import pg from 'pg';
import type { Logger } from '../observability/logger.js';
import type { NotificationHub } from './hub.js';

const { Client } = pg;

export interface ChangeNotifyPayload {
  tenant_id: string;
  table_name: string;
  server_version: number;
}

export interface ListenHandle {
  stop(): Promise<void>;
}

/**
 * Dedicated Postgres connection that LISTENs on `mtds_change` and fans out
 * table_advanced hints via the in-process NotificationHub.
 */
export async function startChangeListener(options: {
  databaseUrl: string;
  hub: NotificationHub;
  logger: Logger;
}): Promise<ListenHandle> {
  const client = new Client({ connectionString: options.databaseUrl });
  await client.connect();
  await client.query('LISTEN mtds_change');

  const onNotification = (msg: pg.Notification) => {
    if (msg.channel !== 'mtds_change' || !msg.payload) return;
    try {
      const parsed = JSON.parse(msg.payload) as ChangeNotifyPayload;
      if (
        typeof parsed.tenant_id !== 'string' ||
        typeof parsed.table_name !== 'string' ||
        typeof parsed.server_version !== 'number'
      ) {
        options.logger.warn('Ignoring malformed mtds_change payload');
        return;
      }
      options.hub.notifyTableAdvanced(
        parsed.tenant_id,
        parsed.table_name,
        parsed.server_version,
      );
    } catch (err) {
      options.logger.warn('Failed to handle mtds_change notify', {
        error: err instanceof Error ? err.message : String(err),
      });
    }
  };

  client.on('notification', onNotification);
  client.on('error', (err) => {
    options.logger.error('LISTEN connection error', { error: err.message });
  });

  options.logger.info('Listening on mtds_change');

  return {
    async stop() {
      client.removeListener('notification', onNotification);
      try {
        await client.query('UNLISTEN mtds_change');
      } catch {
        // ignore
      }
      await client.end();
    },
  };
}
