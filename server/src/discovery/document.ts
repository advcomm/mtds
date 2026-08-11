import type { Env, DiscoveryServerEntry } from '../config/env.js';
import { parseDiscoveryServers } from '../config/env.js';

export interface DiscoveryDocument {
  version: 1;
  epoch: number;
  refreshAfterSeconds: number;
  servers: DiscoveryServerEntry[];
}

export function buildDiscoveryDocument(env: Env): DiscoveryDocument {
  const fallback: DiscoveryServerEntry[] = [
    {
      id: env.MTDS_SERVER_ID,
      url: env.MTDS_PUBLIC_WS_URL ?? `ws://127.0.0.1:${env.MTDS_PORT}`,
    },
  ];

  return {
    version: 1,
    epoch: env.MTDS_DISCOVERY_EPOCH,
    refreshAfterSeconds: 86_400,
    servers: parseDiscoveryServers(env.MTDS_SERVERS, fallback),
  };
}

export function validateDiscoveryDocument(doc: unknown): DiscoveryDocument {
  if (typeof doc !== 'object' || doc === null) {
    throw new Error('discovery document must be an object');
  }
  const d = doc as Record<string, unknown>;
  if (d.version !== 1) throw new Error('discovery version must be 1');
  if (typeof d.epoch !== 'number' || d.epoch < 0) {
    throw new Error('discovery epoch must be a non-negative number');
  }
  if (
    typeof d.refreshAfterSeconds !== 'number' ||
    d.refreshAfterSeconds <= 0
  ) {
    throw new Error('refreshAfterSeconds must be positive');
  }
  if (!Array.isArray(d.servers) || d.servers.length === 0) {
    throw new Error('servers must be a non-empty array');
  }
  const servers = d.servers.map((s, i) => {
    if (
      typeof s !== 'object' ||
      s === null ||
      typeof (s as { id?: unknown }).id !== 'string' ||
      typeof (s as { url?: unknown }).url !== 'string'
    ) {
      throw new Error(`servers[${i}] invalid`);
    }
    return {
      id: (s as { id: string }).id,
      url: (s as { url: string }).url,
    };
  });
  return {
    version: 1,
    epoch: d.epoch,
    refreshAfterSeconds: d.refreshAfterSeconds,
    servers,
  };
}
