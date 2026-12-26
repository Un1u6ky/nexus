<script lang="ts">
  import { onMount } from 'svelte';
  import { mobileFileSharing, chooseDownloadFolder, downloadFolderName, folderPickerSupported, forgetDownloadFolder } from './downloads';
  import { translate, type Language, type MessageKey } from './i18n';
  import Icon from './Icon.svelte';

  export let language: Language;
  export let folder: string | null | undefined = undefined;
  const picker = folderPickerSupported();
  let busy = true;
  let failed = false;
  $: t = (key: MessageKey) => translate(language, key);

  onMount(async () => {
    folder = await downloadFolderName();
    busy = false;
  });

  async function change(reset: boolean) {
    busy = true;
    failed = false;
    try {
      if (reset) {
        await forgetDownloadFolder();
        folder = null;
      } else {
        folder = await chooseDownloadFolder();
      }
    } catch (error) {
      failed = !(error instanceof DOMException && error.name === 'AbortError');
    } finally {
      busy = false;
    }
  }
</script>

<section class="card download-folder">
  <div class="row-with-icon"><Icon name="files" /><h3>{t('downloadFolder')}</h3></div>
  {#if picker}
    <div class="setting-row">
      <span>{folder ?? t('downloadFolderDefault')}</span>
      <div class="button-row">
        {#if folder}<button class="secondary-button compact-button" on:click={() => change(true)} disabled={busy}>{t('resetFolder')}</button>{/if}
        <button class="secondary-button compact-button" on:click={() => change(false)} disabled={busy}>{folder ? t('changeFolder') : t('chooseFolder')}</button>
      </div>
    </div>
    {#if failed}<p class="error">{t('downloadFolderFailed')}</p>{/if}
  {:else}
    <p class="secondary setting-note">{mobileFileSharing() ? t(/Android/.test(navigator.userAgent) ? 'shareAndroidHint' : 'saveFilesHint') : t('downloadFolderUnsupported')}</p>
  {/if}
</section>
