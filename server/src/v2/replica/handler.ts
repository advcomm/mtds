import { writeJson, writeJsonError, HttpError } from '../../http/errors.js';
import type { AuthedHandler } from '../context.js';

/** POST /mtds/v2/replica/heartbeat */
export const handleReplicaHeartbeat: AuthedHandler = async (
  ctx,
  auth,
  _req,
  res,
) => {
  const state = ctx.replicas.heartbeat(auth.tid, auth.replicaId);
  writeJson(res, 200, {
    replicaId: state.replicaId,
    tid: state.tid,
    lastSeenAt: state.lastSeenAt,
    retired: false,
  });
};

/** POST /mtds/v2/replica/retire */
export const handleReplicaRetire: AuthedHandler = async (
  ctx,
  auth,
  _req,
  res,
) => {
  const state = ctx.replicas.retire(auth.tid, auth.replicaId);
  if (!state.retiredAt) {
    writeJsonError(
      res,
      new HttpError(503, 'unavailable', 'failed to retire replica', true),
    );
    return;
  }
  writeJson(res, 200, {
    replicaId: state.replicaId,
    tid: state.tid,
    lastSeenAt: state.lastSeenAt,
    retiredAt: state.retiredAt,
    retired: true,
  });
};
