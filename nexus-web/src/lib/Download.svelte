<script lang="ts">
  import { mobileFileSharing, prepareShare, saveIntoDownloadFolder } from './downloads';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let href: string;
  export let name: string;
  export let folder: string | null | undefined;

  const share = mobileFileSharing();
  const android = /Android/.test(navigator.userAgent);
  let prepared: File | null = null;
  let busy = false;
  let failed = false;
  let saved = '';
  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);

  async function save() {
    busy = true;
    failed = false;
    saved = '';
    try {
      if (folder) {
        saved = await saveIntoDownloadFolder(href, name);
      } else {
        // A slow fetch consumes Safari's transient activation. The next tap can share immediately.
        if (!prepared) {
          prepared = await prepareShare(href, name);
          if (!navigator.userActivation?.isActive) return;
        }
        await navigator.share({ files: [prepared] });
        prepared = null;
      }
    } catch (error) {
      failed = !(error instanceof DOMException && error.name === 'AbortError');
      if (!failed) prepared = null;
    } finally {
      busy = false;
    }
  }
</script>

<div class="download-actions">
  {#if saved}<span class="notice">{t('savedToFolder', { name: saved })}</span>{/if}
  {#if failed}<span class="error">{t(folder ? 'downloadFolderFailed' : 'shareFileFailed')}</span>{/if}
  {#if folder || share}
    <button class="primary compact-button" disabled={busy} on:click={save}>
      {busy ? t('preparingFile') : folder ? t('download') : prepared || android ? t('shareFile') : t('saveToFiles')}
    </button>
  {/if}
  {#if folder === null || failed}
    <a class={share || failed ? 'secondary-button compact-button' : 'primary compact-button'} {href} download={name} rel="noopener">
      {t(folder ? 'browserDownload' : 'download')}
    </a>
  {/if}
</div>
