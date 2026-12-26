<script lang="ts">
  import { onDestroy, onMount, tick } from 'svelte';
  import { screenDevices, type NexusDevice } from './api';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import { avcCodec, errorKey, readHeader, screenPoint } from './vision';

  export let language: Language;
  export let canControl = false;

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
  let devices: NexusDevice[] = [];
  let selectedDevice = '';
  $: deviceLabel = (device: NexusDevice) => {
    if (device.host) return `${device.name} · ${t('thisComputer')}`;
    return device.name;
  };
  let mode: 'desktop' | 'virtual' = 'desktop';
  let viewing = false;
  let connecting = false;
  let immersive = false;
  let nativeFullscreen = false;
  let error = '';
  let notice = '';
  let waitingKey = true;
  let config: VideoDecoderConfig | null = null;
  let decoder: VideoDecoder | null = null;
  let canvas: HTMLCanvasElement | null = null;
  let stage: HTMLDivElement | null = null;
  let socket: WebSocket | null = null;
  let inputStarted = false;
  let decoderFailures = 0;

  let actualWidth = 0;
  let actualHeight = 0;
  let receiveFps = 0;
  let latencyMs = 0;
  let dropped = 0;
  let rendered = 0;
  let received = 0;
  let lastDroppedReported = 0;
  let statsTimer: ReturnType<typeof setInterval> | null = null;
  let ticksThisSecond = 0;
  let ticksWindowStart = 0;

  // Direct screen control
  let keyboardInput: HTMLInputElement | null = null;
  let keyboardFocused = false;
  let composing = false;
  let pointerFrame = 0;
  let pendingMove: { x: number; y: number } | null = null;
  let heldButtons = new Set<number>();
  let activePointers = new Map<number, { x: number; y: number }>();
  let touchMode: 'none' | 'pointer' | 'gesture' = 'none';
  let touchMid = { x: 0, y: 0 };
  let touchDistance = 0;
  let touchMoved = false;
  let touchStartAt = 0;
  let touchStart = { x: 0, y: 0 };
  let touchPointer = { x: 0.5, y: 0.5 };

  $: selectedQuality = qualities[quality];
  $: controlActive = viewing && inputStarted && canControl;
  $: fullscreenActive = immersive || nativeFullscreen;

  const onScreenPageHide = () => stop();

  onMount(() => {
    window.addEventListener('pagehide', onScreenPageHide);
    window.addEventListener('fullscreenchange', onFullscreenChange);
    if (typeof VideoDecoder === 'undefined') {
      error = 'video';
    }
    statsTimer = setInterval(reportStats, 1000);
    void screenDevices().then((list) => {
      devices = list;
      if (!list.some((device) => device.deviceId === selectedDevice)) selectedDevice = list[0]?.deviceId ?? '';
    }).catch(() => { /* the start request reports the same error */ });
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
    lastDroppedReported = 0;
    received = 0;
    rendered = 0;
    receiveFps = 0;
    latencyMs = 0;
    actualWidth = 0;
    actualHeight = 0;
    decoderFailures = 0;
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
      inputStarted = mode === 'desktop' && canControl;
      ws.send(JSON.stringify({
        kind: 'control',
        action: 'start',
        screen: true,
        input: inputStarted,
        virtual: mode === 'virtual',
        ...selectedQuality,
        fps: rate,
        ...(selectedDevice ? { device: selectedDevice } : {}),
      }));
      ticksWindowStart = performance.now();
      ticksThisSecond = 0;
    };
    ws.onmessage = (event) => {
      if (socket !== ws) return;
      if (typeof event.data === 'string') {
        try {
          const message = JSON.parse(event.data) as { type?: string; source?: string; code?: string };
          if (message.type === 'error') {
            if (message.source === 'input' || message.code === 'no_accessibility') {
              if (!inputStarted) return;
              if (message.code === 'permission') inputStarted = false;
              error = message.code === 'permission' ? 'input_permission' : message.code || 'core';
              return;
            }
            error = message.code === 'permission' ? 'screen_permission' : message.code || 'core';
            if (error !== 'too_many') stop(false);
          }
        } catch (_error) { /* not JSON */ }
        return;
      }
      if (event.data instanceof ArrayBuffer) receive(event.data);
    };
    ws.onerror = ws.onclose = () => {
      if (socket !== ws) return;
      error = 'screen_disconnected';
      stop(false);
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
    immersive = false;
    nativeFullscreen = false;
    keyboardFocused = false;
    clearKeyboardSink();
    if (stage && document.fullscreenElement === stage) void document.exitFullscreen().catch(() => undefined);
    heldButtons.clear();
    activePointers.clear();
    inputStarted = false;
    touchMode = 'none';
    cancelAnimationFrame(pointerFrame);
    pointerFrame = 0;
    pendingMove = null;
    resetDecoder(true);
  }

  function receive(data: ArrayBuffer) {
    const header = readHeader(data, 18);
    if (!header) return;
    if (header.kind === 1) {
      const description = new Uint8Array(header.payload);
      const candidate: VideoDecoderConfig = {
        codec: avcCodec(description),
        description,
        optimizeForLatency: true,
      };
      // configure() validates the codec. Awaiting a separate probe here loses the first
      // keyframe on a static desktop, or lets an old configuration win after a resize.
      resetDecoder(true);
      config = candidate;
      return;
    }
    if (header.kind !== 2 || !viewing) return;
    received += 1;
    const keyframe = (header.flags & 1) !== 0;
    if (!config || (waitingKey && !keyframe)) return;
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
      resetDecoder(false);
      requestKeyframe();
      return;
    }
    try {
      decoder.decode(new EncodedVideoChunk({
        type: keyframe ? 'key' : 'delta',
        timestamp: header.timestamp,
        data: header.payload,
      }));
      waitingKey = false;
    } catch (_error) {
      recoverDecoder();
    }
  }

  function recoverDecoder() {
    dropped += 1;
    if (++decoderFailures >= 3) return unsupported();
    resetDecoder(false);
    requestKeyframe();
  }

  function configure(): boolean {
    if (!config || !canvas) return false;
    try {
      const current = new VideoDecoder({
        output: (frame) => {
          if (decoder !== current) { frame.close(); return; }
          decoderFailures = 0;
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
          if (decoder === current) recoverDecoder();
        },
      });
      decoder = current;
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

  async function changeQuality() {
    // Let Svelte apply both select bindings before sending the new settings.
    await tick();
    resetDecoder(false);
    if (socket && socket.readyState === WebSocket.OPEN && viewing) {
      socket.send(JSON.stringify({ kind: 'control', action: 'quality', ...selectedQuality, fps: rate }));
      requestKeyframe();
    }
  }

  function reportStats() {
    if (!viewing || !socket || socket.readyState !== WebSocket.OPEN) return;
    if (waitingKey) requestKeyframe();
    const freshDropped = dropped - lastDroppedReported;
    if (freshDropped > 0 || decoder?.decodeQueueSize) {
      socket.send(JSON.stringify({ kind: 'control', action: 'stats', dropped: freshDropped, latencyMs, queue: decoder?.decodeQueueSize ?? 0 }));
    }
    lastDroppedReported = dropped;
  }

  async function fullscreen() {
    if (!stage) return;
    if (document.fullscreenElement) {
      try { await document.exitFullscreen(); } catch (_error) { /* already left */ }
      return;
    }
    if (immersive) {
      immersive = false;
      return;
    }
    // Some mobile browsers restrict the Fullscreen API to video elements.
    if (typeof stage.requestFullscreen === 'function') {
      try {
        await stage.requestFullscreen();
        return;
      } catch (_error) {
        // Fall back to the CSS fullscreen overlay.
      }
    }
    immersive = true;
  }

  function onFullscreenChange() {
    nativeFullscreen = !!document.fullscreenElement;
    if (!nativeFullscreen && !immersive) keyboardFocused = false;
  }

  // ---------- Remote control on the screen ----------
  function send(message: Record<string, unknown>): boolean {
    const ws = socket;
    if (!ws || ws.readyState !== WebSocket.OPEN || !controlActive) return false;
    try {
      ws.send(JSON.stringify(message));
      return true;
    } catch (_error) {
      return false;
    }
  }

  function eventModifiers(event: KeyboardEvent | PointerEvent | MouseEvent | WheelEvent): string[] {
    const list: string[] = [];
    if (event.shiftKey) list.push('shift');
    if (event.ctrlKey) list.push('control');
    if (event.altKey) list.push('alt');
    if (event.metaKey) list.push('cmd');
    return list;
  }

  function normalize(event: { clientX: number; clientY: number }) {
    const rect = canvas?.getBoundingClientRect();
    if (!rect || !actualWidth || !actualHeight || !rect.width || !rect.height) return { x: 0.5, y: 0.5, inside: false };
    return screenPoint(rect, actualWidth, actualHeight, event.clientX, event.clientY);
  }

  function queueMove(x: number, y: number, modifiers: string[] = []) {
    pendingMove = { x, y };
    if (!pointerFrame) {
      pointerFrame = requestAnimationFrame(() => {
        pointerFrame = 0;
        const point = pendingMove;
        pendingMove = null;
        if (point) send({ kind: 'pointer', action: 'move', x: point.x, y: point.y, modifiers });
      });
    }
  }

  function sendButton(button: number, pressed: boolean, point: { x: number; y: number }, modifiers: string[] = []) {
    if (pressed) heldButtons.add(button);
    else heldButtons.delete(button);
    send({ kind: 'pointer', action: 'button', button, pressed, x: point.x, y: point.y, modifiers });
  }

  function sendWheel(delta: number, deltaX = 0, modifiers: string[] = [], point = touchPointer) {
    send({ kind: 'pointer', action: 'wheel', delta, deltaX, x: point.x, y: point.y, modifiers });
  }

  function sendKey(code: string, key: string, down: boolean, modifiers: string[] = []) {
    send({ kind: 'key', action: down ? 'down' : 'up', code, key, modifiers });
  }

  function tapKey(code: string, key: string, modifiers: string[] = []) {
    sendKey(code, key, true, modifiers);
    sendKey(code, key, false, modifiers);
  }

  function sendZoom(direction: number) {
    const mod = /mac|iphone|ipad/i.test(navigator.platform) || /Mac/i.test(navigator.userAgent) ? 'cmd' : 'control';
    tapKey(direction > 0 ? 'Equal' : 'Minus', direction > 0 ? '+' : '-', [mod]);
  }

  function onStagePointerDown(event: PointerEvent) {
    if (!controlActive) return;
    const point = normalize(event);
    if (!point.inside) return;
    event.preventDefault();
    stage?.focus();
    (event.currentTarget as HTMLElement).setPointerCapture?.(event.pointerId);
    activePointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
    if (event.pointerType === 'touch') {
      if (activePointers.size === 1) {
        touchMode = 'pointer';
        touchMoved = false;
        touchStartAt = performance.now();
        touchStart = { x: event.clientX, y: event.clientY };
        touchPointer = point;
        queueMove(point.x, point.y, eventModifiers(event));
      } else if (activePointers.size === 2) {
        if (touchMode === 'pointer' && !touchMoved && heldButtons.has(0)) sendButton(0, false, touchPointer, eventModifiers(event));
        touchMode = 'gesture';
        const [a, b] = [...activePointers.values()];
        touchMid = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
        touchDistance = Math.hypot(a.x - b.x, a.y - b.y);
      }
      return;
    }
    const button = event.button === 2 ? 1 : event.button === 1 ? 2 : 0;
    queueMove(point.x, point.y, eventModifiers(event));
    sendButton(button, true, point, eventModifiers(event));
  }

  function onStagePointerMove(event: PointerEvent) {
    if (!controlActive) return;
    const point = normalize(event);
    if (!activePointers.has(event.pointerId) && (!point.inside || event.pointerType === 'touch')) return;
    if (event.pointerType === 'touch' && activePointers.has(event.pointerId)) {
      activePointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
      if (activePointers.size >= 2) {
        const [a, b] = [...activePointers.values()];
        const mid = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
        const distance = Math.hypot(a.x - b.x, a.y - b.y);
        const movedX = mid.x - touchMid.x;
        const movedY = mid.y - touchMid.y;
        if (Math.abs(movedX) + Math.abs(movedY) > 1) {
          sendWheel(movedY * 1.6, movedX * 1.6, eventModifiers(event));
          touchMoved = true;
        }
        if (touchDistance > 0 && distance > 0) {
          const ratio = distance / touchDistance;
          if (ratio > 1.12) { sendZoom(1); touchDistance = distance; touchMoved = true; }
          else if (ratio < 0.89) { sendZoom(-1); touchDistance = distance; touchMoved = true; }
        }
        touchMid = mid;
        return;
      }
      if (touchMode === 'pointer') {
        if (Math.hypot(event.clientX - touchStart.x, event.clientY - touchStart.y) > 5) touchMoved = true;
        touchPointer = point;
        queueMove(point.x, point.y, eventModifiers(event));
      }
      return;
    }
    queueMove(point.x, point.y, eventModifiers(event));
  }

  function onStagePointerUp(event: PointerEvent) {
    if (!controlActive) return;
    if (!activePointers.delete(event.pointerId)) return;
    if (event.type === 'pointercancel') return releaseInput();
    if (event.pointerType === 'touch') {
      if (touchMode === 'gesture') {
        if (activePointers.size < 2) touchMode = activePointers.size === 1 ? 'pointer' : 'none';
        if (activePointers.size === 1) {
          const remaining = [...activePointers.values()][0];
          touchStart = { x: remaining.x, y: remaining.y };
          touchMoved = true;
        }
        return;
      }
      if (touchMode === 'pointer' && activePointers.size === 0) {
        const longPress = performance.now() - touchStartAt >= 550 && !touchMoved;
        if (longPress) {
          sendButton(1, true, touchPointer, eventModifiers(event));
          sendButton(1, false, touchPointer, eventModifiers(event));
        } else if (!touchMoved) {
          touchPointer = normalize(event);
          sendButton(0, true, touchPointer, eventModifiers(event));
          sendButton(0, false, touchPointer, eventModifiers(event));
        }
        touchMode = 'none';
      }
      return;
    }
    const point = normalize(event);
    if (heldButtons.has(0) || event.button === 0) sendButton(0, false, point, eventModifiers(event));
    if (heldButtons.has(1) || event.button === 2) sendButton(1, false, point, eventModifiers(event));
    if (heldButtons.has(2) || event.button === 1) sendButton(2, false, point, eventModifiers(event));
  }

  function onStageWheel(event: WheelEvent) {
    if (!controlActive) return;
    event.preventDefault();
    const point = normalize(event);
    if (!point.inside) return;
    sendWheel(-event.deltaY / 40, event.deltaX / 40, eventModifiers(event), point);
  }

  function onStageKeyDown(event: KeyboardEvent) {
    if (!controlActive) return;
    const target = event.target as HTMLElement | null;
    if (target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.tagName === 'BUTTON' || target.isContentEditable)) return;
    event.preventDefault();
    sendKey(event.code, event.key, true, eventModifiers(event));
  }

  function onStageKeyUp(event: KeyboardEvent) {
    if (!controlActive) return;
    const target = event.target as HTMLElement | null;
    if (target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.tagName === 'BUTTON' || target.isContentEditable)) return;
    event.preventDefault();
    sendKey(event.code, event.key, false, eventModifiers(event));
  }

  function releaseInput() {
    for (const button of [...heldButtons]) sendButton(button, false, touchPointer);
    activePointers.clear();
    touchMode = 'none';
    if (socket && socket.readyState === WebSocket.OPEN && controlActive) {
      socket.send(JSON.stringify({ kind: 'control', action: 'release' }));
    }
    clearKeyboardSink();
  }

  /// Text goes straight to the computer. The hidden field is cleared after every input so nothing
  /// the person types is shown in the browser.
  function sendTypedText(text: string) {
    if (!controlActive || !text) return;
    const lines = text.split(/\r?\n/);
    lines.forEach((line, index) => {
      const clean = line.replace(/[\u0000-\u001f\u007f]/g, '');
      for (let offset = 0; offset < clean.length; offset += 250) {
        send({ kind: 'key', action: 'text', text: clean.slice(offset, offset + 250), modifiers: [] });
      }
      if (index < lines.length - 1) tapKey('Enter', 'Enter');
    });
  }

  function clearKeyboardSink() {
    if (keyboardInput) keyboardInput.value = '';
  }

  function onTypedKeyDown(event: KeyboardEvent) {
    if (!controlActive) return;
    const target = event.currentTarget as HTMLInputElement | null;
    if (event.key === 'Enter') {
      event.preventDefault();
      tapKey('Enter', 'Enter');
    } else if (event.key === 'Tab') {
      event.preventDefault();
      tapKey('Tab', 'Tab');
    } else if (event.key === 'Escape') {
      event.preventDefault();
      tapKey('Escape', 'Escape');
    } else if ((event.key === 'Backspace' || event.key === 'Delete') && (!target || target.value === '')) {
      event.preventDefault();
      tapKey(event.key === 'Backspace' ? 'Backspace' : 'Delete', event.key);
    }
  }

  function onTypedInput(event: Event) {
    if (!controlActive || composing) return;
    const input = event.currentTarget as HTMLInputElement;
    const text = input.value;
    input.value = '';
    sendTypedText(text);
  }

  function onCompositionStart() {
    composing = true;
  }

  function onCompositionEnd(event: CompositionEvent) {
    composing = false;
    const input = event.currentTarget as HTMLInputElement | null;
    const text = input?.value ?? '';
    if (input) input.value = '';
    if (text) sendTypedText(text);
  }

  function focusKeyboard() {
    keyboardInput?.focus();
  }

  function onWindowBlur() {
    if (controlActive) releaseInput();
  }

  onDestroy(() => {
    window.removeEventListener('pagehide', onScreenPageHide);
    window.removeEventListener('fullscreenchange', onFullscreenChange);
    if (statsTimer) clearInterval(statsTimer);
    stop();
  });
</script>

<svelte:window on:blur={onWindowBlur} />

<div class="page-stack">
  <section class="card">
    <div class="screen-controls">
      <div class="screen-options">
        {#if devices.length > 0}
          <label class="setting-row">
            <span>{t('targetComputer')}</span>
            <select bind:value={selectedDevice} disabled={viewing || connecting}>
              {#each devices as device}<option value={device.deviceId}>{deviceLabel(device)}</option>{/each}
            </select>
          </label>
        {/if}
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
        <div class="screen-mode-field">
          <span class="secondary small">{t('screenMode')}</span>
          <div class="screen-mode-grid" role="radiogroup" aria-label={t('screenMode')}>
            <label class:selected={mode === 'desktop'} class="screen-mode-card">
              <input type="radio" name="screen-mode" value="desktop" bind:group={mode} disabled={viewing || connecting} />
              <span class="screen-mode-copy">
                <strong><span class="row-with-icon"><Icon name="computer" size={18} />{t('screenModeDesktop')}</span></strong>
                <span class="secondary small">{t('screenModeDesktopHint')}</span>
              </span>
            </label>
            <label class:selected={mode === 'virtual'} class="screen-mode-card">
              <input type="radio" name="screen-mode" value="virtual" bind:group={mode} disabled={viewing || connecting} />
              <span class="screen-mode-copy">
                <strong><span class="row-with-icon"><Icon name="display" size={18} />{t('screenModeVirtual')}</span></strong>
                <span class="secondary small">{t('screenVirtualHint')}</span>
              </span>
            </label>
          </div>
        </div>
      </div>
      {#if mode === 'virtual'}
        <p class="secondary small screen-hint">{t('screenVirtualNoControl')}</p>
      {:else if !canControl}
        <p class="secondary small screen-hint">{t('screenModeViewOnly')}</p>
      {:else}
        <p class="secondary small screen-hint">{t('screenControlHint')}</p>
      {/if}
      <div class="clipboard-actions">
        {#if notice}<span class="notice">{notice}</span>{/if}
        {#if viewing}
          {#if controlActive}<button class="secondary-button" on:click={releaseInput}>{t('remoteRelease')}</button>{/if}
          <button class="secondary-button" on:click={requestKeyframe}>{t('screenRefresh')}</button>
          <button class="secondary-button" on:click={fullscreen}>{fullscreenActive ? t('screenExitFullscreen') : t('screenFullscreen')}</button>
          <button class="primary" on:click={() => stop()}>{t('screenStop')}</button>
        {:else}
          <button class="primary" on:click={start} disabled={connecting}><Icon name="play" size={18} />{connecting ? t('loading') : t('screenWatch')}</button>
        {/if}
      </div>
    </div>
    {#if errorText}<p class="error">{errorText}</p>{/if}
  </section>

  {#if viewing}
    <section class="card screen-view-card">
      <div class="section-heading">
        <h3>{t('screen')}</h3>
        {#if controlActive}<span class="screen-control-badge"><Icon name="remote" size={15} />{t('screenControl')}</span>{/if}
      </div>
      <div
        class:controlling={controlActive}
        class:immersive
        class="screen-stage"
        bind:this={stage}
        role="application"
        tabindex="0"
        aria-label={t('screen')}
        on:pointerdown={onStagePointerDown}
        on:pointermove={onStagePointerMove}
        on:pointerup={onStagePointerUp}
        on:pointercancel={onStagePointerUp}
        on:contextmenu|preventDefault
        on:wheel|nonpassive={onStageWheel}
        on:keydown={onStageKeyDown}
        on:keyup={onStageKeyUp}
      >
        <canvas bind:this={canvas} class="screen-canvas"></canvas>
        {#if waitingKey}<span class="screen-waiting">{t('screenWaiting')}</span>{/if}
        {#if fullscreenActive}
          <button class="screen-exit-fullscreen" aria-label={t('screenExitFullscreen')} title={t('screenExitFullscreen')} on:pointerdown|stopPropagation on:click|stopPropagation={fullscreen}>×</button>
        {/if}
      </div>
      {#if controlActive}
        <p class="secondary small screen-hint">{t('screenKeyboardHint')}</p>
        <div class="live-keyboard">
          <div class="live-keyboard-bar">
            <span class="secondary small">{t('screenInputKeyboard')}</span>
            <button class:active={keyboardFocused} class="secondary-button compact-button" type="button" on:click={focusKeyboard}><Icon name="keyboard" size={17} />{t('screenOpenKeyboard')}</button>
          </div>
          <input
            bind:this={keyboardInput}
            class="keyboard-sink"
            type="text"
            on:input={onTypedInput}
            on:keydown={onTypedKeyDown}
            on:focus={() => { keyboardFocused = true; }}
            on:blur={() => { keyboardFocused = false; }}
            on:compositionstart={onCompositionStart}
            on:compositionend={onCompositionEnd}
            autocomplete="off"
            autocapitalize="off"
            autocorrect="off"
            spellcheck="false"
            aria-label={t('screenInputKeyboard')}
          />
          <div class="keybar">
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Backspace', 'Backspace')}>{t('remoteBackspace')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Enter', 'Enter')}>{t('remoteEnter')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Tab', 'Tab')}>{t('remoteTab')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Escape', 'Escape')}>{t('remoteEscape')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowUp', 'ArrowUp')}>{t('remoteArrowUp')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowDown', 'ArrowDown')}>{t('remoteArrowDown')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowLeft', 'ArrowLeft')}>{t('remoteArrowLeft')}</button>
            <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowRight', 'ArrowRight')}>{t('remoteArrowRight')}</button>
          </div>
        </div>
      {/if}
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
