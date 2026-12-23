import type { MessageKey } from './i18n';

/// Maps a server or browser error code to the localized message and what to do.
export function errorKey(code: string | undefined): MessageKey {
  switch (code) {
    case 'permission':
      return 'errorPermission';
    case 'session':
      return 'errorSession';
    case 'too_many':
      return 'errorTooMany';
    case 'media_busy':
      return 'errorMediaBusy';
    case 'secure':
      return 'mediaSecureRequired';
    case 'camera_unsupported':
      return 'mediaCameraUnsupported';
    case 'no_encoder':
      return 'errorNoEncoder';
    case 'no_capture':
      return 'errorNoCapture';
    case 'camera_permission':
      return 'errorCameraPermission';
    case 'microphone_permission':
      return 'errorMicrophonePermission';
    case 'no_device':
      return 'errorNoDevice';
    case 'device_busy':
      return 'errorDeviceBusy';
    case 'not_supported':
      return 'errorNotSupported';
    case 'capture_failed':
      return 'errorCaptureFailed';
    case 'no_accessibility':
      return 'screenNoAccessibility';
    case 'no_screen_recording':
      return 'screenNoScreenRecording';
    case 'video':
      return 'screenVideoUnsupported';
    default:
      return 'errorCore';
  }
}

/// Reads the big-endian binary header of a screen or media message.
export function readHeader(data: ArrayBuffer, headerLength: number): { kind: number; timestamp: number; flags: number; width: number; height: number; payload: Uint8Array } | null {
  if (data.byteLength < headerLength) return null;
  const view = new DataView(data);
  const kind = view.getUint8(0);
  const hi = view.getUint32(1, false);
  const lo = view.getUint32(5, false);
  const timestamp = hi * 4294967296 + lo;
  const flags = view.getUint8(9);
  let width = 0;
  let height = 0;
  let len = 0;
  if (headerLength === 18) {
    width = view.getUint16(10, false);
    height = view.getUint16(12, false);
    len = view.getUint32(14, false);
    if (data.byteLength !== 18 + len) return null;
    return { kind, timestamp, flags, width, height, payload: new Uint8Array(data, 18, len) };
  }
  len = view.getUint32(10, false);
  if (data.byteLength !== 14 + len) return null;
  return { kind, timestamp, flags, width, height, payload: new Uint8Array(data, 14, len) };
}

/// The codec string of an avcC description: `avc1.PPCCLL`.
export function avcCodec(description: Uint8Array): string {
  if (description.length < 4) return 'avc1.42001f';
  const hex = (value: number) => value.toString(16).padStart(2, '0').toUpperCase();
  return `avc1.${hex(description[1])}${hex(description[2])}${hex(description[3])}`;
}
