import type { Env, DiscoveryServerEntry, MtdsTransportName } from '../config/env.js';
import {
  DEFAULT_V2_TRANSPORTS,
  parseDiscoveryServers,
} from '../config/env.js';

export interface DiscoveryDocumentV1 {
  version: 1;
  epoch: number;
  refreshAfterSeconds: number;
  servers: DiscoveryServerEntry[];
}

export interface DiscoveryDocumentV2 {
  version: 2;
  epoch: number;
  refreshAfterSeconds: number;
  servers: DiscoveryServerEntry[];
  /** Application protocol versions supported by this cluster. */
  protocolVersions?: number[];
  preferredProtocol?: number;
  /** Discovery/cluster epoch alias kept for clarity alongside `epoch`. */
  clusterEpoch?: number;
}

export type DiscoveryDocument = DiscoveryDocumentV1 | DiscoveryDocumentV2;

function defaultUrl(env: Env, version: 1 | 2): string {
  if (version >= 2 && env.MTDS_PUBLIC_HTTP_URL) {
    return env.MTDS_PUBLIC_HTTP_URL;
  }
  return env.MTDS_PUBLIC_WS_URL ?? `ws://127.0.0.1:${env.MTDS_PORT}`;
}

function withDefaultTransports(
  servers: DiscoveryServerEntry[],
  version: 1 | 2,
): DiscoveryServerEntry[] {
  if (version < 2) return servers;
  return servers.map((s) => ({
    ...s,
    transports: s.transports ?? [...DEFAULT_V2_TRANSPORTS],
  }));
}

export function buildDiscoveryDocument(env: Env): DiscoveryDocument {
  const version: 1 | 2 = env.MTDS_DISCOVERY_VERSION >= 2 ? 2 : 1;
  const fallback: DiscoveryServerEntry[] = [
    {
      id: env.MTDS_SERVER_ID,
      url: defaultUrl(env, version),
      ...(version >= 2 ? { transports: [...DEFAULT_V2_TRANSPORTS] as MtdsTransportName[] } : {}),
    },
  ];

  const servers = withDefaultTransports(
    parseDiscoveryServers(env.MTDS_SERVERS, fallback),
    version,
  );

  if (version === 2) {
    return {
      version: 2,
      epoch: env.MTDS_DISCOVERY_EPOCH,
      clusterEpoch: env.MTDS_DISCOVERY_EPOCH,
      refreshAfterSeconds: 86_400,
      protocolVersions: [2, 3],
      preferredProtocol: env.MTDS_PREFERRED_PROTOCOL,
      servers,
    };
  }

  return {
    version: 1,
    epoch: env.MTDS_DISCOVERY_EPOCH,
    refreshAfterSeconds: 86_400,
    servers: servers.map(({ id, url }) => ({ id, url })),
  };
}

function parseServerEntry(s: unknown, i: number): DiscoveryServerEntry {
  if (
    typeof s !== 'object' ||
    s === null ||
    typeof (s as { id?: unknown }).id !== 'string' ||
    typeof (s as { url?: unknown }).url !== 'string'
  ) {
    throw new Error(`servers[${i}] invalid`);
  }
  const entry = s as {
    id: string;
    url: string;
    transports?: unknown;
  };
  const out: DiscoveryServerEntry = { id: entry.id, url: entry.url };
  if (entry.transports !== undefined) {
    if (
      !Array.isArray(entry.transports) ||
      !entry.transports.every((t) => typeof t === 'string')
    ) {
      throw new Error(`servers[${i}].transports must be a string array`);
    }
    out.transports = entry.transports as MtdsTransportName[];
  }
  return out;
}

export function validateDiscoveryDocument(doc: unknown): DiscoveryDocument {
  if (typeof doc !== 'object' || doc === null) {
    throw new Error('discovery document must be an object');
  }
  const d = doc as Record<string, unknown>;
  if (d.version !== 1 && d.version !== 2) {
    throw new Error('discovery version must be 1 or 2');
  }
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
  const servers = d.servers.map((s, i) => parseServerEntry(s, i));
  if (d.version === 2) {
    const protocolVersions = Array.isArray(d.protocolVersions)
      ? d.protocolVersions.filter((v): v is number => typeof v === 'number')
      : undefined;
    const preferredProtocol =
      typeof d.preferredProtocol === 'number' ? d.preferredProtocol : undefined;
    const clusterEpoch =
      typeof d.clusterEpoch === 'number' ? d.clusterEpoch : d.epoch;
    return {
      version: 2,
      epoch: d.epoch,
      clusterEpoch,
      refreshAfterSeconds: d.refreshAfterSeconds,
      ...(protocolVersions && protocolVersions.length > 0
        ? { protocolVersions }
        : {}),
      ...(preferredProtocol !== undefined ? { preferredProtocol } : {}),
      servers,
    };
  }
  return {
    version: 1,
    epoch: d.epoch,
    refreshAfterSeconds: d.refreshAfterSeconds,
    servers: servers.map(({ id, url }) => ({ id, url })),
  };
}
