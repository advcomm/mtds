import { createHmac, createHash, timingSafeEqual } from 'node:crypto';

/** Public opaque cursor prefix. Clients must treat the full token as opaque. */
export const MTDS_CURSOR_PREFIX = 'mtds3.';

/** Internal cursor payload version. */
export const CURSOR_PAYLOAD_VERSION = 1;

export const DEFAULT_SUBSCRIPTION_ID = 'default';

export interface CursorPayload {
  version: number;
  clusterEpoch: bigint;
  /** FNV-1a style 32-bit hash of subscription_id (not reversible to the id). */
  subscriptionHash: number;
  generation: bigint;
  commitSeq: bigint;
  /** Truncated tenant binding hash for mismatch detection. */
  tenantHash: bigint;
}

export type CursorErrorCode =
  | 'INVALID_CURSOR'
  | 'CURSOR_EXPIRED'
  | 'CURSOR_GENERATION_EXPIRED'
  | 'CURSOR_SUBSCRIPTION_MISMATCH'
  | 'CURSOR_TENANT_MISMATCH';

export class CursorError extends Error {
  constructor(
    readonly code: CursorErrorCode,
    message: string,
    readonly recovery: 'RESNAPSHOT' | 'RETRY' | 'NONE' = 'NONE',
  ) {
    super(message);
    this.name = 'CursorError';
  }
}

function fnv1a32(input: string): number {
  let hash = 0x811c9dc5;
  for (let i = 0; i < input.length; i++) {
    hash ^= input.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193);
  }
  return hash >>> 0;
}

/** Stable truncated tenant hash (8 bytes from SHA-256). */
export function tenantHash(tenantId: string): bigint {
  const digest = createHash('sha256').update(tenantId, 'utf8').digest();
  return digest.readBigUInt64BE(0);
}

export function subscriptionHash(subscriptionId: string): number {
  return fnv1a32(subscriptionId);
}

function encodePayload(p: CursorPayload): Buffer {
  const buf = Buffer.alloc(1 + 8 + 4 + 8 + 8 + 8);
  let o = 0;
  buf.writeUInt8(p.version, o);
  o += 1;
  buf.writeBigUInt64BE(p.clusterEpoch, o);
  o += 8;
  buf.writeUInt32BE(p.subscriptionHash >>> 0, o);
  o += 4;
  buf.writeBigUInt64BE(p.generation, o);
  o += 8;
  buf.writeBigUInt64BE(p.commitSeq, o);
  o += 8;
  buf.writeBigUInt64BE(p.tenantHash, o);
  return buf;
}

function decodePayload(buf: Buffer): CursorPayload {
  if (buf.length !== 37) {
    throw new CursorError('INVALID_CURSOR', 'Cursor payload length is invalid');
  }
  let o = 0;
  const version = buf.readUInt8(o);
  o += 1;
  if (version !== CURSOR_PAYLOAD_VERSION) {
    throw new CursorError('INVALID_CURSOR', 'Unsupported cursor version');
  }
  const clusterEpoch = buf.readBigUInt64BE(o);
  o += 8;
  const subscriptionHash = buf.readUInt32BE(o);
  o += 4;
  const generation = buf.readBigUInt64BE(o);
  o += 8;
  const commitSeq = buf.readBigUInt64BE(o);
  o += 8;
  const tenantHash = buf.readBigUInt64BE(o);
  return {
    version,
    clusterEpoch,
    subscriptionHash,
    generation,
    commitSeq,
    tenantHash,
  };
}

function hmacTag(secret: string, payload: Buffer): Buffer {
  return createHmac('sha256', secret).update(payload).digest().subarray(0, 16);
}

function safeEqual(a: Buffer, b: Buffer): boolean {
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

/**
 * Issue an opaque integrity-protected cursor.
 * Public form: `mtds3.<base64url(payload || hmac16)>`
 */
export function issueCursor(
  secret: string,
  payload: Omit<CursorPayload, 'version'> & { version?: number },
): string {
  const full: CursorPayload = {
    version: payload.version ?? CURSOR_PAYLOAD_VERSION,
    clusterEpoch: payload.clusterEpoch,
    subscriptionHash: payload.subscriptionHash,
    generation: payload.generation,
    commitSeq: payload.commitSeq,
    tenantHash: payload.tenantHash,
  };
  const body = encodePayload(full);
  const tag = hmacTag(secret, body);
  const token = Buffer.concat([body, tag]).toString('base64url');
  return `${MTDS_CURSOR_PREFIX}${token}`;
}

/**
 * Parse and verify a cursor. Does not validate generation continuity or retention.
 */
export function parseCursor(secret: string, raw: string): CursorPayload {
  if (typeof raw !== 'string' || !raw.startsWith(MTDS_CURSOR_PREFIX)) {
    throw new CursorError('INVALID_CURSOR', 'Cursor format is invalid');
  }
  const encoded = raw.slice(MTDS_CURSOR_PREFIX.length);
  let buf: Buffer;
  try {
    buf = Buffer.from(encoded, 'base64url');
  } catch {
    throw new CursorError('INVALID_CURSOR', 'Cursor encoding is invalid');
  }
  if (buf.length !== 37 + 16) {
    throw new CursorError('INVALID_CURSOR', 'Cursor length is invalid');
  }
  const payloadBuf = buf.subarray(0, 37);
  const tag = buf.subarray(37);
  const expected = hmacTag(secret, payloadBuf);
  if (!safeEqual(tag, expected)) {
    throw new CursorError('INVALID_CURSOR', 'Cursor integrity check failed');
  }
  return decodePayload(payloadBuf);
}

export interface ValidateCursorOptions {
  secret: string;
  cursor: string | null | undefined;
  tenantId: string;
  subscriptionId: string;
  clusterEpoch: bigint;
  currentGeneration: bigint;
  retainedCommitSeq: bigint;
  /** When true, null/empty cursor means bootstrap at commit_seq 0. */
  allowBootstrap?: boolean;
}

export interface ValidatedCursor {
  payload: CursorPayload;
  /** Exclusive: pull commits with commit_seq > afterCommitSeq. */
  afterCommitSeq: bigint;
  isBootstrap: boolean;
}

/**
 * Validate cursor against authenticated tenant + current stream metadata.
 */
export function validateCursor(opts: ValidateCursorOptions): ValidatedCursor {
  const subHash = subscriptionHash(opts.subscriptionId);
  const tidHash = tenantHash(opts.tenantId);

  if (opts.cursor == null || opts.cursor === '') {
    if (!opts.allowBootstrap) {
      throw new CursorError('INVALID_CURSOR', 'Cursor is required');
    }
    return {
      payload: {
        version: CURSOR_PAYLOAD_VERSION,
        clusterEpoch: opts.clusterEpoch,
        subscriptionHash: subHash,
        generation: opts.currentGeneration,
        commitSeq: 0n,
        tenantHash: tidHash,
      },
      afterCommitSeq: 0n,
      isBootstrap: true,
    };
  }

  const payload = parseCursor(opts.secret, opts.cursor);

  if (payload.tenantHash !== tidHash) {
    throw new CursorError(
      'CURSOR_TENANT_MISMATCH',
      'Cursor does not belong to this tenant',
      'RESNAPSHOT',
    );
  }
  if (payload.subscriptionHash !== subHash) {
    throw new CursorError(
      'CURSOR_SUBSCRIPTION_MISMATCH',
      'Cursor does not match this subscription',
      'RESNAPSHOT',
    );
  }
  if (payload.clusterEpoch !== opts.clusterEpoch) {
    // Cluster epoch change is treated as generation-style discontinuity for pull.
    throw new CursorError(
      'CURSOR_GENERATION_EXPIRED',
      'Cursor cluster epoch is no longer valid',
      'RESNAPSHOT',
    );
  }
  if (payload.generation !== opts.currentGeneration) {
    throw new CursorError(
      'CURSOR_GENERATION_EXPIRED',
      'Cursor generation is no longer valid',
      'RESNAPSHOT',
    );
  }
  if (payload.commitSeq > 0n && payload.commitSeq < opts.retainedCommitSeq) {
    throw new CursorError(
      'CURSOR_EXPIRED',
      'Incremental history required by this cursor is no longer retained',
      'RESNAPSHOT',
    );
  }

  return {
    payload,
    afterCommitSeq: payload.commitSeq,
    isBootstrap: false,
  };
}

/** Short fingerprint for logs (never log full HMAC-bearing tokens at info). */
export function cursorFingerprint(raw: string | null | undefined): string {
  if (raw == null || raw === '') return 'bootstrap';
  return createHash('sha256').update(raw, 'utf8').digest('hex').slice(0, 12);
}
