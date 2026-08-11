import { z } from 'zod';

const boolFromEnv = z
  .union([z.boolean(), z.string()])
  .transform((v) => {
    if (typeof v === 'boolean') return v;
    return ['1', 'true', 'yes', 'on'].includes(v.toLowerCase());
  });

const listenModeSchema = z
  .enum(['uds', 'tcp', 'both'])
  .default('both');

const envSchema = z.object({
  MTDS_SERVER_ID: z.string().min(1).default('mtds-local'),
  MTDS_PORT: z.coerce.number().int().positive().default(8081),
  /** Unix domain socket path for HAProxy ↔ Node (no public TCP when listen mode is uds). */
  MTDS_UDS_PATH: z.string().min(1).default('/run/mtds/node.sock'),
  /**
   * Where the process binds:
   * - `uds` — UDS only (production behind HAProxy)
   * - `tcp` — TCP only (legacy / simple local)
   * - `both` — UDS + TCP (default for backward-compatible tests)
   */
  MTDS_LISTEN_MODE: listenModeSchema,
  /** Octal socket mode as string (e.g. "660"). Use "666" only for shared docker volumes. */
  MTDS_UDS_MODE: z
    .string()
    .regex(/^[0-7]{3}$/)
    .default('660'),
  MTDS_DATABASE_URL: z
    .string()
    .min(1)
    .default('postgres://mtds:mtds@127.0.0.1:5432/mtds'),
  MTDS_JWT_SECRET: z.string().min(8),
  MTDS_JWT_ISSUER: z.string().min(1).default('mtds-test'),
  MTDS_JWT_AUDIENCE: z.string().min(1).default('mtds'),
  MTDS_PUBLIC_WS_URL: z.string().optional(),
  /** Public HTTPS origin advertised in discovery v2 (optional). */
  MTDS_PUBLIC_HTTP_URL: z.string().optional(),
  MTDS_ALLOW_INSECURE_WS: boolFromEnv.default(false),
  MTDS_MAX_MESSAGE_BYTES: z.coerce.number().int().positive().default(1_048_576),
  MTDS_MUTATION_BATCH_MAX_BYTES: z.coerce
    .number()
    .int()
    .positive()
    .default(1_048_576),
  MTDS_SYNC_BATCH_SIZE: z.coerce.number().int().positive().default(100),
  MTDS_SNAPSHOT_BATCH_SIZE: z.coerce.number().int().positive().default(100),
  MTDS_EVENT_HEARTBEAT_SECONDS: z.coerce.number().int().positive().default(30),
  /** When true, /events streams emit server_draining frames. */
  MTDS_DRAINING: boolFromEnv.default(false),
  MTDS_DISCOVERY_PORT: z.coerce.number().int().positive().default(8090),
  MTDS_DISCOVERY_EPOCH: z.coerce.number().int().nonnegative().default(1),
  /** Discovery document version; 2 adds optional transports[]. Default 2. */
  MTDS_DISCOVERY_VERSION: z.coerce.number().int().positive().default(2),
  /**
   * HMAC secret for opaque v3 cursors. Defaults to JWT secret in development;
   * production should set a dedicated secret.
   */
  MTDS_CURSOR_HMAC_SECRET: z.string().min(8).optional(),
  /** Retention window for authoritative replication history (days). Dev default 30. */
  MTDS_REPLICATION_RETENTION_DAYS: z.coerce
    .number()
    .int()
    .positive()
    .default(30),
  /** How often to run replication GC (ms). 0 disables the background timer. */
  MTDS_REPLICATION_RETENTION_INTERVAL_MS: z.coerce
    .number()
    .int()
    .nonnegative()
    .default(3_600_000),
  /** Hard cap for a single v3 pull response size (bytes). */
  MTDS_V3_PULL_MAX_BYTES: z.coerce
    .number()
    .int()
    .positive()
    .default(8_388_608),
  /** Hard cap for transactions returned in one pull. */
  MTDS_V3_PULL_MAX_TRANSACTIONS: z.coerce
    .number()
    .int()
    .positive()
    .default(1000),
  /**
   * When a single authoritative transaction exceeds maxBytes:
   * `allow` returns it alone; `reject` fails the pull.
   */
  MTDS_V3_OVERSIZED_TX_POLICY: z.enum(['allow', 'reject']).default('allow'),
  /** Preferred protocol advertised in discovery (2 or 3). */
  MTDS_PREFERRED_PROTOCOL: z.coerce.number().int().positive().default(3),
  /**
   * Max client HLC physical skew ahead of server wall (nanoseconds).
   * Default: 5 minutes.
   */
  MTDS_HLC_MAX_SKEW_NS: z
    .string()
    .regex(/^\d+$/)
    .default(String(5n * 60n * 1_000_000_000n)),
  /** Conflict audit retention days (0 disables inserts). */
  MTDS_CONFLICT_AUDIT_RETENTION_DAYS: z.coerce
    .number()
    .int()
    .nonnegative()
    .default(30),
  MTDS_SERVERS: z.string().optional(),
  MTDS_LOG_LEVEL: z
    .enum(['debug', 'info', 'warn', 'error'])
    .default('info'),
});

export type Env = Omit<z.infer<typeof envSchema>, 'MTDS_CURSOR_HMAC_SECRET'> & {
  MTDS_CURSOR_HMAC_SECRET: string;
};
export type ListenMode = Env['MTDS_LISTEN_MODE'];

export function loadEnv(source: NodeJS.ProcessEnv = process.env): Env {
  const parsed = envSchema.safeParse(source);
  if (!parsed.success) {
    const details = parsed.error.issues
      .map((i) => `${i.path.join('.')}: ${i.message}`)
      .join('; ');
    throw new Error(`Invalid environment: ${details}`);
  }
  const data = parsed.data;
  return {
    ...data,
    MTDS_CURSOR_HMAC_SECRET:
      data.MTDS_CURSOR_HMAC_SECRET ?? data.MTDS_JWT_SECRET,
  };
}

export type MtdsTransportName =
  | 'mtds-http3-v2'
  | 'mtds-http2-v2'
  | 'mtds-websocket-v1';

export const DEFAULT_V2_TRANSPORTS: MtdsTransportName[] = [
  'mtds-http3-v2',
  'mtds-http2-v2',
  'mtds-websocket-v1',
];

export type DiscoveryServerEntry = {
  id: string;
  url: string;
  transports?: MtdsTransportName[];
};

export function parseDiscoveryServers(
  raw: string | undefined,
  fallback: DiscoveryServerEntry[],
): DiscoveryServerEntry[] {
  if (!raw) return fallback;
  const parsed = JSON.parse(raw) as unknown;
  if (!Array.isArray(parsed) || parsed.length === 0) {
    throw new Error('MTDS_SERVERS must be a non-empty JSON array');
  }
  return parsed.map((entry, index) => {
    if (
      typeof entry !== 'object' ||
      entry === null ||
      typeof (entry as { id?: unknown }).id !== 'string' ||
      typeof (entry as { url?: unknown }).url !== 'string'
    ) {
      throw new Error(`MTDS_SERVERS[${index}] must have id and url strings`);
    }
    const e = entry as {
      id: string;
      url: string;
      transports?: unknown;
    };
    let transports: MtdsTransportName[] | undefined;
    if (e.transports !== undefined) {
      if (!Array.isArray(e.transports) || !e.transports.every((t) => typeof t === 'string')) {
        throw new Error(`MTDS_SERVERS[${index}].transports must be a string array`);
      }
      transports = e.transports as MtdsTransportName[];
    }
    return {
      id: e.id,
      url: e.url,
      ...(transports ? { transports } : {}),
    };
  });
}
