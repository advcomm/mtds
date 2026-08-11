import type { IncomingMessage } from 'node:http';
import type { Socket } from 'node:net';
import {
  AuthError,
  verifyAccessToken,
  type JwtClaims,
  type JwtVerifyOptions,
} from '../auth/jwt.js';
import { HttpError } from './errors.js';

const INTERNAL_HEADER_PREFIX = 'x-mtds-internal-';

export interface InternalDiagnostics {
  transport?: string;
  frontend?: string;
  raw: Record<string, string>;
}

export interface AuthContext {
  tid: string;
  replicaId: string;
  claims: JwtClaims;
  token: string;
  /** Present only when the request arrived over a Unix domain socket (HAProxy). */
  diagnostics?: InternalDiagnostics;
}

function headerValue(
  headers: IncomingMessage['headers'],
  name: string,
): string | undefined {
  const v = headers[name.toLowerCase()];
  if (Array.isArray(v)) return v[0];
  return v;
}

function isUnixSocket(socket: Socket): boolean {
  // node:net Socket for UDS exposes no remotePort; TCP has remotePort.
  const anySock = socket as Socket & { address?: () => unknown };
  try {
    const addr = typeof socket.address === 'function' ? socket.address() : null;
    if (typeof addr === 'string') return true;
    if (addr && typeof addr === 'object' && 'port' in addr) return false;
  } catch {
    // ignore
  }
  return typeof anySock.remotePort !== 'number';
}

/**
 * Collect and remove inbound `X-MTDS-Internal-*` headers.
 *
 * Trust boundary (documented for operators):
 * - Clients must never be allowed to inject these headers.
 * - HAProxy strips client `X-MTDS-Internal-*` then re-injects trusted copies
 *   (`X-MTDS-Internal-Transport`, `X-MTDS-Internal-Frontend`, …) on the UDS hop.
 * - Node strips any copies present on the IncomingMessage (defense in depth) and
 *   only surfaces captured values as diagnostics when the peer is a Unix socket.
 * - These headers are NEVER used for authentication or tenant binding.
 */
export function stripInternalHeaders(req: IncomingMessage): Record<string, string> {
  const captured: Record<string, string> = {};
  for (const key of Object.keys(req.headers)) {
    if (!key.toLowerCase().startsWith(INTERNAL_HEADER_PREFIX)) continue;
    const value = headerValue(req.headers, key);
    if (value !== undefined) {
      captured[key.toLowerCase()] = value;
    }
    delete req.headers[key];
  }
  return captured;
}

function extractBearer(req: IncomingMessage): string {
  const raw = headerValue(req.headers, 'authorization');
  if (!raw) {
    throw new HttpError(401, 'unauthorized', 'Missing Authorization header');
  }
  const match = /^Bearer\s+(.+)$/i.exec(raw.trim());
  if (!match?.[1]) {
    throw new HttpError(401, 'unauthorized', 'Authorization must be Bearer <JWT>');
  }
  return match[1].trim();
}

/**
 * Authenticate an MTDS HTTP request for one of the allowed protocol versions.
 * `tid` is bound exclusively from the verified JWT — never from body/headers.
 */
export async function authenticateProtocolRequest(
  req: IncomingMessage,
  jwt: JwtVerifyOptions,
  allowedProtocols: number[],
): Promise<AuthContext> {
  const internalRaw = stripInternalHeaders(req);

  const protocolRaw = headerValue(req.headers, 'x-mtds-protocol');
  const protocol = protocolRaw == null ? NaN : Number(protocolRaw);
  if (!Number.isInteger(protocol) || !allowedProtocols.includes(protocol)) {
    throw new HttpError(
      400,
      'protocol_version',
      `X-MTDS-Protocol must be one of: ${allowedProtocols.join(', ')}`,
    );
  }

  const replicaId = headerValue(req.headers, 'x-mtds-replica-id');
  if (!replicaId || replicaId.length === 0) {
    throw new HttpError(
      400,
      'missing_header',
      'X-MTDS-Replica-ID is required',
    );
  }

  const token = extractBearer(req);
  let claims: JwtClaims;
  try {
    claims = await verifyAccessToken(token, jwt);
  } catch (err) {
    const message =
      err instanceof AuthError ? err.message : 'JWT verification failed';
    const code = err instanceof AuthError ? err.code : 'auth_failed';
    throw new HttpError(401, code, message);
  }

  // Reject any attempt to supply tenant via untrusted channels — tid is JWT-only.
  void headerValue(req.headers, 'x-mtds-tid');

  let diagnostics: InternalDiagnostics | undefined;
  if (isUnixSocket(req.socket) && Object.keys(internalRaw).length > 0) {
    diagnostics = {
      transport: internalRaw['x-mtds-internal-transport'],
      frontend: internalRaw['x-mtds-internal-frontend'],
      raw: internalRaw,
    };
  }

  return {
    tid: claims.tid,
    replicaId,
    claims,
    token,
    ...(diagnostics ? { diagnostics } : {}),
  };
}

/**
 * Authenticate an MTDS V2 HTTP request.
 * `tid` is bound exclusively from the verified JWT — never from body/headers.
 */
export async function authenticateV2Request(
  req: IncomingMessage,
  jwt: JwtVerifyOptions,
): Promise<AuthContext> {
  return authenticateProtocolRequest(req, jwt, [2]);
}

export { isUnixSocket };
