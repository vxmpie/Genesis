import React, { useCallback, useEffect, useState } from 'react';
import { Layers, Loader2, RefreshCw } from 'lucide-react';
import { useDashboardStore } from '../../store/useDashboard';
import { getComponentCleanupPreview, postComponentCleanupRun } from '../../lib/api';
import type { ComponentCleanupPreview } from '../../types/dashboard';
import { StatusBadge } from '../ui';

const CONFIRM_MESSAGE =
  'Windows Component Store Cleanup (DISM StartComponentCleanup) is a heavy operation that can take up to 30 minutes.\n\n' +
  'All MuMu VMs must be offline before running it. It will be skipped automatically if a VM is running, ' +
  'a reboot is pending, or Windows servicing is active.\n\nContinue?';

export const ComponentCleanupPanel: React.FC = () => {
  const token = useDashboardStore((s) => s.token);
  const authRequired = useDashboardStore((s) => s.authRequired);
  const authenticated = useDashboardStore((s) => s.authenticated);
  const clearSession = useDashboardStore((s) => s.clearSession);
  const openAuthModalWithAction = useDashboardStore((s) => s.openAuthModalWithAction);
  const running = useDashboardStore((s) => s.isCleaningComponents);
  const setRunning = useDashboardStore((s) => s.setIsCleaningComponents);
  const result = useDashboardStore((s) => s.lastComponentCleanupResult);
  const setResult = useDashboardStore((s) => s.setLastComponentCleanupResult);

  const [preview, setPreview] = useState<ComponentCleanupPreview | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);

  const canAccess = !authRequired || authenticated;

  const refresh = useCallback(async () => {
    if (!canAccess) return;
    setLoading(true);
    const res = await getComponentCleanupPreview(token);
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
    void getComponentCleanupPreview(token).then((res) => {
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
      void getComponentCleanupPreview(token).then((res) => {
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
    if (running || !preview || preview.skip_reason || error) return;
    if (!window.confirm(CONFIRM_MESSAGE)) return;
    setRunning(true);
    setError('');
    const res = await postComponentCleanupRun(token);
    if (res.status === 401) {
      setRunning(false);
      clearSession();
      openAuthModalWithAction(() => {
        void refresh();
      });
      return;
    }
    if (res.ok && res.data) {
      if (res.data.started) {
        return;
      }
      setRunning(false);
      setResult(res.data);
    } else {
      setRunning(false);
      setError(res.error ?? 'Component cleanup request failed');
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
    running || loading || (canAccess && (!preview || Boolean(error) || Boolean(skipReason)));

  return (
    <div className="p-3 rounded-md bg-ops-inset border border-ops-border space-y-2 text-xs">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <Layers className="w-3.5 h-3.5 text-ops-warn" />
          <span className="font-medium text-ops-text">Windows Component Store Cleanup</span>
          <StatusBadge tone="muted">Manual only</StatusBadge>
          <StatusBadge tone="muted">Size unknown</StatusBadge>
        </div>
        <div className="flex items-center gap-2">
          <button
            type="button"
            disabled={!canAccess || loading || running}
            onClick={() => void refresh()}
            className="ops-btn h-7 px-2 bg-ops-surface hover:bg-ops-elevated border border-ops-border text-[11px] text-ops-secondary"
            title="Re-check safety gates"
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
            <span>{running ? 'Running DISM...' : 'Run Component Cleanup'}</span>
          </button>
        </div>
      </div>
      {!canAccess && (
        <div className="text-[11px] font-mono text-ops-muted">
          Authenticate to check DISM safety gates and run cleanup.
        </div>
      )}
      {canAccess && skipReason && (
        <div className="text-[11px] font-mono text-ops-warn">Unavailable: {skipReason}</div>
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
            ? `Completed (exit ${result.return_code ?? 0})${result.timestamp ? ` at ${result.timestamp}` : ''}`
            : `Failed: ${result.error ?? `exit ${result.return_code ?? '?'}`}`}
        </div>
      )}
    </div>
  );
};
