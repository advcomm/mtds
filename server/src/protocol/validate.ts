import { z } from 'zod';
import type { ClientMessage } from './messages.js';

const uuidLike = z.string().uuid();
const rowKeySchema = z
  .record(z.union([z.string(), z.number(), z.boolean()]))
  .refine((v) => Object.keys(v).length > 0, 'row key must not be empty');

const helloSchema = z.object({
  type: z.literal('hello'),
  protocolVersion: z.number().int().positive(),
  replicaId: uuidLike,
  tid: z.string().min(1).optional(),
  discoveryEpoch: z.number().int().nonnegative().optional(),
  clientSdkVersion: z.string().optional(),
});

const authRefreshSchema = z.object({
  type: z.literal('auth_refresh'),
  token: z.string().min(1).max(16_384),
});

const mutationSchema = z.object({
  type: z.literal('mutation'),
  replicaId: uuidLike,
  mutationSeq: z.number().int().positive(),
  table: z.string().min(1).max(128),
  operation: z.enum(['upsert', 'delete']),
  key: rowKeySchema,
  baseVersion: z.number().int().nonnegative(),
  payload: z.record(z.unknown()).nullable().optional(),
  schemaHash: z.string().min(1).max(128).optional(),
});

const syncRequestSchema = z.object({
  type: z.literal('sync_request'),
  table: z.string().min(1).max(128),
  cursor: z.number().int().nonnegative(),
  schemaHash: z.string().min(1).max(128).optional(),
});

const snapshotRequestSchema = z.object({
  type: z.literal('snapshot_request'),
  table: z.string().min(1).max(128),
  schemaHash: z.string().min(1).max(128).optional(),
});

const pingSchema = z.object({
  type: z.literal('ping'),
  nonce: z.string().max(256).optional(),
});

const clientMessageSchema = z.discriminatedUnion('type', [
  helloSchema,
  authRefreshSchema,
  mutationSchema,
  syncRequestSchema,
  snapshotRequestSchema,
  pingSchema,
]);

export class ProtocolValidationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ProtocolValidationError';
  }
}

export function parseClientMessage(
  raw: unknown,
  maxBytes: number,
): ClientMessage {
  if (typeof raw === 'string' && Buffer.byteLength(raw, 'utf8') > maxBytes) {
    throw new ProtocolValidationError('message exceeds size limit');
  }

  let value: unknown = raw;
  if (typeof raw === 'string') {
    try {
      value = JSON.parse(raw);
    } catch {
      throw new ProtocolValidationError('invalid JSON');
    }
  }

  const parsed = clientMessageSchema.safeParse(value);
  if (!parsed.success) {
    throw new ProtocolValidationError(parsed.error.message);
  }
  return parsed.data as ClientMessage;
}

export function assertJsonSize(text: string, maxBytes: number): void {
  if (Buffer.byteLength(text, 'utf8') > maxBytes) {
    throw new ProtocolValidationError('message exceeds size limit');
  }
}
