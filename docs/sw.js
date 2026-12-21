// Opens the newest app when online, the saved copy when offline.
const CACHE = "responding-shell-v1";
const SHELL = ["./", "./manifest.webmanifest", "./icon-192.png", "./icon-512.png"];
self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE && k !== SHARE_CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});
// Photos shared to the app from the phone's gallery (Share -> Responding):
// keep them until the app opens, then the app moves them into Add photos.
const SHARE_CACHE = "responding-shared-photos";
self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method === "POST" && new URL(req.url).pathname.endsWith("/share-photos")) {
    e.respondWith((async () => {
      try {
        const form = await req.formData();
        const files = form.getAll("photos").filter(f => f && typeof f !== "string");
        const cache = await caches.open(SHARE_CACHE);
        const stamp = Date.now();
        await Promise.all(files.map((f, i) => cache.put("./shared-photo/" + stamp + "-" + i,
          new Response(f, {headers: {"Content-Type": f.type || "image/jpeg",
            "X-File-Name": encodeURIComponent(f.name || ("photo-" + i + ".jpg"))}}))));
      } catch (err) {}
      return Response.redirect("./?shared=1", 303);
    })());
    return;
  }
  if (req.method !== "GET" || new URL(req.url).origin !== location.origin) return;
  e.respondWith(fetch(req).then(res => {
    if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
    return res;
  }).catch(() => caches.match(req).then(r => r || caches.match("./"))));
});
