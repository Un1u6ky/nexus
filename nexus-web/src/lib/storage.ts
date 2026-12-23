const PREFIX = 'nexus-web-v1';

function key(name: string): string {
  return `${PREFIX}:${name}`;
}

export function read(keyName: string): string | null {
  try {
    return localStorage.getItem(key(keyName));
  } catch (_error) {
    return null;
  }
}

export function write(keyName: string, value: string): void {
  try {
    localStorage.setItem(key(keyName), value);
  } catch (_error) {
    // Private browsing may deny persistence. The live session still works and the UI reports this state.
  }
}

export function remove(keyName: string): void {
  try {
    localStorage.removeItem(key(keyName));
  } catch (_error) {
    // Nothing else to clear when storage is unavailable.
  }
}

export const credentialKey = 'credential';
export const languageKey = 'language';
export const themeKey = 'theme';
export const notificationsKey = 'notifications';
export const transfersKey = 'transfers';
export const serverUrlsKey = 'server-urls';
export const bootstrapUrlsKey = 'bootstrap-urls';
export const handoffHistoryKey = 'handoff-history';
