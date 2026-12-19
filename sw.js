// Guarda o "esqueleto" do app para abrir rápido. Os dados da agenda sempre vêm da internet.
const CACHE = "agenda-taxi-v23";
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

// Avisos (notificações push)
self.addEventListener("push", e => {
  let d = {}; try { d = e.data.json(); } catch (_) {}
  e.waitUntil(self.registration.showNotification(d.titulo || "Agenda do Táxi", {
    body: d.texto || "", icon: "icon-192.png", badge: "icon-192.png", tag: d.tag || "agenda-taxi", renotify: true, data: { url: d.url || "./" }
  }));
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const alvo = new URL((e.notification.data && e.notification.data.url) || "./", self.registration.scope).href;
  e.waitUntil(clients.matchAll({ type: "window", includeUncontrolled: true }).then(lista => {
    for (const c of lista) { if (c.url.split("?")[0] === alvo.split("?")[0] && "focus" in c) return c.focus(); }
    return clients.openWindow(alvo);
  }));
});
