import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  Archive,
  Check,
  Copy,
  KeyRound,
  Loader2,
  Moon,
  RefreshCw,
  ShieldCheck,
  Smartphone,
  Trash2,
  X,
} from 'lucide-react';
import {
  deleteMobileKey,
  getResilienceStatus,
  postRotateMobileKey,
  postSystemBackup,
  putResilienceConfig,
} from '../../lib/api';
import { useDashboardStore } from '../../store/useDashboard';
import type {
  DrBackupResult,
  ResilienceConfig,
  ResilienceStatus,
} from '../../types/dashboard';
import { CardHeader, ConfirmButton, OpsCard, OpsSwitch, StatusBadge } from '../ui';

interface HostResilienceCardProps {
  onRequireAuth: (action: () => void) => void;
}

const HOURS = Array.from({ length: 24 }, (_, idx) => idx);

function formatHour(hour: number): string {
  return `${String(hour % 24).padStart(2, '0')}:00`;
}

function shortGuid(guid: string): string {
  if (!guid) return 'Unknown';
  return guid.length > 13 ? `${guid.slice(0, 8)}...${guid.slice(-4)}` : guid;
}

export const HostResilienceCard: React.FC<HostResilienceCardProps> = ({
  onRequireAuth,
}) => {
  const [status, setStatus] = useState<ResilienceStatus | null>(null);
  const [loading, setLoading] = useState(true);
  const [savingKey, setSavingKey] = useState<string | null>(null);
  const [backingUp, setBackingUp] = useState(false);
  const [lastBackup, setLastBackup] = useState<DrBackupResult | null>(null);
  const [rotatingKey, setRotatingKey] = useState(false);
  const [revokingKey, setRevokingKey] = useState(false);
  const [revealedKey, setRevealedKey] = useState<string>('');
  const [copied, setCopied] = useState(false);
  const mountedRef = useRef(true);

  const fetchStatus = useCallback(async () => {
    setLoading(true);
    const res = await getResilienceStatus();
    if (!mountedRef.current) return;
    setLoading(false);
    if (res.ok && res.data) {
      setStatus(res.data);
    }
  }, []);

  useEffect(() => {
    mountedRef.current = true;
    const loadInitial = async () => {
      const res = await getResilienceStatus();
      if (!mountedRef.current) return;
      setLoading(false);
      if (res.ok && res.data) {
        setStatus(res.data);
      }
    };
    void loadInitial();
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const patchConfig = useCallback(
    (patch: Partial<ResilienceConfig>, opKey: string) => {
      const execute = async () => {
        const store = useDashboardStore.getState();
        setSavingKey(opKey);
        const res = await putResilienceConfig(patch, store.token);
        if (!mountedRef.current) return;
        setSavingKey(null);

        if (res.status === 401) {
          store.clearSession();
          store.openAuthModalWithAction(() => {
            void execute();
          });
          return;
        }

        if (res.ok && res.data?.resilience) {
          setStatus(res.data.resilience);
          if (res.data.config) {
            store.setConfig(res.data.config);
          }
          store.addToast('success', 'Host resilience configuration updated');
        } else {
          store.addToast('error', res.error || 'Failed to update resilience config');
        }
      };

      onRequireAuth(() => {
        void execute();
      });
    },
    [onRequireAuth]
  );

  const handleRunBackup = useCallback(() => {
    const execute = async () => {
      const store = useDashboardStore.getState();
      setBackingUp(true);
      const res = await postSystemBackup(store.token, 7);
      if (!mountedRef.current) return;
      setBackingUp(false);

      if (res.status === 401) {
        store.clearSession();
        store.openAuthModalWithAction(() => {
          void execute();
        });
        return;
      }

      if (res.ok && res.data?.ok) {
        setLastBackup(res.data);
        store.addToast(
          'success',
          `DR snapshot created: ${res.data.filename || 'snapshot.zip'}`
        );
      } else {
        store.addToast('error', res.data?.error || res.error || 'DR backup failed');
      }
    };

    onRequireAuth(() => {
      void execute();
    });
  }, [onRequireAuth]);

  const handleRotateMobileKey = useCallback(() => {
    const execute = async () => {
      const store = useDashboardStore.getState();
      setRotatingKey(true);
      const res = await postRotateMobileKey(store.token);
      if (!mountedRef.current) return;
      setRotatingKey(false);

      if (res.status === 401) {
        store.clearSession();
        store.openAuthModalWithAction(() => {
          void execute();
        });
        return;
      }

      if (res.ok && res.data?.ok) {
        setRevealedKey(res.data.api_key);
        setCopied(false);
        setStatus((prev) =>
          prev ? { ...prev, mobile_api: res.data!.mobile_api } : prev
        );
        store.addToast('success', 'Mobile Shortcut API key generated (copy it now)');
      } else {
        store.addToast('error', res.error || 'Failed to generate Mobile API key');
      }
    };

    onRequireAuth(() => {
      void execute();
    });
  }, [onRequireAuth]);

  const handleRevokeMobileKey = useCallback(() => {
    const execute = async () => {
      const store = useDashboardStore.getState();
      setRevokingKey(true);
      const res = await deleteMobileKey(store.token);
      if (!mountedRef.current) return;
      setRevokingKey(false);

      if (res.status === 401) {
        store.clearSession();
        store.openAuthModalWithAction(() => {
          void execute();
        });
        return;
      }

      if (res.ok && res.data?.ok) {
        setRevealedKey('');
        setStatus((prev) =>
          prev ? { ...prev, mobile_api: res.data!.mobile_api } : prev
        );
        store.addToast('warning', 'Mobile Shortcut API key revoked');
      } else {
        store.addToast('error', res.error || 'Failed to revoke Mobile API key');
      }
    };

    onRequireAuth(() => {
      void execute();
    });
  }, [onRequireAuth]);

  const handleCopyKey = useCallback(async () => {
    if (!revealedKey) return;
    try {
      await navigator.clipboard.writeText(revealedKey);
      setCopied(true);
      useDashboardStore.getState().addToast('success', 'Mobile API key copied to clipboard');
      window.setTimeout(() => {
        if (mountedRef.current) setCopied(false);
      }, 2500);
    } catch {
      useDashboardStore.getState().addToast('warning', 'Clipboard copy blocked; copy manually');
    }
  }, [revealedKey]);

  const cfg = status?.config;
  const night = status?.night_profile;
  const valveSlots = Object.entries(status?.ram_valve.slots ?? {});
  const mobileApi = status?.mobile_api;
  const originHint =
    typeof window !== 'undefined' ? window.location.origin : 'http://localhost:7700';

  return (
    <OpsCard className="space-y-4">
      <CardHeader
        icon={<ShieldCheck className="w-4 h-4 text-ops-ok" />}
        title="24/7 Host Resilience & Mobile Shortcut API"
        subtitle="MuMu RAM Leak Auto-Valve, Windows Night Power-Cap, DR Snapshots, and Bearer-authenticated Mobile Shortcuts."
        badge={
          <div className="flex flex-wrap items-center gap-1.5">
            <StatusBadge tone={cfg?.ram_valve_enabled ? 'ok' : 'muted'} dot>
              {cfg?.ram_valve_enabled ? 'Valve Armed' : 'Valve Off'}
            </StatusBadge>
            <StatusBadge tone={night?.night_active ? 'info' : 'muted'} dot>
              {night?.night_active ? 'Night Cap Active' : 'Day Plan'}
            </StatusBadge>
          </div>
        }
        actions={
          <button
            type="button"
            disabled={loading}
            onClick={() => void fetchStatus()}
            className="ops-btn h-7 px-2.5 text-[11px] bg-ops-elevated hover:bg-ops-border text-ops-secondary border border-ops-border"
          >
            <RefreshCw className={`w-3 h-3 ${loading ? 'animate-spin' : ''}`} />
            <span>Refresh</span>
          </button>
        }
      />

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        {/* Column 1: RAM Valve & Night Power-Cap */}
        <div className="space-y-3 min-w-0">
          {/* #14 RAM Leak Auto-Valve */}
          <div className="rounded-md border border-ops-border bg-ops-inset divide-y divide-ops-border text-xs">
            <div className="px-3 py-2.5 flex items-center justify-between gap-2">
              <div className="min-w-0">
                <div className="font-medium text-ops-text">MuMu RAM Leak Auto-Valve</div>
                <div className="text-[11px] text-ops-muted">
                  Safe-gated controlled restart on sustained leak (4h cooldown).
                </div>
              </div>
              <OpsSwitch
                ariaLabel="Toggle RAM Leak Auto-Valve"
                checked={Boolean(cfg?.ram_valve_enabled)}
                pending={savingKey === 'ram_valve_enabled'}
                disabled={!cfg}
                tone="ok"
                onChange={(next) => patchConfig({ ram_valve_enabled: next }, 'ram_valve_enabled')}
              />
            </div>

            <div className="px-3 py-2.5 flex items-center justify-between gap-2">
              <div>
                <div className="font-medium text-ops-text">RSS Threshold</div>
                <div className="text-[11px] text-ops-muted">
                  Sustain {Math.round((cfg?.ram_valve_sustain_sec ?? 300) / 60)}m | Cooldown{' '}
                  {Math.round((cfg?.ram_valve_cooldown_sec ?? 14400) / 3600)}h
                </div>
              </div>
              <div className="flex items-center gap-1.5">
                <button
                  type="button"
                  disabled={!cfg || savingKey === 'ram_valve_threshold_mb' || cfg.ram_valve_threshold_mb <= 1400}
                  onClick={() =>
                    cfg &&
                    patchConfig(
                      { ram_valve_threshold_mb: Math.max(1200, cfg.ram_valve_threshold_mb - 200) },
                      'ram_valve_threshold_mb'
                    )
                  }
                  aria-label="Decrease RAM valve threshold"
                  className="ops-btn w-7 h-7 bg-ops-elevated hover:bg-ops-border border border-ops-border text-ops-text font-mono"
                >
                  -
                </button>
                <span className="num font-mono text-xs font-semibold text-ops-warn min-w-[66px] text-center">
                  {cfg ? `${cfg.ram_valve_threshold_mb} MB` : '-'}
                </span>
                <button
                  type="button"
                  disabled={!cfg || savingKey === 'ram_valve_threshold_mb' || cfg.ram_valve_threshold_mb >= 8000}
                  onClick={() =>
                    cfg &&
                    patchConfig(
                      { ram_valve_threshold_mb: Math.min(8192, cfg.ram_valve_threshold_mb + 200) },
                      'ram_valve_threshold_mb'
                    )
                  }
                  aria-label="Increase RAM valve threshold"
                  className="ops-btn w-7 h-7 bg-ops-elevated hover:bg-ops-border border border-ops-border text-ops-text font-mono"
                >
                  +
                </button>
              </div>
            </div>

            <div className="px-3 py-2 flex flex-wrap items-center justify-between gap-2 text-[11px] font-mono text-ops-muted">
              <span>Restarts triggered: {status?.ram_valve.total_restarts ?? 0}</span>
              <div className="flex flex-wrap items-center gap-1.5">
                {valveSlots.length === 0 ? (
                  <span>No active slots sampled yet</span>
                ) : (
                  valveSlots.map(([slot, info]) => (
                    <StatusBadge
                      key={slot}
                      tone={
                        info.last_status?.startsWith('blocked')
                          ? 'warn'
                          : info.last_status === 'triggered'
                          ? 'danger'
                          : 'ok'
                      }
                    >
                      S{slot}: {info.last_ram_mb ? `${Math.round(info.last_ram_mb)}MB` : '-'} ({info.last_status || 'ok'})
                    </StatusBadge>
                  ))
                )}
              </div>
            </div>
          </div>

          {/* #15 Windows Night Power-Cap */}
          <div className="rounded-md border border-ops-border bg-ops-inset divide-y divide-ops-border text-xs">
            <div className="px-3 py-2.5 flex items-center justify-between gap-2">
              <div className="min-w-0">
                <div className="font-medium text-ops-text flex items-center gap-1.5">
                  <Moon className="w-3.5 h-3.5 text-ops-telemetry" />
                  <span>Night Power-Cap Schedule</span>
                </div>
                <div className="text-[11px] text-ops-muted">
                  Switches to Windows Power Saver overnight and restores original plan.
                </div>
              </div>
              <OpsSwitch
                ariaLabel="Toggle Night Power-Cap Profile"
                checked={Boolean(cfg?.night_profile_enabled)}
                pending={savingKey === 'night_profile_enabled'}
                disabled={!cfg}
                tone="accent"
                onChange={(next) =>
                  patchConfig({ night_profile_enabled: next }, 'night_profile_enabled')
                }
              />
            </div>

            <div className="px-3 py-2.5 flex flex-wrap items-center justify-between gap-2">
              <span className="font-medium text-ops-text">Night Window</span>
              <div className="flex items-center gap-2">
                <select
                  aria-label="Night start hour"
                  disabled={!cfg || savingKey === 'night_hours'}
                  value={cfg?.night_start_hour ?? 1}
                  onChange={(e) =>
                    patchConfig({ night_start_hour: Number(e.target.value) }, 'night_hours')
                  }
                  className="ops-input num h-8 px-2 text-xs font-mono"
                >
                  {HOURS.map((h) => (
                    <option key={h} value={h}>
                      {formatHour(h)}
                    </option>
                  ))}
                </select>
                <span className="text-ops-muted font-mono">to</span>
                <select
                  aria-label="Night end hour"
                  disabled={!cfg || savingKey === 'night_hours'}
                  value={cfg?.night_end_hour ?? 7}
                  onChange={(e) =>
                    patchConfig({ night_end_hour: Number(e.target.value) }, 'night_hours')
                  }
                  className="ops-input num h-8 px-2 text-xs font-mono"
                >
                  {HOURS.map((h) => (
                    <option key={h} value={h}>
                      {formatHour(h)}
                    </option>
                  ))}
                </select>
              </div>
            </div>

            <div className="px-3 py-2 flex flex-wrap items-center justify-between gap-2 text-[11px] font-mono text-ops-muted">
              <span>
                Active GUID:{' '}
                <span className="text-ops-secondary">
                  {shortGuid(night?.active_scheme_guid || '')}
                </span>
              </span>
              {night?.saved_day_guid && (
                <span>
                  Saved Day:{' '}
                  <span className="text-ops-ok">{shortGuid(night.saved_day_guid)}</span>
                </span>
              )}
            </div>
          </div>
        </div>

        {/* Column 2: One-Click DR Backup & Mobile Shortcut API Key */}
        <div className="space-y-3 min-w-0">
          {/* DR Backup Snapshot */}
          <div className="p-3 rounded-md border border-ops-border bg-ops-inset space-y-2.5 text-xs">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="min-w-0">
                <div className="font-medium text-ops-text flex items-center gap-1.5">
                  <Archive className="w-3.5 h-3.5 text-ops-accent" />
                  <span>DR Backup Snapshot</span>
                </div>
                <div className="text-[11px] text-ops-muted">
                  Exports redacted config, Discord state, docs, and SPTS settings (keeps 7).
                </div>
              </div>
              <button
                type="button"
                disabled={backingUp}
                onClick={handleRunBackup}
                className="ops-btn h-8 px-3 bg-ops-accent hover:bg-blue-500 text-white text-xs font-semibold shrink-0"
              >
                {backingUp ? (
                  <Loader2 className="w-3.5 h-3.5 animate-spin" />
                ) : (
                  <Archive className="w-3.5 h-3.5" />
                )}
                <span>{backingUp ? 'Backing up...' : 'Create Snapshot'}</span>
              </button>
            </div>

            {lastBackup && (
              <div className="px-2.5 py-2 rounded bg-ops-surface border border-ops-border flex flex-wrap items-center justify-between gap-2 text-[11px] font-mono">
                <span className="text-ops-text truncate">{lastBackup.filename}</span>
                <div className="flex items-center gap-1.5">
                  <StatusBadge tone="ok">
                    {lastBackup.entry_count ?? 0} files
                  </StatusBadge>
                  {lastBackup.verified_clean && (
                    <StatusBadge tone="info">Secret-Free</StatusBadge>
                  )}
                </div>
              </div>
            )}
          </div>

          {/* #24 Mobile Shortcut API Key */}
          <div className="p-3 rounded-md border border-ops-border bg-ops-inset space-y-3 text-xs">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="min-w-0">
                <div className="font-medium text-ops-text flex items-center gap-1.5">
                  <Smartphone className="w-3.5 h-3.5 text-ops-warn" />
                  <span>Mobile Shortcut API Key</span>
                </div>
                <div className="text-[11px] text-ops-muted">
                  Bearer-authenticated endpoints for iOS Shortcuts & Android Widgets.
                </div>
              </div>
              <div className="flex items-center gap-1.5">
                <StatusBadge tone={mobileApi?.configured ? 'ok' : 'muted'} dot>
                  {mobileApi?.configured ? 'Configured' : 'Unset'}
                </StatusBadge>
                <StatusBadge tone="info">
                  {mobileApi?.rate_limit_per_min ?? 12}/min
                </StatusBadge>
              </div>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              {mobileApi?.configured ? (
                <ConfirmButton
                  compact
                  tone="warn"
                  label="Rotate Key"
                  confirmLabel="Rotate Now"
                  pendingLabel="Rotating..."
                  icon={<KeyRound className="w-3.5 h-3.5" />}
                  pending={rotatingKey}
                  onConfirm={handleRotateMobileKey}
                />
              ) : (
                <button
                  type="button"
                  disabled={rotatingKey}
                  onClick={handleRotateMobileKey}
                  className="ops-btn h-7 px-2.5 text-[11px] bg-ops-accent hover:bg-blue-500 text-white border border-ops-accent"
                >
                  {rotatingKey ? (
                    <Loader2 className="w-3.5 h-3.5 animate-spin" />
                  ) : (
                    <KeyRound className="w-3.5 h-3.5" />
                  )}
                  <span>Generate Key</span>
                </button>
              )}

              {mobileApi?.configured && (
                <ConfirmButton
                  compact
                  tone="danger"
                  label="Revoke Key"
                  confirmLabel="Revoke"
                  pendingLabel="Revoking..."
                  icon={<Trash2 className="w-3.5 h-3.5" />}
                  pending={revokingKey}
                  onConfirm={handleRevokeMobileKey}
                />
              )}
            </div>

            {revealedKey && (
              <div className="p-2.5 rounded-md border border-ops-warn/40 bg-ops-warn/10 space-y-2">
                <div className="flex items-center justify-between gap-2 text-[11px] font-medium text-ops-warn">
                  <span>One-time key display. Save this now before dismissing.</span>
                  <button
                    type="button"
                    aria-label="Dismiss revealed key"
                    onClick={() => setRevealedKey('')}
                    className="text-ops-muted hover:text-ops-text"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                </div>
                <div className="flex items-center gap-2">
                  <code className="flex-1 px-2 py-1.5 rounded bg-ops-surface border border-ops-border font-mono text-[11px] text-ops-text break-all select-all">
                    {revealedKey}
                  </code>
                  <button
                    type="button"
                    onClick={() => void handleCopyKey()}
                    className="ops-btn h-8 px-2.5 bg-ops-elevated hover:bg-ops-border border border-ops-border text-ops-text shrink-0"
                  >
                    {copied ? <Check className="w-3.5 h-3.5 text-ops-ok" /> : <Copy className="w-3.5 h-3.5" />}
                    <span>{copied ? 'Copied' : 'Copy'}</span>
                  </button>
                </div>
              </div>
            )}

            <div className="p-2.5 rounded bg-ops-surface border border-ops-border space-y-1.5 font-mono text-[11px] text-ops-secondary overflow-x-auto">
              <div className="text-[10px] uppercase tracking-wider text-ops-muted">
                Shortcut / curl Hint
              </div>
              <pre className="whitespace-pre-wrap break-all text-[11px] text-ops-text">
                {`curl -X POST ${originHint}/api/mobile/action/spts_status -H "Authorization: Bearer <KEY>"`}
              </pre>
              <div className="text-[10px] text-ops-muted">
                Actions: snap_mumu, ram_boost, spts_status, toggle_pause, audit_sync, dr_backup | GET /api/mobile/status
              </div>
            </div>
          </div>
        </div>
      </div>
    </OpsCard>
  );
};
