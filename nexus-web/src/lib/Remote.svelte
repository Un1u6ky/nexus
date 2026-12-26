<script lang="ts">
  import { onDestroy, onMount, tick } from 'svelte';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import { errorKey } from './vision';

  export let language: Language;
  export let platform = '';
  export let device = '';

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: errorText = error ? t(errorKey(error)) : '';
  $: platformKey = (platform.includes('mac') || platform.includes('darwin')
    ? 'remoteTouchpadMac'
    : platform.includes('win')
      ? 'remoteTouchpadWindows'
      : platform.includes('linux')
        ? 'remoteTouchpadLinux'
        : null) as MessageKey | null;

  let active = false;
  let startedDevice = '';
  let connecting = false;
  let error = '';
  let pointerLocked = false;
  let socket: WebSocket | null = null;
  let stage: HTMLDivElement | null = null;
  let pointerX = 0.5;
  let pointerY = 0.5;
  let sentEvents = 0;
  let keyboardInput: HTMLInputElement | null = null;
  let keyboardFocused = false;
  let composing = false;

  let moveFrame = 0;
  let pendingMove: { x: number; y: number } | null = null;

  let modShift = false;
  let modControl = false;
  let modAlt = false;
  let modCmd = false;

  // Touchpad gesture state
  interface TouchPoint { x: number; y: number; startX: number; startY: number; at: number }
  let pointers = new Map<number, TouchPoint>();
  let mode: 'idle' | 'pointer' | 'scroll' | 'swipe' = 'idle';
  let tapMoved = false;
  let tapDragging = false;
  let tapStart = { x: 0, y: 0 };
  let tapTravel = 0;
  let lastTapAt = 0;
  let lastTapPos = { x: 0, y: 0 };
  let lastMovePos = { x: 0, y: 0 };
  let scrollMid = { x: 0, y: 0 };
  let scrollDistance = 0;
  let scrollMoved = false;
  let scrollStartAt = 0;
  let scrollRest = { x: 0, y: 0 };
  let scrollAccum = { x: 0, y: 0 };
  let swipeStart = { x: 0, y: 0 };
  let swipeSent = false;
  let swipeLast = { x: 0, y: 0 };

  function selectedModifiers(): string[] {
    const list: string[] = [];
    if (modShift) list.push('shift');
    if (modControl) list.push('control');
    if (modAlt) list.push('alt');
    if (modCmd) list.push('cmd');
    return list;
  }

  function eventModifiers(event: KeyboardEvent | PointerEvent | WheelEvent): string[] {
    const set = new Set(selectedModifiers());
    if (event.shiftKey) set.add('shift');
    if (event.ctrlKey) set.add('control');
    if (event.altKey) set.add('alt');
    if (event.metaKey) set.add('cmd');
    return [...set];
  }

  function send(message: Record<string, unknown>): boolean {
    const ws = socket;
    if (!ws || ws.readyState !== WebSocket.OPEN) return false;
    try {
      ws.send(JSON.stringify(message));
      sentEvents += 1;
      return true;
    } catch (_error) {
      return false;
    }
  }

  async function start() {
    if (active || connecting) return;
    error = '';
    sentEvents = 0;
    startedDevice = device;
    connecting = true;
    const ws = new WebSocket(`wss://${location.host}/api/v1/screen`);
    socket = ws;
    ws.onopen = () => {
      if (socket !== ws) return;
      connecting = false;
      active = true;
      ws.send(JSON.stringify({ kind: 'control', action: 'start', screen: false, input: true, ...(device ? { device } : {}) }));
    };
    ws.onmessage = (event) => {
      if (socket !== ws || typeof event.data !== 'string') return;
      try {
        const message = JSON.parse(event.data) as { type?: string; code?: string };
        if (message.type === 'error' && message.code) {
          error = message.code;
          if (message.code === 'permission' || message.code === 'session') stop(false);
        }
      } catch (_error) { /* ignore */ }
    };
    ws.onerror = () => {
      if (socket === ws) connecting = false;
    };
    ws.onclose = () => {
      if (socket !== ws) return;
      const was = active;
      socket = null;
      connecting = false;
      active = false;
      releasePointer();
      if (was && !error) error = 'session';
    };
  }

  async function lockPointer() {
    await tick();
    const target = stage as (HTMLDivElement & { requestPointerLock?: () => unknown }) | null;
    try {
      const result = target?.requestPointerLock?.();
      if (result && typeof (result as Promise<void>).catch === 'function') await (result as Promise<void>).catch(() => undefined);
    } catch (_error) { /* touchpad still works */ }
  }

  function releasePointer() {
    try {
      if (document.pointerLockElement) void document.exitPointerLock();
    } catch (_error) { /* ignore */ }
    pointerLocked = false;
  }

  function stop(sendStop = true) {
    if (sendStop && socket && socket.readyState === WebSocket.OPEN) {
      try { socket.send(JSON.stringify({ kind: 'control', action: 'stop' })); } catch (_error) { /* closed */ }
    }
    const ws = socket;
    socket = null;
    try { ws?.close(); } catch (_error) { /* closed */ }
    active = false;
    connecting = false;
    pointerLocked = false;
    releasePointer();
    pointers.clear();
    mode = 'idle';
    tapDragging = false;
    pendingMove = null;
    clearKeyboardSink();
    if (moveFrame) {
      cancelAnimationFrame(moveFrame);
      moveFrame = 0;
    }
  }

  function releaseAll() {
    if (active) send({ kind: 'control', action: 'release' });
  }

  function queueMove(x: number, y: number) {
    pointerX = Math.min(1, Math.max(0, x));
    pointerY = Math.min(1, Math.max(0, y));
    pendingMove = { x: pointerX, y: pointerY };
    if (!moveFrame) {
      moveFrame = requestAnimationFrame(() => {
        moveFrame = 0;
        if (pendingMove && active) {
          const { x: px, y: py } = pendingMove;
          pendingMove = null;
          send({ kind: 'pointer', action: 'move', x: px, y: py, modifiers: selectedModifiers() });
        }
      });
    }
  }

  function click(button: number) {
    send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button, pressed: true, modifiers: selectedModifiers() });
    send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button, pressed: false, modifiers: selectedModifiers() });
  }

  function tapKey(code: string, key: string, modifiers: string[] = selectedModifiers()) {
    send({ kind: 'key', action: 'down', code, key, modifiers });
    send({ kind: 'key', action: 'up', code, key, modifiers });
  }

  function sendWheel(delta: number, deltaX = 0) {
    if (Math.abs(delta) < 0.01 && Math.abs(deltaX) < 0.01) return;
    send({ kind: 'pointer', action: 'wheel', x: pointerX, y: pointerY, delta, deltaX, modifiers: selectedModifiers() });
  }

  function sendZoom(direction: number) {
    const modifier = /mac|iphone|ipad/i.test(platform) ? 'cmd' : 'control';
    tapKey(direction > 0 ? 'Equal' : 'Minus', direction > 0 ? '+' : '-', [modifier]);
  }

  function platformGesture(direction: 'next' | 'previous' | 'up' | 'down') {
    const p = platform.toLowerCase();
    if (p.includes('mac') || p.includes('darwin')) {
      if (direction === 'next') tapKey('ArrowRight', 'ArrowRight', ['control']);
      else if (direction === 'previous') tapKey('ArrowLeft', 'ArrowLeft', ['control']);
      else if (direction === 'up') tapKey('ArrowUp', 'ArrowUp', ['control']);
      else tapKey('ArrowDown', 'ArrowDown', ['control']);
    } else if (p.includes('win')) {
      if (direction === 'up') tapKey('Tab', 'Tab', ['cmd']);
      else if (direction === 'down') tapKey('KeyD', 'd', ['cmd']);
      else if (direction === 'next') tapKey('Tab', 'Tab', ['alt']);
      else tapKey('Tab', 'Tab', ['alt', 'shift']);
    } else {
      if (direction === 'up') tapKey('MetaLeft', 'Meta', []);
      else if (direction === 'down') tapKey('KeyD', 'd', ['cmd']);
      else if (direction === 'next') tapKey('ArrowRight', 'ArrowRight', ['control', 'alt']);
      else tapKey('ArrowLeft', 'ArrowLeft', ['control', 'alt']);
    }
  }

  function onDocumentMove(event: MouseEvent) {
    if (!pointerLocked || !active) return;
    const stepX = (event.movementX || 0) / Math.max(window.innerWidth, 320);
    const stepY = (event.movementY || 0) / Math.max(window.innerHeight, 240);
    queueMove(pointerX + stepX * 1.6, pointerY + stepY * 1.6);
  }

  function onPointerLockChange() {
    const locked = document.pointerLockElement === stage;
    const wasLocked = pointerLocked;
    pointerLocked = locked;
    if (wasLocked && !locked) releaseAll();
  }

  function onDocumentKeyDown(event: KeyboardEvent) {
    if (!active) return;
    const target = event.target as HTMLElement | null;
    if (target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.tagName === 'SELECT' || target.isContentEditable)) return;
    if (event.code === 'Escape' && !pointerLocked) return;
    event.preventDefault();
    send({ kind: 'key', action: 'down', code: event.code, key: event.key, modifiers: eventModifiers(event) });
  }

  function onDocumentKeyUp(event: KeyboardEvent) {
    if (!active) return;
    const target = event.target as HTMLElement | null;
    if (target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.tagName === 'SELECT' || target.isContentEditable)) return;
    event.preventDefault();
    send({ kind: 'key', action: 'up', code: event.code, key: event.key, modifiers: eventModifiers(event) });
  }

  function onWindowBlur() {
    if (active) releaseAll();
  }

  function onPageHide() {
    if (active) {
      if (socket && socket.readyState === WebSocket.OPEN) {
        try {
          socket.send(JSON.stringify({ kind: 'control', action: 'release' }));
          socket.send(JSON.stringify({ kind: 'control', action: 'stop' }));
        } catch (_error) { /* closed */ }
      }
      stop(false);
    }
  }

  onMount(() => {
    window.addEventListener('pointerlockchange', onPointerLockChange);
    window.addEventListener('blur', onWindowBlur);
    window.addEventListener('pagehide', onPageHide);
    document.addEventListener('mousemove', onDocumentMove);
    window.addEventListener('keydown', onDocumentKeyDown);
    window.addEventListener('keyup', onDocumentKeyUp);
  });

  $: if (active && device !== startedDevice) stop();

  // ---------- Touchpad ----------
  function centroid(): { x: number; y: number } {
    let x = 0;
    let y = 0;
    for (const point of pointers.values()) {
      x += point.x;
      y += point.y;
    }
    const count = Math.max(1, pointers.size);
    return { x: x / count, y: y / count };
  }

  function pairMetrics(): { mid: { x: number; y: number }; distance: number } {
    const points = [...pointers.values()];
    if (points.length < 2) return { mid: centroid(), distance: 0 };
    const [a, b] = points;
    return {
      mid: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 },
      distance: Math.hypot(a.x - b.x, a.y - b.y),
    };
  }

  function onTouchpadDown(event: PointerEvent) {
    if (!active) return;
    event.preventDefault();
    const target = event.currentTarget as HTMLElement;
    target.setPointerCapture?.(event.pointerId);
    pointers.set(event.pointerId, { x: event.clientX, y: event.clientY, startX: event.clientX, startY: event.clientY, at: performance.now() });
    if (pointers.size === 1) {
      mode = 'pointer';
      tapMoved = false;
      tapTravel = 0;
      tapStart = { x: event.clientX, y: event.clientY };
      lastMovePos = { x: event.clientX, y: event.clientY };
      const now = performance.now();
      const nearLast = Math.hypot(event.clientX - lastTapPos.x, event.clientY - lastTapPos.y) < 28;
      tapDragging = now - lastTapAt < 340 && nearLast;
      if (tapDragging) {
        send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button: 0, pressed: true, modifiers: selectedModifiers() });
        lastTapAt = 0;
      }
    } else if (pointers.size === 2) {
      if (tapDragging) {
        send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button: 0, pressed: false, modifiers: selectedModifiers() });
        tapDragging = false;
      }
      mode = 'scroll';
      const { mid, distance } = pairMetrics();
      scrollMid = mid;
      scrollDistance = distance;
      scrollMoved = false;
      scrollStartAt = performance.now();
      scrollRest = { x: 0, y: 0 };
      scrollAccum = { x: 0, y: 0 };
    } else if (pointers.size >= 3) {
      mode = 'swipe';
      const c = centroid();
      swipeStart = c;
      swipeLast = c;
      swipeSent = false;
    }
  }

  function onTouchpadMove(event: PointerEvent) {
    if (!active || !pointers.has(event.pointerId)) return;
    const point = pointers.get(event.pointerId)!;
    pointers.set(event.pointerId, { ...point, x: event.clientX, y: event.clientY });

    if (mode === 'pointer' && pointers.size === 1) {
      const dx = event.clientX - lastMovePos.x;
      const dy = event.clientY - lastMovePos.y;
      if (Math.abs(dx) + Math.abs(dy) < 0.1) return;
      lastMovePos = { x: event.clientX, y: event.clientY };
      if (!tapMoved) {
        tapTravel += Math.hypot(dx, dy);
        // Fingers land with a few pixels of jitter: keep a tap a tap until the travel is real.
        if (tapTravel < 8) return;
        tapMoved = true;
      }
      const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
      const speed = event.pointerType === 'touch' ? 2.1 : 2.4;
      queueMove(pointerX + (dx / Math.max(rect.width, 160)) * speed, pointerY + (dy / Math.max(rect.height, 120)) * speed);
      return;
    }

    if (mode === 'scroll' && pointers.size >= 2 && pointers.size < 3) {
      const { mid, distance } = pairMetrics();
      const dx = mid.x - scrollMid.x;
      const dy = mid.y - scrollMid.y;
      if (Math.abs(dx) + Math.abs(dy) > 0.2) {
        if (Math.abs(dx) > 2 || Math.abs(dy) > 2) scrollMoved = true;
        scrollAccum.x += dx;
        scrollAccum.y += dy;
        if (Math.abs(scrollAccum.x) >= 3 || Math.abs(scrollAccum.y) >= 3) {
          sendWheel(scrollAccum.y * 0.24, scrollAccum.x * 0.24);
          scrollAccum = { x: 0, y: 0 };
        }
      }
      if (scrollDistance > 4 && distance > 4) {
        const ratio = distance / scrollDistance;
        if (ratio > 1.13) { sendZoom(1); scrollDistance = distance; scrollMoved = true; }
        else if (ratio < 0.88) { sendZoom(-1); scrollDistance = distance; scrollMoved = true; }
      }
      scrollMid = mid;
      return;
    }

    if (mode === 'swipe' && pointers.size >= 3) {
      const c = centroid();
      swipeLast = c;
      if (swipeSent) return;
      const dx = c.x - swipeStart.x;
      const dy = c.y - swipeStart.y;
      const distance = Math.hypot(dx, dy);
      if (distance < 32) return;
      if (Math.abs(dx) > Math.abs(dy) * 1.25) {
        swipeSent = true;
        // Fingers move left to go to the next space/workspace/app, right for the previous one.
        platformGesture(dx < 0 ? 'next' : 'previous');
      } else if (Math.abs(dy) > Math.abs(dx) * 1.25) {
        swipeSent = true;
        platformGesture(dy < 0 ? 'up' : 'down');
      }
    }
  }

  function onTouchpadUp(event: PointerEvent) {
    if (!pointers.has(event.pointerId)) return;
    const previous = pointers.get(event.pointerId)!;
    pointers.delete(event.pointerId);

    if (mode === 'pointer' && pointers.size === 0) {
      const duration = performance.now() - previous.at;
      if (tapDragging) {
        send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button: 0, pressed: false, modifiers: selectedModifiers() });
        tapDragging = false;
      } else if (!tapMoved && duration < 700) {
        click(0);
        lastTapAt = performance.now();
        lastTapPos = { x: previous.x, y: previous.y };
      }
      mode = 'idle';
      return;
    }

    if (mode === 'scroll') {
      if (pointers.size === 0) {
        const duration = performance.now() - scrollStartAt;
        if (!scrollMoved && duration < 600) click(1);
        mode = 'idle';
      }
      return;
    }

    if (mode === 'swipe') {
      if (!swipeSent && pointers.size <= 1) {
        const dx = swipeLast.x - swipeStart.x;
        const dy = swipeLast.y - swipeStart.y;
        if (Math.hypot(dx, dy) >= 24) {
          if (Math.abs(dx) > Math.abs(dy) * 1.25) platformGesture(dx < 0 ? 'next' : 'previous');
          else if (Math.abs(dy) > Math.abs(dx) * 1.25) platformGesture(dy < 0 ? 'up' : 'down');
        }
      }
      if (pointers.size === 0) mode = 'idle';
      else if (pointers.size === 1) {
        const [remaining] = [...pointers.values()];
        mode = 'pointer';
        tapMoved = true;
        lastMovePos = { x: remaining.x, y: remaining.y };
      } else {
        mode = 'scroll';
        const { mid, distance } = pairMetrics();
        scrollMid = mid;
        scrollDistance = distance;
        scrollMoved = true;
        scrollStartAt = performance.now();
        scrollAccum = { x: 0, y: 0 };
      }
    }
  }

  function onTouchpadCancel(event: PointerEvent) {
    pointers.delete(event.pointerId);
    if (pointers.size === 0) {
      if (tapDragging) {
        send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button: 0, pressed: false, modifiers: selectedModifiers() });
        tapDragging = false;
      }
      mode = 'idle';
    }
  }

  function mouseDown(event: PointerEvent, button: number) {
    if (!active) return;
    event.preventDefault();
    event.stopPropagation();
    send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button, pressed: true, modifiers: selectedModifiers() });
  }

  function mouseUp(event: PointerEvent, button: number) {
    event.preventDefault();
    event.stopPropagation();
    if (active) send({ kind: 'pointer', action: 'button', x: pointerX, y: pointerY, button, pressed: false, modifiers: selectedModifiers() });
  }

  function onWheel(event: WheelEvent) {
    if (!active) return;
    event.preventDefault();
    sendWheel(-event.deltaY / 40, event.deltaX / 40);
  }

  // ---------- Live keyboard ----------
  function sendText(text: string) {
    if (!active || !text) return;
    const lines = text.split(/\r?\n/);
    lines.forEach((line, index) => {
      const clean = line.replace(/[\u0000-\u001f\u007f]/g, '');
      for (let offset = 0; offset < clean.length; offset += 250) {
        send({ kind: 'key', action: 'text', text: clean.slice(offset, offset + 250), modifiers: [] });
      }
      if (index < lines.length - 1) tapKey('Enter', 'Enter', []);
    });
  }

  function clearKeyboardSink() {
    if (keyboardInput) keyboardInput.value = '';
  }

  function focusKeyboard() {
    keyboardInput?.focus();
  }

  function onTypedKeyDown(event: KeyboardEvent) {
    if (!active) return;
    const target = event.currentTarget as HTMLInputElement | null;
    if (event.key === 'Enter') {
      event.preventDefault();
      tapKey('Enter', 'Enter', selectedModifiers());
    } else if (event.key === 'Tab') {
      event.preventDefault();
      tapKey('Tab', 'Tab', selectedModifiers());
    } else if (event.key === 'Escape') {
      event.preventDefault();
      tapKey('Escape', 'Escape', selectedModifiers());
    } else if ((event.key === 'Backspace' || event.key === 'Delete') && (!target || target.value === '')) {
      event.preventDefault();
      tapKey(event.key === 'Backspace' ? 'Backspace' : 'Delete', event.key, selectedModifiers());
    }
  }

  function onTypedInput(event: Event) {
    if (!active || composing) return;
    const input = event.currentTarget as HTMLInputElement;
    const text = input.value;
    input.value = '';
    if (text) sendText(text);
  }

  function onCompositionStart() {
    composing = true;
  }

  function onCompositionEnd(event: CompositionEvent) {
    composing = false;
    const input = event.currentTarget as HTMLInputElement | null;
    const text = input?.value ?? '';
    if (input) input.value = '';
    if (text) sendText(text);
  }

  onDestroy(() => {
    window.removeEventListener('pointerlockchange', onPointerLockChange);
    window.removeEventListener('blur', onWindowBlur);
    window.removeEventListener('pagehide', onPageHide);
    document.removeEventListener('mousemove', onDocumentMove);
    window.removeEventListener('keydown', onDocumentKeyDown);
    window.removeEventListener('keyup', onDocumentKeyUp);
    stop();
  });
</script>

<div class="page-stack remote-page">
  <section class="card">
    <div class="section-heading"><h3>{t('remoteInput')}</h3></div>
    <p class="secondary section-note">{t('remoteInputHint')}</p>
    <div class="clipboard-actions">
      {#if active}
        <button class="secondary-button" on:click={releaseAll}>{t('remoteRelease')}</button>
        <button class="primary" on:click={() => stop()}>{t('remoteStop')}</button>
      {:else}
        <button class="primary" on:click={start} disabled={connecting}>{connecting ? t('loading') : t('remoteStart')}</button>
      {/if}
    </div>
    {#if errorText}<p class="error">{errorText}</p>{/if}
    {#if !active && !errorText}<p class="secondary small">{t('remoteStartHint')}</p>{/if}
    {#if pointerLocked}<p class="notice">{t('remotePointerLock')}</p>{/if}
  </section>

  {#if active}
    <section class="card">
      <div class="section-heading">
        <h3><span class="row-with-icon"><Icon name="touchpad" size={19} />{t('remoteTouchpad')}</span></h3>
        <span class="secondary small">{pointerX.toFixed(2)} · {pointerY.toFixed(2)}</span>
      </div>
      <div
        class="remote-stage touchpad-stage"
        bind:this={stage}
        role="application"
        aria-label={t('remoteTouchpad')}
        on:pointerdown={onTouchpadDown}
        on:pointermove={onTouchpadMove}
        on:pointerup={onTouchpadUp}
        on:pointercancel={onTouchpadCancel}
        on:wheel|preventDefault={onWheel}
        on:contextmenu|preventDefault
      >
        <div class="touchpad-glow"></div>
        <span class="touchpad-label">{t('remoteTouchpad')}</span>
        <span class="touchpad-sub">{t('remoteTouchpadHint')}</span>
      </div>
      {#if platformKey}<p class="secondary small touchpad-platform-hint">{t(platformKey)}</p>{/if}
      <div class="remote-button-grid">
        <button class="secondary-button" on:click={lockPointer}>{t('remoteLockPointer')}</button>
        <button class="secondary-button" on:pointerdown={(event) => mouseDown(event, 0)} on:pointerup={(event) => mouseUp(event, 0)} on:pointercancel={(event) => mouseUp(event, 0)} on:contextmenu|preventDefault>{t('remoteLeft')}</button>
        <button class="secondary-button" on:pointerdown={(event) => mouseDown(event, 2)} on:pointerup={(event) => mouseUp(event, 2)} on:pointercancel={(event) => mouseUp(event, 2)} on:contextmenu|preventDefault>{t('remoteMiddle')}</button>
        <button class="secondary-button" on:pointerdown={(event) => mouseDown(event, 1)} on:pointerup={(event) => mouseUp(event, 1)} on:pointercancel={(event) => mouseUp(event, 1)} on:contextmenu|preventDefault>{t('remoteRight')}</button>
        <button class="secondary-button" on:click={() => sendWheel(-3)}>{t('remoteScrollUp')}</button>
        <button class="secondary-button" on:click={() => sendWheel(3)}>{t('remoteScrollDown')}</button>
      </div>
    </section>

    <section class="card">
      <div class="section-heading"><h3><span class="row-with-icon"><Icon name="keyboard" size={19} />{t('remoteLiveKeyboard')}</span></h3></div>
      <div class="modifier-row">
        <label class="check-chip"><input type="checkbox" bind:checked={modShift} /> <span>{t('remoteShift')}</span></label>
        <label class="check-chip"><input type="checkbox" bind:checked={modControl} /> <span>{t('remoteControl')}</span></label>
        <label class="check-chip"><input type="checkbox" bind:checked={modAlt} /> <span>{t('remoteAlt')}</span></label>
        <label class="check-chip"><input type="checkbox" bind:checked={modCmd} /> <span>{t('remoteCmd')}</span></label>
      </div>
      <p class="secondary small">{t('remoteKeyboardHint')}</p>
      <div class="live-keyboard">
        <div class="live-keyboard-bar">
          <button class:active={keyboardFocused} class="secondary-button" type="button" on:click={focusKeyboard}><Icon name="keyboard" size={17} />{t('remoteOpenKeyboard')}</button>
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
          aria-label={t('remoteLiveKeyboard')}
        />
        <div class="keybar">
          <button class="key-button wide" type="button" on:pointerdown|preventDefault={() => tapKey('Backspace', 'Backspace')}>{t('remoteBackspace')}</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Enter', 'Enter')}>{t('remoteEnter')}</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Tab', 'Tab')}>{t('remoteTab')}</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('Escape', 'Escape')}>{t('remoteEscape')}</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowUp', 'ArrowUp')} aria-label={t('remoteArrowUp')}>↑</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowDown', 'ArrowDown')} aria-label={t('remoteArrowDown')}>↓</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowLeft', 'ArrowLeft')} aria-label={t('remoteArrowLeft')}>←</button>
          <button class="key-button" type="button" on:pointerdown|preventDefault={() => tapKey('ArrowRight', 'ArrowRight')} aria-label={t('remoteArrowRight')}>→</button>
        </div>
      </div>
      <dl class="detail-list remote-stats-list">
        <div><dt>{t('remoteStats')}</dt><dd>{t('remoteSent')}: {sentEvents}</dd></div>
      </dl>
    </section>
  {/if}
</div>
