import http from 'node:http';
import { describe, expect, it } from 'vitest';
import { signTestToken } from '../../src/auth/jwt.js';
import {
  authenticateProtocolRequest,
  authenticateV2Request,
  stripInternalHeaders,
} from '../../src/http/auth-context.js';
import { HttpError } from '../../src/http/errors.js';

const jwt = {
  secret: 'mtds-test-hmac-secret-change-in-production',
  issuer: 'mtds-test',
  audience: 'mtds',
};

function mockReq(
  headers: Record<string, string>,
  opts?: { unix?: boolean },
): http.IncomingMessage {
  const req = {
    headers: { ...headers },
    socket: opts?.unix
      ? { remotePort: undefined, address: () => '/tmp/test.sock' }
      : { remotePort: 12345, address: () => ({ port: 12345 }) },
  };
  return req as unknown as http.IncomingMessage;
}

describe('auth-context', () => {
  it('rejects invalid JWT', async () => {
    const req = mockReq({
      authorization: 'Bearer not-a-jwt',
      'x-mtds-protocol': '2',
      'x-mtds-replica-id': '550e8400-e29b-41d4-a716-446655440000',
    });
    await expect(authenticateV2Request(req, jwt)).rejects.toBeInstanceOf(
      HttpError,
    );
    try {
      await authenticateV2Request(req, jwt);
    } catch (err) {
      expect(err).toBeInstanceOf(HttpError);
      expect((err as HttpError).status).toBe(401);
    }
  });

  it('binds tid from JWT only and requires protocol/replica headers', async () => {
    const token = await signTestToken({ tid: 'tenant-a' }, jwt);
    const req = mockReq({
      authorization: `Bearer ${token}`,
      'x-mtds-protocol': '2',
      'x-mtds-replica-id': '550e8400-e29b-41d4-a716-446655440000',
      'x-mtds-tid': 'spoofed-tenant',
    });
    const auth = await authenticateV2Request(req, jwt);
    expect(auth.tid).toBe('tenant-a');
    expect(auth.replicaId).toBe('550e8400-e29b-41d4-a716-446655440000');
  });

  it('strips spoofed X-MTDS-Internal-* headers on TCP and ignores for diagnostics', async () => {
    const token = await signTestToken({ tid: 'tenant-a' }, jwt);
    const req = mockReq({
      authorization: `Bearer ${token}`,
      'x-mtds-protocol': '2',
      'x-mtds-replica-id': '550e8400-e29b-41d4-a716-446655440000',
      'x-mtds-internal-transport': 'spoofed',
      'x-mtds-internal-frontend': 'evil',
    });
    const auth = await authenticateV2Request(req, jwt);
    expect(auth.diagnostics).toBeUndefined();
    expect(req.headers['x-mtds-internal-transport']).toBeUndefined();
    expect(req.headers['x-mtds-internal-frontend']).toBeUndefined();
  });

  it('stripInternalHeaders removes all internal headers from the request', () => {
    const req = mockReq({
      'x-mtds-internal-transport': 'h3',
      'x-mtds-internal-frontend': 'fe1',
      'x-mtds-protocol': '2',
    });
    const captured = stripInternalHeaders(req);
    expect(captured['x-mtds-internal-transport']).toBe('h3');
    expect(req.headers['x-mtds-internal-transport']).toBeUndefined();
    expect(req.headers['x-mtds-protocol']).toBe('2');
  });

  it('accepts HAProxy-injected internals as diagnostics only on UDS', async () => {
    const token = await signTestToken({ tid: 'tenant-a' }, jwt);
    const req = mockReq(
      {
        authorization: `Bearer ${token}`,
        'x-mtds-protocol': '2',
        'x-mtds-replica-id': '550e8400-e29b-41d4-a716-446655440000',
        'x-mtds-internal-transport': 'h3',
        'x-mtds-internal-frontend': 'mtds_public',
      },
      { unix: true },
    );
    const auth = await authenticateV2Request(req, jwt);
    expect(auth.tid).toBe('tenant-a');
    expect(auth.diagnostics?.transport).toBe('h3');
    expect(auth.diagnostics?.frontend).toBe('mtds_public');
    // Still stripped from the raw request object (defense in depth).
    expect(req.headers['x-mtds-internal-transport']).toBeUndefined();
  });

  it('requires X-MTDS-Protocol: 2', async () => {
    const token = await signTestToken({ tid: 't1' }, jwt);
    const req = mockReq({
      authorization: `Bearer ${token}`,
      'x-mtds-protocol': '1',
      'x-mtds-replica-id': '550e8400-e29b-41d4-a716-446655440000',
    });
    await expect(authenticateV2Request(req, jwt)).rejects.toMatchObject({
      status: 400,
      code: 'protocol_version',
    });
  });

  it('authenticateProtocolRequest accepts X-MTDS-Protocol: 3', async () => {
    const token = await signTestToken({ tid: 'tenant-v3' }, jwt);
    const req = mockReq({
      authorization: `Bearer ${token}`,
      'x-mtds-protocol': '3',
      'x-mtds-replica-id': '550e8400-e29b-41d4-a716-446655440000',
    });
    const auth = await authenticateProtocolRequest(req, jwt, [3]);
    expect(auth.tid).toBe('tenant-v3');
  });
});
