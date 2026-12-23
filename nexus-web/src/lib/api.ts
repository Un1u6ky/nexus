export interface Permissions {
  deviceInfo: boolean;
  files: boolean;
  clipboard: boolean;
  handoff: boolean;
  screen: boolean;
  remoteInput: boolean;
  media: boolean;
  notifications: boolean;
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

export type Section = 'overview' | 'devices' | 'files' | 'clipboard' | 'handoff' | 'notifications' | 'media' | 'screen' | 'remote' | 'control' | 'settings';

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

/// The phone's microphone as it reaches the browser.
export interface MediaEvent {
  type: 'event';
  kind: 'media';
  state: 'ready' | 'audio' | 'video-config' | 'video' | 'stopped';
  timestamp?: number;
  sampleRate?: number;
  channels?: number;
  /// Int16 PCM, base64, channels interleaved.
  data?: string;
  codec?: string;
  /// avcC, base64.
  description?: string;
  keyframe?: boolean;
  at: number;
}

/// One notification feature message from a phone, as the app sent it.
export interface NotificationEvent {
  type: 'event';
  kind: 'notification';
  deviceId: string;
  /// The app's JSON envelope: post, dismiss, or error.
  json: string;
  at: number;
}

export interface NotificationPost {
  kind?: string;
  id?: string;
  app?: string;
  title?: string;
  body?: string;
  time?: number;
  reply?: boolean;
  reason?: string;
}

/// A notification kept in the browser's list.
export interface ShownNotification {
  key: string;
  /// The phone's notification id, used by a later dismiss.
  id: string;
  deviceId: string;
  app: string;
  title: string;
  body: string;
  time: number;
  dismissed: boolean;
  /// The phone's app takes a typed answer.
  reply: boolean;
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

export async function trustedDevices(): Promise<NexusDevice[]> {
  const result = await request<{ devices: NexusDevice[] }>('/api/v1/devices');
  return result.devices;
}

export async function webBrowsers(): Promise<WebBrowserDevice[]> {
  const result = await request<{ browsers: WebBrowserDevice[] }>('/api/v1/browsers');
  return result.browsers;
}

export async function replyNotification(deviceId: string, id: string, text: string): Promise<void> {
  await request<void>('/api/v1/notifications/reply', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ deviceId, id, text }),
  });
}

/// Runs one of the app's allowed actions on the computer that serves the page.
export async function deviceCommand(action: string, value?: number): Promise<void> {
  await request<void>('/api/v1/device/command', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(value === undefined ? { action } : { action, value }),
  });
}

/// The last volume and mute state this computer reported.
export async function deviceState(): Promise<DeviceState> {
  return request<DeviceState>('/api/v1/device/state');
}

/// Asks the native app for fresh volume and mute state; the answer arrives as a `device-state` event.
export async function requestDeviceState(): Promise<void> {
  await request<void>('/api/v1/device/state', { method: 'POST' });
}

export interface MediaDevice {
  deviceId: string;
  name: string;
  platform: string;
  camera: boolean;
  microphone: boolean;
}

export async function mediaDevices(): Promise<MediaDevice[]> {
  const result = await request<{ devices: MediaDevice[] }>('/api/v1/media/devices');
  return result.devices;
}

export async function openMedia(deviceId: string, video: boolean, audio: boolean): Promise<void> {
  await request<void>('/api/v1/media/open', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ deviceId, video, audio }),
  });
}

export async function closeMedia(): Promise<void> {
  await request<void>('/api/v1/media/close', { method: 'POST' });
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
