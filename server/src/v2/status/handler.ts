import { writeJson } from '../../http/errors.js';
import { metrics } from '../../observability/metrics.js';
import type { AuthedHandler } from '../context.js';

/** GET /mtds/v2/status */
export const handleStatus: AuthedHandler = async (ctx, auth, _req, res) => {
  writeJson(res, 200, {
    serverId: ctx.env.MTDS_SERVER_ID,
    protocolVersion: 2,
    tid: auth.tid,
    replicaId: auth.replicaId,
    draining: ctx.env.MTDS_DRAINING,
    discoveryEpoch: ctx.env.MTDS_DISCOVERY_EPOCH,
    capabilities: {
      syncBatchSize: ctx.env.MTDS_SYNC_BATCH_SIZE,
      snapshotBatchSize: ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
      maxMessageBytes: ctx.env.MTDS_MAX_MESSAGE_BYTES,
      mutationBatchMaxBytes: ctx.env.MTDS_MUTATION_BATCH_MAX_BYTES,
      eventHeartbeatSeconds: ctx.env.MTDS_EVENT_HEARTBEAT_SECONDS,
    },
    metrics: metrics.snapshot(),
  });
};
