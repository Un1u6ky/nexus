<script lang="ts">
  import { onDestroy, onMount, tick } from 'svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import { errorKey } from './vision';

  export let language: Language;

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: errorText = error ? t(errorKey(error)) : '';

  let active = false;
  let connecting = false;
  let error = '';
  let pointerLocked = false;
  let socket: WebSocket | null = null;
  let stage: HTMLDivElement | null = null;
  let pointerX = 0.5;
  let pointerY = 0.5;
  let sentEvents = 0;
  let text = '';
  let touchpadDragging = false;
  let touchpadMoved = false;
  let touchpadLast = { x: 0, y: 0, id: -1 };
  let moveFrame = 0;
  let pendingMove: { x: number; y: number } | null = null;

  let modShift = false;
  let modControl = false;
  let modAlt = false;
  let modCmd = false;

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
    connecting = true;
    const ws = new WebSocket(`wss://${location.host}/api/v1/screen`);
    socket = ws;
    ws.onopen = () => {
      if (socket !== ws) return;
      connecting = false;
      active = true;
      ws.send(JSON.stringify({ kind: 'control', action: 'start', screen: false, input: true }));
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
    touchpadDragging = false;
    pendingMove = null;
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

  function onTouchpadDown(event: PointerEvent) {
    if (!active) return;
    touchpadDragging = true;
    touchpadMoved = false;
    touchpadLast = { x: event.clientX, y: event.clientY, id: event.pointerId };
    (event.currentTarget as HTMLElement).setPointerCapture?.(event.pointerId);
  }

  function onTouchpadMove(event: PointerEvent) {
    if (!active || !touchpadDragging || event.pointerId !== touchpadLast.id) return;
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const dx = event.clientX - touchpadLast.x;
    const dy = event.clientY - touchpadLast.y;
    if (Math.abs(dx) + Math.abs(dy) < 0.5) return;
    touchpadLast = { x: event.clientX, y: event.clientY, id: event.pointerId };
    if (Math.abs(dx) > 1 || Math.abs(dy) > 1) touchpadMoved = true;
    queueMove(pointerX + (dx / Math.max(rect.width, 160)) * 2.4, pointerY + (dy / Math.max(rect.height, 120)) * 2.4);
  }

  function onTouchpadUp(event: PointerEvent) {
    if (event.pointerId !== touchpadLast.id) return;
    const tap = !touchpadMoved;
    touchpadDragging = false;
    touchpadLast.id = -1;
    if (tap && active) {
      const point = { x: pointerX, y: pointerY };
      send({ kind: 'pointer', action: 'button', x: point.x, y: point.y, button: 0, pressed: true, modifiers: selectedModifiers() });
      send({ kind: 'pointer', action: 'button', x: point.x, y: point.y, button: 0, pressed: false, modifiers: selectedModifiers() });
    }
  }

  function mouseDown(event: PointerEvent, button: number) {
    if (!active) return;
    event.preventDefault();
    event.stopPropagation();
    (event.currentTarget as HTMLElement).setPointerCapture?.(event.pointerId);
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
    const delta = Math.max(-50, Math.min(50, Math.round(-event.deltaY / 40) || (event.deltaY > 0 ? -1 : 1)));
    send({ kind: 'pointer', action: 'wheel', x: pointerX, y: pointerY, delta, modifiers: selectedModifiers() });
  }

  function sendText() {
    if (!active || !text) return;
    send({ kind: 'key', action: 'text', text, modifiers: selectedModifiers() });
    text = '';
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

<div class="page-stack">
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
      <div class="section-heading"><h3>{t('remoteTouchpad')}</h3></div>
      <div
        class="remote-stage"
        bind:this={stage}
        role="application"
        aria-label={t('remoteTouchpad')}
        on:pointerdown={onTouchpadDown}
        on:pointermove={onTouchpadMove}
        on:pointerup={onTouchpadUp}
        on:pointercancel={onTouchpadUp}
        on:wheel={onWheel}
      >
        <span>{t('remoteTouchpad')}</span>
        <small>{pointerX.toFixed(2)} · {pointerY.toFixed(2)}</small>
      </div>
      <div class="remote-button-grid">
        <button class="secondary-button" on:click={lockPointer}>{t('remoteLockPointer')}</button>
        <button class="secondary-button" on:pointerdown={(event) => mouseDown(event, 0)} on:pointerup={(event) => mouseUp(event, 0)} on:pointercancel={(event) => mouseUp(event, 0)} on:contextmenu|preventDefault>{t('remoteLeft')}</button>
        <button class="secondary-button" on:pointerdown={(event) => mouseDown(event, 2)} on:pointerup={(event) => mouseUp(event, 2)} on:pointercancel={(event) => mouseUp(event, 2)} on:contextmenu|preventDefault>{t('remoteMiddle')}</button>
        <button class="secondary-button" on:pointerdown={(event) => mouseDown(event, 1)} on:pointerup={(event) => mouseUp(event, 1)} on:pointercancel={(event) => mouseUp(event, 1)} on:contextmenu|preventDefault>{t('remoteRight')}</button>
        <button class="secondary-button" on:click={() => send({ kind: 'pointer', action: 'wheel', x: pointerX, y: pointerY, delta: -3, modifiers: selectedModifiers() })}>{t('remoteScrollUp')}</button>
        <button class="secondary-button" on:click={() => send({ kind: 'pointer', action: 'wheel', x: pointerX, y: pointerY, delta: 3, modifiers: selectedModifiers() })}>{t('remoteScrollDown')}</button>
      </div>
    </section>

    <section class="card">
      <div class="section-heading"><h3>{t('remoteKeyboard')}</h3></div>
      <div class="modifier-row">
        <label><input type="checkbox" bind:checked={modShift} /> {t('remoteShift')}</label>
        <label><input type="checkbox" bind:checked={modControl} /> {t('remoteControl')}</label>
        <label><input type="checkbox" bind:checked={modAlt} /> {t('remoteAlt')}</label>
        <label><input type="checkbox" bind:checked={modCmd} /> {t('remoteCmd')}</label>
      </div>
      <form class="reply-form" on:submit|preventDefault={sendText}>
        <input type="text" bind:value={text} placeholder={t('remoteTextPlaceholder')} autocomplete="off" autocapitalize="off" spellcheck="false" />
        <button class="primary" type="submit">{t('remoteSendText')}</button>
      </form>
      <dl class="detail-list">
        <div><dt>{t('remoteStats')}</dt><dd>{t('remoteSent')}: {sentEvents}</dd></div>
      </dl>
    </section>
  {/if}
</div>
