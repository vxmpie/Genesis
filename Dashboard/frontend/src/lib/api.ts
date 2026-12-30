import type {
  AlertsConfigUpdatePayload,
  AlertsPurgeResult,
  AlertsStatus,
  AlertTestResult,
  ClientConfig,
  ComponentCleanupPreview,
  ComponentCleanupResult,
  DrBackupResult,
  MobileApiMaskedConfig,
  MobileKeyRotateResult,
  ResilienceConfig,
  ResilienceStatus,
  ShadowCleanupPreview,
  ShadowCleanupResult,
  SptsLiveSnapshot,
  SptsRemoteResult,
  TunnelRestartResult,
} from '../types/dashboard';
import { isRecord } from '../types/ws';

export type LoginResult =
  | { ok: true; token: string }
  | { ok: false; status: number; error: string; retryAfterSeconds?: number };

export interface ApiResponse<T> {
  ok: boolean;
  status: number;
  data?: T;
  error?: string;
}

async function apiFetch<T>(
  path: string,
  init: RequestInit = {},
  token = ''
): Promise<ApiResponse<T>> {
  const headers = new Headers(init.headers);
  if (!headers.has('Content-Type') && init.body !== undefined) {
    headers.set('Content-Type', 'application/json');
  }
  if (token) {
    headers.set('X-Auth-Token', token);
  }

  try {
    const res = await fetch(path, { ...init, headers });
    const raw: unknown = await res.json().catch(() => null);
    if (!res.ok) {
      const errorMsg =
        isRecord(raw) && typeof raw.error === 'string'
          ? raw.error
          : `Request failed (HTTP ${res.status})`;
      return {
        ok: false,
        status: res.status,
        data: isRecord(raw) ? (raw as T) : undefined,
        error: errorMsg,
      };
    }
    return { ok: true, status: res.status, data: raw as T };
  } catch (err) {
    return {
      ok: false,
      status: 0,
      error: err instanceof Error ? err.message : 'Network request failed',
    };
  }
}

export async function loginWithPin(pin: string): Promise<LoginResult> {
  try {
    const res = await fetch('/api/auth/login', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ pin }),
    });
    const raw: unknown = await res.json().catch(() => null);
    if (res.ok && isRecord(raw) && typeof raw.token === 'string') {
      return { ok: true, token: raw.token };
    }
    const errMsg =
      isRecord(raw) && typeof raw.error === 'string'
        ? raw.error
        : 'Invalid PIN code. Please try again.';
    const retryAfter =
      isRecord(raw) && typeof raw.retry_after_seconds === 'number'
        ? raw.retry_after_seconds
        : undefined;
    return {
      ok: false,
      status: res.status,
      error: errMsg,
      retryAfterSeconds: retryAfter,
    };
  } catch {
    return {
      ok: false,
      status: 0,
      error: 'Connection error. Could not verify PIN.',
    };
  }
}

export async function putAlertsConfig(
  payload: AlertsConfigUpdatePayload,
  token: string
): Promise<ApiResponse<{ ok: boolean; alerts: AlertsStatus }>> {
  return apiFetch<{ ok: boolean; alerts: AlertsStatus }>(
    '/api/alerts/config',
    { method: 'PUT', body: JSON.stringify(payload) },
    token
  );
}

export async function postTestAlert(token: string): Promise<ApiResponse<AlertTestResult>> {
  return apiFetch<AlertTestResult>(
    '/api/alerts/test',
    { method: 'POST', body: JSON.stringify({}) },
    token
  );
}

export async function postPurgeDiscordAlerts(
  payload: { limit?: number; bot_only?: boolean },
  token: string
): Promise<ApiResponse<AlertsPurgeResult>> {
  return apiFetch<AlertsPurgeResult>(
    '/api/alerts/purge',
    { method: 'POST', body: JSON.stringify(payload) },
    token
  );
}

export async function postRestartTunnel(
  token: string
): Promise<ApiResponse<TunnelRestartResult>> {
  return apiFetch<TunnelRestartResult>(
    '/api/tunnel/restart',
    { method: 'POST', body: JSON.stringify({}) },
    token
  );
}

export async function postRestartServer(
  token: string
): Promise<ApiResponse<{ success: boolean; message: string }>> {
  return apiFetch<{ success: boolean; message: string }>(
    '/api/system/restart',
    { method: 'POST', body: JSON.stringify({}) },
    token
  );
}

export async function getComponentCleanupPreview(
  token: string
): Promise<ApiResponse<ComponentCleanupPreview>> {
  return apiFetch<ComponentCleanupPreview>('/api/deep-clean/component-cleanup/preview', {}, token);
}

export async function postComponentCleanupRun(
  token: string
): Promise<ApiResponse<ComponentCleanupResult>> {
  return apiFetch<ComponentCleanupResult>(
    '/api/deep-clean/component-cleanup/run',
    { method: 'POST', body: JSON.stringify({}) },
    token
  );
}

export async function getShadowCleanupPreview(
  token: string
): Promise<ApiResponse<ShadowCleanupPreview>> {
  return apiFetch<ShadowCleanupPreview>('/api/deep-clean/shadow-cleanup/preview', {}, token);
}

export async function postShadowCleanupRun(
  token: string
): Promise<ApiResponse<ShadowCleanupResult>> {
  return apiFetch<ShadowCleanupResult>(
    '/api/deep-clean/shadow-cleanup/run',
    { method: 'POST', body: JSON.stringify({}) },
    token
  );
}

export interface ResolvePlaceResponse {
  place_id: number;
  game_name: string;
}

export async function resolveRobloxPlace(
  placeId: number,
  signal?: AbortSignal
): Promise<ResolvePlaceResponse | null> {
  try {
    const res = await fetch(`/api/roblox/resolve_place?place_id=${placeId}`, { signal });
    if (!res.ok) return null;
    const raw: unknown = await res.json().catch(() => null);
    if (
      isRecord(raw) &&
      typeof raw.place_id === 'number' &&
      typeof raw.game_name === 'string'
    ) {
      return { place_id: raw.place_id, game_name: raw.game_name };
    }
    return null;
  } catch {
    return null;
  }
}

// --- SPTS Live, Host Resilience & Mobile Shortcut API ---
export async function getSptsLive(
  force = false,
  signal?: AbortSignal
): Promise<ApiResponse<SptsLiveSnapshot>> {
  const url = force ? '/api/spts/live?force=1' : '/api/spts/live';
  return apiFetch<SptsLiveSnapshot>(url, { signal });
}

export async function postSptsRemote(
  payload: { action: string; args?: Record<string, unknown>; instance_idx?: number },
  token: string
): Promise<ApiResponse<SptsRemoteResult>> {
  return apiFetch<SptsRemoteResult>(
    '/api/spts/remote',
    { method: 'POST', body: JSON.stringify(payload) },
    token
  );
}

export async function getResilienceStatus(
  signal?: AbortSignal
): Promise<ApiResponse<ResilienceStatus>> {
  return apiFetch<ResilienceStatus>('/api/resilience/status', { signal });
}

export async function putResilienceConfig(
  patch: Partial<ResilienceConfig>,
  token: string
): Promise<ApiResponse<{ ok: boolean; resilience: ResilienceStatus; config?: ClientConfig }>> {
  return apiFetch<{ ok: boolean; resilience: ResilienceStatus; config?: ClientConfig }>(
    '/api/resilience/config',
    { method: 'PUT', body: JSON.stringify(patch) },
    token
  );
}

export async function postSystemBackup(
  token: string,
  keep = 7
): Promise<ApiResponse<DrBackupResult>> {
  return apiFetch<DrBackupResult>(
    '/api/system/backup',
    { method: 'POST', body: JSON.stringify({ keep }) },
    token
  );
}

export async function postRotateMobileKey(
  token: string
): Promise<ApiResponse<MobileKeyRotateResult>> {
  return apiFetch<MobileKeyRotateResult>(
    '/api/mobile/key/rotate',
    { method: 'POST', body: JSON.stringify({}) },
    token
  );
}

export async function deleteMobileKey(
  token: string
): Promise<ApiResponse<{ ok: boolean; mobile_api: MobileApiMaskedConfig }>> {
  return apiFetch<{ ok: boolean; mobile_api: MobileApiMaskedConfig }>(
    '/api/mobile/key',
    { method: 'DELETE' },
    token
  );
}
