<script lang="ts">
  import { onDestroy, onMount, tick } from 'svelte';
  import workletUrl from '../audio-worklet.js?url';
  import { ApiError, closeMedia, mediaDevices, openMedia, type MediaDevice, type MediaEvent } from './api';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import { errorKey, readHeader } from './vision';

  export let language: Language;
  /// The newest media message from the computer.
  export let event: MediaEvent | null = null;

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);

  // ---------- Phone → browser ----------
  let phones: MediaDevice[] = [];
  let phone = '';
  let wantCamera = true;
  let wantAudio = true;
  let running = false;
  let busy = false;
  let mediaError = '';
  let mediaNotice = '';

  let context: AudioContext | null = null;
  let playing = false;
  let nextTime = 0;
  let handled: MediaEvent | null = null;
  let format = '';
  let blocks = 0;
  let canvas: HTMLCanvasElement | null = null;
  let decoder: VideoDecoder | null = null;
  let decoderConfig: VideoDecoderConfig | null = null;
  let waitingForKey = true;
  let videoError = '';

  $: picked = phones.find((item) => item.deviceId === phone);
  $: video = wantCamera && picked?.camera === true;
  $: audio = wantAudio && picked?.microphone === true;
  $: if (event && event !== handled) {
    handled = event;
    receive(event);
  }

  // ---------- Browser → computer ----------
  let mediaSocket: WebSocket | null = null;
  let socketPromise: Promise<WebSocket> | null = null;
  let capturing = false;
  let captureBusy = false;
  let captureCamera = false;
  let captureMicrophone = false;
  let cameraUnsupported = false;
  let encoderCodec = 'avc1.42001f';
  let captureError = '';
  let captureNotice = '';
  let previewVideo: HTMLVideoElement | null = null;
  let captureStream: MediaStream | null = null;
  let micContext: AudioContext | null = null;
  let micSource: MediaStreamAudioSourceNode | null = null;
  let micAnalyser: AnalyserNode | null = null;
  let micNode: AudioWorkletNode | ScriptProcessorNode | null = null;
  let micGain: GainNode | null = null;
  let micLevel = 0;
  let micLevelTimer: ReturnType<typeof setInterval> | null = null;
  let videoEncoder: VideoEncoder | null = null;
  let frameTimer: ReturnType<typeof setInterval> | null = null;
  let captureCanvas: HTMLCanvasElement | null = null;
  let captureLimitTimer: ReturnType<typeof setTimeout> | null = null;
  let videoConfigSent = false;
  let frameCounter = 0;
  let lastKeyframeAt = 0;
  let pendingStart: { resolve: () => void; reject: (error: string) => void } | null = null;
  let captureGeneration = 0;

  // ---------- Computer sound → browser ----------
  let soundContext: AudioContext | null = null;
  let soundGain: GainNode | null = null;
  let soundAnalyser: AnalyserNode | null = null;
  let soundNextTime = 0;
  let listening = false;
  let soundBusy = false;
  let soundError = '';
  let soundNotice = '';
  let soundVolume = 0.8;
  let muteSource = false;
  let soundLevel = 0;
  let soundLevelTimer: ReturnType<typeof setInterval> | null = null;
  let soundLimitTimer: ReturnType<typeof setTimeout> | null = null;
  let hiddenTimer: ReturnType<typeof setTimeout> | null = null;

  $: captureErrorText = captureError ? t(errorKey(captureError)) : '';
  $: soundErrorText = soundError ? t(errorKey(soundError)) : '';

  function closeOnPageHide() {
    void fetch('/api/v1/media/close', { method: 'POST', credentials: 'same-origin', keepalive: true }).catch(() => undefined);
  }

  onMount(async () => {
    window.addEventListener('pagehide', onPageHide);
    document.addEventListener('visibilitychange', onVisibility);
    try {
      phones = await mediaDevices();
      phone = phones[0]?.deviceId ?? '';
    } catch (_error) {
      mediaError = t('networkError');
    }
    void checkCameraSupport();
  });

  async function startPhone() {
    if (!picked || busy || running || (!video && !audio)) return;
    busy = true;
    mediaError = '';
    mediaNotice = '';
    try {
      await openMedia(phone, video, audio);
      running = true;
      mediaNotice = t('mediaOpened');
    } catch (error) {
      mediaError = error instanceof ApiError && error.status === 409 ? t('deviceOffline') : t('networkError');
    } finally {
      busy = false;
    }
  }

  async function stopPhone() {
    if (busy) return;
    busy = true;
    try {
      await closeMedia();
      running = false;
      mediaNotice = t('mediaClosed');
    } catch (_error) {
      mediaError = t('networkError');
    } finally {
      busy = false;
    }
  }

  function startSound() {
    context ??= new AudioContext();
    void context.resume();
    playing = true;
    nextTime = 0;
  }

  function stopSound() {
    playing = false;
    void context?.suspend();
  }

  /// Plays each PCM block after the one before it, so the sound is continuous.
  function receive(message: MediaEvent) {
    if (message.state === 'ready') {
      running = true;
      format = `${message.sampleRate ?? 0} Hz · ${message.channels === 1 ? 'mono' : 'stereo'}`;
      return;
    }
    if (message.state === 'stopped') {
      playing = false;
      running = false;
      resetDecoder();
      return;
    }
    if (message.state === 'video-config' || message.state === 'video') {
      running = true;
      receiveVideo(message);
      return;
    }
    if (message.state !== 'audio') return;
    running = true;
    if (!playing || !context || !message.data || !message.sampleRate || !message.channels) return;
    const binary = atob(message.data);
    const bytes = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
    const samples = new Int16Array(bytes.buffer);
    const frames = Math.floor(samples.length / message.channels);
    if (frames === 0) return;
    const buffer = context.createBuffer(message.channels, frames, message.sampleRate);
    for (let channel = 0; channel < message.channels; channel += 1) {
      const output = buffer.getChannelData(channel);
      for (let frame = 0; frame < frames; frame += 1) output[frame] = samples[frame * message.channels + channel] / 32768;
    }
    const source = context.createBufferSource();
    source.buffer = buffer;
    source.connect(context.destination);
    const now = context.currentTime;
    if (nextTime < now || nextTime > now + 0.5) nextTime = now + 0.05;
    source.start(nextTime);
    nextTime += buffer.duration;
    blocks += 1;
  }

  function resetDecoder() {
    if (decoder && decoder.state !== 'closed') decoder.close();
    decoder = null;
    waitingForKey = true;
  }

  function receiveVideo(message: MediaEvent) {
    if (typeof VideoDecoder === 'undefined') {
      videoError = t('videoUnsupported');
      return;
    }
    if (message.state === 'video-config') {
      if (message.codec && message.description) {
        decoderConfig = {
          codec: message.codec,
          description: Uint8Array.from(atob(message.description), (character) => character.charCodeAt(0)),
          optimizeForLatency: true,
        };
        resetDecoder();
      }
      return;
    }
    if (!message.data) return;
    if (message.keyframe) waitingForKey = false;
    if (waitingForKey) return;
    if (!decoder && !configureDecoder()) return;
    if (!decoder || decoder.state !== 'configured') return;
    try {
      decoder.decode(new EncodedVideoChunk({
        type: message.keyframe ? 'key' : 'delta',
        timestamp: message.timestamp ?? 0,
        data: Uint8Array.from(atob(message.data), (character) => character.charCodeAt(0)),
      }));
    } catch (_error) {
      videoError = t('videoUnsupported');
      resetDecoder();
    }
  }

  function configureDecoder(): boolean {
    if (!decoderConfig || !canvas) return false;
    decoder = new VideoDecoder({
      output: (frame) => {
        const target = canvas?.getContext('2d');
        if (canvas && target) {
          if (canvas.width !== frame.displayWidth || canvas.height !== frame.displayHeight) {
            canvas.width = frame.displayWidth;
            canvas.height = frame.displayHeight;
          }
          target.drawImage(frame, 0, 0);
        }
        frame.close();
      },
      error: () => {
        videoError = t('videoUnsupported');
        resetDecoder();
      },
    });
    decoder.configure(decoderConfig);
    return true;
  }

  // ---------- Media WebSocket ----------
  function ensureSocket(): Promise<WebSocket> {
    if (mediaSocket && mediaSocket.readyState === WebSocket.OPEN) return Promise.resolve(mediaSocket);
    if (socketPromise) return socketPromise;
    socketPromise = new Promise((resolve, reject) => {
      const ws = new WebSocket(`wss://${location.host}/api/v1/media`);
      ws.binaryType = 'arraybuffer';
      mediaSocket = ws;
      ws.onopen = () => {
        socketPromise = null;
        resolve(ws);
      };
      ws.onmessage = (message) => {
        if (typeof message.data === 'string') onMediaText(message.data);
        else if (message.data instanceof ArrayBuffer) onMediaBinary(message.data);
      };
      ws.onerror = () => {
        if (socketPromise) {
          socketPromise = null;
          reject(new Error('media socket'));
        }
      };
      ws.onclose = () => {
        if (mediaSocket === ws) mediaSocket = null;
        socketPromise = null;
        if (pendingStart) {
          const pending = pendingStart;
          pendingStart = null;
          pending.reject('core');
        }
        if (capturing || captureCamera || captureMicrophone || captureStream) void stopCapture(false);
        if (listening) stopComputerSound(false, true);
      };
    });
    return socketPromise;
  }

  function onMediaText(raw: string) {
    try {
      const message = JSON.parse(raw) as { type?: string; state?: string; reason?: string; code?: string; width?: number; height?: number; sound?: boolean; channels?: number; source?: string };
      if (message.type === 'error') {
        const code = message.code || 'core';
        if (pendingStart) {
          const pending = pendingStart;
          pendingStart = null;
          pending.reject(code);
        }
        if (capturing || captureBusy) captureError = code;
        else if (listening) soundError = code;
        return;
      }
      if (message.state === 'ready') {
        if (pendingStart) {
          const pending = pendingStart;
          pendingStart = null;
          pending.resolve();
        }
        if (message.sound) soundNotice = t('mediaServerSoundReady');
        return;
      }
      if (message.state === 'stopped') {
        const reason = message.reason || 'stop';
        if (pendingStart) {
          const pending = pendingStart;
          pendingStart = null;
          pending.reject(reason === 'media_busy' ? 'media_busy' : 'core');
        }
        if (capturing || captureBusy || captureStream) {
          if (reason === 'media_busy') captureError = 'media_busy';
          else if (reason === 'permission') captureError = 'permission';
          void stopCapture(false);
        }
        if (listening) {
          if (reason === 'media_busy') soundError = 'media_busy';
          stopComputerSound(false, true);
        }
        return;
      }
    } catch (_error) { /* ignore malformed messages */ }
  }

  function onMediaBinary(data: ArrayBuffer) {
    const header = readHeader(data, 14);
    if (!header || header.kind !== 1) return;
    if (!listening || !soundContext || !soundGain) return;
    const samples = new Int16Array(header.payload.buffer, header.payload.byteOffset, Math.floor(header.payload.byteLength / 2));
    const frames = Math.floor(samples.length / 2);
    if (frames <= 0) return;
    const buffer = soundContext.createBuffer(2, frames, 48000);
    const left = buffer.getChannelData(0);
    const right = buffer.getChannelData(1);
    for (let frame = 0; frame < frames; frame += 1) {
      left[frame] = samples[frame * 2] / 32768;
      right[frame] = samples[frame * 2 + 1] / 32768;
    }
    const source = soundContext.createBufferSource();
    source.buffer = buffer;
    source.connect(soundGain);
    const now = soundContext.currentTime;
    if (soundNextTime < now || soundNextTime > now + 0.6) soundNextTime = now + 0.08;
    source.start(soundNextTime);
    soundNextTime += buffer.duration;
  }

  async function sendStartRequest(camera: boolean, microphone: boolean, width: number, height: number): Promise<void> {
    const ws = await ensureSocket();
    const response = new Promise<void>((resolve, reject) => {
      pendingStart = { resolve, reject };
    });
    ws.send(JSON.stringify({ type: 'media', action: 'start', camera, microphone, width, height }));
    const timeout = new Promise<void>((_, reject) => setTimeout(() => reject('core'), 4000));
    try {
      await Promise.race([response, timeout]);
    } finally {
      if (pendingStart) pendingStart = null;
    }
  }

  function sendMediaAction(payload: Record<string, unknown>) {
    const ws = mediaSocket;
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    try { ws.send(JSON.stringify({ type: 'media', ...payload })); } catch (_error) { /* closed */ }
  }

  function mediaErrorCode(error: unknown, camera: boolean, microphone: boolean): string {
    if (typeof error === 'string') return error;
    const name = error && typeof error === 'object' && 'name' in error ? String((error as { name?: unknown }).name) : '';
    if (name === 'NotAllowedError' || name === 'SecurityError' || name === 'PermissionDeniedError') {
      if (microphone && !camera) return 'microphone_permission';
      return 'camera_permission';
    }
    if (name === 'NotFoundError' || name === 'DevicesNotFoundError' || name === 'OverconstrainedError') return 'no_device';
    if (name === 'NotReadableError' || name === 'TrackStartError' || name === 'AbortError') return 'device_busy';
    if (name === 'NotSupportedError' || name === 'TypeError') return 'not_supported';
    return 'capture_failed';
  }

  type LegacyNavigator = Navigator & {
    getUserMedia?: (constraints: MediaStreamConstraints, success: (stream: MediaStream) => void, failure: (error: unknown) => void) => void;
    webkitGetUserMedia?: (constraints: MediaStreamConstraints, success: (stream: MediaStream) => void, failure: (error: unknown) => void) => void;
  };

  function hasUserMedia(): boolean {
    if (typeof navigator.mediaDevices?.getUserMedia === 'function') return true;
    const legacy = navigator as LegacyNavigator;
    return typeof legacy.getUserMedia === 'function' || typeof legacy.webkitGetUserMedia === 'function';
  }

  /// getUserMedia with the legacy Safari callback form when the modern promise API is missing.
  function requestUserMedia(constraints: MediaStreamConstraints): Promise<MediaStream> {
    if (typeof navigator.mediaDevices?.getUserMedia === 'function') return navigator.mediaDevices.getUserMedia(constraints);
    const legacy = navigator as LegacyNavigator;
    const call = legacy.getUserMedia || legacy.webkitGetUserMedia;
    if (!call) return Promise.reject(new DOMException('getUserMedia is unavailable', 'NotSupportedError'));
    return new Promise<MediaStream>((resolve, reject) => call.call(navigator, constraints, resolve, reject));
  }

  /// Created inside the click handler so iOS Safari keeps the audio session tied to the user gesture.
  function makeMicrophoneContext(): AudioContext {
    try {
      return new AudioContext({ sampleRate: 48000 });
    } catch (_error) {
      return new AudioContext();
    }
  }

  function resampleTo48k(samples: Float32Array, inputRate: number): Float32Array {
    if (Math.abs(inputRate - 48000) < 1) return samples;
    const step = inputRate / 48000;
    const length = Math.max(1, Math.round(samples.length / step));
    const out = new Float32Array(length);
    for (let index = 0; index < length; index += 1) {
      const position = index * step;
      const left = Math.min(samples.length - 1, Math.floor(position));
      const right = Math.min(samples.length - 1, left + 1);
      const fraction = position - left;
      out[index] = samples[left] + (samples[right] - samples[left]) * fraction;
    }
    return out;
  }

  // ---------- Browser capture ----------
  async function checkCameraSupport() {
    if (!window.isSecureContext) return;
    if (typeof VideoEncoder === 'undefined') {
      cameraUnsupported = true;
      return;
    }
    for (const codec of ['avc1.42001f', 'avc1.42E01E', 'avc1.4D401F']) {
      try {
        const result = await VideoEncoder.isConfigSupported({
          codec,
          width: 1920,
          height: 1080,
          bitrate: 4_000_000,
          framerate: 30,
          latencyMode: 'realtime',
          avc: { format: 'avc' },
        } as VideoEncoderConfig);
        if (result.supported) {
          encoderCodec = codec;
          cameraUnsupported = false;
          return;
        }
      } catch (_error) { /* try next profile */ }
    }
    cameraUnsupported = true;
  }

  async function startCamera() {
    if (captureBusy || captureCamera) return;
    captureError = '';
    captureNotice = '';
    if (!window.isSecureContext) { captureError = 'secure'; return; }
    if (!hasUserMedia()) { captureError = 'not_supported'; return; }
    if (cameraUnsupported) {
      await checkCameraSupport();
      if (cameraUnsupported) { captureError = 'camera_unsupported'; return; }
    }
    captureBusy = true;
    const generation = ++captureGeneration;
    let stream: MediaStream | null = null;
    try {
      // getUserMedia runs immediately in the click handler: Safari needs the user gesture.
      stream = await requestUserMedia({
        video: { width: { max: 1920 }, height: { max: 1080 }, frameRate: { max: 30 } },
        audio: false,
      });
      if (generation !== captureGeneration) {
        for (const track of stream.getTracks()) track.stop();
        return;
      }
      const track = stream.getVideoTracks()[0];
      if (!track) {
        for (const item of stream.getTracks()) item.stop();
        captureError = 'no_device';
        return;
      }
      await sendStartRequest(true, captureMicrophone, 1920, 1080);
      if (generation !== captureGeneration) {
        track.stop();
        return;
      }
      captureStream ??= new MediaStream();
      captureStream.addTrack(track);
      captureCamera = true;
      capturing = true;
      await startCameraEncoding(track);
      if (!captureMicrophone && captureLimitTimer) clearTimeout(captureLimitTimer);
    } catch (error) {
      stream?.getTracks().forEach((track) => track.stop());
      captureError = mediaErrorCode(error, true, false);
      const wasOtherSource = captureMicrophone;
      if (!wasOtherSource) sendMediaAction({ action: 'stop' });
      maybeCloseSocket();
    } finally {
      captureBusy = false;
    }
  }

  async function startMicrophone() {
    if (captureBusy || captureMicrophone) return;
    captureError = '';
    captureNotice = '';
    if (!window.isSecureContext) { captureError = 'secure'; return; }
    if (!hasUserMedia()) { captureError = 'not_supported'; return; }
    captureBusy = true;
    const generation = ++captureGeneration;
    let stream: MediaStream | null = null;
    try {
      // The audio context and the permission request both start inside the click handler: iOS Safari
      // otherwise leaves the context suspended or loses the permission tie after a network wait.
      const context = makeMicrophoneContext();
      micContext = context;
      void context.resume().catch(() => undefined);
      try {
        stream = await requestUserMedia({
          video: false,
          audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
        });
      } catch (error) {
        const name = error && typeof error === 'object' && 'name' in error ? String((error as { name?: unknown }).name) : '';
        if (name !== 'OverconstrainedError' && name !== 'TypeError') throw error;
        stream = await requestUserMedia({ video: false, audio: true });
      }
      if (generation !== captureGeneration) {
        for (const track of stream.getTracks()) track.stop();
        await releaseMicrophoneParts();
        return;
      }
      const track = stream.getAudioTracks()[0];
      if (!track) {
        for (const item of stream.getTracks()) item.stop();
        await releaseMicrophoneParts();
        captureError = 'no_device';
        return;
      }
      // Build the audio graph before waiting on the server so the worklet loads while the tab has focus.
      await startMicrophoneEncoding(track, context);
      if (context.state === 'suspended') await context.resume().catch(() => undefined);
      await sendStartRequest(captureCamera, true, 1920, 1080);
      if (generation !== captureGeneration) {
        track.stop();
        await releaseMicrophoneParts();
        return;
      }
      captureStream ??= new MediaStream();
      captureStream.addTrack(track);
      captureMicrophone = true;
      capturing = true;
      if (captureLimitTimer) clearTimeout(captureLimitTimer);
      captureLimitTimer = setTimeout(() => {
        if (capturing && captureMicrophone) {
          void stopMicrophone();
          captureNotice = t('mediaCaptureLimit');
        }
      }, 5 * 60 * 1000);
    } catch (error) {
      stream?.getTracks().forEach((track) => track.stop());
      await releaseMicrophoneParts();
      captureError = mediaErrorCode(error, false, true);
      if (!captureCamera) sendMediaAction({ action: 'stop' });
      maybeCloseSocket();
    } finally {
      captureBusy = false;
    }
  }

  async function startCameraEncoding(track: MediaStreamTrack) {
    const element = previewVideo;
    if (!element) return;
    const previewStream = new MediaStream([track]);
    element.srcObject = previewStream;
    element.muted = true;
    element.playsInline = true;
    await element.play().catch(() => undefined);
    await tick();
    const settings = track.getSettings();
    const width = Math.min(1920, Math.max(2, settings.width ?? 1280)) & ~1;
    const height = Math.min(1080, Math.max(2, settings.height ?? 720)) & ~1;
    sendMediaAction({ action: 'size', width, height });
    captureCanvas = document.createElement('canvas');
    captureCanvas.width = width;
    captureCanvas.height = height;
    videoConfigSent = false;
    frameCounter = 0;
    lastKeyframeAt = 0;
    videoEncoder = new VideoEncoder({
      output: (chunk, metadata) => {
        const description = metadata?.decoderConfig?.description;
        if (description && !videoConfigSent) {
          let bytes: Uint8Array;
          if (description instanceof ArrayBuffer) bytes = new Uint8Array(description);
          else if (ArrayBuffer.isView(description)) bytes = new Uint8Array(description.buffer as ArrayBuffer, description.byteOffset, description.byteLength);
          else bytes = new Uint8Array(description as unknown as ArrayLike<number>);
          if (bytes.length >= 7) {
            sendBinary(2, 0, 0, bytes);
            videoConfigSent = true;
          }
        }
        const payload = new Uint8Array(chunk.byteLength);
        chunk.copyTo(payload);
        if (payload.length <= 2 * 1024 * 1024) sendBinary(3, Math.round(chunk.timestamp), chunk.type === 'key' ? 1 : 0, payload);
      },
      error: () => {
        if (captureCamera) captureError = 'no_encoder';
      },
    });
    videoEncoder.configure({
      codec: encoderCodec,
      width,
      height,
      bitrate: 4_000_000,
      framerate: 30,
      latencyMode: 'realtime',
      avc: { format: 'avc' },
    } as VideoEncoderConfig);
    const canvasContext = captureCanvas.getContext('2d');
    frameTimer = setInterval(() => {
      if (!captureCamera || !videoEncoder || !previewVideo || !captureCanvas || !canvasContext) return;
      if (previewVideo.readyState < 2) return;
      canvasContext.drawImage(previewVideo, 0, 0, width, height);
      const now = Math.round((performance.timeOrigin + performance.now()) * 1000);
      const frame = new VideoFrame(captureCanvas, { timestamp: now });
      const keyFrame = frameCounter === 0 || now - lastKeyframeAt >= 2_000_000;
      try {
        videoEncoder.encode(frame, { keyFrame });
      } catch (_error) { /* encoder closing */ }
      frame.close();
      if (keyFrame) lastKeyframeAt = now;
      frameCounter += 1;
    }, 1000 / 30);
  }

  async function startMicrophoneEncoding(track: MediaStreamTrack, preparedContext?: AudioContext) {
    const audioContext = preparedContext ?? makeMicrophoneContext();
    micContext = audioContext;
    if (audioContext.state === 'suspended') await audioContext.resume().catch(() => undefined);
    const source = audioContext.createMediaStreamSource(new MediaStream([track]));
    micSource = source;
    const analyser = audioContext.createAnalyser();
    analyser.fftSize = 512;
    micAnalyser = analyser;
    source.connect(analyser);
    const gain = audioContext.createGain();
    gain.gain.value = 0;
    micGain = gain;
    gain.connect(audioContext.destination);
    const inputRate = audioContext.sampleRate || 48000;
    const emit = (samples: Float32Array) => {
      if (!captureMicrophone) return;
      const converted = resampleTo48k(samples, inputRate);
      const pcm = new Int16Array(converted.length);
      for (let index = 0; index < converted.length; index += 1) {
        const value = Math.max(-1, Math.min(1, converted[index]));
        pcm[index] = value < 0 ? Math.round(value * 32768) : Math.round(value * 32767);
      }
      const bytes = new Uint8Array(pcm.buffer);
      if (bytes.length > 64 * 1024) return;
      sendBinary(1, Math.round((performance.timeOrigin + performance.now()) * 1000), 0, bytes);
    };
    if (audioContext.audioWorklet) {
      try {
        await audioContext.audioWorklet.addModule(workletUrl);
        const node = new AudioWorkletNode(audioContext, 'nexus-pcm');
        node.port.onmessage = (message) => {
          if (message.data instanceof Float32Array) emit(message.data);
        };
        source.connect(node);
        node.connect(gain);
        micNode = node;
      } catch (_error) {
        startScriptProcessor(audioContext, source, gain, emit);
      }
    } else {
      startScriptProcessor(audioContext, source, gain, emit);
    }
    micLevelTimer = setInterval(() => {
      if (!micAnalyser) return;
      const data = new Float32Array(micAnalyser.fftSize);
      micAnalyser.getFloatTimeDomainData(data);
      let sum = 0;
      for (const value of data) sum += value * value;
      micLevel = Math.min(1, Math.sqrt(sum / data.length) * 4);
    }, 60);
  }

  function startScriptProcessor(audioContext: AudioContext, source: MediaStreamAudioSourceNode, gain: GainNode, emit: (samples: Float32Array) => void) {
    const node = audioContext.createScriptProcessor(960, 1, 1);
    node.onaudioprocess = (event) => {
      const input = event.inputBuffer.getChannelData(0);
      emit(new Float32Array(input));
    };
    source.connect(node);
    node.connect(gain);
    micNode = node;
  }

  function sendBinary(kind: number, timestampUs: number, flags: number, payload: Uint8Array): boolean {
    const ws = mediaSocket;
    if (!ws || ws.readyState !== WebSocket.OPEN) return false;
    const packet = new Uint8Array(14 + payload.length);
    const view = new DataView(packet.buffer);
    view.setUint8(0, kind);
    const hi = Math.floor(timestampUs / 4294967296);
    const lo = Math.floor(timestampUs % 4294967296);
    view.setUint32(1, hi, false);
    view.setUint32(5, lo, false);
    view.setUint8(9, flags);
    view.setUint32(10, payload.length, false);
    packet.set(payload, 14);
    try {
      ws.send(packet);
      return true;
    } catch (_error) {
      return false;
    }
  }

  function releaseCameraParts() {
    if (frameTimer) {
      clearInterval(frameTimer);
      frameTimer = null;
    }
    if (videoEncoder) {
      try {
        if (videoEncoder.state === 'configured') videoEncoder.close();
      } catch (_error) { /* closed */ }
      videoEncoder = null;
    }
    if (captureStream) {
      for (const track of captureStream.getVideoTracks()) {
        try { track.stop(); captureStream.removeTrack(track); } catch (_error) { /* ignore */ }
      }
    }
    if (previewVideo) previewVideo.srcObject = null;
    captureCanvas = null;
  }

  async function releaseMicrophoneParts() {
    if (micLevelTimer) {
      clearInterval(micLevelTimer);
      micLevelTimer = null;
    }
    if (captureLimitTimer) {
      clearTimeout(captureLimitTimer);
      captureLimitTimer = null;
    }
    if (micNode) {
      try { micNode.disconnect(); } catch (_error) { /* ignore */ }
      micNode = null;
    }
    if (micSource) {
      try { micSource.disconnect(); } catch (_error) { /* ignore */ }
      micSource = null;
    }
    if (micAnalyser) {
      try { micAnalyser.disconnect(); } catch (_error) { /* ignore */ }
      micAnalyser = null;
    }
    if (micGain) {
      try { micGain.disconnect(); } catch (_error) { /* ignore */ }
      micGain = null;
    }
    if (micContext) {
      try { await micContext.close(); } catch (_error) { /* closed */ }
      micContext = null;
    }
    if (captureStream) {
      for (const track of captureStream.getAudioTracks()) {
        try { track.stop(); captureStream.removeTrack(track); } catch (_error) { /* ignore */ }
      }
    }
    micLevel = 0;
  }

  async function stopCamera() {
    if (!captureCamera) return;
    captureGeneration += 1;
    captureCamera = false;
    releaseCameraParts();
    if (captureMicrophone) sendMediaAction({ action: 'start', camera: false, microphone: true, width: 1920, height: 1080 });
    else await stopCapture(true);
    maybeCloseSocket();
  }

  async function stopMicrophone() {
    if (!captureMicrophone) return;
    captureGeneration += 1;
    captureMicrophone = false;
    await releaseMicrophoneParts();
    if (captureCamera) sendMediaAction({ action: 'start', camera: true, microphone: false, width: 1920, height: 1080 });
    else await stopCapture(true);
    maybeCloseSocket();
  }

  async function stopCapture(sendStop = true) {
    captureGeneration += 1;
    const hadCapture = capturing || captureCamera || captureMicrophone || !!captureStream;
    capturing = false;
    captureCamera = false;
    captureMicrophone = false;
    releaseCameraParts();
    await releaseMicrophoneParts();
    if (captureStream) {
      for (const track of captureStream.getTracks()) {
        try { track.stop(); } catch (_error) { /* ignore */ }
      }
      captureStream = null;
    }
    if (hadCapture && sendStop) sendMediaAction({ action: 'stop' });
    maybeCloseSocket();
  }

  // ---------- Computer sound ----------
  async function startComputerSound() {
    if (listening || soundBusy) return;
    soundError = '';
    soundNotice = '';
    if (!window.isSecureContext) {
      soundError = 'secure';
      return;
    }
    soundBusy = true;
    try {
      const ctx = new AudioContext({ sampleRate: 48000 });
      soundContext = ctx;
      if (ctx.state === 'suspended') await ctx.resume().catch(() => undefined);
      const gain = ctx.createGain();
      gain.gain.value = soundVolume;
      const analyser = ctx.createAnalyser();
      analyser.fftSize = 512;
      gain.connect(analyser);
      analyser.connect(ctx.destination);
      soundGain = gain;
      soundAnalyser = analyser;
      const ws = await ensureSocket();
      ws.send(JSON.stringify({ type: 'media', action: 'sound', start: true, mute: muteSource }));
      listening = true;
      soundNextTime = 0;
      if (soundLimitTimer) clearTimeout(soundLimitTimer);
      soundLimitTimer = setTimeout(() => {
        if (listening) {
          stopComputerSound(true, false);
          soundNotice = t('mediaLimitSound');
        }
      }, 60 * 60 * 1000);
      if (soundLevelTimer) clearInterval(soundLevelTimer);
      soundLevelTimer = setInterval(() => {
        if (!soundAnalyser) return;
        const data = new Float32Array(soundAnalyser.fftSize);
        soundAnalyser.getFloatTimeDomainData(data);
        let sum = 0;
        for (const value of data) sum += value * value;
        soundLevel = Math.min(1, Math.sqrt(sum / data.length) * 4);
      }, 80);
    } catch (error) {
      const code = error instanceof DOMException ? 'no_capture' : 'core';
      soundError = code;
      cleanupSound();
    } finally {
      soundBusy = false;
    }
  }

  function stopComputerSound(sendStop: boolean, fromServer: boolean) {
    if (!listening && !soundContext) return;
    listening = false;
    if (sendStop) sendMediaAction({ action: 'sound', start: false });
    if (soundLimitTimer) {
      clearTimeout(soundLimitTimer);
      soundLimitTimer = null;
    }
    cleanupSound();
    if (fromServer && !soundError) soundNotice = t('mediaSoundStopped');
    maybeCloseSocket();
  }

  function cleanupSound() {
    if (soundLevelTimer) {
      clearInterval(soundLevelTimer);
      soundLevelTimer = null;
    }
    if (soundGain) {
      try { soundGain.disconnect(); } catch (_error) { /* ignore */ }
      soundGain = null;
    }
    if (soundAnalyser) {
      try { soundAnalyser.disconnect(); } catch (_error) { /* ignore */ }
      soundAnalyser = null;
    }
    if (soundContext) {
      void soundContext.close().catch(() => undefined);
      soundContext = null;
    }
    soundLevel = 0;
  }

  function updateSoundVolume() {
    if (soundGain) soundGain.gain.value = soundVolume;
  }

  function toggleMuteSource() {
    muteSource = !muteSource;
    if (listening) sendMediaAction({ action: 'sound', start: true, mute: muteSource });
  }

  function maybeCloseSocket() {
    if (capturing || captureCamera || captureMicrophone || listening || captureBusy) return;
    const ws = mediaSocket;
    mediaSocket = null;
    try { ws?.close(); } catch (_error) { /* closed */ }
  }

  function onPageHide() {
    if (capturing || captureCamera || captureMicrophone) void stopCapture(true);
    if (listening) stopComputerSound(true, false);
  }

  function onVisibility() {
    if (hiddenTimer) {
      clearTimeout(hiddenTimer);
      hiddenTimer = null;
    }
    if (document.visibilityState === 'hidden') {
      hiddenTimer = setTimeout(() => {
        if (capturing || captureCamera || captureMicrophone) void stopCapture(true);
        if (listening) stopComputerSound(true, false);
      }, 30_000);
    }
  }

  onDestroy(() => {
    window.removeEventListener('pagehide', onPageHide);
    document.removeEventListener('visibilitychange', onVisibility);
    closeOnPageHide();
    if (hiddenTimer) clearTimeout(hiddenTimer);
    if (captureLimitTimer) clearTimeout(captureLimitTimer);
    if (soundLimitTimer) clearTimeout(soundLimitTimer);
    if (capturing || captureCamera || captureMicrophone) void stopCapture(true);
    if (listening) stopComputerSound(true, false);
    const ws = mediaSocket;
    mediaSocket = null;
    try { ws?.close(); } catch (_error) { /* closed */ }
    void closeMedia().catch(() => undefined);
    void context?.close();
    if (decoder && decoder.state !== 'closed') decoder.close();
  });
</script>

<div class="page-stack media-page">
  <section class="card media-device-card">
    <div class="media-card-head">
      <div class="platform-icon media-icon"><Icon name="camera" size={22} /></div>
      <div>
        <h3>{t('mediaThisDevice')}</h3>
        <p class="secondary section-note">{t('mediaThisDeviceHint')}</p>
      </div>
    </div>
    {#if !window.isSecureContext}
      <p class="warning">{t('mediaSecureRequired')}</p>
    {/if}
    <div class="media-capture-grid">
      <div class="media-preview-box">
        <video bind:this={previewVideo} class:visible={capturing && captureCamera} class="media-preview" autoplay playsinline muted aria-label={t('mediaCameraPreview')}></video>
        {#if !capturing || !captureCamera}
          <div class="media-placeholder"><Icon name="camera" size={30} /><span>{t('mediaPreviewPlaceholder')}</span></div>
        {/if}
        <span class="media-caption"><Icon name="camera" size={15} />{t('mediaDeviceCamera')} · {captureCamera ? t('mediaCameraOn') : t('mediaCameraOff')}</span>
      </div>
      <div class="media-meter-box">
        <div class="media-meter-head"><Icon name="mic" size={18} /><span>{t('mediaDeviceMicrophone')}</span></div>
        <div class="level-bar"><div class="level-fill" style={`width:${Math.round((captureMicrophone ? micLevel : 0) * 100)}%`}></div></div>
        <span class="secondary small">{captureMicrophone ? t('mediaMicrophoneOn') : t('mediaMicrophoneOff')}</span>
      </div>
    </div>
    {#if cameraUnsupported}<p class="warning">{t('mediaCameraUnsupported')}</p>{/if}
    {#if captureErrorText}<p class="error">{captureErrorText}</p>{/if}
    {#if captureNotice}<p class="notice">{captureNotice}</p>{/if}
    <div class="media-capture-actions">
      {#if captureCamera}
        <button class="secondary-button stop-button" on:click={stopCamera} disabled={captureBusy}><Icon name="camera" size={17} />{t('mediaCameraStop')}</button>
      {:else}
        <button class="primary" on:click={startCamera} disabled={captureBusy || cameraUnsupported}><Icon name="camera" size={17} />{t('mediaCameraStart')}</button>
      {/if}
      {#if captureMicrophone}
        <button class="secondary-button stop-button" on:click={stopMicrophone} disabled={captureBusy}><Icon name="mic" size={17} />{t('mediaMicrophoneStop')}</button>
      {:else}
        <button class="primary" on:click={startMicrophone} disabled={captureBusy}><Icon name="mic" size={17} />{t('mediaMicrophoneStart')}</button>
      {/if}
    </div>
    <p class="secondary small media-help">{t('mediaPermissionsHelp')}</p>
    <p class="secondary small media-help">{t('mediaThisDeviceSoundHint')}</p>
  </section>

  <section class="card">
    <div class="media-card-head">
      <div class="platform-icon browser"><Icon name="media" size={22} /></div>
      <div>
        <h3>{t('mediaPhoneTitle')}</h3>
        <p class="secondary section-note">{t('mediaPhoneHint')}</p>
      </div>
    </div>
    {#if phones.length === 0}
      <p class="secondary section-note">{t('mediaNone')}</p>
    {:else}
      <div class="clipboard-form">
        <label class="setting-row">
          <span>{t('mediaPhone')}</span>
          <select bind:value={phone} disabled={running}>
            {#each phones as item}<option value={item.deviceId}>{item.name}</option>{/each}
          </select>
        </label>
        <div class="media-toggle-row">
          <label class="check-chip">
            <input type="checkbox" bind:checked={wantCamera} disabled={running || !picked?.camera} />
            <span>{t('mediaVideo')}</span>
          </label>
          <label class="check-chip">
            <input type="checkbox" bind:checked={wantAudio} disabled={running || !picked?.microphone} />
            <span>{t('mediaAudio')}</span>
          </label>
        </div>
        <div class="clipboard-actions">
          {#if mediaNotice}<span class="notice">{mediaNotice}</span>{/if}
          {#if running}
            <button class="secondary-button" on:click={stopPhone} disabled={busy}>{t('mediaStop')}</button>
          {:else}
            <button class="primary" on:click={startPhone} disabled={busy || (!video && !audio)}>{busy ? t('sending') : t('mediaStart')}</button>
          {/if}
        </div>
      </div>
    {/if}
    {#if mediaError}<p class="error">{mediaError}</p>{/if}
    {#if running && video}
      <div class="media-phone-stage">
        <canvas bind:this={canvas} class="media-canvas active"></canvas>
      </div>
    {/if}
    {#if videoError}<p class="error">{videoError}</p>{/if}
    <div class="transfer-meta">
      <button class="secondary-button" on:click={playing ? stopSound : startSound}>{playing ? t('stopSound') : t('playSound')}</button>
      {#if format}<span>{format}</span>{/if}
    </div>
  </section>

  <section class="card">
    <div class="media-card-head">
      <div class="platform-icon computer"><Icon name="volume" size={22} /></div>
      <div>
        <h3>{t('mediaComputerSound')}</h3>
        <p class="secondary section-note">{t('mediaSoundHelp')}</p>
      </div>
    </div>
    {#if soundErrorText}<p class="error">{soundErrorText}</p>{/if}
    {#if soundNotice}<p class="notice">{soundNotice}</p>{/if}
    <div class="sound-controls">
      <div class="sound-volume-row">
        <label class="setting-row">
          <span>{t('mediaSoundVolume')}</span>
          <input type="range" min="0" max="1" step="0.01" bind:value={soundVolume} on:input={updateSoundVolume} />
        </label>
        <div class="level-bar"><div class="level-fill" style={`width:${Math.round((listening ? soundLevel : 0) * 100)}%`}></div></div>
      </div>
      <div class="clipboard-actions">
        {#if listening}
          <button class="secondary-button stop-button" on:click={() => stopComputerSound(true, false)} disabled={soundBusy}>{t('mediaSoundStop')}</button>
        {:else}
          <button class="primary" on:click={startComputerSound} disabled={soundBusy || !window.isSecureContext}>{t('mediaSoundPlay')}</button>
        {/if}
      </div>
      <label class="check-chip">
        <input type="checkbox" checked={muteSource} on:change={toggleMuteSource} />
        <span>{t('mediaSoundMuteSource')}</span>
      </label>
    </div>
  </section>
</div>
