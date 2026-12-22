<script lang="ts">
  import type { SessionState } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let state: SessionState;
  export let socketConnected: boolean;

  $: t = (key: MessageKey) => translate(language, key);
  const permissionKeys: Array<keyof SessionState['permissions']> = ['deviceInfo', 'files', 'clipboard', 'handoff', 'screen', 'remoteInput', 'media', 'notifications', 'deviceControl'];
</script>

<div class="page-stack">
  <section class="hero-card">
    <div class="hero-heading">
      <img src="/favicon.svg" alt="" class="device-art" />
      <div>
        <p class="eyebrow">{t('thisComputer')}</p>
        <h2>{state.host.name || t('thisComputer')}</h2>
        <p class="secondary">{state.host.platform ? `${state.host.platform} · ${t('localOnly')}` : t('localOnly')}</p>
      </div>
      <span class:online={socketConnected} class="status-pill">{socketConnected ? t('connected') : t('reconnecting')}</span>
    </div>
    <div class="secure-note">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10V7a5 5 0 0 1 10 0v3m-11 0h12a2 2 0 0 1 2 2v8H4v-8a2 2 0 0 1 2-2Z" /></svg>
      <div><strong>{t('secureConnection')}</strong><p class="secondary">{t('noCloud')}</p></div>
    </div>
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('permissions')}</h3></div>
    <p class="secondary section-note">{t('permissionsHelp')}</p>
    <div class="permission-list">
      {#each permissionKeys as key}
        <div class="permission-row">
          <span>{t(key)}</span>
          <span class:granted={state.permissions[key]} class="permission-state">{state.permissions[key] ? t('allowed') : t('denied')}</span>
        </div>
      {/each}
    </div>
  </section>
</div>
