<script lang="ts">
  import Clipboard from './Clipboard.svelte';
  import Files from './Files.svelte';
  import Handoff from './Handoff.svelte';
  import { translate, type MessageKey, type Language } from './i18n';
  import type { ClipboardImageEvent, ClipboardTextEvent, HandoffEvent, Permissions, ShareTab, SharedFileEvent, TransferEvent } from './api';

  export let language: Language;
  export let tab: ShareTab = 'files';
  export let permissions: Permissions;
  export let standalone = false;
  export let events: TransferEvent[] = [];
  export let fileEvents: SharedFileEvent[] = [];
  export let clipboardEvents: ClipboardTextEvent[] = [];
  export let clipboardImages: ClipboardImageEvent[] = [];
  export let handoffEvents: HandoffEvent[] = [];

  $: t = (key: MessageKey) => translate(language, key);
  $: available = ([
    { id: 'files', label: 'filesTab', enabled: permissions.files },
    { id: 'clipboard', label: 'clipboardTab', enabled: permissions.clipboard },
    { id: 'handoff', label: 'handoff', enabled: permissions.handoff },
  ] as Array<{ id: ShareTab; label: MessageKey; enabled: boolean }>).filter((item) => item.enabled);
  $: if (available.length > 0 && !available.some((item) => item.id === tab)) tab = available[0].id;
</script>

{#if available.length > 1}
  <div class="section-tabs" role="tablist" aria-label={t('share')}>
    {#each available as item (item.id)}
      <button type="button" role="tab" aria-selected={tab === item.id} class:active={tab === item.id} on:click={() => (tab = item.id)}>
        {t(item.label)}
      </button>
    {/each}
  </div>
{/if}

{#if permissions.files}
  <div hidden={tab !== 'files'}>
    <Files {language} events={events} {fileEvents} />
  </div>
{/if}
{#if permissions.clipboard}
  <div hidden={tab !== 'clipboard'}>
    <Clipboard {language} events={clipboardEvents} images={clipboardImages} />
  </div>
{/if}
{#if permissions.handoff}
  <div hidden={tab !== 'handoff'}>
    <Handoff {language} {standalone} events={handoffEvents} />
  </div>
{/if}
