// The web console used to live at "/" and registered a service worker here. It moved to /app/, and
// "/" is now the landing page. This replacement removes the old worker and its caches, so returning
// visitors see the landing page instead of a cached copy of the old console.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) await caches.delete(key);
    await self.registration.unregister();
    for (const client of await self.clients.matchAll({ type: 'window' })) client.navigate(client.url);
  })());
});
