/**
 * V1 WebSocket server — thin re-export of the unified transport.
 * Prefer `startMtdsServer` from `../transport/uds-server.js`.
 */
export {
  startMtdsServer,
  startMtdsWebSocketServer,
  type MtdsServerOptions as MtdsWebSocketServerOptions,
  type RunningMtdsServer as RunningServer,
} from '../transport/uds-server.js';
