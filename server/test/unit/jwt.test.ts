import { describe, expect, it } from 'vitest';
import { AuthError, signTestToken, verifyAccessToken } from '../../src/auth/jwt.js';

const opts = {
  secret: 'mtds-test-hmac-secret-change-in-production',
  issuer: 'mtds-test',
  audience: 'mtds',
};

describe('jwt', () => {
  it('verifies HS256 token and extracts tid', async () => {
    const token = await signTestToken({ tid: 'tenant-a', sub: 'user-1' }, opts);
    const claims = await verifyAccessToken(token, opts);
    expect(claims.tid).toBe('tenant-a');
    expect(claims.sub).toBe('user-1');
  });

  it('rejects missing tid', async () => {
    const { SignJWT } = await import('jose');
    const { createSecretKey } = await import('node:crypto');
    const key = createSecretKey(Buffer.from(opts.secret, 'utf8'));
    const token = await new SignJWT({})
      .setProtectedHeader({ alg: 'HS256' })
      .setIssuer(opts.issuer)
      .setAudience(opts.audience)
      .setExpirationTime('1h')
      .sign(key);

    await expect(verifyAccessToken(token, opts)).rejects.toBeInstanceOf(AuthError);
  });

  it('rejects wrong issuer', async () => {
    const token = await signTestToken({ tid: 't1' }, { ...opts, issuer: 'other' });
    await expect(verifyAccessToken(token, opts)).rejects.toBeInstanceOf(AuthError);
  });

  it('rejects expired token', async () => {
    const { SignJWT } = await import('jose');
    const { createSecretKey } = await import('node:crypto');
    const key = createSecretKey(Buffer.from(opts.secret, 'utf8'));
    const token = await new SignJWT({ tid: 't1' })
      .setProtectedHeader({ alg: 'HS256' })
      .setIssuer(opts.issuer)
      .setAudience(opts.audience)
      .setExpirationTime('0s')
      .sign(key);
    await new Promise((r) => setTimeout(r, 50));
    await expect(verifyAccessToken(token, opts)).rejects.toBeInstanceOf(AuthError);
  });
});
