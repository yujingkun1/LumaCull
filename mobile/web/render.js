// Same numeric recipe model as the desktop editions. All rendering uses device-local canvas pixels.
(() => {
  "use strict";
  const M = window.LumaMedia;
  const controls = {
    ev: ["曝光", -2, 2, .05, "先看主体亮度，再检查天空和浅色衣物。"],
    contrast: ["对比度", -100, 100, 1, "拉开明暗差距能突出主体，留意黑发和衣褶。"],
    saturation: ["饱和度", -100, 100, 1, "降低饱和度可以突出轮廓，留意肤色是否自然。"],
    warmth: ["色温", -100, 100, 1, "向左偏冷，向右偏暖。可用白墙作参照。"],
    tint: ["色调", -100, 100, 1, "阴影发绿时，向右微调洋红。"],
    shadows: ["阴影", -100, 100, 1, "背光时尝试提亮暗部，注意噪点。"],
    highlights: ["高光", -100, 100, 1, "适当压低高光，比较云层和皮肤的亮部。"],
    fade: ["褪色", 0, 100, 1, "轻微抬高黑位，形成雾面质感。"],
    split: ["分离色调", -100, 100, 1, "正值使暗部偏冷、亮部偏暖，负值相反。"]
  };
  const frames = {
    none: ["无边框", 0, 0, 0, 0, "#fff"],
    signature: ["相机签名", 0, 0, 0, 110, "#fff"],
    paper: ["留白画廊", 63, 63, 63, 156, "#f7f4eb"],
    noir: ["黑金夜幕", 26, 26, 26, 126, "#161617"],
    film: ["胶片印样", 18, 39, 18, 128, "#181817"],
    split: ["分栏杂志", 0, 0, 316, 0, "#f1f0ea"],
    mist: ["雾面衬底", 65, 65, 65, 153, "#303336"],
    travel: ["旅行明信片", 43, 43, 43, 164, "#fbf8ed"],
    minimal: ["极简细线", 22, 22, 22, 82, "#ffffff"]
  };
  const switches = { brand: "相机品牌", camera: "机型", lens: "镜头", focal: "焦距", aperture: "光圈",
    shutter: "快门", iso: "感光度", date: "拍摄日期" };
  const custom = { location: ["地点", 60], author: ["摄影署名", 60], caption: ["短标题", 90] };
  const sizes = [0, 4096, 2560, 2048, 1080];
  const zero = () => Object.fromEntries(Object.keys(controls).map(k => [k, 0]));
  function defaults() {
    const fields = Object.fromEntries(Object.keys(switches).map(k => [k, true]));
    for (const k of Object.keys(custom)) fields[k] = "";
    return { grade: zero(), strength: 1, frame: "none", fields, longEdge: 2560, quality: 94 };
  }
  const uuid = () => {
    if (crypto.randomUUID) return crypto.randomUUID();
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    return [...bytes].map((v, i) => ([4, 6, 8, 10].includes(i) ? "-" : "") + v.toString(16).padStart(2, "0")).join("");
  };
  const textOK = (s, n) => typeof s === "string" && !/[\x00-\x1f\x7f-\x9f\u2028\u2029]/.test(s) && [...s].length <= n;
  const inRange = (v, lo, hi) => typeof v === "number" && Number.isFinite(v) && v >= lo && v <= hi;
  function validate(p) {
    if (typeof p?.id !== "string" || !/^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(p.id) ||
        !textOK(p.name, 48) || !p.name.trim() || typeof p.favorite !== "boolean" ||
        !inRange(p.strength, 0, 1) || !sizes.includes(p.longEdge) || !Number.isInteger(p.quality) ||
        !inRange(p.quality, 60, 100) || !Object.keys(frames).includes(p.frame) ||
        !Object.entries(controls).every(([k, [, lo, hi]]) => inRange(p.grade?.[k], lo, hi)) ||
        !Object.keys(switches).every(k => typeof p.fields?.[k] === "boolean") ||
        !Object.entries(custom).every(([k, [, n]]) => textOK(p.fields?.[k], n))) {
      throw new Error("预设参数不完整或超出范围，未保存任何更改");
    }
    const normalized = defaults();
    for (const k of Object.keys(normalized.grade)) normalized.grade[k] = p.grade[k];
    for (const k of Object.keys(normalized.fields)) normalized.fields[k] = p.fields[k];
    return { id: p.id, name: p.name.trim(), favorite: p.favorite, grade: normalized.grade,
      strength: p.strength, frame: p.frame, fields: normalized.fields, longEdge: p.longEdge, quality: p.quality };
  }
  function parse(json, current) {
    let data;
    try { data = JSON.parse(json); } catch { throw new Error("不是有效的 JSON 文件"); }
    if (data?.format !== "LumaCullPresets" || data.version !== 1 || !Array.isArray(data.presets) ||
        data.presets.length < 1 || data.presets.length > 500) throw new Error("请选择拾光 v1 格式的预设文件");
    if (current.length + data.presets.length > 500) throw new Error("导入后将超过 500 个预设，先整理一下");
    const used = new Set(current.map(p => p.name.toLocaleLowerCase()));
    return data.presets.map(validate).map(p => {
      let name = p.name, suffix = 2;
      while (used.has(name.toLocaleLowerCase())) {
        const tail = " (" + suffix++ + ")";
        name = [...p.name].slice(0, 48 - tail.length).join("") + tail;
      }
      used.add(name.toLocaleLowerCase());
      return { ...p, id: uuid(), name };
    });
  }
  function dump(list) {
    if (!list.length || list.length > 500) throw new Error("请选择 1 至 500 个预设");
    return new Blob([JSON.stringify({ format: "LumaCullPresets", version: 1, presets: list.map(validate) }, null, 2)],
      { type: "application/json" });
  }

  // Tiled pixel processing bounds the extra memory required even for large files.
  function process(canvas, g, strength) {
    if (strength <= 0 || !Object.values(g).some(Number)) return;
    const ctx = M.context(canvas);
    const gain = 2 ** (g.ev / 2.2), contrast = 1 + g.contrast / 100;
    const chroma = gain * contrast * (1 + g.saturation / 100);
    const warmth = g.warmth * .0016, tint = g.tint * .001;
    const fade = g.fade * .003, mask = new Float32Array(1024), split = new Float32Array(1024);
    for (let i = 0; i < 1024; i++) {
      const v = i / 1023 * gain, l = Math.min(1, v);
      mask[i] = ((v - .45) * contrast + .45 + g.shadows * .0035 * (1 - l) ** 3 + g.highlights * .0035 * l ** 3) * 255;
      split[i] = (l * 2 - 1) * g.split * .0018;
    }
    const red = warmth + tint * .55, green = warmth * .12 - tint, blue = -warmth + tint * .55;
    for (let start = 0; start < canvas.height; start += 160) {
      const image = ctx.getImageData(0, start, canvas.width, Math.min(160, canvas.height - start));
      const px = image.data;
      for (let i = 0; i < px.length; i += 4) {
        const r = px[i], g = px[i + 1], b = px[i + 2];
        const y = r * .2126 + g * .7152 + b * .0722;
        const lin = Math.round(y * (1023 / 255));
        const tone = mask[lin] - y * chroma;
        const delta = split[lin];
        let v = ((r * chroma + tone + (red + delta) * 255) * (1 - fade)) + fade * 255;
        px[i] = r + (Math.min(255, Math.max(0, v)) - r) * strength;
        v = ((g * chroma + tone + (green + delta * .15) * 255) * (1 - fade)) + fade * 255;
        px[i + 1] = g + (Math.min(255, Math.max(0, v)) - g) * strength;
        v = ((b * chroma + tone + (blue - delta) * 255) * (1 - fade)) + fade * 255;
        px[i + 2] = b + (Math.min(255, Math.max(0, v)) - b) * strength;
      }
      ctx.putImageData(image, 0, start);
    }
  }

  function reading(source) {
    const scale = Math.min(1, 220 / Math.max(source.width, source.height));
    const c = M.canvas(source.width * scale, source.height * scale);
    const ctx = M.context(c);
    ctx.drawImage(source, 0, 0, c.width, c.height);
    const data = ctx.getImageData(0, 0, c.width, c.height).data;
    const n = data.length / 4, values = new Float32Array(n), bins = Array(64).fill(0);
    let light = 0, dark = 0, mean = 0, color = 0, edges = 0, cast = 0;
    for (let i = 0; i < n; i++) {
      const r = data[i * 4], g = data[i * 4 + 1], b = data[i * 4 + 2];
      const v = (r * .2126 + g * .7152 + b * .0722) / 255;
      values[i] = v;
      bins[Math.min(63, Math.floor(v * 64))]++;
      if (v < .12) dark++;
      if (v > .9) light++;
      mean += v;
      cast += (r - b) / 255;
      color += (Math.max(r, g, b) - Math.min(r, g, b)) / 255;
      if (i > c.width && i % c.width) edges += Math.abs(v - values[i - 1]) + Math.abs(v - values[i - c.width]);
    }
    M.free(c);
    mean /= n; dark /= n; light /= n; color /= n; cast /= n;
    let sum = 0, low = -1, high = 63;
    for (let i = 0; i < 64; i++) {
      sum += bins[i] / n;
      if (low < 0 && sum >= .05) low = i;
      if (sum >= .95) { high = i; break; }
    }
    const range = (high - low) / 63;
    const grade = zero(), reasons = [];
    if (mean < .36 || dark > .30) {
      grade.shadows = Math.round(Math.min(28, 10 + dark * 25));
      grade.ev = Math.max(0, Math.min(.45, Math.round((.39 - mean) * 32) / 20));
      reasons.push("画面偏暗，试提亮阴影 +" + grade.shadows);
    }
    if (mean > .68 || light > .13) {
      grade.highlights = -Math.round(Math.min(35, 10 + light * 45));
      grade.ev = Math.min(0, Math.max(-.35, Math.round((.65 - mean) * 24) / 20));
      reasons.push("亮部偏多，试把高光调到 " + grade.highlights);
    }
    if (range < .55) { grade.contrast = 12; reasons.push("反差较小，可略加对比"); }
    else if (range > .85) { grade.contrast = -9; reasons.push("反差较强，可柔化明暗过渡"); }
    if (Math.abs(cast) > .075) grade.warmth = cast > 0 ? -5 : 5;
    grade.saturation = color > .31 ? -5 : color < .13 ? 6 : 0;
    const quality = Math.round(45 * Math.min(1, (edges / n) * 5) + 35 * (1 - dark - light) + 20 * range);
    const tags = [mean < .45 ? "dark" : "bright", range < .69 ? "flat" : "contrast"];
    if (Math.abs(cast) > .03) tags.push(cast > 0 ? "warm" : "cool");
    return { grade, reason: reasons.join("。") || "曝光较均衡，建议保持自然色彩。", quality, bins, tags };
  }

  // A compact, in-memory colour grid for finding candidates, never a deletion decision.
  // Adjacent shots are compared directly. A coarse luminance layout also catches copies
  // elsewhere in the roll. Every candidate must still pass a stricter comparison.
  function fingerprint(source) {
    const c = M.canvas(12, 12), ctx = M.context(c);
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(source, 0, 0, 12, 12);
    const grid = ctx.getImageData(0, 0, 12, 12).data;
    M.free(c);
    const blocks = new Float32Array(16);
    let mean = 0, spread = 0, key = 0;
    for (let p = 0; p < 144; p++) {
      const i = p * 4;
      grid[i + 3] = grid[i] * .2126 + grid[i + 1] * .7152 + grid[i + 2] * .0722;
      mean += grid[i + 3] / 144;
      blocks[Math.floor(p / 36) * 4 + Math.floor(p % 12 / 3)] += grid[i + 3] / 9;
    }
    for (let i = 3; i < grid.length; i += 4) spread += Math.abs(grid[i] - mean) / 144;
    for (const block of blocks) key = (key << 1) | +(block > mean);
    return { grid, key, mean, spread, ratio: source.width / source.height };
  }
  function near(a, b) {
    if (Math.abs(a.ratio / b.ratio - 1) > .055 || Math.abs(a.mean - b.mean) > 32) return false;
    const shift = a.mean - b.mean, limit = Math.min(14, 2 + Math.min(a.spread, b.spread) * .31) * 144;
    let rgb = 0, detail = 0, outliers = 0;
    for (let i = 0; i < a.grid.length; i += 4) {
      const delta = Math.abs(a.grid[i + 3] - b.grid[i + 3] - shift);
      detail += delta;
      if (detail > limit || (delta > 42 && ++outliers > 9)) return false;
      for (let j = 0; j < 3; j++) rgb += Math.abs(a.grid[i + j] - b.grid[i + j] - shift);
    }
    return rgb < Math.min(18 * 432, limit * 4 + 864);
  }
  function similarGroups(items) {
    const groups = [], index = new Map(), recent = [];
    for (const item of items) {
      const sig = item.fingerprint;
      const candidates = index.get(sig.key) || [];
      let group = candidates.find(g => near(sig, g[0].fingerprint)) ||
        recent.find(g => near(sig, g[0].fingerprint));
      if (!group) {
        group = [];
        groups.push(group);
        candidates.unshift(group);
        if (candidates.length > 12) candidates.pop();
        index.set(sig.key, candidates);
      }
      group.push(item);
      if (recent[0] !== group) recent.unshift(group);
      if (recent.length > 14) recent.pop();
    }
    return groups.filter(g => g.length > 1).map(g => g.sort((a, b) =>
      +(b.flag === "pick") - +(a.flag === "pick") || b.stars - a.stars || b.score - a.score || M.compare(a, b)));
  }

  function labels(item, meta, f) {
    const known = (meta.make + " " + meta.camera).toUpperCase();
    const extension = item.raw ? M.ext(item.raw) : "";
    const entries = [
      ["Nikon", "nef nrw", "#f6c527"], ["Canon", "cr2 cr3 crw", "#ce172b"],
      ["SONY", "arw sr2", "#ed5f21"], ["FUJIFILM", "raf", "#008555"],
      ["Leica", "", "#b71d2b"], ["LUMIX", "rw2", "#2762a0"], ["OLYMPUS", "orf", "#214886"],
      ["RICOH", "", "#bf243c"], ["Apple", "", "#83888d"]
    ];
    const brand = entries.find(([name, extensions]) => known.includes(name.toUpperCase()) ||
      (extension && extensions.split(" ").includes(extension)) || (name === "LUMIX" && known.includes("PANASONIC")));
    const mark = brand?.[0] || meta.make || "";
    let camera = f.camera ? meta.camera || "" : "";
    if (mark && camera.toLowerCase().startsWith(mark.toLowerCase())) camera = camera.slice(mark.length).trim();
    const lens = f.lens ? meta.lens || "" : "", word = f.brand ? mark : "";
    const date = f.date ? (meta.date || "").replace(/-/g, ".") : "";
    const values = Object.entries({ focal: "FOCAL", aperture: "APERTURE", shutter: "SHUTTER", iso: "ISO" })
      .filter(([k]) => f[k] && meta[k]).map(([k, label]) => [label, meta[k]]);
    return { word, camera, lens, date, values, title: [word, camera].filter(Boolean).join("  "),
      settings: values.map(v => v[1]).join("   ·   "), detail: [lens, date].filter(Boolean).join("   /   "),
      accent: f.brand && brand ? brand[2] : "#b78a5e" };
  }
  function frame(source, style, fields, item, meta) {
    if (style === "none") return source;
    const [, left, top, right, bottom, bg] = frames[style];
    const extras = ["location", "caption", "author"].filter(k => fields[k].trim());
    const u = source.width / 1000;
    const size = v => Math.round(v * u);
    const x = size(left), y = size(top);
    const w = source.width + x + size(right);
    const h = source.height + y + size(bottom) + (extras.length ? size(58) : 0);
    if (w * h > 65e6) throw new Error("添加相框后图片过大，请减小导出尺寸");
    const out = M.canvas(w, h), c = M.context(out), wide = w / u;
    c.fillStyle = bg; c.fillRect(0, 0, w, h);
    if (style === "mist") {
      // A small, upscaled colour wash is also usable on WebKit without canvas filters.
      const small = M.canvas(14, Math.max(2, Math.round(14 * source.height / source.width)));
      M.context(small).drawImage(source, 0, 0, small.width, small.height);
      c.imageSmoothingEnabled = true; c.imageSmoothingQuality = "high";
      c.drawImage(small, 0, 0, w, h); M.free(small);
      c.fillStyle = "#05060780"; c.fillRect(0, 0, w, h);
      c.shadowBlur = u * 20; c.shadowOffsetY = 6 * u; c.shadowColor = "#0007";
    }
    c.drawImage(source, x, y);
    c.shadowColor = "transparent";
    c.scale(u, u);
    const origin = (y + source.height) / u, H = source.height / u;
    const t = labels(item, meta, fields), dark = ["noir", "film", "mist"].includes(style);
    const ink = dark ? "#f8f7f0" : "#202223", muted = dark ? "#d4d0ca" : "#636361";
    const sans = "-apple-system, BlinkMacSystemFont, 'PingFang SC', Arial, sans-serif";
    const serif = "Georgia, 'Times New Roman', serif", mono = "Menlo, Consolas, monospace";
    function bar(x, y, w, h, color) {
      c.fillStyle = color; c.fillRect(x, origin + y, w, h);
    }
    function text(label, x, y, w, px, align = "left", color = ink, font = sans, weight = "500") {
      if (!label || !w) return;
      label = String(label);
      c.textAlign = align; c.textBaseline = "middle"; c.fillStyle = color;
      c.font = weight + " " + px + "px " + font;
      let length = c.measureText(label).width;
      if (length > w) {
        c.font = weight + " " + Math.max(.73 * px, px * w / length) + "px " + font;
        if (c.measureText(label).width > w) {
          const chars = [...label];
          while (chars.length && c.measureText(chars.join("") + "…").width > w) chars.pop();
          label = chars.join("") + "…";
        }
      }
      c.fillText(label, x + (align === "right" ? w : align === "center" ? w / 2 : 0), origin + y, w);
    }
    function logo(x, y, w, size, color = ink, align = "left") {
      text(t.word, x, y, w, size, align, color, ["Canon", "SONY", "Leica"].includes(t.word) ? serif : sans,
        t.word === "Nikon" ? "italic 900" : "800");
    }
    if (style === "signature") {
      text(t.camera, 35, t.lens ? 40 : 55, 380, 26, "left", ink, sans, "700");
      text(t.lens, 35, t.camera ? 74 : 55, 380, 16, "left", muted);
      logo(429, 54, 142, 34, ink, "center");
      if (t.word) bar(484, 81, 32, 3, t.accent);
      if (t.settings || t.date) bar(597, 32, 1, 46, "#cbcaca");
      text(t.settings, 624, t.date ? 41 : 55, 341, 18, "right", ink, sans, "600");
      text(t.date, 624, t.settings ? 74 : 55, 341, 14, "right", muted, mono);
    } else if (style === "paper") {
      text(t.title, 70, 46, wide - 140, 35, "center", ink, serif);
      text(t.detail, 70, 85, wide - 140, 16, "center", muted);
      bar(wide / 2 - 16, 104, 32, 1.6, "#af9c7b");
      text(t.settings, 70, 128, wide - 140, 16, "center", muted, mono);
    } else if (style === "noir" || style === "mist") {
      const gold = style === "noir", pad = gold ? 34 : 65;
      const shade = gold ? "#dbbd87" : ink, center = gold ? 70 : 77;
      if (gold) bar(26, 20, wide - 52, 1, "#806748");
      logo(pad, t.camera ? center - 14 : center, 240, gold ? 34 : 40, shade);
      text(t.camera, pad, t.word ? center + 24 : center, 240, 20);
      text(gold ? t.detail : t.settings, 320, center - 16, wide - 320 - pad, 21, "right",
        ink, gold ? serif : sans, gold ? "italic 500" : "600");
      text(gold ? t.settings : t.detail, 320, center + 22, wide - 320 - pad, 17, "right", shade, gold ? mono : sans);
    } else if (style === "film") {
      for (let i = 0; i < 28; i++) {
        bar(i * 36 + 23, -H - 28, 18, 17, "#ece9dd");
        bar(i * 36 + 23, 100, 18, 17, "#ece9dd");
      }
      text("▶  " + t.title.toUpperCase(), 32, 35, 440, 20, "left", "#f7ad57", mono, "700");
      text(t.lens, 32, 68, 440, 15, "left", muted, mono);
      text(t.settings, 499, 35, wide - 531, 17, "right", ink, mono);
      text(t.date, 499, 67, wide - 531, 15, "right", "#f7ad57", mono);
    } else if (style === "split") {
      const v = Math.min(1.25, H / 578), X = 1030;
      bar(X, -H + 29 * v, 51, 7 * v, t.accent);
      logo(X, -H + 84 * v, 256, 42 * v);
      text(t.camera, X, -H + 131 * v, 256, 25 * v, "left", ink, sans, "700");
      text(t.lens, X, -H + 169 * v, 256, 16 * v, "left", muted);
      t.values.slice().reverse().forEach(([k, val], i) => {
        const pos = -(168 + i * 48) * v;
        bar(X, pos - 24 * v, 256, v, "#bbbfba");
        text(k, X, pos, 110, 12 * v, "left", muted, sans, "600");
        text(val.replace(/^ISO /, ""), X + 110, pos, 146, 18 * v, "right", ink, mono);
      });
      text(t.date, X, -96 * v, 256, 17 * v, "left", muted, mono);
      const strip = M.canvas(5, 1), s = M.context(strip);
      s.drawImage(source, 0, 0, 5, 1);
      const colors = s.getImageData(0, 0, 5, 1).data;
      for (let i = 0; i < 5; i++) bar(X + i * 52, -56 * v, 48, 25 * v,
        "rgb(" + colors.slice(i * 4, i * 4 + 3).join(",") + ")");
      M.free(strip);
    } else if (style === "travel") {
      text(t.title, 45, 46, 727, 34, "left", "#335069", serif, "italic 600");
      text(t.lens, 45, 81, 727, 16, "left", muted);
      text(t.settings, 45, 111, 727, 16, "left", ink, mono);
      const rust = "#ac4537";
      c.strokeStyle = rust;
      for (const r of [55, 50]) {
        c.lineWidth = r === 55 ? 2 : 1;
        c.beginPath(); c.arc(wide - 135, origin + 72, r, 0, 2 * Math.PI); c.stroke();
      }
      bar(wide - 220, 59, 170, 27, bg);
      bar(wide - 220, 58, 170, 1, rust); bar(wide - 220, 86, 170, 1, rust);
      text(t.date || "· · ·", wide - 215, 72, 160, 19, "center", rust, mono, "700");
      for (let i = 0; i < 32; i++) bar(43 + i * 31.5, 140, 17, 5, i % 2 ? rust : "#335069");
    } else if (style === "minimal") {
      bar(22, 17, wide - 44, 1, "#cbcccb");
      text(t.title, 23, 40, 443, 17, "left", ink, sans, "700");
      text(t.lens, 23, 63, 443, 13, "left", muted);
      text(t.settings, 482, 40, wide - 505, 15, "right", ink, mono);
      text(t.date, 482, 63, wide - 505, 12, "right", muted);
    }
    if (extras.length) {
      let x = 36;
      const available = wide - 72 - (extras.length - 1) * 20;
      bar(36, bottom, wide - 72, 1, dark ? "#91918e" : "#d4d2ce");
      extras.forEach((k, i) => {
        const caption = k === "caption", main = extras.length === 3 ? .44 : .6;
        const fraction = extras.length === 1 ? 1 : !extras.includes("caption") ? .5
          : caption ? main : (1 - main) / (extras.length - 1);
        const span = available * fraction;
        const align = extras.length === 1 || (i === 1 && extras.length === 3) ? "center" : i === 0 ? "left" : "right";
        text(fields[k].trim(), x, bottom + 29, span, caption ? 21 : 16, align, ink,
          caption ? serif : sans, caption ? "italic 500" : "600");
        x += span + 20;
      });
    }
    return out;
  }

  function render(source, settings, item, meta, inPlace = false) {
    const image = inPlace ? source : M.canvas(source.width, source.height);
    if (!inPlace) M.context(image).drawImage(source, 0, 0);
    process(image, settings.grade, settings.strength);
    const output = frame(image, settings.frame, settings.fields, item, meta);
    if (image !== output) M.free(image);
    return output;
  }
  window.LumaRender = { controls, switches, custom, frames, sizes, defaults, uuid, validate, parse, dump,
    reading, render, fingerprint, similarGroups };
})();
