/// Saves browser downloads into a folder the person picked in Settings, where the browser supports
/// the File System Access API. Other browsers keep their own Downloads folder and use the normal link.

interface WritableLike {
  write(data: Blob): Promise<void>;
  close(): Promise<void>;
}

interface FileHandleLike {
  createWritable(): Promise<WritableLike>;
}

interface DirectoryHandleLike {
  name: string;
  queryPermission?: (options: { mode: 'readwrite' }) => Promise<string>;
  requestPermission?: (options: { mode: 'readwrite' }) => Promise<string>;
  getFileHandle: (name: string, options?: { create?: boolean }) => Promise<FileHandleLike>;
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
  try {
    const db = await openDb();
    try {
      await new Promise<void>((resolve, reject) => {
        const transaction = db.transaction(STORE, 'readwrite');
        if (handle) transaction.objectStore(STORE).put(handle, KEY);
        else transaction.objectStore(STORE).delete(KEY);
        transaction.oncomplete = () => resolve();
        transaction.onerror = () => reject(transaction.error ?? new Error('write failed'));
        transaction.onabort = () => reject(transaction.error ?? new Error('write aborted'));
      });
    } finally {
      db.close();
    }
  } catch (_error) {
    // The chosen folder stays unusable, and downloads fall back to the browser's folder.
  }
}

export function folderPickerSupported(): boolean {
  return typeof window !== 'undefined' && typeof (window as unknown as PickerWindow).showDirectoryPicker === 'function';
}

export async function downloadFolderName(): Promise<string | null> {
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
  } catch (_error) {
    return false;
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

/// Writes the file into the chosen folder and returns the folder name; null means fall back to
/// the browser's normal download.
export async function saveIntoDownloadFolder(blob: Blob, name: string): Promise<string | null> {
  const handle = await readHandle();
  if (!handle) return null;
  try {
    let permission = 'granted';
    if (typeof handle.queryPermission === 'function') permission = await handle.queryPermission({ mode: 'readwrite' });
    if (permission !== 'granted' && typeof handle.requestPermission === 'function') {
      permission = await handle.requestPermission({ mode: 'readwrite' });
    }
    if (permission !== 'granted') return null;
    const targetName = await uniqueName(handle, name);
    const file = await handle.getFileHandle(targetName, { create: true });
    const writable = await file.createWritable();
    await writable.write(blob);
    await writable.close();
    return handle.name;
  } catch (_error) {
    return null;
  }
}
