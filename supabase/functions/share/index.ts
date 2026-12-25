// Pictures out of the Share list of an iPhone. The Shortcut there sends each one to the link of its owner,
// .../functions/v1/share/<his key>. It waits in the database till he opens the app (014_share.sql).
// What is answered here he reads on his phone.
const SERVER = Deno.env.get("SUPABASE_URL") || "", KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";
const MOST = 10_000_000;
const WHY: Record<string, string> = {
  link: "This link is not right. Copy it again in Responding: tap your name on top, then Share from WhatsApp.",
  type: "Only pictures and videos can go in.",
  big: "This one is too big. In Responding tap Pictures, then From gallery.",
  full: "A lot of pictures are waiting already. Open Responding first, then share this one again.",
};
const say = (text: string, key = "") => new Response(text, { headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store",
  // his phone is known by it from then on
  ...(key && { "Set-Cookie": `share=${key}; Path=/functions/v1/share; Max-Age=34560000; Secure; HttpOnly; SameSite=Lax` }) } });

// What it is, by its first bytes: what a phone calls it is not always right
function kind(b: Uint8Array) {
  const is = (at: number, s: string) => b.length > at + s.length && [...s].every((c, i) => b[at + i] === c.charCodeAt(0));
  if (is(0, "\xff\xd8\xff")) return "image/jpeg";
  if (is(0, "\x89PNG")) return "image/png";
  if (is(0, "GIF8")) return "image/gif";
  if (is(0, "RIFF") && is(8, "WEBP")) return "image/webp";
  if (!is(4, "ftyp")) return "";
  const brand = String.fromCharCode(...b.subarray(8, 12));
  return /^(hei|hev|mif|msf)/.test(brand) ? "image/heic" : /^avi/.test(brand) ? "image/avif" : brand === "qt  " ? "video/quicktime" : "video/mp4";
}
// An iPhone sends its last answer along once more, as if it were a picture: it gets it back
function words(b: Uint8Array) {
  if (b.length > 500) return "";
  try { return new TextDecoder("utf-8", { fatal: true }).decode(b).trim(); } catch (_) { return ""; }
}
const OURS = /^(The picture is|\d+ pictures are) in Responding\. Open the app\.$/;
async function keep(key: string, body: ArrayBuffer): Promise<{ n?: number; error?: string }> {
  const type = kind(new Uint8Array(body));
  if (!type) return { error: "type" };
  if (body.byteLength > MOST) return { error: "big" };
  const r = await fetch(SERVER + "/rest/v1/rpc/r_share_put", {
    method: "POST", headers: { apikey: KEY, "Content-Type": "application/octet-stream", "x-share-key": key, "x-share-type": type }, body });
  if (!r.ok) throw new Error("rpc " + r.status + " " + (await r.text()).slice(0, 200));
  return await r.json();
}
// One picture as it is, or a form with some of them
async function sent(req: Request) {
  if (!/^multipart\/form-data/i.test(req.headers.get("content-type") || "")) return [await req.arrayBuffer()];
  const files = [...(await req.formData()).values()].filter((f): f is File => typeof f !== "string");
  return Promise.all(files.map((f) => f.arrayBuffer()));
}

Deno.serve(async (req: Request) => {
  const last = new URL(req.url).pathname.split("/").pop() || "", known = /(?:^|;\s*)share=([0-9a-f]{32})/.exec(req.headers.get("cookie") || "");
  const key = /^[0-9a-f]{32}$/.test(last) ? last : known ? known[1] : "";
  // The first version of the app asked here for the Shortcut itself.
  if (req.method !== "POST") return say(last.endsWith(".shortcut") ? "Close this page. In Responding tap the round arrow on top, then tap Set it up once more." : "Paste this link in the Shortcut.");
  if (Number(req.headers.get("content-length")) > MOST * 4) return say(WHY.big);
  try {
    const all = (await sent(req)).filter((b) => b.byteLength);
    let n = 0, no = all.length ? "" : "type";
    const text = all.length === 1 && !kind(new Uint8Array(all[0])) ? words(new Uint8Array(all[0])) : "";
    // what came, never what stands in it
    console.log(JSON.stringify({ cookie: !!known, link: key === last, sizes: all.map((b) => b.byteLength), kinds: all.map((b) => kind(new Uint8Array(b))), ours: OURS.test(text), text: text.length }));
    if (text) return say(OURS.test(text) ? text : "Open Responding to see what came in.", key);
    for (const b of all) {
      const r = await keep(key, b);
      if (r.error) no = r.error; else n = r.n || 0;
      if (no === "link" || no === "full") break;
    }
    return say(no ? WHY[no] : (n === 1 ? "The picture is" : n + " pictures are") + " in Responding. Open the app.", no === "link" ? "" : key);
  } catch (e) {
    console.error(String(e).slice(0, 300));
    return say("Something went wrong. Share it once more.");
  }
});
