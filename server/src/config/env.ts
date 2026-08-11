import { z } from 'zod';

const boolFromEnv = z
  .union([z.boolean(), z.string()])
  .transform((v) => {
    if (typeof v === 'boolean') return v;
    return ['1', 'true', 'yes', 'on'].includes(v.toLowerCase());
  });

const envSchema = z.object({
  MTDS_SERVER_ID: z.string().min(1).default('mtds-local'),
  MTDS_PORT: z.coerce.number().int().positive().default(8081),
  MTDS_DATABASE_URL: z
    .string()
    .min(1)
    .default('postgres://mtds:mtds@127.0.0.1:5432/mtds'),
  MTDS_JWT_SECRET: z.string().min(8),
  MTDS_JWT_ISSUER: z.string().min(1).default('mtds-test'),
  MTDS_JWT_AUDIENCE: z.string().min(1).default('mtds'),
  MTDS_PUBLIC_WS_URL: z.string().optional(),
  MTDS_ALLOW_INSECURE_WS: boolFromEnv.default(false),
  MTDS_MAX_MESSAGE_BYTES: z.coerce.number().int().positive().default(1_048_576),
  MTDS_SYNC_BATCH_SIZE: z.coerce.number().int().positive().default(100),
  MTDS_SNAPSHOT_BATCH_SIZE: z.coerce.number().int().positive().default(100),
  MTDS_DISCOVERY_PORT: z.coerce.number().int().positive().default(8090),
  MTDS_DISCOVERY_EPOCH: z.coerce.number().int().nonnegative().default(1),
  MTDS_SERVERS: z.string().optional(),
  MTDS_LOG_LEVEL: z
    .enum(['debug', 'info', 'warn', 'error'])
    .default('info'),
});

export type Env = z.infer<typeof envSchema>;

export function loadEnv(source: NodeJS.ProcessEnv = process.env): Env {
  const parsed = envSchema.safeParse(source);
  if (!parsed.success) {
    const details = parsed.error.issues
      .map((i) => `${i.path.join('.')}: ${i.message}`)
      .join('; ');
    throw new Error(`Invalid environment: ${details}`);
  }
  return parsed.data;
}

export type DiscoveryServerEntry = { id: string; url: string };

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
    return {
      id: (entry as { id: string }).id,
      url: (entry as { url: string }).url,
    };
  });
}
