import test from 'node:test';
import assert from 'node:assert/strict';
import { screenPoint, errorKey } from '../src/lib/vision.ts';

test('remote input follows the picture after safe insets and letterboxing', () => {
  const box = { left: 60, top: 10, width: 800, height: 360 };
  assert.deepEqual(screenPoint(box, 1920, 1080, 140, 10), { x: 0, y: 0, inside: true });
  assert.deepEqual(screenPoint(box, 1920, 1080, 460, 190), { x: 0.5, y: 0.5, inside: true });
  assert.deepEqual(screenPoint(box, 1920, 1080, 810, 370), { x: 1, y: 1, inside: false });
  const portrait = { left: 8, top: 60, width: 384, height: 780 };
  assert.equal(screenPoint(portrait, 1920, 1080, 200, 330).inside, false);
  assert.equal(screenPoint(portrait, 1920, 1080, 200, 558).y, 1);
});

test('input, screen permission and network errors give different instructions', () => {
  assert.equal(errorKey('input_permission'), 'screenNoControlPermission');
  assert.equal(errorKey('screen_permission'), 'screenPermission');
  assert.equal(errorKey('screen_disconnected'), 'screenDisconnected');
});
