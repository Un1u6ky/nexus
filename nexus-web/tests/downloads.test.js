import assert from 'node:assert/strict';
import test from 'node:test';
import { mobileFileSharing, prepareShare, saveIntoDownloadFolder } from '../src/lib/downloads.ts';

function install(t, key, value) {
  const previous = Object.getOwnPropertyDescriptor(globalThis, key);
  Object.defineProperty(globalThis, key, { value, configurable: true });
  t.after(() => {
    if (previous) Object.defineProperty(globalThis, key, previous);
    else delete globalThis[key];
  });
}

test('mobile sharing also works with the iPad desktop user agent', (t) => {
  const browser = { share() {}, canShare() {} };
  install(t, 'navigator', browser);
  for (const userAgent of ['iPhone', 'iPad', 'Android']) {
    browser.userAgent = userAgent;
    assert.equal(mobileFileSharing(), true);
  }
  Object.assign(browser, { userAgent: 'Macintosh', platform: 'MacIntel', maxTouchPoints: 5 });
  assert.equal(mobileFileSharing(), true);
  browser.maxTouchPoints = 0;
  assert.equal(mobileFileSharing(), false);
  browser.userAgent = 'iPhone';
  delete browser.canShare;
  assert.equal(mobileFileSharing(), false);
});

test('sharing preserves the file and rejects unsupported types and HTTP errors', async (t) => {
  const browser = { canShare: ({ files }) => files[0].type === 'text/plain' };
  install(t, 'navigator', browser);
  t.mock.method(globalThis, 'fetch', async () => new Response('данные', { headers: { 'Content-Type': 'text/plain' } }));
  const file = await prepareShare('/file', 'Мой файл.txt');
  assert.equal(file.name, 'Мой файл.txt');
  assert.equal(await file.text(), 'данные');
  browser.canShare = () => false;
  await assert.rejects(prepareShare('/file', 'file'), /unsupported file/);
  fetch.mock.mockImplementation(async () => new Response('denied', { status: 403 }));
  await assert.rejects(prepareShare('/file', 'file'), /download failed/);
});

test('a saved folder requires access before fetching and preserves existing files', async (t) => {
  const chunks = [];
  const folder = {
    name: 'Downloads',
    queryPermission: async () => 'prompt',
    requestPermission: async () => 'denied',
    async getFileHandle(name, options) {
      if (!options && name === 'Фото.png') return {};
      assert.equal(name, 'Фото (1).png');
      if (!options) throw new DOMException('', 'NotFoundError');
      assert.equal(options.create, true);
      return { createWritable: () => new WritableStream({ write: bytes => chunks.push(...bytes) }) };
    },
  };
  function success(result) {
    const request = { result };
    queueMicrotask(() => request.onsuccess());
    return request;
  }
  const store = { get: () => success(folder) };
  const db = { transaction: () => ({ objectStore: () => store }), close() {} };
  install(t, 'indexedDB', { open: () => success(db) });
  const request = t.mock.method(globalThis, 'fetch', async () => new Response(new Uint8Array([0, 1, 255])));
  await assert.rejects(saveIntoDownloadFolder('/image', 'Фото.png'), /permission denied/);
  assert.equal(request.mock.callCount(), 0);
  folder.requestPermission = async () => 'granted';
  assert.equal(await saveIntoDownloadFolder('/image', 'Фото.png'), 'Downloads');
  assert.deepEqual(chunks, [0, 1, 255]);
});
