// Opens the newest app when online, the saved copy when offline.
const CACHE = "responding-shell-v2";
const SHELL = ["./", "./manifest.webmanifest", "./icon-192.png", "./icon-512.png"];
self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL.map(u => new Request(u, {cache: "reload"})))).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil((async () => {
    const old = (await caches.keys()).filter(k => k !== CACHE && k !== SHARE_CACHE);
    await Promise.all(old.map(k => caches.delete(k)));
    // The first face reader is not used any more.
    const shell = await caches.open(CACHE);
    for (const r of await shell.keys()) if (/\/face\/(face-api|model)/.test(r.url)) await shell.delete(r);
    await self.clients.claim();
    // A phone coming from an older copy: open the newest app right away,
    // since the page on its screen may be the old one.
    if (old.length) for (const c of await self.clients.matchAll({type: "window"})) c.navigate(c.url).catch(() => {});
  })());
});
// Pictures and videos shared to the app from the phone's gallery (Share -> Responding):
// keep them until the app opens, then the app moves them into Add photos.
const SHARE_CACHE = "responding-shared-photos";
self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method === "POST" && new URL(req.url).pathname.endsWith("/share-photos")) {
    e.respondWith((async () => {
      let came = 0;
      try {
        const form = await req.formData();
        const files = form.getAll("photos").filter(f => f && typeof f !== "string");
        const cache = await caches.open(SHARE_CACHE);
        const stamp = Date.now();
        await Promise.all(files.map((f, i) => cache.put("./shared-photo/" + stamp + "-" + i,
          new Response(f, {headers: {"Content-Type": f.type || "image/jpeg",
            "X-File-Name": encodeURIComponent(f.name || ("photo-" + i + ".jpg"))}}))));
        came = files.length;
      } catch (err) {}
      return Response.redirect("./?shared=" + (came ? 1 : 0), 303);
    })());
    return;
  }
  if (req.method !== "GET" || new URL(req.url).origin !== location.origin) return;
  // The version check must come from the server, never from a saved copy.
  if (new URL(req.url).pathname.endsWith("/version.json")) return;
  // The app page itself: always ask the server, never the phone's 10-minute copy.
  const page = req.mode === "navigate";
  const fresh = () => (page ? fetch(req.url, {cache: "no-cache"}) : fetch(req)).then(res => {
    if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
    return res;
  }).catch(() => caches.match(req).then(r => r || caches.match("./")));
  // The face reader is big and never changes under the same number: fetched once.
  e.respondWith(/\/face\/\d+\//.test(req.url) ? caches.match(req).then(r => r || fresh()) : fresh());
});
// A notification: a contact was shared, or there is a login to check. Pressed,
// it opens the app right there.
self.addEventListener("push", e => {
  let m = {};
  try { m = e.data.json(); } catch (err) {}
  e.waitUntil(self.registration.showNotification(m.title || "Responding", {
    body: m.body || "", tag: m.tag || undefined, icon: "./icon-192.png", badge: "./badge.png", data: {open: m.open || ""}}));
});
self.addEventListener("notificationclick", e => {
  const open = (e.notification.data || {}).open || "";
  e.notification.close();
  e.waitUntil((async () => {
    for (const c of await self.clients.matchAll({type: "window", includeUncontrolled: true})) {
      if (open) c.postMessage({open});
      try { return await c.focus(); } catch (err) {}
    }
    return self.clients.openWindow("./" + (open ? "?open=" + open : ""));
  })());
});
