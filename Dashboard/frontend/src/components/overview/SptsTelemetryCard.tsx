import React from 'react';
import { Activity, AlertTriangle, Clock, RefreshCw, ShieldAlert } from 'lucide-react';
import { useDashboardStore } from '../../store/useDashboard';
import { StatusBadge, type SemanticTone } from '../ui';

function formatAgeSeconds(seconds: number | null | undefined): string {
  if (seconds === null || seconds === undefined || Number.isNaN(seconds)) {
    return 'N/A';
  }
  const s = Math.max(0, Math.floor(seconds));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  const remS = s % 60;
  if (m < 60) return `${m}m ${remS}s`;
  const h = Math.floor(m / 60);
  return `${h}h ${m % 60}m`;
}

export const SptsTelemetryCard: React.FC = () => {
  const sptsStatus = useDashboardStore((s) => s.sptsStatus);
  const snap = sptsStatus?.snapshot ?? null;

  const rhStatus = snap?.rate_health?.status ?? 'OK';
  const isStale = Boolean(snap?.is_stale);
  const isCritical = rhStatus === 'STALLED' || isStale;
  const isWarning = !isCritical && rhStatus === 'DEGRADED';

  const getBadgeTone = (): SemanticTone => {
    if (!snap) return 'muted';
    if (isCritical) return 'danger';
    if (isWarning) return 'warn';
    return 'ok';
  };

  const getBadgeLabel = (): string => {
    if (!snap) return 'WAITING';
    if (rhStatus === 'STALLED') return 'STALLED';
    if (isStale) return 'STALE';
    if (rhStatus === 'DEGRADED') return 'DEGRADED';
    return 'OK';
  };

  const statKeys = ['FS', 'BT', 'PP', 'JF', 'MS', 'TP', 'Tokens', 'Shards'] as const;

  return (
    <div className="ops-card p-4 flex flex-col gap-3">
      {/* Header */}
      <div className="flex items-center justify-between gap-2 flex-wrap">
        <div className="flex items-center gap-2 min-w-0">
          <Activity className="w-4 h-4 text-ops-accent shrink-0" />
          <h2 className="text-xs font-semibold text-ops-text uppercase tracking-wider truncate">
            SPTS Live Telemetry
          </h2>
          {snap?.instance_name && (
            <span className="num font-mono text-[10px] px-1.5 py-0.5 rounded bg-ops-inset border border-ops-border text-ops-secondary">
              {snap.instance_name}
            </span>
          )}
          {snap?.rank_name && snap.rank_name !== 'Unknown' && (
            <span className="text-[10px] px-1.5 py-0.5 rounded bg-ops-inset border border-ops-border text-ops-text font-medium">
              {snap.rank_name}
            </span>
          )}
        </div>

        <div className="flex items-center gap-2">
          {snap && (
            <span className="num font-mono text-[11px] text-ops-secondary inline-flex items-center gap-1">
              <Clock className="w-3 h-3" />
              <span>Age: {formatAgeSeconds(snap.stale_seconds)}</span>
            </span>
          )}
          <StatusBadge tone={getBadgeTone()} dot={isCritical}>
            {getBadgeLabel()}
          </StatusBadge>
        </div>
      </div>

      {/* Waiting State */}
      {!sptsStatus?.available || !snap ? (
        <div className="px-3 py-5 rounded-md bg-ops-inset border border-ops-border flex items-center justify-center gap-2 text-xs text-ops-secondary">
          <RefreshCw className="w-3.5 h-3.5 text-ops-muted" />
          <span>Waiting for SPTS snapshot from active MuMu ADB instance (polls every 30s).</span>
        </div>
      ) : (
        <>
          {/* Critical / Degraded / Stale Banner */}
          {(isCritical || isWarning) && (
            <div
              className={`px-3 py-2 rounded-md border text-xs flex items-center gap-2 ${
                isCritical
                  ? 'bg-ops-danger/10 border-ops-danger/30 text-ops-danger'
                  : 'bg-ops-warn/10 border-ops-warn/30 text-ops-warn'
              }`}
            >
              {isCritical ? (
                <ShieldAlert className="w-4 h-4 shrink-0" />
              ) : (
                <AlertTriangle className="w-4 h-4 shrink-0" />
              )}
              <span className="font-medium">
                {rhStatus !== 'OK'
                  ? `Rate Health ${rhStatus}: ${snap.rate_health.reason}`
                  : `Snapshot Stale (${formatAgeSeconds(snap.stale_seconds)} old): ADB pull or script dump may be paused.`}
              </span>
            </div>
          )}

          {/* Primary Metrics Grid */}
          <div className="grid grid-cols-2 sm:grid-cols-4 gap-2.5">
            <div className="px-3 py-2 rounded-md bg-ops-inset border border-ops-border">
              <div className="text-[10px] text-ops-secondary uppercase tracking-wider">Active Mode</div>
              <div className="text-xs font-semibold text-ops-text truncate mt-0.5">{snap.active_mode}</div>
              <div className="text-[10px] text-ops-muted truncate">{snap.current_zone}</div>
            </div>

            <div className="px-3 py-2 rounded-md bg-ops-inset border border-ops-border">
              <div className="text-[10px] text-ops-secondary uppercase tracking-wider">Live Rate</div>
              <div className="num font-mono text-xs font-semibold text-ops-ok truncate mt-0.5">
                {snap.live_rate_display}
              </div>
              <div className="num font-mono text-[10px] text-ops-muted truncate">
                Peak Ratio: {snap.rate_health.ratio_pct}%
              </div>
            </div>

            <div className="px-3 py-2 rounded-md bg-ops-inset border border-ops-border">
              <div className="text-[10px] text-ops-secondary uppercase tracking-wider">Main Quest</div>
              <div className="num font-mono text-xs font-semibold text-ops-text truncate mt-0.5">
                #{snap.main_quest_no} ({snap.training_eta.display})
              </div>
              <div className="text-[10px] text-ops-muted truncate">{snap.next_quest_summary}</div>
            </div>

            <div className="px-3 py-2 rounded-md bg-ops-inset border border-ops-border">
              <div className="text-[10px] text-ops-secondary uppercase tracking-wider">Token ROI</div>
              <div className="num font-mono text-xs font-semibold text-ops-accent truncate mt-0.5">
                {snap.token_roi.display}
              </div>
              <div className="text-[10px] text-ops-muted truncate">
                BT: {snap.bt_ladder.display}
              </div>
            </div>
          </div>

          {/* Secondary Telemetry Row */}
          <div className="grid grid-cols-2 sm:grid-cols-4 gap-2.5 text-xs">
            <div className="px-3 py-1.5 rounded bg-ops-elevated border border-ops-border flex items-center justify-between gap-2">
              <span className="text-ops-secondary">Aura</span>
              <span className="font-mono text-[11px] text-ops-text truncate">{snap.presence_aura.display}</span>
            </div>
            <div className="px-3 py-1.5 rounded bg-ops-elevated border border-ops-border flex items-center justify-between gap-2">
              <span className="text-ops-secondary">HP / Deaths</span>
              <span className="num font-mono text-[11px] text-ops-text">
                {snap.hp_pct.toFixed(0)}% / {snap.deaths}
              </span>
            </div>
            <div className="px-3 py-1.5 rounded bg-ops-elevated border border-ops-border flex items-center justify-between gap-2">
              <span className="text-ops-secondary">Perf</span>
              <span className="num font-mono text-[11px] text-ops-text">{snap.perf.display}</span>
            </div>
            <div className="px-3 py-1.5 rounded bg-ops-elevated border border-ops-border flex items-center justify-between gap-2">
              <span className="text-ops-secondary">Place Ver</span>
              <span className="num font-mono text-[11px] text-ops-text">
                {snap.update_guard.place_version || 'N/A'}
                {snap.update_guard.paused ? ' (GUARD)' : ''}
              </span>
            </div>
          </div>

          {/* Compact Stats Strip */}
          <div className="flex flex-wrap gap-1.5">
            {statKeys.map((k) => {
              const val = snap.stats_formatted[k];
              if (!val) return null;
              return (
                <span
                  key={k}
                  className="num font-mono text-[11px] px-2 py-0.5 rounded bg-ops-inset border border-ops-border text-ops-secondary"
                >
                  <strong className="text-ops-text font-semibold">{k}:</strong> {val}
                </span>
              );
            })}
          </div>

          {/* Recent Actions (Last 5) */}
          {snap.recent_actions.length > 0 && (
            <div className="pt-1 border-t border-ops-border/70">
              <div className="text-[10px] text-ops-secondary uppercase tracking-wider mb-1.5">
                Recent Actions
              </div>
              <div className="space-y-1">
                {snap.recent_actions.slice(0, 5).map((act, idx) => (
                  <div
                    key={`${act.t}-${act.tag}-${idx}`}
                    className="flex items-center gap-2 text-[11px] font-mono text-ops-secondary truncate"
                  >
                    <span className="text-ops-muted shrink-0">[{act.t || '--:--:--'}]</span>
                    <span className="text-ops-accent shrink-0">[{act.tag}]</span>
                    <span className="text-ops-text truncate">{act.detail}</span>
                  </div>
                ))}
              </div>
            </div>
          )}
        </>
      )}
    </div>
  );
};
