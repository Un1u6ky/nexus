import { defineConfig, type Plugin } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';

function precacheManifest(): Plugin {
  return {
    name: 'nexus-precache-manifest',
    enforce: 'post',
    generateBundle(_options, bundle) {
      const files = Object.keys(bundle).filter((name) => !name.endsWith('.map'));
      this.emitFile({
        type: 'asset',
        fileName: 'precache.json',
        source: JSON.stringify(['/', '/manifest.webmanifest', '/favicon.svg', '/icons/icon-192.png', '/icons/icon-512.png', ...files]),
      });
    },
  };
}

export default defineConfig({
  plugins: [svelte(), precacheManifest()],
  build: {
    target: 'es2022',
    sourcemap: false,
    cssCodeSplit: false,
  },
});
