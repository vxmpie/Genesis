import React, { useCallback, useEffect, useState } from 'react';
import { History, Loader2, RefreshCw } from 'lucide-react';
import { useDashboardStore } from '../../store/useDashboard';
import { getShadowCleanupPreview, postShadowCleanupRun } from '../../lib/api';
import type { ShadowCleanupPreview } from '../../types/dashboard';
import { StatusBadge } from '../ui';

export const ShadowCleanupPanel: React.FC = () => {
  const token = useDashboardStore((s) => s.token);
  const authRequired = useDashboardStore((s) => s.authRequired);
  const authenticated = useDashboardStore((s) => s.authenticated);
  const clearSession = useDashboardStore((s) => s.clearSession);
  const openAuthModalWithAction = useDashboardStore((s) => s.openAuthModalWithAction);
  const running = useDashboardStore((s) => s.isCleaningShadows);
  const setRunning = useDashboardStore((s) => s.setIsCleaningShadows);
  const result = useDashboardStore((s) => s.lastShadowCleanupResult);
  const setResult = useDashboardStore((s) => s.setLastShadowCleanupResult);

  const [preview, setPreview] = useState<ShadowCleanupPreview | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);

  const canAccess = !authRequired || authenticated;

  const refresh = useCallback(async () => {
    if (!canAccess) return;
    setLoading(true);
    const res = await getShadowCleanupPreview(token);
    setLoading(false);
    if (res.status === 401) {
      clearSession();
      setPreview(null);
      setError('Authentication required');
      return;
    }
    if (res.ok && res.data) {
      setPreview(res.data);
      setError('');
      if (res.data.running !== undefined) {
        setRunning(Boolean(res.data.running));
      }
    } else {
      setPreview(null);
      setError(res.error ?? 'Failed to load preview');
    }
  }, [canAccess, clearSession, setRunning, token]);

  useEffect(() => {
    if (!canAccess) return;
    let active = true;
    void getShadowCleanupPreview(token).then((res) => {
      if (!active) return;
      if (res.status === 401) {
        clearSession();
        setPreview(null);
        setError('Authentication required');
        return;
      }
      if (res.ok && res.data) {
        setPreview(res.data);
        setError('');
        if (res.data.running !== undefined) {
          setRunning(Boolean(res.data.running));
        }
      } else {
        setPreview(null);
        setError(res.error ?? 'Failed to load preview');
      }
    });
    return () => {
      active = false;
    };
  }, [canAccess, clearSession, setRunning, token]);

  useEffect(() => {
    if (!running && canAccess && result) {
      let active = true;
      void getShadowCleanupPreview(token).then((res) => {
        if (active && res.ok && res.data) {
          setPreview(res.data);
        }
      });
      return () => {
        active = false;
      };
    }
  }, [canAccess, result, running, token]);

  const executeRun = useCallback(async () => {
    if (running || !preview || preview.skip_reason || error || preview.shadow_count === 0) return;
    const confirmMsg =
      `Delete all System Restore points and Volume Shadow Copies on C:?\n\n` +
      `This will permanently remove ${preview.shadow_count} restore point(s) using ${preview.used_gb} GB (${preview.used_mb} MB) on C:.\n\n` +
      `This action cannot be undone. Continue?`;
    if (!window.confirm(confirmMsg)) return;
    setRunning(true);
    setError('');
    const res = await postShadowCleanupRun(token);
    if (res.status === 401) {
      setRunning(false);
      clearSession();
      openAuthModalWithAction(() => {
        void refresh();
      });
      return;
    }
    setRunning(false);
    if (res.ok && res.data) {
      setResult(res.data);
    } else {
      setError(res.error ?? 'Shadow copy cleanup request failed');
    }
    void refresh();
  }, [
    clearSession,
    error,
    openAuthModalWithAction,
    preview,
    refresh,
    running,
    setResult,
    setRunning,
    token,
  ]);

  const handleRun = () => {
    if (!canAccess) {
      openAuthModalWithAction(() => {
        void refresh();
      });
      return;
    }
    void executeRun();
  };

  const skipReason = preview?.skip_reason ?? null;
  const runDisabled =
    running ||
    loading ||
    (canAccess && (!preview || Boolean(error) || Boolean(skipReason) || preview.shadow_count === 0));

  return (
    <div className="p-3 rounded-md bg-ops-inset border border-ops-border space-y-2 text-xs">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <History className="w-3.5 h-3.5 text-ops-warn" />
          <span className="font-medium text-ops-text">System Restore & Shadow Copies</span>
          <StatusBadge tone="muted">Manual only</StatusBadge>
          {preview ? (
            <StatusBadge tone={preview.shadow_count > 0 ? 'warn' : 'muted'}>
              {preview.used_gb} GB ({preview.shadow_count} pts)
            </StatusBadge>
          ) : (
            <StatusBadge tone="muted">0 pts</StatusBadge>
          )}
        </div>
        <div className="flex items-center gap-2">
          <button
            type="button"
            disabled={!canAccess || loading || running}
            onClick={() => void refresh()}
            className="ops-btn h-7 px-2 bg-ops-surface hover:bg-ops-elevated border border-ops-border text-[11px] text-ops-secondary"
            title="Re-check shadow copy storage"
          >
            <RefreshCw className={`w-3.5 h-3.5 ${loading ? 'animate-spin' : ''}`} />
          </button>
          <button
            type="button"
            disabled={runDisabled}
            onClick={handleRun}
            className="ops-btn h-7 px-3 bg-ops-warn/10 hover:bg-ops-warn/20 border border-ops-warn/30 text-[11px] text-ops-warn"
          >
            {running && <Loader2 className="w-3.5 h-3.5 animate-spin" />}
            <span>{running ? 'Deleting Shadows...' : 'Delete Shadow Copies'}</span>
          </button>
        </div>
      </div>
      {!canAccess && (
        <div className="text-[11px] font-mono text-ops-muted">
          Authenticate to inspect shadow copy storage and run cleanup.
        </div>
      )}
      {canAccess && skipReason && (
        <div className="text-[11px] font-mono text-ops-warn">Unavailable: {skipReason}</div>
      )}
      {canAccess && !skipReason && preview && preview.shadow_count === 0 && (
        <div className="text-[11px] font-mono text-ops-muted">
          No Volume Shadow Copies found on C:.
        </div>
      )}
      {canAccess && error && <div className="text-[11px] font-mono text-ops-danger">{error}</div>}
      {result && !running && (
        <div
          className={`text-[11px] font-mono ${
            result.skipped ? 'text-ops-warn' : result.ok ? 'text-ops-ok' : 'text-ops-danger'
          }`}
        >
          {result.skipped
            ? `Skipped: ${result.skip_reason ?? 'unsafe conditions'}`
            : result.ok
            ? `Freed ${result.freed_mb ?? 0} MB (${result.deleted_count ?? 0} deleted)${result.timestamp ? ` at ${result.timestamp}` : ''}`
            : `Failed: ${result.error ?? `exit ${result.return_code ?? '?'}`}`}
        </div>
      )}
    </div>
  );
};
