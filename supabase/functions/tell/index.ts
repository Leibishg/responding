// Sends a notification to phones (Web Push, RFC 8291 and 8292). Only the
// database calls it, app.tell() in 006_tell.sql, with a key that both know.
// Its secrets are kept on the server: TELL_KEY, VAPID_PUBLIC, VAPID_PRIVATE.
const text = new TextEncoder();
const un = (s: string) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
const b64 = (b: ArrayBuffer | Uint8Array) =>
  btoa(String.fromCharCode(...new Uint8Array(b as ArrayBuffer))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
function join(...parts: Uint8Array[]) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
}
const PUBLIC = Deno.env.get("VAPID_PUBLIC") || "", PRIVATE = Deno.env.get("VAPID_PRIVATE") || "", KEY = Deno.env.get("TELL_KEY") || "";

async function hkdf(secret: Uint8Array, salt: Uint8Array, info: Uint8Array, size: number) {
  const k = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, k, size * 8));
}
// Only that phone can read it
async function sealed(sub: any, message: string) {
  const his = un(sub.keys.p256dh), curve = { name: "ECDH", namedCurve: "P-256" };
  const mine: any = await crypto.subtle.generateKey(curve, true, ["deriveBits"]);
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", mine.publicKey));
  const shared = new Uint8Array(await crypto.subtle.deriveBits(
    { name: "ECDH", public: await crypto.subtle.importKey("raw", his, curve, false, []) }, mine.privateKey, 256));
  const secret = await hkdf(shared, un(sub.keys.auth), join(text.encode("WebPush: info\0"), his, pub), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const key = await crypto.subtle.importKey("raw", await hkdf(secret, salt, text.encode("Content-Encoding: aes128gcm\0"), 16), "AES-GCM", false, ["encrypt"]);
  const iv = await hkdf(secret, salt, text.encode("Content-Encoding: nonce\0"), 12);
  const body = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, join(text.encode(message), new Uint8Array([2]))));
  return join(salt, new Uint8Array([0, 0, 16, 0, pub.length]), pub, body);
}
async function signature(endpoint: string) {
  const p = un(PUBLIC);
  const key = await crypto.subtle.importKey("jwk", { kty: "EC", crv: "P-256", x: b64(p.slice(1, 33)), y: b64(p.slice(33, 65)), d: PRIVATE },
    { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const say = (o: unknown) => b64(text.encode(JSON.stringify(o)));
  const head = say({ typ: "JWT", alg: "ES256" }) + "." + say({
    aud: new URL(endpoint).origin, exp: Math.floor(Date.now() / 1000) + 43200, sub: "https://leibishg.github.io/responding/" });
  return head + "." + b64(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, text.encode(head)));
}
// A phone that was turned on this very second is not known everywhere yet (410): again a little later
async function send(sub: any, message: string) {
  let last = { status: 0, said: "", tries: 0 };
  for (const wait of [0, 2500, 6000]) {
    if (wait) await new Promise((done) => setTimeout(done, wait));
    last = { status: 0, said: "", tries: last.tries + 1 };
    try {
      const r = await fetch(sub.endpoint, { method: "POST", body: await sealed(sub, message), headers: {
        "Content-Type": "application/octet-stream", "Content-Encoding": "aes128gcm", "TTL": "259200", "Urgency": "high",
        "Authorization": `vapid t=${await signature(sub.endpoint)}, k=${PUBLIC}` } });
      last.status = r.status;
      if (r.ok) break;
      last.said = (await r.text()).slice(0, 200);
      if (r.status < 500 && ![404, 410, 429].includes(r.status)) break;
    } catch (e) {
      last.said = String(e).slice(0, 200);
    }
  }
  return last;
}
Deno.serve(async (req: Request) => {
  if (!KEY || req.headers.get("x-key") !== KEY) return new Response("no", { status: 403 });
  const m = await req.json(), message = JSON.stringify({ title: m.title, body: m.body, open: m.open, tag: m.tag });
  return Response.json(await Promise.all((m.subs || []).map((s: any) => send(s, message))));
});
