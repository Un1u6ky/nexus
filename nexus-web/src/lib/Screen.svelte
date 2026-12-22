<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import { avcCodec, errorKey, readHeader } from './vision';

  export let language: Language;

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: errorText = error ? t(errorKey(error)) : '';

  const qualities = [
    { width: 1280, height: 720 },
    { width: 1920, height: 1080 },
    { width: 2560, height: 1440 },
    { width: 3840, height: 2160 },
  ];
  const rates = [30, 60, 120];

  let quality = 1;
  let rate = 60;
  let viewing = false;
  let connecting = false;
  let error = '';
  let notice = '';
  let waitingKey = true;
  let config: VideoDecoderConfig | null = null;
  let decoder: VideoDecoder | null = null;
  let canvas: HTMLCanvasElement | null = null;
  let stage: HTMLDivElement | null = null;
  let socket: WebSocket | null = null;
  let streamGeneration = 0;

  let actualWidth = 0;
  let actualHeight = 0;
  let receiveFps = 0;
  let latencyMs = 0;
  let dropped = 0;
  let rendered = 0;
  let received = 0;
  let lastCountAt = 0;
  let lastDroppedReported = 0;
  let statsTimer: ReturnType<typeof setInterval> | null = null;
  let ticksThisSecond = 0;
  let ticksWindowStart = 0;

  $: selectedQuality = qualities[quality];

  const onScreenPageHide = () => stop();

  onMount(() => {
    window.addEventListener('pagehide', onScreenPageHide);
    if (typeof VideoDecoder === 'undefined') {
      error = 'video';
    }
    statsTimer = setInterval(reportStats, 1000);
  });

  function resetDecoder(clearConfig = true) {
    if (decoder && decoder.state !== 'closed') {
      try { decoder.close(); } catch (_error) { /* already closed */ }
    }
    decoder = null;
    if (clearConfig) config = null;
    waitingKey = true;
  }

  function unsupported() {
    error = 'video';
    waitingKey = true;
    stop();
  }

  function start() {
    if (viewing || connecting) return;
    error = '';
    notice = '';
    dropped = 0;
    received = 0;
    rendered = 0;
    receiveFps = 0;
    latencyMs = 0;
    actualWidth = 0;
    actualHeight = 0;
    streamGeneration += 1;
    resetDecoder(true);
    if (typeof VideoDecoder === 'undefined') {
      error = 'video';
      return;
    }
    connecting = true;
    const ws = new WebSocket(`wss://${location.host}/api/v1/screen`);
    ws.binaryType = 'arraybuffer';
    socket = ws;
    ws.onopen = () => {
      if (socket !== ws) return;
      connecting = false;
      viewing = true;
      ws.send(JSON.stringify({ kind: 'control', action: 'start', input: false, ...selectedQuality, fps: rate }));
      ticksWindowStart = performance.now();
      ticksThisSecond = 0;
    };
    ws.onmessage = (event) => {
      if (socket !== ws) return;
      if (typeof event.data === 'string') {
        try {
          const message = JSON.parse(event.data) as { type?: string; state?: string; code?: string; message?: string };
          if (message.type === 'error') {
            error = message.code || 'core';
            // A native screen failure ends the stream; leave the blank stage instead of waiting forever.
            if (error !== 'too_many') stop(false);
          }
        } catch (_error) { /* not JSON */ }
        return;
      }
      if (event.data instanceof ArrayBuffer) receive(event.data);
    };
    ws.onerror = () => {
      if (socket !== ws) return;
      connecting = false;
      if (viewing) error = error || 'core';
    };
    ws.onclose = () => {
      if (socket !== ws) return;
      const was = viewing;
      socket = null;
      viewing = false;
      connecting = false;
      streamGeneration += 1;
      resetDecoder(true);
      if (was && !error) error = 'session';
    };
  }

  function stop(sendStop = true) {
    const ws = socket;
    socket = null;
    if (ws && ws.readyState === WebSocket.OPEN && sendStop) {
      try { ws.send(JSON.stringify({ kind: 'control', action: 'stop' })); } catch (_error) { /* closed */ }
    }
    try { ws?.close(); } catch (_error) { /* closed */ }
    viewing = false;
    connecting = false;
    streamGeneration += 1;
    resetDecoder(true);
  }

  async function receive(data: ArrayBuffer) {
    const header = readHeader(data, 18);
    if (!header) return;
    if (header.kind === 1) {
      const description = new Uint8Array(header.payload);
      const candidate: VideoDecoderConfig = {
        codec: avcCodec(description),
        description,
        optimizeForLatency: true,
      };
      const generation = streamGeneration;
      try {
        const support = await VideoDecoder.isConfigSupported(candidate);
        if (!viewing || generation !== streamGeneration || socket?.readyState !== WebSocket.OPEN) return;
        if (!support.supported) {
          unsupported();
          return;
        }
      } catch (_error) {
        if (!viewing || generation !== streamGeneration) return;
        unsupported();
        return;
      }
      resetDecoder(true);
      config = candidate;
      waitingKey = true;
      requestKeyframe();
      return;
    }
    if (header.kind !== 2 || !viewing) return;
    received += 1;
    const keyframe = (header.flags & 1) !== 0;
    if (keyframe) waitingKey = false;
    if (waitingKey || !config) return;
    if (!decoder && !configure()) {
      if (keyframe) {
        waitingKey = true;
        requestKeyframe();
      }
      return;
    }
    if (!decoder || decoder.state !== 'configured') return;
    if (decoder.decodeQueueSize > 4 && !keyframe) {
      dropped += 1;
      return;
    }
    try {
      decoder.decode(new EncodedVideoChunk({
        type: keyframe ? 'key' : 'delta',
        timestamp: header.timestamp,
        data: header.payload,
      }));
    } catch (_error) {
      dropped += 1;
      resetDecoder(false);
      requestKeyframe();
    }
  }

  function configure(): boolean {
    if (!config || !canvas) return false;
    try {
      decoder = new VideoDecoder({
        output: (frame) => {
          const target = canvas;
          if (target) {
            const context = target.getContext('2d');
            if (context) {
              if (target.width !== frame.displayWidth || target.height !== frame.displayHeight) {
                target.width = frame.displayWidth;
                target.height = frame.displayHeight;
              }
              context.drawImage(frame, 0, 0);
            }
            actualWidth = frame.displayWidth;
            actualHeight = frame.displayHeight;
          }
          rendered += 1;
          ticksThisSecond += 1;
          const nowMs = performance.timeOrigin + performance.now();
          const sentMs = Number(frame.timestamp) / 1000;
          if (sentMs > 1_000_000_000_000 && nowMs >= sentMs && nowMs - sentMs < 60_000) {
            latencyMs = nowMs - sentMs;
          }
          const now = performance.now();
          if (now - ticksWindowStart >= 1000) {
            receiveFps = Math.round((ticksThisSecond * 1000) / (now - ticksWindowStart));
            ticksThisSecond = 0;
            ticksWindowStart = now;
          }
          frame.close();
        },
        error: () => {
          dropped += 1;
          resetDecoder(false);
          requestKeyframe();
        },
      });
      decoder.configure(config);
      return true;
    } catch (_error) {
      unsupported();
      return false;
    }
  }

  function requestKeyframe() {
    if (socket && socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ kind: 'control', action: 'keyframe' }));
    }
  }

  function changeQuality() {
    resetDecoder(false);
    if (socket && socket.readyState === WebSocket.OPEN && viewing) {
      socket.send(JSON.stringify({ kind: 'control', action: 'quality', ...selectedQuality, fps: rate }));
      requestKeyframe();
    }
  }

  function reportStats() {
    if (!viewing || !socket || socket.readyState !== WebSocket.OPEN) return;
    const freshDropped = dropped - lastDroppedReported;
    if (freshDropped > 0 || decoder?.decodeQueueSize) {
      socket.send(JSON.stringify({ kind: 'stats', dropped: freshDropped, latencyMs, queue: decoder?.decodeQueueSize ?? 0 }));
    }
    lastDroppedReported = dropped;
  }

  async function fullscreen() {
    if (!stage) return;
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else await stage.requestFullscreen();
    } catch (_error) {
      notice = t('screenFullscreenUnsupported');
    }
  }

  onDestroy(() => {
    window.removeEventListener('pagehide', onScreenPageHide);
    if (statsTimer) clearInterval(statsTimer);
    stop();
  });
</script>

<div class="page-stack">
  <section class="card">
    <div class="section-heading"><h3>{t('screen')}</h3></div>
    <div class="screen-controls">
      <label class="setting-row">
        <span>{t('screenQuality')}</span>
        <select bind:value={quality} on:change={changeQuality} disabled={connecting}>
          {#each qualities as item, index}
            <option value={index}>{item.height >= 2160 ? '4K' : `${item.height}p`}</option>
          {/each}
        </select>
      </label>
      <label class="setting-row">
        <span>{t('screenRate')}</span>
        <select bind:value={rate} on:change={changeQuality} disabled={connecting}>
          {#each rates as value}<option value={value}>{value} fps</option>{/each}
        </select>
      </label>
      <div class="clipboard-actions">
        {#if notice}<span class="notice">{notice}</span>{/if}
        {#if viewing}
          <button class="secondary-button" on:click={requestKeyframe}>{t('screenRefresh')}</button>
          <button class="secondary-button" on:click={fullscreen}>{t('screenFullscreen')}</button>
          <button class="primary" on:click={() => stop()}>{t('screenStop')}</button>
        {:else}
          <button class="primary" on:click={start} disabled={connecting}>{connecting ? t('loading') : t('screenWatch')}</button>
        {/if}
      </div>
    </div>
    {#if errorText}<p class="error">{errorText}</p>{/if}
  </section>

  {#if viewing}
    <section class="card">
      <div class="section-heading"><h3>{t('screen')}</h3></div>
      <div class="screen-stage" bind:this={stage}>
        <canvas bind:this={canvas} class="screen-canvas"></canvas>
        {#if waitingKey}<span class="screen-waiting">{t('screenWaiting')}</span>{/if}
      </div>
    </section>
    <section class="card">
      <div class="section-heading"><h3>{t('screenStats')}</h3></div>
      <dl class="detail-list">
        <div><dt>{t('screenResolution')}</dt><dd>{actualWidth > 0 ? `${actualWidth}×${actualHeight}` : '—'}</dd></div>
        <div><dt>{t('screenFps')}</dt><dd>{receiveFps > 0 ? String(receiveFps) : `${rate}`}</dd></div>
        <div><dt>{t('screenLatency')}</dt><dd>{latencyMs > 0 ? `${latencyMs.toFixed(1)} ms` : '—'}</dd></div>
        <div><dt>{t('screenDropped')}</dt><dd>{dropped}</dd></div>
        <div><dt>{t('received')}</dt><dd>{received} / {rendered}</dd></div>
      </dl>
    </section>
  {/if}
</div>
