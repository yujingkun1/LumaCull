const VERSION = 'lumacull-web-1.3.0-1';
const assets = ['./', './index.html', './app.css', './app.js', './media.js', './render.js', './looks.js',
  './platform.js', './vendor/exifr.js', './vendor/fflate.js', './app.webmanifest',
  './icon-192.png', './icon-512.png', './apple-touch-icon.png'];
const allowed = new Set(assets.map(s => new URL(s, self.registration.scope).href));
self.addEventListener('install', event => event.waitUntil((async () => {
  const cache = await caches.open(VERSION);
  await cache.addAll(assets);
  await self.skipWaiting();
})()));
self.addEventListener('activate', event => event.waitUntil((async () => {
  for (const key of await caches.keys()) {
    if (key.startsWith('lumacull-web-') && key !== VERSION) await caches.delete(key);
  }
  await self.clients.claim();
})()));
self.addEventListener('fetch', event => {
  if (event.request.method === 'GET' && allowed.has(event.request.url)) {
    event.respondWith(caches.open(VERSION).then(async cache => (await cache.match(event.request)) || fetch(event.request)));
  }
});
