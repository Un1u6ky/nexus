export interface Permissions {
  deviceInfo: boolean;
  files: boolean;
  clipboard: boolean;
  handoff: boolean;
  screen: boolean;
  remoteInput: boolean;
  media: boolean;
  deviceControl: boolean;
}

export interface BrowserInfo {
  deviceId: string;
  name: string;
  platform: 'web';
  connected: boolean;
  activeSessions: number;
  createdUnix: number;
  lastSeenUnix: number;
  permissions: Permissions;
}

export interface HostInfo {
  deviceId: string;
  name: string;
  platform: string;
  capabilities: string[];
  webAccess: boolean;
}

export type Section = 'devices' | 'share' | 'media' | 'screen' | 'remote' | 'settings';
export type ShareTab = 'files' | 'clipboard' | 'handoff';
export type RemoteTab = 'touchpad' | 'control';

export interface SessionState {
  type: 'state';
  apiVersion: string;
  browser: BrowserInfo | null;
  host: HostInfo;
  permissions: Permissions;
  sections: Section[];
  serverTime: number;
}

export interface NexusDevice {
  deviceId: string;
  name: string;
  platform: string;
  /// The computer that runs Nexus Web; text or files sent to it stay on it.
  host: boolean;
  /// A paired browser: content sent to it arrives in that browser.
  browser?: boolean;
  current?: boolean;
}

export interface WebBrowserDevice {
  deviceId: string;
  name: string;
  platform: 'web';
  connected: boolean;
  current: boolean;
}

/// One clipboard text the core received from a trusted device.
export interface ClipboardTextEvent {
  type: 'event';
  kind: 'clipboard';
  deviceId: string;
  /// null when the text is over the browser limit; bytes still says how large it was.
  text: string | null;
  bytes: number;
  at: number;
}

/// One clipboard image from a device, kept by the computer under `id`.
export interface ClipboardImageEvent {
  type: 'event';
  kind: 'clipboard-image';
  deviceId: string;
  id: string;
  bytes: number;
  at: number;
}

/// One step of a file transfer the computer reports.
export interface TransferEvent {
  type: 'event';
  kind: 'transfer';
  state: 'progress' | 'completed' | 'failed' | 'cancelled';
  transferId: string;
  deviceId?: string;
  name?: string;
  done?: number;
  total?: number;
  speed?: number;
  eta?: number;
  sha256?: string;
  message?: string;
  /// True when the computer saved the file and the browser may download it.
  downloadable?: boolean;
  at: number;
}

/// A file sent to this browser by the computer or another browser.
export interface SharedFileEvent {
  type: 'event';
  kind: 'file';
  id: string;
  deviceId: string;
  name: string;
  bytes: number;
  at: number;
}

/// A link or text sent to this browser through Handoff.
export interface HandoffEvent {
  type: 'event';
  kind: 'handoff';
  deviceId: string;
  url?: string | null;
  text?: string | null;
  at: number;
}

/// A command the desktop app sends to the browser (for example a media source toggle).
export interface CommandEvent {
  type: 'event';
  kind: 'command';
  action: string;
  json: string;
  at: number;
}

/// The controlled computer's current volume and mute state, reported by the native app.
export interface DeviceState {
  volume: number | null;
  muted: boolean | null;
  actions: string[];
}

export interface DeviceStateEvent extends DeviceState {
  type: 'event';
  kind: 'device-state';
  at: number;
}

export interface UploadResult {
  transferId: string;
  name: string;
  bytes: number;
  sha256: string;
  saved?: boolean;
}

export interface PublicInfo {
  service: string;
  apiVersion: string;
  deviceName: string;
  pairingRequired: boolean;
  certificateFingerprint: string;
  urls?: string[];
  bootstrapUrls?: string[];
}

export class ApiError extends Error {
  constructor(public code: string, public status: number) {
    super(code);
    this.name = 'ApiError';
  }
}

async function request<T>(path: string, init: RequestInit = {}): Promise<T> {
  const response = await fetch(path, {
    ...init,
    credentials: 'same-origin',
    headers: { Accept: 'application/json', ...(init.headers || {}) },
  });
  if (response.status === 204) return undefined as T;
  const body = await response.json().catch(() => null);
  if (!response.ok) {
    throw new ApiError(body?.error?.code || 'network', response.status);
  }
  return body as T;
}

export function publicInfo(): Promise<PublicInfo> {
  return request<PublicInfo>('/api/v1/info');
}

export function currentSession(): Promise<SessionState> {
  return request<SessionState>('/api/v1/session');
}

export async function openSession(credential: string): Promise<SessionState> {
  const result = await request<{ state: SessionState }>('/api/v1/sessions', {
    method: 'POST',
    headers: { Authorization: `Bearer ${credential}` },
  });
  return result.state;
}

export async function pair(code: string, name: string): Promise<{ credential: string; state: SessionState }> {
  return request<{ credential: string; state: SessionState }>('/api/v1/pair', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ code, name }),
  });
}

export async function disconnect(): Promise<void> {
  await request<void>('/api/v1/session', { method: 'DELETE' });
}

export async function clipboardDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/clipboard/devices');
  return result.devices;
}

export async function handoffDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/handoff/devices');
  return result.devices;
}

export async function fileDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/files/devices');
  return result.devices;
}

export async function mediaDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/media/devices');
  return result.devices;
}

export async function screenDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/screen/devices');
  return result.devices;
}

export async function remoteDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/remote/devices');
  return result.devices;
}

export async function webBrowsers(): Promise<WebBrowserDevice[]> {
  const result = await request<{ browsers: WebBrowserDevice[] }>('/api/v1/browsers');
  return result.browsers;
}

/// Runs one of the app's allowed actions on the computer that serves the page or on an online desktop target.
export async function deviceCommand(action: string, value?: number, deviceId?: string): Promise<void> {
  const body: Record<string, unknown> = value === undefined ? { action } : { action, value };
  if (deviceId) body.deviceId = deviceId;
  await request<void>('/api/v1/device/command', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
}

/// The last volume and mute state this computer reported.
export async function deviceState(): Promise<DeviceState> {
  return request<DeviceState>('/api/v1/device/state');
}

/// Asks the native app for fresh volume and mute state; the answer arrives as a `device-state` event.
export async function requestDeviceState(deviceId?: string): Promise<void> {
  const query = deviceId ? `?device=${encodeURIComponent(deviceId)}` : '';
  await request<void>(`/api/v1/device/state${query}`, { method: 'POST' });
}

/// Continues a link or text on another device: a link opens there, text goes to its clipboard.
export async function handoff(deviceId: string, text: string): Promise<void> {
  await request<void>('/api/v1/handoff', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ deviceId, text }),
  });
}

export async function sendClipboard(deviceId: string, text: string): Promise<void> {
  await request<void>('/api/v1/clipboard', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ deviceId, text }),
  });
}

const UPLOAD_CHUNK = 4 * 1024 * 1024;

interface UploadState {
  uploadId: string;
  offset: number;
  name: string;
  size: number;
}

async function createUpload(deviceId: string, file: File): Promise<UploadState> {
  return request<UploadState>('/api/v1/uploads', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: file.name, size: file.size, device: deviceId }),
  });
}

export interface RunningUpload {
  promise: Promise<UploadResult>;
  abort: () => void;
}

/// Sends a file in slices. A dropped connection or a reloaded page continues from the last saved
/// offset, because the computer keeps the part it already has.
export function uploadFile(deviceId: string, file: File, onUpload: (fraction: number) => void): RunningUpload {
  const controller = new AbortController();
  let uploadId = '';
  const promise = (async () => {
    let state = await createUpload(deviceId, file);
    uploadId = state.uploadId;
    onUpload(file.size ? state.offset / file.size : 0);
    let attempts = 0;
    while (state.offset < file.size) {
      if (controller.signal.aborted) throw new ApiError('cancelled', 0);
      const end = Math.min(state.offset + UPLOAD_CHUNK, file.size);
      try {
        const result = await request<{ offset: number }>(`/api/v1/uploads/${encodeURIComponent(uploadId)}`, {
          method: 'PUT',
          headers: { 'Content-Type': 'application/octet-stream', 'X-Offset': String(state.offset) },
          body: file.slice(state.offset, end),
        });
        state = { ...state, offset: result.offset };
        attempts = 0;
      } catch (error) {
        if (controller.signal.aborted) throw new ApiError('cancelled', 0);
        if (++attempts >= 5) throw error;
        await new Promise((resolve) => setTimeout(resolve, attempts * 1000));
        // The computer is the authority on how much it already has.
        state = await createUpload(deviceId, file);
        uploadId = state.uploadId;
      }
      onUpload(file.size ? state.offset / file.size : 1);
    }
    return await request<UploadResult>(`/api/v1/uploads/${encodeURIComponent(uploadId)}/finish`, { method: 'POST' });
  })();
  return {
    promise,
    abort: () => {
      controller.abort();
      if (uploadId) void request<void>(`/api/v1/uploads/${encodeURIComponent(uploadId)}`, { method: 'DELETE' }).catch(() => undefined);
    },
  };
}

export async function cancelTransfer(transferId: string): Promise<void> {
  await request<void>(`/api/v1/files/${encodeURIComponent(transferId)}/cancel`, { method: 'POST' });
}
