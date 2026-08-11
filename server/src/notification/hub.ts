import type { TableAdvancedMessage } from '../protocol/messages.js';
import { metrics } from '../observability/metrics.js';

export type TableAdvancedHandler = (msg: TableAdvancedMessage) => void;

interface ConnectionRegistration {
  connectionId: string;
  tenantId: string;
  send: TableAdvancedHandler;
}

/**
 * In-process fan-out of table_advanced hints to authenticated sockets.
 */
export class NotificationHub {
  private readonly byTenant = new Map<string, Map<string, ConnectionRegistration>>();

  register(reg: ConnectionRegistration): void {
    let map = this.byTenant.get(reg.tenantId);
    if (!map) {
      map = new Map();
      this.byTenant.set(reg.tenantId, map);
    }
    map.set(reg.connectionId, reg);
  }

  unregister(tenantId: string, connectionId: string): void {
    const map = this.byTenant.get(tenantId);
    if (!map) return;
    map.delete(connectionId);
    if (map.size === 0) this.byTenant.delete(tenantId);
  }

  notifyTableAdvanced(
    tenantId: string,
    table: string,
    throughVersion: number,
  ): void {
    const map = this.byTenant.get(tenantId);
    if (!map || map.size === 0) return;

    const message: TableAdvancedMessage = {
      type: 'table_advanced',
      table,
      throughVersion,
    };

    for (const reg of map.values()) {
      try {
        reg.send(message);
        metrics.notificationsEmitted += 1;
      } catch {
        // Connection send failures are handled by the websocket layer.
      }
    }
  }
}

export const notificationHub = new NotificationHub();
