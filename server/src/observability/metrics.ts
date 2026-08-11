export interface MetricsSnapshot {
  activeWebSockets: number;
  connectedReplicas: number;
  mutationsProcessed: number;
  duplicateMutations: number;
  notificationsEmitted: number;
  syncBatches: number;
  authFailures: number;
  schemaMismatches: number;
  v3Pulls: number;
  v3PullTransactions: number;
  v3PullDurationMs: number;
  v3Snapshots: number;
  v3SnapshotDurationMs: number;
  v3CursorErrors: number;
  v3ResnapshotSignals: number;
  notificationCoalesces: number;
  hlcSkewEvents: number;
  lwwConcurrentResolutions: number;
  mvConflictsCreated: number;
  mvConflictsResolved: number;
  counterOps: number;
  orSetOps: number;
  removeWinsResolutions: number;
  deleteUpdateConflicts: number;
  serverArbitrationRejections: number;
  stateMachineRejections: number;
  causalContextExpired: number;
  policyVersionMismatches: number;
}

export class Metrics {
  activeWebSockets = 0;
  connectedReplicas = 0;
  mutationsProcessed = 0;
  duplicateMutations = 0;
  notificationsEmitted = 0;
  syncBatches = 0;
  authFailures = 0;
  schemaMismatches = 0;
  v3Pulls = 0;
  v3PullTransactions = 0;
  v3PullDurationMs = 0;
  v3Snapshots = 0;
  v3SnapshotDurationMs = 0;
  v3CursorErrors = 0;
  v3ResnapshotSignals = 0;
  notificationCoalesces = 0;
  hlcSkewEvents = 0;
  lwwConcurrentResolutions = 0;
  mvConflictsCreated = 0;
  mvConflictsResolved = 0;
  counterOps = 0;
  orSetOps = 0;
  removeWinsResolutions = 0;
  deleteUpdateConflicts = 0;
  serverArbitrationRejections = 0;
  stateMachineRejections = 0;
  causalContextExpired = 0;
  policyVersionMismatches = 0;

  snapshot(): MetricsSnapshot {
    return {
      activeWebSockets: this.activeWebSockets,
      connectedReplicas: this.connectedReplicas,
      mutationsProcessed: this.mutationsProcessed,
      duplicateMutations: this.duplicateMutations,
      notificationsEmitted: this.notificationsEmitted,
      syncBatches: this.syncBatches,
      authFailures: this.authFailures,
      schemaMismatches: this.schemaMismatches,
      v3Pulls: this.v3Pulls,
      v3PullTransactions: this.v3PullTransactions,
      v3PullDurationMs: this.v3PullDurationMs,
      v3Snapshots: this.v3Snapshots,
      v3SnapshotDurationMs: this.v3SnapshotDurationMs,
      v3CursorErrors: this.v3CursorErrors,
      v3ResnapshotSignals: this.v3ResnapshotSignals,
      notificationCoalesces: this.notificationCoalesces,
      hlcSkewEvents: this.hlcSkewEvents,
      lwwConcurrentResolutions: this.lwwConcurrentResolutions,
      mvConflictsCreated: this.mvConflictsCreated,
      mvConflictsResolved: this.mvConflictsResolved,
      counterOps: this.counterOps,
      orSetOps: this.orSetOps,
      removeWinsResolutions: this.removeWinsResolutions,
      deleteUpdateConflicts: this.deleteUpdateConflicts,
      serverArbitrationRejections: this.serverArbitrationRejections,
      stateMachineRejections: this.stateMachineRejections,
      causalContextExpired: this.causalContextExpired,
      policyVersionMismatches: this.policyVersionMismatches,
    };
  }
}

export const metrics = new Metrics();
