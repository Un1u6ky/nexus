import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { capabilityLabel, translate } from '../src/lib/i18n.ts';

test('PWA launch URLs contain no credential or session material', async () => {
  const manifest = JSON.parse(await readFile(new URL('../public/manifest.webmanifest', import.meta.url), 'utf8'));
  for (const key of ['start_url', 'scope', 'id']) {
    assert.ok(!manifest[key].includes('?'));
    assert.ok(!manifest[key].includes('credential'));
    assert.ok(!manifest[key].includes('token'));
  }
  assert.equal(manifest.display, 'standalone');
  assert.ok(manifest.icons.length >= 2);
});

test('service worker never caches API responses or listens for external push', async () => {
  const worker = await readFile(new URL('../public/sw.js', import.meta.url), 'utf8');
  assert.ok(worker.includes("url.pathname.startsWith('/api/')"));
  assert.ok(!worker.includes("addEventListener('push'"));
  assert.ok(!worker.includes('notificationclick'));
  assert.ok(!worker.includes('credential'));
  assert.ok(!worker.includes('Authorization'));
});

test('English and Russian strings are real translations', () => {
  assert.equal(translate('en', 'pair'), 'Pair');
  assert.equal(translate('ru', 'pair'), 'Сопряжение');
  assert.equal(translate('ru', 'pairTitle', { name: 'Mac' }), 'Подключение к Mac');
  assert.equal(translate('ru', 'share'), 'Обмен');
  assert.equal(translate('ru', 'remoteSection'), 'Пульт');
  assert.equal(translate('ru', 'screenTab'), 'Экран');
  assert.equal(capabilityLabel('ru', 'device-control'), 'Управление устройством');
  assert.equal(capabilityLabel('en', 'future-feature'), 'future-feature');
  assert.notEqual(translate('en', 'permissionsHelp'), translate('ru', 'permissionsHelp'));
});
