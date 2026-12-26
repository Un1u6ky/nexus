<script lang="ts">
  export let name: string;
  export let size = 20;
</script>

<svg class="icon" width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
  {#if name === 'devices'}
    <rect x="3" y="4" width="18" height="12" rx="2" /><path d="M8 20h8m-4-4v4" />
  {:else if name === 'share'}
    <path d="M12 15V4m0 0L8 8m4-4 4 4" /><path d="M5 13v5a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-5" />
  {:else if name === 'files'}
    <path d="M4 7a2 2 0 0 1 2-2h4l2 2h6a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2Z" />
  {:else if name === 'clipboard'}
    <rect x="6" y="4" width="12" height="17" rx="2" /><path d="M9 4h6v3H9zM9 11h6M9 15h4" />
  {:else if name === 'handoff'}
    <path d="M4 12h14m0 0-5-5m5 5-5 5" />
  {:else if name === 'media'}
    <rect x="4" y="5" width="16" height="14" rx="3" /><path d="m10 9 5 3-5 3z" />
  {:else if name === 'screen'}
    <rect x="3" y="4" width="18" height="13" rx="2" /><path d="M8 21h8m-4-4v4" /><path d="M7 10h10M7 13h6" />
  {:else if name === 'remote'}
    <rect x="5" y="3" width="14" height="18" rx="2" /><path d="M9 7h6M9 11h6M9 15h3" />
  {:else if name === 'control'}
    <path d="M3 7h3m5 0h10M3 17h10m5 0h3"/><circle cx="8.5" cy="7" r="2.5"/><circle cx="15.5" cy="17" r="2.5"/>
  {:else if name === 'phone' || name === 'tablet'}
    <rect x={name === 'phone' ? 6 : 3} y="2" width={name === 'phone' ? 12 : 18} height="20" rx="3"/><path d="M10 19h4"/>
  {:else if name === 'settings'}
    <circle cx="12" cy="12" r="3" /><path d="M19 12a7 7 0 0 0-.1-1.2l2-1.5-2-3.4-2.3 1a7 7 0 0 0-2-1.2L14 3h-4l-.5 2.7a7 7 0 0 0-2 1.2l-2.3-1-2 3.4 2 1.5A7 7 0 0 0 5 12c0 .4 0 .8.1 1.2l-2 1.5 2 3.4 2.3-1a7 7 0 0 0 2 1.2L10 21h4l.5-2.7a7 7 0 0 0 2-1.2l2.3 1 2-3.4-2-1.5c.1-.4.2-.8.2-1.2Z" />
  {:else if name === 'lock'}
    <rect x="5" y="10" width="14" height="10" rx="2" /><path d="M8 10V7a4 4 0 0 1 8 0v3" />
  {:else if name === 'sleep'}
    <path d="M20 14.5A8 8 0 1 1 9.5 4 6.5 6.5 0 0 0 20 14.5Z" />
  {:else if name === 'display'}
    <rect x="3" y="4" width="18" height="12" rx="2" /><path d="M8 20h8m-4-4v4M7 8l2 2-2 2" />
  {:else if name === 'shutdown'}
    <path d="M12 3v9" /><path d="M7 6.5a7 7 0 1 0 10 0" />
  {:else if name === 'volume'}
    <path d="M4 10v4h3l4 4V6L7 10Z" /><path d="M15 9a4 4 0 0 1 0 6" /><path d="M17.5 6.5a8 8 0 0 1 0 11" />
  {:else if name === 'mute'}
    <path d="M4 10v4h3l4 4V6L7 10Z" /><path d="m16 10 4 4m0-4-4 4" />
  {:else if name === 'play'}
    <path d="m9 7 8 5-8 5z" />
  {:else if name === 'next'}
    <path d="m7 6 7 6-7 6zM17 6v12" />
  {:else if name === 'prev'}
    <path d="m17 6-7 6 7 6zM7 6v12" />
  {:else if name === 'paste'}
    <rect x="6" y="4" width="12" height="17" rx="2" /><path d="M9 4h6v3H9zM10 12h4m-2-2v4" />
  {:else if name === 'camera'}
    <rect x="3" y="7" width="13" height="10" rx="2" /><path d="m16 11 5-3v8l-5-3z" />
  {:else if name === 'mic'}
    <rect x="9" y="3" width="6" height="11" rx="3" /><path d="M5 11a7 7 0 0 0 14 0M12 18v3M9 21h6" />
  {:else if name === 'touchpad'}
    <rect x="4" y="3" width="16" height="18" rx="2" /><path d="M4 14h16" />
  {:else if name === 'keyboard'}
    <rect x="2.5" y="6" width="19" height="12" rx="2" /><path d="M6 9h.01M9 9h.01M12 9h.01M15 9h.01M18 9h.01M7 13h10" />
  {:else if name === 'browser'}
    <circle cx="12" cy="12" r="9" /><path d="M3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18" />
  {:else if name === 'computer'}
    <rect x="3" y="4" width="18" height="12" rx="2" /><path d="M8 20h8m-4-4v4" />
  {:else}
    <circle cx="12" cy="12" r="8" />
  {/if}
</svg>

<style>
  .icon { display: block; flex: none; }
</style>
