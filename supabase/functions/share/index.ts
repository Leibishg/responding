// Pictures out of the Share list of an iPhone. The Shortcut there sends each one to the link of its owner,
// .../functions/v1/share/<his key>. It waits in the database till he opens the app (014_share.sql).
// What is answered here he reads on his phone. The Shortcut itself comes from here too: out of the pages of
// the app an iPhone would open it inside the app, with no way back.
const SERVER = Deno.env.get("SUPABASE_URL") || "", KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";
const MOST = 10_000_000, FILE = "Responding.shortcut";
const WHY: Record<string, string> = {
  link: "This link is not right. Copy it again in Responding: tap your name on top, then Share from WhatsApp.",
  type: "Only pictures and videos can go in.",
  big: "This one is too big. In Responding tap Pictures, then From gallery.",
  full: "A lot of pictures are waiting already. Open Responding first, then share this one again.",
};
const say = (text: string) => new Response(text, { headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" } });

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
async function shortcut() {
  const r = await fetch("https://leibishg.github.io/responding/" + FILE);
  return r.ok ? new Response(r.body, { headers: { "Content-Type": "application/octet-stream" } }) : say("It is not here yet. Try again later.");
}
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
  const last = new URL(req.url).pathname.split("/").pop() || "", key = last.replace(/[^0-9a-f]/g, "");
  if (req.method !== "POST") return last === FILE ? shortcut() : say("Paste this link in the Shortcut.");
  if (Number(req.headers.get("content-length")) > MOST * 4) return say(WHY.big);
  try {
    const all = (await sent(req)).filter((b) => b.byteLength);
    let n = 0, no = all.length ? "" : "type";
    for (const b of all) {
      const r = await keep(key, b);
      if (r.error) no = r.error; else n = r.n || 0;
      if (no === "link" || no === "full") break;
    }
    return say(no ? WHY[no] : (n === 1 ? "The picture is" : n + " pictures are") + " in Responding. Open the app.");
  } catch (e) {
    console.error(String(e).slice(0, 300));
    return say("Something went wrong. Share it once more.");
  }
});
