// Opens the newest app when online, the saved copy when offline or when the internet is slow.
const CACHE = "responding-shell-v2";
const SHELL = ["./manifest.webmanifest", "./icon-192.png", "./icon-512.png"];
self.addEventListener("install", e => {
  e.waitUntil(Promise.all([newest(PAGE), caches.open(CACHE).then(c => c.addAll(SHELL.map(u => new Request(u, {cache: "reload"}))))]).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil((async () => {
    const old = (await caches.keys()).filter(k => k !== CACHE && k !== SHARE_CACHE);
    await Promise.all(old.map(k => caches.delete(k)));
    // The first face reader is not used any more.
    const shell = await caches.open(CACHE);
    // Nor the page once more for each way it was opened (?open=, ?shared=).
    for (const r of await shell.keys()) if (/\/face\/(face-api|model)|\/\?/.test(r.url)) await shell.delete(r);
    await self.clients.claim();
    // A phone coming from an older copy: open the newest app right away,
    // since the page on its screen may be the old one.
    if (old.length) for (const c of await self.clients.matchAll({type: "window"})) c.navigate(c.url).catch(() => {});
  })());
});
// The page of the app, whole or not at all: half of it is no app, and what a filter or a
// wifi login puts in its place is not it either. Always asked from the server, never the
// phone's 10-minute copy, and kept.
const PAGE = "./", WHOLE = "window.__kjBooted=true";
async function newest(url) {
  const res = await fetch(url, {cache: "no-cache"}), body = res.ok && await res.arrayBuffer();
  if (!body || !new TextDecoder().decode(body).includes(WHOLE)) throw new Error("not the whole page");
  const page = () => new Response(body, {headers: {"Content-Type": "text/html; charset=utf-8"}});
  await caches.open(CACHE).then(c => c.put(PAGE, page())).catch(() => {});
  return page();
}
// It is not there soon: the copy on the phone opens. The newest one goes on coming, for the next time.
async function soon(req, got) {
  const page = await Promise.race([got.catch(() => null), new Promise(r => setTimeout(r, 2500))]);
  return page || await caches.match(PAGE, {cacheName: CACHE}) || got.catch(() => fetch(req));
}
// Pictures and videos shared to the app from the phone's gallery (Share -> Responding):
// keep them until the app opens, then the app moves them into Add photos. Words without a
// link are a list: the app opens Paste a list with them.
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
        const text = String(form.get("text") || "").trim();
        came = files.length ? 1 : 0;
        if (!came && text && !/https?:/i.test(text)) {
          await cache.put("./shared-text", new Response(text, {headers: {"Content-Type": "text/plain; charset=utf-8"}}));
          came = 2;
        }
      } catch (err) {}
      return Response.redirect("./?shared=" + came, 303);
    })());
    return;
  }
  const url = new URL(req.url);
  if (req.method !== "GET" || url.origin !== location.origin) return;
  // The version check must come from the server, never from a saved copy.
  if (url.pathname.endsWith("/version.json")) return;
  // The app page itself.
  if (url.pathname.replace(/index\.html$/, "") === new URL(PAGE, location).pathname) {
    const got = newest(req.url);
    e.waitUntil(got.catch(() => {}));
    e.respondWith(req.mode === "navigate" ? soon(req, got) : got);
    return;
  }
  const fresh = () => fetch(req).then(res => {
    if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
    return res;
  }).catch(() => caches.match(req));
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
