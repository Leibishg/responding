// Pictures out of the Share list of an iPhone. Everybody has a Shortcut of his own there (scripts/make-shortcut.py),
// and it sends each one to an address of his own:
//   .../functions/v1/share/<his key>?q=unit <the number he typed>
// It waits in the database till he opens the app (014_share.sql to 016_share_box.sql). What is answered here he reads
// on his phone.
const SERVER = Deno.env.get("SUPABASE_URL") || "", KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";
const MOST = 10_000_000;
const WHY: Record<string, string> = {
  link: "This one is old. Set it up again in Responding: tap your name on top, then Share from WhatsApp.",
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
  if (is(4, "ftyp")) {
    const brand = String.fromCharCode(...b.subarray(8, 12));
    return /^(hei|hev|mif|msf)/.test(brand) ? "image/heic" : /^avi/.test(brand) ? "image/avif" : brand === "qt  " ? "video/quicktime" : "video/mp4";
  }
  // An iPhone sends some words along after the picture. They are not kept, but the last answer is the one he reads.
  if (b.length < 5000) try { if (!/[\0-\x08]/.test(new TextDecoder("utf-8", { fatal: true }).decode(b))) return "text/plain"; } catch (_) { /* no words */ }
  return "";
}
async function keep(key: string, body: ArrayBuffer, unit: string): Promise<{ n?: number; of?: number; error?: string }> {
  const type = kind(new Uint8Array(body));
  if (!type) return { error: "type" };
  if (body.byteLength > MOST) return { error: "big" };
  const r = await fetch(SERVER + "/rest/v1/rpc/r_share_put", {
    method: "POST", headers: { apikey: KEY, "Content-Type": "application/octet-stream", "x-share-key": key, "x-share-type": type,
      "x-share-unit": btoa(String.fromCharCode(...new TextEncoder().encode(unit))) }, body });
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
  const url = new URL(req.url), key = (/[0-9a-f]{32}/.exec(url.pathname) || [""])[0];
  let unit = url.searchParams.get("q") || "";
  if (/%[0-9a-f]{2}/i.test(unit)) try { unit = decodeURIComponent(unit); } catch (_) { /* as it is */ }
  unit = unit.replace(/^\s*unit\b/i, "").replace(/\s+/g, " ").trim().slice(0, 60);
  if (req.method !== "POST") return say("Close this page. In Responding tap your name on top, then Share from WhatsApp.");
  if (Number(req.headers.get("content-length")) > MOST * 4) return say(WHY.big);
  try {
    const all = (await sent(req)).filter((b) => b.byteLength);
    // what came, never what stands in it
    console.log(JSON.stringify({ key: !!key, unit: !!unit, sizes: all.map((b) => b.byteLength), kinds: all.map((b) => kind(new Uint8Array(b))) }));
    let no = !key ? "link" : all.length ? "" : "type", n = 0, of = 0;
    if (!no) for (const b of all) {
      const r = await keep(key, b, unit);
      no = r.error || no; n = r.n || n; of = r.of || of;
      if (no === "link" || no === "full") break;
    }
    if (!no && !n) no = "type";
    const many = of || n, his = of ? " for " + unit : "";
    return say(no ? WHY[no] : (many === 1 ? "The picture" + his + " is" : many + " pictures" + his + " are") + " in Responding. Open the app.");
  } catch (e) {
    console.error(String(e).slice(0, 300));
    return say("Something went wrong. Share it once more.");
  }
});
