/* Finds the faces in a picture and describes each one, so that two pictures of
   the same man can be told. It runs on the phone, no picture leaves it.
   YuNet finds the faces, SFace describes them, ONNX Runtime runs both. These
   big files did not change since face/2 and are taken from there. */
importScripts("../2/ort.wasm.min.js");
ort.env.logLevel = "error";
ort.env.wasm.numThreads = 1;
var FROM = new URL("../2/", self.location.href).href;
ort.env.wasm.wasmPaths = FROM;
var OPTS = {executionProviders:["wasm"], graphOptimizationLevel:"all", logSeverityLevel:3, extra:{session:{disable_quant_qdq:"1"}}};
var ready = null;
function load(){
  if (!ready) ready = ort.InferenceSession.create(FROM + "find.onnx", OPTS).then(function(find){
    return ort.InferenceSession.create(FROM + "know.onnx", OPTS).then(function(know){ return {find:find, know:know}; });
  });
  return ready;
}
function sheet(w, h){
  var c = new OffscreenCanvas(w, h), x = c.getContext("2d", {willReadFrequently:true});
  x.imageSmoothingEnabled = true; x.imageSmoothingQuality = "high";
  return x;
}
/* The faces on a sheet W by H: [{x, y, w, h, s, dots}] in its pixels. s: how
   sure, 0 to 1. dots: right eye, left eye, nose, corners of the mouth. */
function scan(find, x, W, H, least){
  var px = x.getImageData(0, 0, W, H).data, n = W * H, inp = new Float32Array(n * 3), i, feeds = {};
  for (i = 0; i < n; i++){ inp[i] = px[i * 4 + 2]; inp[n + i] = px[i * 4 + 1]; inp[n * 2 + i] = px[i * 4]; }
  feeds[find.inputNames[0]] = new ort.Tensor("float32", inp, [1, 3, H, W]);
  return find.run(feeds).then(function(r){
    var out = [];
    [8, 16, 32].forEach(function(step){
      var cls = r["cls_" + step].data, obj = r["obj_" + step].data, box = r["bbox_" + step].data, kps = r["kps_" + step].data, cols = W / step;
      for (var k = 0; k < cls.length; k++){
        var s = Math.sqrt(Math.max(0, Math.min(1, cls[k])) * Math.max(0, Math.min(1, obj[k])));
        if (s < least) continue;
        var c = k % cols, row = (k - c) / cols, fw = Math.exp(box[k * 4 + 2]) * step, fh = Math.exp(box[k * 4 + 3]) * step, dots = [];
        for (var d = 0; d < 5; d++) dots.push([(kps[k * 10 + d * 2] + c) * step, (kps[k * 10 + d * 2 + 1] + row) * step]);
        out.push({x:(c + box[k * 4]) * step - fw / 2, y:(row + box[k * 4 + 1]) * step - fh / 2, w:fw, h:fh, s:s, dots:dots});
      }
    });
    return out;
  });
}
/* The faces in the picture, looked at no bigger than most, in pixels of the picture */
function look(find, pic, most){
  var sc = Math.min(1, most / Math.max(pic.width, pic.height)), w = Math.max(1, Math.round(pic.width * sc)), h = Math.max(1, Math.round(pic.height * sc));
  var W = Math.ceil(w / 32) * 32, H = Math.ceil(h / 32) * 32, x = sheet(W, H);
  x.fillStyle = "#000"; x.fillRect(0, 0, W, H); x.drawImage(pic, 0, 0, w, h);
  return scan(find, x, W, H, .6).then(function(list){
    return list.map(function(f){
      return {x:f.x / sc, y:f.y / sc, w:f.w / sc, h:f.h / sc, s:f.s, dots:f.dots.map(function(p){ return [p[0] / sc, p[1] / sc]; })};
    });
  });
}
/* How much one lies on the other, 1 is all of it */
function over(f, g){
  var w = Math.min(f.x + f.w, g.x + g.w) - Math.max(f.x, g.x), h = Math.min(f.y + f.h, g.y + g.h) - Math.max(f.y, g.y);
  return w > 0 && h > 0 ? w * h / (f.w * f.h + g.w * g.h - w * h) : 0;
}
/* A closer look at him: how sure it is a face then (a hand or a sign is none any
   more), and his eyes, nose and mouth halfway between both looks, which is steadier. */
function closer(find, pic, f){
  var side = Math.max(f.w, f.h) * 2.2, sc = 224 / side, x0 = f.x + f.w / 2 - side / 2, y0 = f.y + f.h / 2 - side / 2, x = sheet(224, 224);
  x.fillStyle = "#000"; x.fillRect(0, 0, 224, 224); x.drawImage(pic, x0, y0, side, side, 0, 0, 224, 224);
  return scan(find, x, 224, 224, .2).then(function(list){
    var him = list.filter(function(g){ return over(f, {x:g.x / sc + x0, y:g.y / sc + y0, w:g.w / sc, h:g.h / sc}) > .3; })
      .sort(function(a, b){ return b.s - a.s; })[0];
    return {near:f.s >= .9 ? f.s : him ? him.s : 0, dots:!him ? f.dots : f.dots.map(function(p, i){
      return [(p[0] + him.dots[i][0] / sc + x0) / 2, (p[1] + him.dots[i][1] / sc + y0) / 2];
    })};
  });
}
/* The same face found more than once is one face. */
function once(list){
  var out = [];
  list.sort(function(a, b){ return b.s - a.s; }).forEach(function(f){
    if (!out.some(function(g){ return over(f, g) > .3; })) out.push(f);
  });
  return out;
}
/* His face turned upright, eyes and mouth always in the same place. */
var PLACE = [[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366], [41.5493, 92.3655], [70.7299, 92.2041]];
function upright(pic, dots, size){
  var k = size / 112, mx = 0, my = 0, ux = 0, uy = 0, re = 0, im = 0, sum = 0;
  dots.forEach(function(p, i){ mx += p[0] / 5; my += p[1] / 5; ux += PLACE[i][0] * k / 5; uy += PLACE[i][1] * k / 5; });
  dots.forEach(function(p, i){
    var a = p[0] - mx, b = p[1] - my, c = PLACE[i][0] * k - ux, d = PLACE[i][1] * k - uy;
    re += a * c + b * d; im += a * d - b * c; sum += a * a + b * b;
  });
  re /= sum || 1; im /= sum || 1;
  var x = sheet(size, size);
  x.fillStyle = "#000"; x.fillRect(0, 0, size, size);
  x.setTransform(re, im, -im, re, ux - re * mx + im * my, uy - im * mx - re * my);
  x.drawImage(pic, 0, 0);
  return x.getImageData(0, 0, size, size).data;
}
/* How good a picture of him it is, 0 to 100: sharp and big, straight at the
   camera, in good light and all of the face in it. */
function good(pic, f){
  var N = 224, px = upright(pic, f.dots, N), g = new Float32Array(N * N), i, x, y, n = 0, sum = 0, sq = 0, edge = 0;
  for (i = 0; i < N * N; i++) g[i] = px[i * 4] * .299 + px[i * 4 + 1] * .587 + px[i * 4 + 2] * .114;
  for (y = 40; y < N - 16; y++) for (x = 36; x < N - 36; x++){
    i = y * N + x;
    var l = 4 * g[i] - g[i - 1] - g[i + 1] - g[i - N] - g[i + N];
    n++; sum += g[i]; sq += g[i] * g[i]; edge += l * l;
  }
  var mean = sum / n, dev = Math.sqrt(Math.max(1, sq / n - mean * mean)), sharp = Math.sqrt(edge / n) / dev;
  var e = f.dots, far = Math.hypot(e[1][0] - e[0][0], e[1][1] - e[0][1]) || 1, cx = (e[0][0] + e[1][0]) / 2, cy = (e[0][1] + e[1][1]) / 2;
  var side = Math.abs((e[2][0] - cx) * (e[1][0] - e[0][0]) + (e[2][1] - cy) * (e[1][1] - e[0][1])) / far / far;
  var cut = f.x < 0 || f.y < 0 || f.x + f.w > pic.width || f.y + f.h > pic.height;
  return Math.round(100 * Math.min(1, sharp / .3) * (1 - Math.min(.5, Math.max(0, side - .15))) * (mean > 70 && mean < 200 && dev > 22 ? 1 : .75) * (cut ? .6 : 1));
}
/* What he looks like, in 128 numbers, and len: how much of a face there was to go by.
   Looked at twice, the second time as in a mirror: both together know him better. */
function know(net, pic, dots){
  var px = upright(pic, dots, 112), n = 112 * 112;
  function side(mirror){
    var inp = new Float32Array(n * 3), i, j, feeds = {};
    for (i = 0; i < n; i++){ j = (mirror ? i - 2 * (i % 112) + 111 : i) * 4; inp[i] = px[j]; inp[n + i] = px[j + 1]; inp[n * 2 + i] = px[j + 2]; }
    feeds[net.inputNames[0]] = new ort.Tensor("float32", inp, [1, 3, 112, 112]);
    return net.run(feeds).then(function(r){ return Array.from(r[net.outputNames[0]].data); });
  }
  return side(false).then(function(a){
    return side(true).then(function(b){
      var v = a.map(function(x, i){ return (x + b[i]) / 2; }), len = Math.sqrt(v.reduce(function(s, x){ return s + x * x; }, 0)) || 1;
      return {v:Int8Array.from(v, function(x){ return Math.max(-127, Math.min(127, Math.round(x / len * 300))); }), len:len};
    });
  });
}
function faces(net, pic){
  return look(net.find, pic, 640).then(function(near){
    return Math.max(pic.width, pic.height) > 640 ? look(net.find, pic, 1600).then(function(more){ return near.concat(more); }) : near;
  }).then(function(list){
    list = once(list).sort(function(a, b){ return b.w * b.h - a.w * a.h; }).slice(0, 40);
    return list.reduce(function(chain, f){
      return chain.then(function(out){
        /* one after the other: two at once break the runtime */
        return closer(net.find, pic, f).then(function(near){
          return know(net.know, pic, near.dots).then(function(him){
            out.push({x:f.x / pic.width, y:f.y / pic.height, w:f.w / pic.width, h:f.h / pic.height, px:f.w, q:good(pic, f), v:him.v, len:him.len, s:f.s, near:near.near});
            return out;
          });
        });
      });
    }, Promise.resolve([]));
  });
}
/* One picture after the other: {id, blob} in, {id, w, h, faces} out, the
   biggest face first; no faces when it is not a picture. broken: this phone
   can't do it, or could not load what it needs. */
var line = Promise.resolve();
self.onmessage = function(ev){
  var id = ev.data.id;
  line = line.then(load).then(function(net){
    return createImageBitmap(ev.data.blob).then(function(pic){
      return faces(net, pic).then(function(list){
        self.postMessage({id:id, w:pic.width, h:pic.height, faces:list});
        pic.close();
      });
    }, function(){ self.postMessage({id:id, w:0, h:0, faces:[]}); });
  }).catch(function(e){ self.postMessage({id:id, broken:String(e && e.message || e)}); });
};
