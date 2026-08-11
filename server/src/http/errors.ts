import type { ServerResponse } from 'node:http';
import { MTDS_V2_JSON } from './media-types.js';

export interface MtdsErrorBody {
  error: {
    code: string;
    message: string;
    retryable: boolean;
    recovery?: string;
  };
}

export class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly retryable = false,
    readonly recovery?: string,
  ) {
    super(message);
    this.name = 'HttpError';
  }

  toBody(): MtdsErrorBody {
    return {
      error: {
        code: this.code,
        message: this.message,
        retryable: this.retryable,
        ...(this.recovery ? { recovery: this.recovery } : {}),
      },
    };
  }
}

/** Map a logical MTDS error code to an HTTP status. */
export function statusForCode(code: string): number {
  switch (code) {
    case 'invalid_request':
    case 'invalid_protocol':
    case 'protocol_version':
    case 'missing_header':
    case 'validation_error':
      return 400;
    case 'unauthorized':
    case 'auth_failed':
    case 'jwt_invalid':
    case 'missing_tid':
    case 'token_expired':
      return 401;
    case 'forbidden':
    case 'tenant_mismatch':
    case 'replica_mismatch':
      return 403;
    case 'not_found':
    case 'table_not_allowed':
    case 'mutation_not_found':
      return 404;
    case 'conflict':
    case 'schema_mismatch':
    case 'schema_error':
    case 'CURSOR_EXPIRED':
    case 'CURSOR_GENERATION_EXPIRED':
    case 'CURSOR_SUBSCRIPTION_MISMATCH':
    case 'CURSOR_TENANT_MISMATCH':
      return 409;
    case 'INVALID_CURSOR':
      return 400;
    case 'payload_too_large':
      return 413;
    case 'throttled':
    case 'rate_limited':
      return 429;
    case 'unavailable':
    case 'draining':
    case 'in_progress':
      return 503;
    default:
      return 500;
  }
}

export function writeJsonError(
  res: ServerResponse,
  err:
    | HttpError
    | {
        status: number;
        code: string;
        message: string;
        retryable?: boolean;
        recovery?: string;
      },
): void {
  const status = err.status;
  const recovery =
    'recovery' in err && typeof err.recovery === 'string'
      ? err.recovery
      : undefined;
  const body: MtdsErrorBody = {
    error: {
      code: err.code,
      message: err.message,
      retryable: 'retryable' in err ? Boolean(err.retryable) : false,
      ...(recovery ? { recovery } : {}),
    },
  };
  if (!res.headersSent) {
    res.writeHead(status, {
      'content-type': MTDS_V2_JSON,
      'cache-control': 'no-store',
    });
  }
  res.end(JSON.stringify(body));
}

export function writeJson(
  res: ServerResponse,
  status: number,
  body: unknown,
): void {
  if (!res.headersSent) {
    res.writeHead(status, {
      'content-type': MTDS_V2_JSON,
      'cache-control': 'no-store',
    });
  }
  res.end(JSON.stringify(body));
}
