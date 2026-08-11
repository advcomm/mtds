import { createHmac, createSecretKey } from 'node:crypto';
import * as jose from 'jose';

export interface JwtClaims {
  tid: string;
  sub?: string;
  iss?: string;
  aud?: string | string[];
  exp?: number;
  iat?: number;
}

export interface JwtVerifyOptions {
  secret: string;
  issuer: string;
  audience: string;
}

export class AuthError extends Error {
  constructor(
    message: string,
    readonly code: string = 'auth_failed',
  ) {
    super(message);
    this.name = 'AuthError';
  }
}

export async function verifyAccessToken(
  token: string,
  options: JwtVerifyOptions,
): Promise<JwtClaims> {
  try {
    const key = createSecretKey(Buffer.from(options.secret, 'utf8'));
    const { payload } = await jose.jwtVerify(token, key, {
      algorithms: ['HS256'],
      issuer: options.issuer,
      audience: options.audience,
    });

    const tid = payload.tid;
    if (typeof tid !== 'string' || tid.length === 0) {
      throw new AuthError('JWT missing required tid claim', 'missing_tid');
    }

    return {
      tid,
      sub: typeof payload.sub === 'string' ? payload.sub : undefined,
      iss: typeof payload.iss === 'string' ? payload.iss : undefined,
      aud: payload.aud as string | string[] | undefined,
      exp: typeof payload.exp === 'number' ? payload.exp : undefined,
      iat: typeof payload.iat === 'number' ? payload.iat : undefined,
    };
  } catch (err) {
    if (err instanceof AuthError) throw err;
    throw new AuthError(
      err instanceof Error ? err.message : 'JWT verification failed',
      'jwt_invalid',
    );
  }
}

/** Deterministic HS256 helper for unit/integration tests. */
export async function signTestToken(
  claims: { tid: string; sub?: string },
  options: JwtVerifyOptions & { expiresInSeconds?: number },
): Promise<string> {
  const key = createSecretKey(Buffer.from(options.secret, 'utf8'));
  const builder = new jose.SignJWT({ tid: claims.tid })
    .setProtectedHeader({ alg: 'HS256' })
    .setIssuer(options.issuer)
    .setAudience(options.audience)
    .setIssuedAt()
    .setExpirationTime(`${options.expiresInSeconds ?? 3600}s`);
  if (claims.sub) builder.setSubject(claims.sub);
  return builder.sign(key);
}

/** Lightweight helper used when jose is unavailable in pure unit checks. */
export function hmacSha256Base64Url(secret: string, data: string): string {
  return createHmac('sha256', secret).update(data).digest('base64url');
}
