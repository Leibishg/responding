// Build the published app: src/app.html -> docs/index.html with every
// code comment removed.
const fs = require("fs");
const path = require("path");
const { minify } = require("terser");
(async () => {
  const root = path.join(__dirname, "..");
  let html = fs.readFileSync(path.join(root, "src/app.html"), "utf8");
  // Everybody can read this repository, the comments too: no names in it, not even in an example.
  if (/[\u0590-\u05FF]{3,}/.test(html)) throw new Error("A name in the source, line " + html.slice(0, html.search(/[\u0590-\u05FF]{3,}/)).split("\n").length);
  // Two functions with one name: the second would quietly take the place of the first.
  const names = html.match(/^function [\w$]+/gm), twice = names.filter((n, i) => names.indexOf(n) !== i);
  if (twice.length) throw new Error("There twice: " + twice.join(", "));
  // And a var with the name of a function: the function is not there any more.
  const hidden = (html.match(/^var [^\n]*/gm) || []).join("\n").match(/(?:^var |, )[\w$]+ = /gm).map(v => "function " + v.replace(/^var |, | = $/g, ""))
    .filter(v => names.includes(v));
  if (hidden.length) throw new Error("A var is called the same: " + hidden.join(", "));
  const parts = html.split(/(<script>[\s\S]*?<\/script>)/);
  for (let i = 0; i < parts.length; i++) {
    const m = /^<script>([\s\S]*)<\/script>$/.exec(parts[i]);
    if (!m) continue;
    const r = await minify(m[1], { compress: false, mangle: false,
      format: { comments: false, beautify: false, ascii_only: false } });
    parts[i] = "<script>" + r.code + "</script>";
  }
  html = parts.join("")
    .replace(/<!--[\s\S]*?-->/g, "")
    .replace(/(<style>)([\s\S]*?)(<\/style>)/g, (a, o, css, c) =>
      o + css.replace(/\/\*[\s\S]*?\*\//g, "") + c);
  if (/[\u0590-\u05FF]{3,}/.test(html)) {
    const left = html.match(/[\u0590-\u05FF][\u0590-\u05FF ]{2,}/g);
    console.error("Names still in the build:", left.slice(0, 10));
    process.exit(1);
  }
  fs.mkdirSync(path.join(root, "docs"), { recursive: true });
  // Stamp this version, so the app can tell when a newer one is out.
  const build = require("crypto").createHash("sha256").update(html).digest("hex").slice(0, 12);
  if (html.split('var APP_BUILD="dev"').length !== 2) throw new Error("APP_BUILD not found once");
  // The service worker keeps a page only when this is on it: without it nobody gets the new version.
  if (html.split("window.__kjBooted=true").length !== 2) throw new Error("the end of the page not found once");
  html = html.replace('var APP_BUILD="dev"', 'var APP_BUILD="' + build + '"');
  fs.writeFileSync(path.join(root, "docs/version.json"), JSON.stringify({ build }) + "\n");
  fs.writeFileSync(path.join(root, "docs/index.html"), html);
  fs.writeFileSync(path.join(root, "docs/.nojekyll"), "");
  console.log("built docs/index.html", (html.length / 1024).toFixed(0) + " KB");
})();
