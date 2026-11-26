// Jam Koi service worker: পেজ network-first (আপডেট পৌঁছাতে), অফলাইনে শেষ কপি। Supabase ও অন্য সব cross-origin অনুরোধ কখনো ধরা/ক্যাশ হয় না (NetworkOnly)।
var V = "jamkoi-v4", SHELL = ["./", "index.html", "icon.svg", "manifest.webmanifest"];
self.addEventListener("install", function (e) {
  e.waitUntil(caches.open(V).then(function (c) { return c.addAll(SHELL); }).then(function () { return self.skipWaiting(); }));
});
self.addEventListener("activate", function (e) {
  e.waitUntil(caches.keys().then(function (ks) {
    return Promise.all(ks.filter(function (k) { return k !== V; }).map(function (k) { return caches.delete(k); }));
  }).then(function () { return self.clients.claim(); }));
});
self.addEventListener("fetch", function (e) {
  var req = e.request, u = new URL(req.url);
  if (req.method !== "GET" || u.origin !== self.location.origin) return;
  if (req.mode === "navigate") {
    e.respondWith(fetch(req).then(function (r) {
      if (r.ok) { var c = r.clone(); caches.open(V).then(function (x) { x.put("index.html", c); }); }
      return r;
    }).catch(function () { return caches.match("index.html"); }));
    return;
  }
  e.respondWith(caches.match(req).then(function (r) { return r || fetch(req); }));
});
