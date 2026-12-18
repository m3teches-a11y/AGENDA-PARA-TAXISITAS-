// Guarda o "esqueleto" do app para abrir rápido. Os dados da agenda sempre vêm da internet.
const CACHE = "agenda-taxi-v11";
const ARQUIVOS = ["./", "index.html", "supabase.js", "manifest.webmanifest", "icon-192.png", "icon-512.png", "logo.png"];

self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(ARQUIVOS)).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener("fetch", e => {
  const r = e.request;
  if (r.method !== "GET" || new URL(r.url).origin !== location.origin) return;
  e.respondWith(
    fetch(r,{cache:"no-cache"}).then(res => { const copia = res.clone(); caches.open(CACHE).then(c => c.put(r, copia)); return res; })
      .catch(() => caches.match(r).then(m => m || caches.match("index.html")))
  );
});
