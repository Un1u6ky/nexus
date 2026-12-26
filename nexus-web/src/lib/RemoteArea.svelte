<script lang="ts">
  import Control from './Control.svelte';
  import Remote from './Remote.svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import type { DeviceState, Permissions, RemoteTab } from './api';

  export let language: Language;
  export let tab: RemoteTab = 'touchpad';
  export let permissions: Permissions;
  export let platform = '';
  export let deviceState: DeviceState | null = null;

  $: t = (key: MessageKey) => translate(language, key);
  $: available = ([
    { id: 'touchpad', label: 'remote', enabled: permissions.remoteInput },
    { id: 'control', label: 'controlTab', enabled: permissions.deviceControl },
  ] as Array<{ id: RemoteTab; label: MessageKey; enabled: boolean }>).filter((item) => item.enabled);
  $: if (available.length > 0 && !available.some((item) => item.id === tab)) tab = available[0].id;
</script>

{#if available.length > 1}
  <div class="section-tabs" role="tablist" aria-label={t('remoteSection')}>
    {#each available as item (item.id)}
      <button type="button" role="tab" aria-selected={tab === item.id} class:active={tab === item.id} on:click={() => (tab = item.id)}>
        {t(item.label)}
      </button>
    {/each}
  </div>
{/if}

{#if tab === 'touchpad' && permissions.remoteInput}
  <Remote {language} {platform} />
{:else if tab === 'control' && permissions.deviceControl}
  <Control {language} {deviceState} />
{/if}
