// The files of the app itself, once more. They are on GitHub, and some wifis block it, or cut a big file off: there
// the app gets them from here, where its lists come from too. Only what everybody can open there anyway, and nothing
// of a member: this never looks into the database.
//   ?f=logos/x.webp              a file as it is
//   ?at=0&n=48000&v=<version>    a piece of the page: {h: its version, n: how long all of it is, t: the piece}
const APP = "https://leibishg.github.io/responding/";
const OPEN = { "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store" };
let page = { h: "", t: "" };

// The one that is kept here is used as long as that version is asked for; a phone that starts gets the newest.
async function newest(v: string | null) {
  if (page.h && page.h === v) return page;
  const { build } = await (await fetch(APP + "version.json?t=" + Date.now())).json();
  if (build !== page.h) {
    const t = await (await fetch(APP + "?v=" + build)).text();
    if (!t.includes(`APP_BUILD="${build}"`)) throw new Error("it is not there yet");
    page = { h: build, t };
  }
  return page;
}

Deno.serve(async (req: Request) => {
  const q = new URL(req.url).searchParams, file = q.get("f"), at = Number(q.get("at")) || 0;
  try {
    if (file === null) {
      const p = await newest(q.get("v")), n = Math.min(Math.max(Number(q.get("n")) || 48000, 1000), 200000);
      return Response.json({ h: p.h, n: p.t.length, t: p.t.slice(at, at + n) }, { headers: OPEN });
    }
    if (!/^[\w-]+(\/[\w-]+)*(\.[\w-]+)+$/.test(file)) return new Response("no such file", { status: 404, headers: OPEN });
    const r = await fetch(APP + file + "?t=" + Date.now());
    return new Response(r.body, { status: r.status, headers: { ...OPEN, "Content-Type": r.headers.get("content-type") || "application/octet-stream" } });
  } catch (e) {
    console.error(String(e).slice(0, 200));
    return new Response("later", { status: 502, headers: OPEN });
  }
});
