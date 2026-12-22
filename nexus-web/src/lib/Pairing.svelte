<script lang="ts">
  import { ApiError, pair, type PublicInfo, type SessionState } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let info: PublicInfo;
  export let initialName: string;
  export let onPaired: (credential: string, state: SessionState) => void;

  let code = '';
  let name = initialName;
  let busy = false;
  let errorKey: MessageKey | null = null;

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);

  async function submit() {
    if (busy || !window.isSecureContext) return;
    busy = true;
    errorKey = null;
    try {
      const result = await pair(code, name);
      onPaired(result.credential, result.state);
    } catch (error) {
      if (error instanceof ApiError) {
        errorKey = error.code === 'pairing_code' ? 'pairingCodeError' : error.code === 'pairing_limited' ? 'pairingLimited' : error.code === 'network' ? 'networkError' : 'pairingRejected';
      } else {
        errorKey = 'networkError';
      }
    } finally {
      busy = false;
    }
  }
</script>

<main class="pairing-page">
  <section class="pairing-card">
    <img class="pairing-icon" src="/favicon.svg" alt="" />
    <p class="eyebrow">Nexus Web</p>
    <h1>{t('pairTitle', { name: info.deviceName })}</h1>
    <p class="secondary">{t('pairBody')}</p>

    {#if !window.isSecureContext}
      <div class="warning">{t('secureContextRequired')}</div>
    {/if}

    <form on:submit|preventDefault={submit}>
      <label>
        <span>{t('pairCode')}</span>
        <input class="code-input" bind:value={code} inputmode="numeric" autocomplete="one-time-code" maxlength="9" placeholder={t('pairCodePlaceholder')} required autofocus />
      </label>
      <label>
        <span>{t('browserName')}</span>
        <input bind:value={name} maxlength="64" autocomplete="off" required />
      </label>
      {#if errorKey}<p class="error" role="alert">{t(errorKey)}</p>{/if}
      <button class="primary full" type="submit" disabled={busy || !window.isSecureContext || !code.trim() || !name.trim()}>
        {busy ? t('pairing') : t('pair')}
      </button>
    </form>

    <details class="certificate-details">
      <summary>{t('certificate')}</summary>
      <p class="secondary small">{t('certificateHelp')}</p>
      <code>{info.certificateFingerprint}</code>
    </details>
    <p class="secondary small center">{t('noCloud')}</p>
  </section>
</main>
