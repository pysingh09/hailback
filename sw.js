// Service worker: offline shell + push notifications that open the right session.
const SHELL = "shell-v86";
const FILES = ["/", "/manifest.webmanifest", "/icons/icon-192.png", "/icons/icon-180.png"];
// Cached when first fetched (the Terminal view loads them lazily), not at install.
const RUNTIME = ["/vendor/xterm/xterm.js", "/vendor/xterm/xterm.css"];

self.addEventListener("install", e => {
  e.waitUntil(caches.open(SHELL).then(c => c.addAll(FILES)).catch(() => {}).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== SHELL).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

// Pages: network first, so the dashboard is always current; the cached shell only
// shows when the Mac can't be reached. The API is never cached.
self.addEventListener("fetch", e => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin || url.pathname.startsWith("/api/")) return;
  e.respondWith(
    fetch(e.request).then(r => {
      if (r.ok && (e.request.mode === "navigate" || FILES.includes(url.pathname) || RUNTIME.includes(url.pathname))) {
        const copy = r.clone();
        caches.open(SHELL).then(c => c.put(e.request.mode === "navigate" ? "/" : e.request, copy));
      }
      return r;
    }).catch(() => caches.match(e.request.mode === "navigate" ? "/" : e.request))
  );
});

self.addEventListener("push", e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch { d = { title: "Hailback", body: e.data && e.data.text() }; }
  if (typeof d.badge === "number" && self.navigator?.setAppBadge) self.navigator.setAppBadge(d.badge).catch(() => {});
  e.waitUntil(self.registration.showNotification(d.title || "Hailback", {
    body: d.body || "",
    tag: d.tag || "claude",
    renotify: true,
    icon: "/icons/icon-192.png",
    badge: "/icons/icon-192.png",
    data: { url: d.url || "/" },
  }));
});

self.addEventListener("notificationclick", e => {
  e.notification.close();
  const url = new URL(e.notification.data?.url || "/", location.origin).href;
  e.waitUntil(self.clients.matchAll({ type: "window", includeUncontrolled: true }).then(list => {
    for (const c of list) {
      if (new URL(c.url).origin === location.origin) {
        c.postMessage({ type: "open", url });
        return c.focus();
      }
    }
    return self.clients.openWindow(url);
  }));
});
