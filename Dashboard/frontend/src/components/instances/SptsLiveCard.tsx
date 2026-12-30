import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  Activity,
  Box,
  Loader2,
  Pause,
  RefreshCw,
  ShieldAlert,
  Sparkles,
  UploadCloud,
} from 'lucide-react';
import { getSptsLive, postSptsRemote } from '../../lib/api';
import { useDashboardStore } from '../../store/useDashboard';
import type { SptsLiveSnapshot } from '../../types/dashboard';
import { CardHeader, OpsCard, StatusBadge, type SemanticTone } from '../ui';

interface SptsLiveCardProps {
  onRequireAuth: (action: () => void) => void;
}

const POLL_INTERVAL_MS = 15_000;

function keyTone(state: string): SemanticTone {
  switch (state) {
    case 'armed':
      return 'ok';
    case 'warning':
      return 'warn';
    case 'locked':
    case 'expired':
      return 'danger';
    default:
      return 'muted';
  }
}

function effTone(ratio: number | null | undefined): SemanticTone {
  if (typeof ratio !== 'number' || !Number.isFinite(ratio)) return 'muted';
  if (ratio >= 85) return 'ok';
  if (ratio >= 60) return 'warn';
  return 'danger';
}

export const SptsLiveCard: React.FC<SptsLiveCardProps> = ({ onRequireAuth }) => {
  const [snap, setSnap] = useState<SptsLiveSnapshot | null>(null);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [busyAction, setBusyAction] = useState<string | null>(null);
  const [lastActionNote, setLastActionNote] = useState<string>('');
  const [fetchError, setFetchError] = useState<string>('');
  const mountedRef = useRef(true);

  const fetchLive = useCallback(async (force = false) => {
    if (force) {
      setRefreshing(true);
    }
    const res = await getSptsLive(force);
    if (!mountedRef.current) return;
    setLoading(false);
    setRefreshing(false);
    if (res.ok && res.data) {
      setSnap(res.data);
      setFetchError('');
    } else {
      setFetchError(res.error || 'Failed to load SPTS telemetry');
    }
  }, []);

  useEffect(() => {
    mountedRef.current = true;
    const loadSilent = async () => {
      const res = await getSptsLive(false);
      if (!mountedRef.current) return;
      setLoading(false);
      if (res.ok && res.data) {
        setSnap(res.data);
        setFetchError('');
      } else {
        setFetchError(res.error || 'Failed to load SPTS telemetry');
      }
    };
    void loadSilent();

    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') {
        void loadSilent();
      }
    }, POLL_INTERVAL_MS);

    const handleVisibility = () => {
      if (document.visibilityState === 'visible') {
        void loadSilent();
      }
    };
    document.addEventListener('visibilitychange', handleVisibility);

    return () => {
      mountedRef.current = false;
      window.clearInterval(timer);
      document.removeEventListener('visibilitychange', handleVisibility);
    };
  }, []);

  const runRemoteAction = useCallback(
    (action: string, label: string, args: Record<string, unknown> = {}) => {
      const execute = async () => {
        const store = useDashboardStore.getState();
        setBusyAction(action);
        const res = await postSptsRemote({ action, args }, store.token);
        if (!mountedRef.current) return;
        setBusyAction(null);

        if (res.status === 401) {
          store.clearSession();
          store.openAuthModalWithAction(() => {
            void execute();
          });
          return;
        }

        if (res.ok && res.data?.ok) {
          const detail = res.data.detail || `${label} dispatched`;
          setLastActionNote(detail);
          store.addToast('success', `SPTS: ${detail}`);
          void fetchLive(true);
        } else {
          const err = res.data?.detail || res.data?.error || res.error || `${label} failed`;
          setLastActionNote(err);
          store.addToast('error', `SPTS: ${err}`);
        }
      };

      onRequireAuth(() => {
        void execute();
      });
    },
    [fetchLive, onRequireAuth]
  );

  const online = Boolean(snap?.online);
  const progressPct = Math.max(0, Math.min(100, snap?.progress_pct ?? 0));
  const effRatio = snap?.efficiency?.ratio_pct;
  const ramMb = snap?.ram_mb ?? 0;
  const ramThreshold = snap?.resilience?.config.ram_valve_threshold_mb ?? 2600;
  const ramTone: SemanticTone =
    ramMb <= 0 ? 'muted' : ramMb >= ramThreshold ? 'danger' : ramMb >= ramThreshold * 0.85 ? 'warn' : 'ok';

  const coreStats = [
    { label: 'TP', value: snap?.tp ?? '-', tone: 'text-ops-accent' },
    { label: 'FS', value: snap?.fs ?? '-', tone: 'text-ops-text' },
    { label: 'BT', value: snap?.bt ?? '-', tone: 'text-ops-text' },
    { label: 'PP', value: snap?.pp ?? '-', tone: 'text-ops-text' },
    { label: 'Tokens', value: snap?.tokens ?? '-', tone: 'text-ops-warn' },
    { label: 'Shards', value: snap?.shards ?? '-', tone: 'text-ops-telemetry' },
  ];

  const quickButtons: Array<{
    action: string;
    label: string;
    icon: React.ReactNode;
    toneClass: string;
  }> = [
    {
      action: 'audit_sync',
      label: 'Audit & Sync',
      icon: <UploadCloud className="w-3.5 h-3.5" />,
      toneClass: 'bg-ops-accent/15 hover:bg-ops-accent/25 text-ops-accent border-ops-accent/35',
    },
    {
      action: 'auto_best',
      label: 'Best AFK',
      icon: <Sparkles className="w-3.5 h-3.5" />,
      toneClass: 'bg-ops-ok/10 hover:bg-ops-ok/20 text-ops-ok border-ops-ok/30',
    },
    {
      action: 'toggle_pause',
      label: 'Toggle Pause',
      icon: <Pause className="w-3.5 h-3.5" />,
      toneClass: 'bg-ops-warn/10 hover:bg-ops-warn/20 text-ops-warn border-ops-warn/30',
    },
    {
      action: 'toggle_3d',
      label: 'Toggle 3D',
      icon: <Box className="w-3.5 h-3.5" />,
      toneClass: 'bg-ops-elevated hover:bg-ops-border text-ops-text border-ops-border',
    },
  ];

  return (
    <OpsCard className="space-y-4">
      <CardHeader
        icon={<Activity className="w-4 h-4 text-ops-accent" />}
        title="SPTS Live Telemetry & Remote Control"
        subtitle={
          snap
            ? `${snap.mode} | Zone: ${snap.zone}${snap.doing && snap.doing !== '-' ? ` | ${snap.doing}` : ''}`
            : 'Polling live spts_diag.json over MuMu ADB (15s TTL cache).'
        }
        badge={
          <div className="flex flex-wrap items-center gap-1.5">
            <StatusBadge tone={online ? 'ok' : 'muted'} dot>
              {loading ? 'Loading' : online ? 'Online' : 'Offline'}
            </StatusBadge>
            {snap?.version && snap.version !== 'offline' && (
              <StatusBadge tone="info">{snap.version}</StatusBadge>
            )}
            {snap?.rank && snap.rank !== 'Offline' && (
              <StatusBadge tone="accent">{snap.rank}</StatusBadge>
            )}
          </div>
        }
        actions={
          <button
            type="button"
            disabled={refreshing}
            onClick={() => void fetchLive(true)}
            className="ops-btn h-7 px-2.5 text-[11px] bg-ops-elevated hover:bg-ops-border text-ops-secondary border border-ops-border"
          >
            <RefreshCw className={`w-3 h-3 ${refreshing ? 'animate-spin' : ''}`} />
            <span>Refresh</span>
          </button>
        }
      />

      {fetchError && (
        <div className="px-3 py-2 rounded-md border border-ops-danger/30 bg-ops-danger/10 text-xs text-ops-danger">
          {fetchError}
        </div>
      )}

      {/* 6 Core Stats */}
      <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-2">
        {coreStats.map((item) => (
          <div
            key={item.label}
            className="p-2.5 rounded-md bg-ops-inset border border-ops-border min-w-0"
          >
            <div className="text-[10px] font-mono uppercase tracking-wider text-ops-muted">
              {item.label}
            </div>
            <div className={`num font-mono text-sm font-semibold mt-0.5 truncate ${item.tone}`}>
              {item.value}
            </div>
          </div>
        ))}
      </div>

      {/* Active Rate, Quest Progress & Health Badges */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-3">
        <div className="p-3 rounded-md bg-ops-inset border border-ops-border space-y-2.5 min-w-0">
          <div className="flex flex-wrap items-center justify-between gap-2 text-xs">
            <span className="font-medium text-ops-text truncate">
              Active Rate: <span className="num font-mono text-ops-ok">{snap?.active_stat ?? 'FS'} {snap?.active_rate_hr ?? '0'}/h</span>
            </span>
            <span className="num font-mono text-[11px] text-ops-secondary">
              ETA: {snap?.eta_text || '-'}
            </span>
          </div>

          <div className="space-y-1">
            <div className="flex items-center justify-between gap-2 text-[11px] font-mono">
              <span className="text-ops-secondary truncate" title={snap?.active_quest || 'None'}>
                Quest: {snap?.active_quest || 'None'}
              </span>
              <span className="num text-ops-text shrink-0">{progressPct.toFixed(1)}%</span>
            </div>
            <div className="h-2 w-full rounded-full bg-ops-surface border border-ops-border overflow-hidden">
              <div
                className="h-full bg-ops-accent transition-all duration-300"
                style={{ width: `${progressPct}%` }}
              />
            </div>
          </div>

          <div className="flex flex-wrap items-center justify-between gap-2 text-[11px] font-mono text-ops-muted">
            <span className="truncate">Next BP: {snap?.next_bp || '-'}</span>
            <span className="num shrink-0">
              Shards/h: {snap?.shards_hr || '0'} | Tokens/h: {snap?.tokens_hr || '0'}
            </span>
          </div>
        </div>

        <div className="p-3 rounded-md bg-ops-inset border border-ops-border flex flex-col justify-between gap-2.5 min-w-0">
          <div className="flex flex-wrap items-center gap-1.5">
            <StatusBadge tone={effTone(effRatio)}>
              Eff: {typeof effRatio === 'number' ? `${effRatio.toFixed(0)}%` : '-'}
            </StatusBadge>
            <StatusBadge tone={snap && snap.fps >= 20 ? 'ok' : snap && snap.fps > 0 ? 'warn' : 'muted'}>
              FPS: {snap?.fps ?? 0}
            </StatusBadge>
            <StatusBadge tone={ramTone}>
              RAM: {ramMb > 0 ? `${ramMb.toFixed(0)} MB` : '-'}
            </StatusBadge>
            <StatusBadge tone={keyTone(snap?.delta_key?.state || 'untracked')} dot>
              Key: {snap?.delta_key?.short_text || 'Untracked'}
            </StatusBadge>
            {snap?.update_guard_paused && (
              <StatusBadge tone="danger" dot>
                <span className="inline-flex items-center gap-1">
                  <ShieldAlert className="w-3 h-3" />
                  UpdateGuard Paused
                </span>
              </StatusBadge>
            )}
            {snap?.bt_retreating && (
              <StatusBadge tone="warn" dot>
                BT Retreat
              </StatusBadge>
            )}
          </div>

          <div className="flex flex-wrap items-center justify-between gap-2 text-[11px] font-mono text-ops-muted">
            <span className="num">
              Watchdog: <span className="text-ops-secondary">{snap?.watchdog_status || '-'}</span> | Deaths:{' '}
              <span className="text-ops-secondary">{snap?.deaths ?? 0}</span>
            </span>
            <span className="num truncate">
              {snap?.updated_at ? `Updated ${snap.updated_at}` : snap?.serial || 'No device'}
            </span>
          </div>
        </div>
      </div>

      {/* Quick Remote Controls */}
      <div className="pt-2 border-t border-ops-border flex flex-wrap items-center justify-between gap-2">
        <div className="flex flex-wrap items-center gap-2">
          {quickButtons.map((btn) => {
            const isBusy = busyAction === btn.action;
            return (
              <button
                key={btn.action}
                type="button"
                disabled={busyAction !== null}
                onClick={() => runRemoteAction(btn.action, btn.label)}
                className={`ops-btn h-8 px-2.5 text-xs border ${btn.toneClass}`}
              >
                {isBusy ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : btn.icon}
                <span>{btn.label}</span>
              </button>
            );
          })}
        </div>

        {lastActionNote && (
          <span className="text-[11px] font-mono text-ops-secondary truncate max-w-full">
            {lastActionNote}
          </span>
        )}
      </div>
    </OpsCard>
  );
};
