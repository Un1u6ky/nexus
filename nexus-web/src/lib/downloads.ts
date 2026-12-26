/// Files and Settings share a folder handle where the File System Access API is available.
/// Mobile browsers can also export individual files through the system share sheet.

interface DirectoryHandleLike {
  name: string;
  queryPermission?: (options: { mode: 'readwrite' }) => Promise<string>;
  requestPermission?: (options: { mode: 'readwrite' }) => Promise<string>;
  getFileHandle: (name: string, options?: { create?: boolean }) => Promise<FileSystemFileHandle>;
}

interface PickerWindow {
  showDirectoryPicker?: (options?: { id?: string; mode?: 'read' | 'readwrite'; startIn?: string }) => Promise<DirectoryHandleLike>;
}

const DB_NAME = 'nexus-web-downloads';
const STORE = 'settings';
const KEY = 'folder';

function openDb(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    if (typeof indexedDB === 'undefined') {
      reject(new Error('indexedDB unavailable'));
      return;
    }
    const request = indexedDB.open(DB_NAME, 1);
    request.onupgradeneeded = () => {
      if (!request.result.objectStoreNames.contains(STORE)) request.result.createObjectStore(STORE);
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error ?? new Error('indexedDB failed'));
  });
}

async function readHandle(): Promise<DirectoryHandleLike | null> {
  try {
    const db = await openDb();
    try {
      return await new Promise<DirectoryHandleLike | null>((resolve, reject) => {
        const transaction = db.transaction(STORE, 'readonly');
        const request = transaction.objectStore(STORE).get(KEY);
        request.onsuccess = () => resolve((request.result as DirectoryHandleLike | undefined) ?? null);
        request.onerror = () => reject(request.error ?? new Error('read failed'));
      });
    } finally {
      db.close();
    }
  } catch (_error) {
    return null;
  }
}

async function writeHandle(handle: DirectoryHandleLike | null): Promise<void> {
  const db = await openDb();
  try {
    await new Promise<void>((resolve, reject) => {
      const transaction = db.transaction(STORE, 'readwrite');
      if (handle) transaction.objectStore(STORE).put(handle, KEY);
      else transaction.objectStore(STORE).delete(KEY);
      transaction.oncomplete = () => resolve();
      transaction.onabort = () => reject(transaction.error ?? new Error('write aborted'));
    });
  } finally {
    db.close();
  }
}

export function mobileFileSharing(): boolean {
  return (/iPhone|iPad|iPod|Android/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1))
    && typeof navigator.share === 'function' && typeof navigator.canShare === 'function';
}

export function folderPickerSupported(): boolean {
  return typeof window !== 'undefined' && typeof (window as unknown as PickerWindow).showDirectoryPicker === 'function';
}

export async function downloadFolderName(): Promise<string | null> {
  if (!folderPickerSupported()) return null;
  const handle = await readHandle();
  return handle?.name ?? null;
}

export async function chooseDownloadFolder(): Promise<string | null> {
  const picker = (window as unknown as PickerWindow).showDirectoryPicker;
  if (typeof picker !== 'function') return null;
  const handle = await picker.call(window, { id: 'nexus-downloads', mode: 'readwrite', startIn: 'downloads' });
  await writeHandle(handle);
  return handle.name;
}

export async function forgetDownloadFolder(): Promise<void> {
  await writeHandle(null);
}

async function nameExists(directory: DirectoryHandleLike, name: string): Promise<boolean> {
  try {
    await directory.getFileHandle(name);
    return true;
  } catch (error) {
    if (error instanceof DOMException && error.name === 'NotFoundError') return false;
    throw error;
  }
}

async function uniqueName(directory: DirectoryHandleLike, name: string): Promise<string> {
  if (!(await nameExists(directory, name))) return name;
  const dot = name.lastIndexOf('.');
  const stem = dot > 0 ? name.slice(0, dot) : name;
  const suffix = dot > 0 ? name.slice(dot) : '';
  for (let index = 1; index < 1000; index += 1) {
    const candidate = `${stem} (${index})${suffix}`;
    if (!(await nameExists(directory, candidate))) return candidate;
  }
  return `${stem} (${Date.now()})${suffix}`;
}

async function download(href: string): Promise<Response> {
  const response = await fetch(href, { credentials: 'same-origin' });
  if (!response.ok) throw new Error('download failed');
  return response;
}

export async function prepareShare(href: string, name: string): Promise<File> {
  const blob = await (await download(href)).blob();
  const file = new File([blob], name, { type: blob.type });
  if (!navigator.canShare({ files: [file] })) throw new Error('unsupported file');
  return file;
}

/// Request access before the network wait, while user activation is still available.
export async function saveIntoDownloadFolder(href: string, name: string): Promise<string> {
  const handle = await readHandle();
  if (!handle) throw new Error('missing folder');
  const options = { mode: 'readwrite' } as const;
  if (handle.queryPermission && await handle.queryPermission(options) !== 'granted'
      && await handle.requestPermission?.(options) !== 'granted') {
    throw new Error('folder permission denied');
  }
  const response = await download(href);
  if (!response.body) throw new Error('missing file');
  const targetName = await uniqueName(handle, name);
  const file = await handle.getFileHandle(targetName, { create: true });
  await response.body.pipeTo(await file.createWritable());
  return handle.name;
}
