// Local-only media indexing and decoding. Keep heavy image data out of application state.
(() => {
  "use strict";
  const formats = words => new Set(words.split(" "));
  const raw = formats("nef nrw nefx cr2 cr3 crw raf arw dng sr2 srf orf raw rw2 rwl pef iiq srw x3f 3fr fff");
  const companions = formats("jpg jpeg jpe heic heif hif");
  const videos = formats("mp4 mov m4v webm mkv avi mts m2ts mpg mpeg 3gp 3g2 wmv mxf nev");
  const other = formats("png gif webp avif bmp tif tiff jxl");
  const sorter = new Intl.Collator("zh-Hans", { numeric: true, sensitivity: "base" });
  const ext = file => file.name.slice(file.name.lastIndexOf(".") + 1).toLowerCase();
  const key = file => JSON.stringify([file.webkitRelativePath || file.name, file.size, file.lastModified]);
  const compare = (a, b) => sorter.compare(a.file.name, b.file.name) || sorter.compare(a.key, b.key);
  const stamp = text => {
    let a = 2166136261, b = 15342667;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i);
      a = Math.imul(a ^ c, 16777619);
      b = Math.imul(b ^ c, 33163439);
    }
    return (a >>> 0).toString(36) + "." + (b >>> 0).toString(36);
  };
  function index(files) {
    const groups = new Map(), items = [], seen = new Set();
    function add(file, companion) {
      const pair = companion ? [file, companion] : [file];
      const id = pair.map(key).join("|");
      items.push({
        id: stamp(id), key: id, file, files: pair, raw: companion || (raw.has(ext(file)) ? file : null),
        name: file.name.replace(/\.[^.]*$/, ""), type: videos.has(ext(file)) ? "video" : "photo",
        size: pair.reduce((sum, f) => sum + f.size, 0), flag: "", stars: 0
      });
    }
    for (const f of files) {
      const x = ext(f);
      const path = f.webkitRelativePath || f.name;
      if (path.split("/").some(p => p.startsWith(".")) || !f.size || seen.has(key(f))) continue;
      seen.add(key(f));
      if (raw.has(x) || companions.has(x)) {
        const root = path.slice(0, path.length - f.name.length);
        const name = root + f.name.slice(0, -(x.length + 1)).normalize("NFC").toLowerCase();
        if (!groups.has(name)) groups.set(name, []);
        groups.get(name).push(f);
      } else if (other.has(x) || videos.has(x)) add(f);
    }
    for (const files of groups.values()) {
      const r = files.find(f => raw.has(ext(f)));
      const jpeg = files.find(f => companions.has(ext(f)));
      if (files.length === 2 && r && jpeg) add(jpeg, r);
      else files.forEach(f => add(f));
    }
    return items.sort(compare);
  }

  const exifCache = new WeakMap();
  const fields = ["Make", "Model", "LensModel", "FocalLength", "FNumber", "ExposureTime", "ISO",
    "DateTimeOriginal", "CreateDate", "Orientation", "ExifImageWidth", "ExifImageHeight", "ImageWidth", "ImageHeight"];
  function tags(file) {
    if (!exifCache.has(file)) {
      const task = exifr.parse(file, { pick: fields, gps: false, translateValues: false, reviveValues: false,
        xmp: false, iptc: false, makerNote: false, userComment: false }).catch(() => null);
      exifCache.set(file, task);
    }
    return exifCache.get(file);
  }
  const clean = s => typeof s === "string" ? s.replace(/[\0-\x1f]/g, "").trim().replace(/^[-_]+$/, "").slice(0, 160) : "";
  const number = x => Number.isFinite(+x) && x > 0 ? +Number(x).toFixed(2) : "";
  function day(value) {
    const parts = String(value || "").match(/^(\d{4})[:/-](\d\d)[:/-](\d\d)/);
    return parts ? parts.slice(1).join("-") : "";
  }
  const localDay = ms => {
    const d = new Date(ms);
    return Number.isFinite(+d) && ms > 0 ? [d.getFullYear(), String(d.getMonth() + 1).padStart(2, "0"),
      String(d.getDate()).padStart(2, "0")].join("-") : "";
  };
  async function metadata(file) {
    if (ext(file) === "cr3") return (await canon(file)).meta;
    const data = await tags(file);
    if (ext(file) === "raf" && !data?.Model) {
      const jpeg = await embedded(file).catch(() => null);
      if (jpeg) return { ...data, ...await tags(jpeg.blob) };
    }
    return data;
  }
  async function info(item) {
    if (item.info) return item.info;
    const a = item.type === "photo" ? (await metadata(item.file) || {}) : {};
    let m = a;
    if (item.files.length === 2 && (!a.Model || !a.DateTimeOriginal || !a.FNumber)) {
      const b = await metadata(item.raw);
      if (b) m = { ...b, ...Object.fromEntries(Object.entries(a).filter(([, v]) => v != null && v !== "")) };
    }
    const t = Number(m.ExposureTime), iso = number(m.ISO), f = number(m.FNumber), mm = number(m.FocalLength);
    item.info = {
      make: clean(m.Make), camera: clean(m.Model), lens: clean(m.LensModel),
      iso: iso ? "ISO " + iso : "", aperture: f ? "ƒ/" + f : "", focal: mm ? mm + " mm" : "",
      shutter: t > 0 && isFinite(t) ? (t < .5 ? "1/" + Math.round(1 / t) : number(t)) + " s" : "",
      date: day(m.DateTimeOriginal || m.CreateDate), orientation: +m.Orientation || 1,
      width: number(m.ExifImageWidth || m.ImageWidth), height: number(m.ExifImageHeight || m.ImageHeight)
    };
    return item.info;
  }

  // Inspect bounded header ranges, never read a complete multi-gigabyte card into memory.
  // Nikon/ARW/CR2 TIFF previews are frequently much larger than the EXIF thumbnail.
  const rawCache = new WeakMap();
  // CR3 stores two separate TIFFs in CMT1/CMT2 and a JPEG preview in PRVW or mdat.
  const canonCache = new WeakMap();
  function canon(file) {
    if (!canonCache.has(file)) canonCache.set(file, canonData(file).catch(() => ({ meta: {} })));
    return canonCache.get(file);
  }
  async function canonData(file) {
    const data = new Uint8Array(await file.slice(0, 2097152).arrayBuffer());
    const v = new DataView(data.buffer);
    const meta = {};
    let first = 0, fallback;
    for (let i = 4; i + 24 <= data.length; i++) {
      if (data[i] !== 67 && data[i] !== 80 && data[i] !== 109) continue;
      const tag = v.getUint32(i);
      if (tag === 0x434d5431 || tag === 0x434d5432) {
        const length = v.getUint32(i - 4) - 8;
        if (length < 12 || length > 262144 || i + length + 4 > data.length) continue;
        const bytes = new Uint8Array(length + 18);
        bytes.set(data.subarray(i + 4, i + 4 + length));
        if (tag === 0x434d5432) {
          // The second TIFF starts at the EXIF IFD. Append a pointer from an IFD0
          // in this isolated copy, without changing offsets of out-of-line values.
          const view = new DataView(bytes.buffer), le = bytes[0] === 73;
          view.setUint32(length + 10, view.getUint32(4, le), le);
          view.setUint32(4, length, le);
          view.setUint16(length, 1, le);
          view.setUint16(length + 2, 34665, le);
          view.setUint16(length + 4, 4, le);
          view.setUint32(length + 6, 1, le);
        }
        Object.assign(meta, await tags(new Blob([bytes], { type: "image/tiff" })));
        i += length + 3;
      } else if (tag === 0x50525657 && v.getUint16(i + 20) === 0xffd8) {
        const size = v.getUint32(i + 16);
        if (size > 100 && size < 33554432 && size + i + 20 <= file.size)
          fallback = file.slice(i + 20, i + 20 + size, "image/jpeg");
      } else if (tag === 0x6d646174) {
        const start = i + (v.getUint32(i - 4) === 1 ? 12 : 4);
        if (v.getUint16(start) === 0xffd8) { first = start; break; }
      }
    }
    if (first) {
      const limit = Math.min(file.size, first + 33554432);
      for (let p = first; p < limit - 1; p += 1048575) {
        const part = new Uint8Array(await file.slice(p, Math.min(p + 1048576, limit)).arrayBuffer());
        for (let n = part.indexOf(255); n >= 0; n = part.indexOf(255, n + 1)) {
          if (part[n + 1] === 217) return { meta, blob: file.slice(first, p + n + 2, "image/jpeg") };
        }
      }
    }
    return { meta, blob: fallback };
  }
  async function embedded(file) {
    if (!rawCache.has(file)) rawCache.set(file, findPreview(file));
    return rawCache.get(file);
  }
  async function findPreview(file) {
    if (ext(file) === "cr3") {
      const { meta, blob } = await canon(file);
      if (blob) return { blob, orientation: +meta.Orientation || 1 };
    }
    const view = new DataView(await file.slice(0, 1024 * 1024).arrayBuffer());
    const choices = [];
    const collect = (offset, length, orientation) => {
      if (offset > 0 && length >= 128 && length <= 48 * 1048576 && length + offset <= file.size) {
        choices.push({ offset, length, orientation });
      }
    };
    if (view.byteLength > 100) {
      const magic = view.getUint16(0);
      if (magic === 0x4949 || magic === 0x4d4d) {
        const little = magic === 0x4949;
        const u16 = n => view.getUint16(n, little), u32 = n => view.getUint32(n, little);
        const pending = [u32(4)], visited = new Set();
        let orientation = 1;
        while (pending.length && visited.size < 20) {
          const at = pending.pop();
          if (!at || visited.has(at) || at + 2 > view.byteLength) continue;
          visited.add(at);
          const count = u16(at), end = at + 2 + count * 12;
          if (count > 1500 || end + 4 > view.byteLength) continue;
          pending.push(u32(end));
          const v = {};
          for (let p = at + 2; p < end; p += 12) {
            const tag = u16(p), type = u16(p + 2), n = u32(p + 4), val = u32(p + 8);
            if (n === 1) v[tag] = type === 3 ? u16(p + 8) : val;
            if (tag === 330 && (type === 4 || type === 13) && n <= 20) {
              if (n === 1) pending.push(val);
              else for (let j = 0; j < n && val + j * 4 + 4 <= view.byteLength; j++) pending.push(u32(val + j * 4));
            }
          }
          if (v[274] > 1) orientation = v[274];
          collect(v[513], v[514], orientation);
          collect(v[273], v[279], orientation);
        }
      } else if (magic === 0x4655) {
        collect(view.getUint32(84), view.getUint32(88), 1);
      }
    }
    for (const pick of choices.sort((a, b) => b.length - a.length)) {
      const blob = file.slice(pick.offset, pick.offset + pick.length, "image/jpeg");
      const b = new Uint8Array(await blob.slice(0, 3).arrayBuffer());
      if (b[0] === 255 && b[1] === 216 && b[2] === 255) return { blob, orientation: pick.orientation };
    }
    const thumb = await exifr.thumbnail(file).catch(() => null);
    if (thumb) return { blob: new Blob([thumb], { type: "image/jpeg" }), orientation: 1 };
    throw new Error("此 RAW 没有可用的内嵌预览，请同时导入同名 JPG");
  }

  function canvas(w, h) {
    const out = document.createElement("canvas");
    out.width = Math.max(1, Math.round(w));
    out.height = Math.max(1, Math.round(h));
    return out;
  }
  function context(c) {
    const ctx = c.getContext("2d", { alpha: false, willReadFrequently: true });
    if (!ctx) throw new Error("图片太大，请尝试 2048 像素");
    return ctx;
  }
  function free(c) { if (c) { c.width = 1; c.height = 1; } }
  async function bitmap(blob) {
    if (typeof createImageBitmap === "function") {
      try { return await createImageBitmap(blob); } catch (_) { /* use image decoder below */ }
    }
    const src = URL.createObjectURL(blob);
    try {
      const im = new Image();
      await new Promise((resolve, reject) => {
        im.onload = resolve;
        im.onerror = () => reject(new Error("设备无法解码这种格式"));
        im.src = src;
      });
      return im;
    } finally { URL.revokeObjectURL(src); }
  }
  function draw(im, w, h, side, orientation) {
    const scale = side ? Math.min(1, side / Math.max(w, h)) : 1;
    const width = Math.max(1, Math.round(w * scale)), height = Math.max(1, Math.round(h * scale));
    if (width * height > 60e6) throw new Error("原片分辨率过高，请选择较小尺寸");
    const swap = orientation >= 5 && orientation <= 8;
    const out = canvas(swap ? height : width, swap ? width : height);
    const ctx = context(out);
    const transforms = [null, null, [-1, 0, 0, 1, width, 0], [-1, 0, 0, -1, width, height],
      [1, 0, 0, -1, 0, height], [0, 1, 1, 0, 0, 0], [0, 1, -1, 0, height, 0],
      [0, -1, -1, 0, height, width], [0, -1, 1, 0, 0, width]];
    if (transforms[orientation]) ctx.setTransform(...transforms[orientation]);
    ctx.imageSmoothingQuality = side <= 360 ? "medium" : "high";
    ctx.drawImage(im, 0, 0, width, height);
    ctx.resetTransform();
    return out;
  }
  async function poster(item, side) {
    const video = document.createElement("video");
    const src = URL.createObjectURL(item.file);
    video.muted = true;
    video.playsInline = true;
    video.preload = "auto";
    let timer;
    try {
      await new Promise((resolve, reject) => {
        const fail = () => reject(new Error("无法读取视频帧"));
        timer = setTimeout(fail, 7000);
        video.onloadeddata = resolve;
        video.onerror = fail;
        video.src = src;
      });
      item.duration = video.duration;
      item.dimensions = [video.videoWidth, video.videoHeight];
      return draw(video, video.videoWidth, video.videoHeight, side, 1);
    } finally {
      clearTimeout(timer);
      video.onerror = video.onloadeddata = null;
      video.removeAttribute("src");
      video.load();
      URL.revokeObjectURL(src);
    }
  }
  async function photo(item, side, useRaw = false) {
    if (item.type === "video") return poster(item, side);
    const primary = useRaw && item.raw ? item.raw : item.file;
    let im, orientation = 1;
    try {
      if (primary !== item.raw) {
        try { im = await bitmap(primary); }
        catch (error) { if (!item.raw) throw error; }
      }
      if (!im && item.raw) {
        const data = await embedded(item.raw);
        im = await bitmap(data.blob);
        if (data.orientation !== 1) {
          const inner = await tags(data.blob);
          if (!inner || !inner.Orientation || +inner.Orientation === 1) orientation = data.orientation;
        }
      }
      if (!im) throw new Error("无法加载照片");
      const w = im.naturalWidth || im.width, h = im.naturalHeight || im.height;
      if (!w || !h) throw new Error("无法读取图片尺寸");
      if (!useRaw) item.dimensions = orientation >= 5 ? [h, w] : [w, h];
      return draw(im, w, h, side, orientation);
    } finally { im?.close?.(); }
  }
  function jpg(canvas, quality) {
    return new Promise((resolve, reject) => {
      canvas.toBlob(blob => blob && blob.size ? resolve(blob) : reject(new Error("编码失败，请减小导出尺寸")),
        "image/jpeg", quality / 100);
    });
  }
  function archive() {
    // Store already-compressed JPEGs as-is, a file at a time.
    const pieces = [];
    let error = null, done = false;
    const zip = new fflate.Zip((err, data, final) => {
      if (err) error = err;
      else if (data?.length) pieces.push(new Blob([data]));
      if (final) done = true;
    });
    return {
      async add(name, blob) {
        const entry = new fflate.ZipPassThrough(name);
        zip.add(entry);
        entry.push(new Uint8Array(await blob.arrayBuffer()), true);
        if (error) throw error;
      },
      finish() {
        zip.end();
        if (error || !done) throw error || new Error("无法生成压缩包");
        return new Blob(pieces, { type: "application/zip" });
      }
    };
  }
  window.LumaMedia = { index, key, compare, ext, info, photo, jpg, archive, canvas, context, free, localDay };
})();
