// Short-lived view onto one desktop library. Nothing is stored between sessions.
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const buttons = action => [...document.querySelectorAll('[data-act="' + action + '"]')];
  const paths = {
    left:"M15 5l-7 7 7 7", right:"M9 5l7 7-7 7", close:"M5 5l14 14M19 5L5 19",
    undo:"M4 9h10a6 6 0 010 12h-2M9 4L4 9l5 5",
    more:"M5 12a1 1 0 110 .01M12 12a1 1 0 110 .01M19 12a1 1 0 110 .01",
    grid:"M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
    pick:"M5 21V4q4-2 8 0t7 0v10q-3 2-7 0t-8 0",
    reject:"M3 6h18M9 6V3h6v3M5 6l1.3 14a1 1 0 001 1h9.4a1 1 0 001-1L19 6m-9 5v5m4-5v5",
    none:"M5 5h14v16l-7-5-7 5z",
    star:"M12 2l3 6.4 7 .9-5 5 1.3 7-6.3-3.4-6.3 3.4 1.3-7-5-5 7-.9z",
    zero:"M22 12A10 10 0 112 12a10 10 0 0120 0M5 19L19 5",
    adjust:"M3 7h2m6 0h10M3 17h10m6 0h2M11 7a3 3 0 11-6 0 3 3 0 016 0m8 10a3 3 0 11-6 0 3 3 0 016 0",
    monitor:"M4 4h16q2 0 2 2v9q0 2-2 2H4q-2 0-2-2V6q0-2 2-2M12 17v4m-5 0h10",
    gesture:"M8 12V5a2 2 0 014 0v6-3a1.8 1.8 0 013.6 0v3-2a1.8 1.8 0 013.6 0v5q0 7-6 7h-2q-3 0-5-3l-3-5q-1-4 3-2l2 2z",
    lock:"M6 10h12q2 0 2 2v7q0 2-2 2H6q-2 0-2-2v-7q0-2 2-2zM8 10V7a4 4 0 018 0v3M12 14v3",
    photo:"M3 4h18v16H3zM3 17l5-5 4 3 4-5 5 6M10 9a1.4 1.4 0 11-2.8 0 1.4 1.4 0 012.8 0",
    video:"M5 3v18l15-9z",
    zoom:"M18 10a8 8 0 11-16 0 8 8 0 0116 0m-2 6 6 6M7 10h6m-3-3v6",
    shrink:"M18 10a8 8 0 11-16 0 8 8 0 0116 0m-2 6 6 6M7 10h6",
    offline:"M3 3l18 18M2 9l4-3m4-1q6-1 12 4M5 13l4-2m5-1 4 2M9 17q3-2 6 0M12 20v.5",
  };
  const NS = "http://www.w3.org/2000/svg";
  function icon(key) {
    const svg = document.createElementNS(NS, "svg"), path = document.createElementNS(NS, "path");
    const attrs = { viewBox:"0 0 24 24", fill:"none", stroke:"currentColor", "aria-hidden":"true",
      "stroke-width":"1.8", "stroke-linejoin":"round", "stroke-linecap":"round", class:"i" };
    for (const [k,v] of Object.entries(attrs)) svg.setAttribute(k, v);
    path.setAttribute("d", paths[key]); svg.append(path);
    return svg;
  }
  for (const el of document.querySelectorAll("i[data-icon]")) el.replaceWith(icon(el.dataset.icon));
  function element(tag, cls, label = "") {
    const node = document.createElement(tag);
    node.className = cls;
    node.textContent = label;
    return node;
  }
  const pressed = (el, on) => el.setAttribute("aria-pressed", String(on));
  const names = { pick:"已保留", reject:"待删", none:"未标记" };
  const scopeNames = { all:"全部", pick:"保留", reject:"待删", none:"未标记" };
  const emptyFilters = () => ({ search:"", min:0, sort:"name", pair:false });
  const displayName = s => String(s).split(/[\\/]/).pop().replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g,"").slice(0, 256);
  const clamp = (n, low, high) => Math.min(high, Math.max(low, n));
  const grid = $("scroll"), host = $("tiles"), scene = $("scene");
  const flags = buttons("mark"), ratings = buttons("rate");
  let rows = [], shown = [], title = "", kind = "photo", scope = "all", filters = emptyFilters();
  let position = -1, advance = true, toastTimer;
  const viewing = () => position >= 0;
  const current = () => rows[shown[position]];
  function toast(text, ms = 2200) {
    clearTimeout(toastTimer);
    $("toast").textContent = text;
    $("toast").className = viewing() ? "viewing" : "";
    $("toast").hidden = false;
    toastTimer = setTimeout(() => $("toast").hidden = true, ms);
  }

  // Exactly one catalog, changes or mark request at a time. A mark response is
  // not a revision cursor; only a complete catalog or change batch advances it.
  const pending = [], history = [];
  let revision = -1, refreshing = true, connected = false, expired = false;
  let running = false, timer, failures = 0, state = "loading", refreshAfter = false;
  let frozen = false, generation = 0, active = null, unconfirmed = 0;
  const stateNames = { loading:"连接中", sending:"同步中", ready:"已同步", offline:"已断线", busy:"电脑忙" };
  const canEdit = () => connected && !refreshing && !frozen && !document.hidden && pending.length < 8;
  const validMark = row => row && Number.isInteger(row.id) && row.id >= 0 &&
    ["pick","reject","none"].includes(row.flag) && Number.isInteger(row.stars) && row.stars >= 0 && row.stars <= 5;
  const validRev = rev => Number.isSafeInteger(rev) && rev >= 0;
  function setState(next, message = "") {
    state = next;
    $("sync").dataset.state = next;
    $("sync").textContent = expired ? "已结束" : stateNames[next];
    $("notice").hidden = !message;
    $("reason").textContent = message;
    $("undo").disabled = !canEdit() || !!pending.length || !history.length;
    if (viewing()) viewControls();
  }
  function effects(item) {
    if (!pending.length) return item;
    const value = { flag:item.flag, stars:item.stars };
    for (const p of pending) if (p.id === item.id) value[p.field] = p.value;
    return value;
  }
  function enqueue(field, value, undo = false) {
    if (!canEdit()) return;
    const last = history[history.length - 1];
    const item = undo ? rows[last?.id] : current();
    if (!item || (undo && pending.length)) return;
    const before = effects(item)[field];
    if (undo && before !== last.value) {
      history.pop(); setState(state); toast("这项标记已在电脑更改，无法撤销"); return;
    }
    if (before === value) {
      if (field === "flag" && value !== "none" && advance) step(1);
      return;
    }
    pending.push({ id:item.id, field, before, value, undo });
    setState("sending");
    if (!undo && field === "flag" && value !== "none" && advance && position + 1 < shown.length) {
      step(1); toast(value === "pick" ? "已选保留" : "已选待删", 850);
    }
    schedule(0);
  }
  function undo() {
    const last = history.at(-1);
    if (last && canEdit() && !pending.length) enqueue(last.field, last.before, true);
  }
  function acceptMark(row, change) {
    if (!validMark(row) || row.id !== change.id || row[change.field] !== change.value) throw new Error();
    pending.shift();
    Object.assign(rows[row.id], { flag:row.flag, stars:row.stars });
    if (change.undo) {
      history.pop();
      if (viewing()) {
        const i = shown.indexOf(change.id);
        if (i >= 0 && i !== position) open(i);
      }
      toast("已撤销上次标记");
    } else {
      history.push(change);
      if (history.length > 80) history.shift();
    }
    if (!viewing()) refreshGrid();
  }
  function acceptCatalog(data) {
    if (!validRev(data?.rev) || !Array.isArray(data.items) ||
      !data.items.every((r,i) => validMark(r) && r.id === i && typeof r.name === "string" &&
        (r.kind === "photo" || r.kind === "video") && typeof r.paired === "boolean")) throw new Error();
    const changed = revision < 0 || rows.length !== data.items.length ||
      rows.some((r,i) => r.name !== displayName(data.items[i].name) || r.kind !== data.items[i].kind);
    if (changed) {
      resetMedia();
      position = -1; history.length = 0;
      $("viewer").hidden = true; $("library").hidden = false;
      grid.scrollTop = 0;
      scope = "all"; filters = emptyFilters();
      kind = data.items.some(i => i.kind === "photo") ? "photo" : "video";
    }
    title = displayName(data.title || "") || "电脑图库";
    rows = data.items.map(r => ({ id:r.id, name:displayName(r.name), kind:r.kind, paired:r.paired,
      flag:r.flag, stars:r.stars }));
    revision = data.rev;
    refreshing = false;
    frozen = false;
    $("lockout").hidden = true;
    $("library").hidden = viewing();
    $("viewer").hidden = !viewing();
    for (const el of tiles.values()) delete el.dataset.failed;
    if (viewing()) header();
    if (!viewing()) refreshGrid(changed);
    if (unconfirmed) {
      toast("有 " + unconfirmed + " 项操作未确认，已读取电脑状态，请核对", 4300);
      unconfirmed = 0;
    }
  }
  function acceptChanges(data) {
    if (!validRev(data?.rev) || data.rev < revision || !Array.isArray(data.items) ||
        !data.items.every(r => validMark(r) && r.id < rows.length)) throw new Error();
    let count = 0, visible = false;
    for (const r of data.items) {
      const item = rows[r.id];
      if (item.flag === r.flag && item.stars === r.stars) continue;
      item.flag = r.flag; item.stars = r.stars; count++;
      if (viewing() && current()?.id === r.id) visible = true;
    }
    revision = data.rev;
    if (!count) return;
    if (!viewing()) refreshGrid();
    if (visible && !pending.length) toast("电脑已更新当前标记", 1450);
  }
  function schedule(ms) {
    clearTimeout(timer);
    if (!running && !document.hidden) timer = setTimeout(sync, ms);
  }
  function reconnect() {
    if (running || pending.length) refreshAfter = true;
    else refreshing = true;
    if (!connected && !expired) setState("loading", "正在重新连接，暂时不能标记");
    schedule(0);
  }
  // Discard queued writes on interruption. An in-flight request may already
  // have reached the desktop, so verify with a fresh catalog and never replay it.
  function freeze() {
    frozen = true;
    connected = false; refreshing = true;
    if (pending.length) {
      const i = shown.indexOf(pending[0].id);
      if (viewing() && i !== -1) position = i;
      unconfirmed += pending.length; pending.length = 0;
    }
    resetMedia();
    $("sheet").close(); $("toast").hidden = true;
    $("library").hidden = true; $("viewer").hidden = true;
    $("lockout").hidden = false;
    $("brand").removeAttribute("hidden"); $("back").hidden = true; $("help").hidden = true;
    $("title").textContent = "手机选片"; $("subtitle").textContent = "拾光 · 电脑图库";
    $("lockTitle").textContent = expired ? "共享已结束" : "图库已暂停";
    $("lockMessage").textContent = (unconfirmed ? "有 " + unconfirmed + " 项标记未确认，请核对电脑记录。" : "") +
      (expired ? "请在电脑重新开启共享，然后扫描新二维码。" : "请保持两台设备在同一网络，重连后会自动恢复。");
    if (expired) {
      position = -1; revision = -1; rows = []; shown = []; history.length = 0;
      title = ""; filters = emptyFilters(); scope = "all";
    }
    for (const el of [...flags, ...ratings]) el.disabled = true;
  }
  function interrupt() {
    generation++;
    clearTimeout(timer); active?.abort(); refreshAfter = false;
    freeze();
    setState("offline", "连接暂停，重连后才能继续标记");
    schedule(1300);
  }
  const request = { cache:"no-store", credentials:"omit", mode:"same-origin", redirect:"error", referrerPolicy:"origin" };
  async function sync() {
    if (running || document.hidden) return;
    running = true;
    const full = refreshing || revision < 0;
    const change = full ? null : pending[0];
    const path = full ? "catalog" : change ?
      ["mark", change.id, change.field, change.before, change.value].join("/") : "changes/" + revision;
    const controller = new AbortController();
    active = controller;
    const version = generation;
    const timeout = setTimeout(() => controller.abort(), full ? 20000 : 4800);
    let delay = 1050, status = 0;
    try {
      const options = { ...request, signal:controller.signal };
      if (change) { options.method = "POST"; options.headers = { "X-LumaCull":"1" }; }
      const response = await fetch(path, options);
      status = response.status;
      if (!response.ok) throw new Error();
      const data = await response.json();
      if (version !== generation) return;
      const recovering = failures > 0;
      if (full) acceptCatalog(data);
      else if (change) acceptMark(data, change);
      else acceptChanges(data);
      failures = 0; expired = false; connected = true;
      if (document.hidden) { interrupt(); return; }
      setState(pending.length ? "sending" : "ready");
      if (recovering || full) {
        if (!viewing()) { layout(); loadTiles(); }
        else if (scene.querySelector(".problem") || !scene.childElementCount) showMedia();
      }
      if (change) delay = 0;
    } catch {
      if (version !== generation) return;
      connected = false; refreshing = true;
      const transient = (status === 409 && !full) || (status === 423 && !frozen);
      const lost = transient ? pending.splice(0) : [];
      if (status === 409 && !full) {
        setState("loading", "正在核对电脑上的最新标记");
        if (lost.length) toast("标记冲突，未覆盖电脑上的更改，请重新核对", 3800);
        delay = 50;
      } else if (status === 423 && !frozen) {
        setState("busy", "电脑正在处理文件，暂时不能标记");
        delay = 1400;
      } else {
        failures++;
        expired = full && (status === 404 || status === 410);
        freeze();
        setState("offline", expired ? "共享已结束，请在电脑重新开启" : "连接中断，暂停标记，正在自动重连");
        delay = expired ? 12000 : Math.min(7500, 1300 * failures);
      }
      if (lost.length) {
        if (status !== 409) toast("有 " + lost.length + " 项标记未确认，请重连后核对", 4000);
        const i = shown.indexOf(lost[0].id);
        if (viewing() && i >= 0 && position !== i) open(i);
      }
      if (viewing()) viewControls();
    } finally {
      clearTimeout(timeout);
      running = false; active = null;
      if (version !== generation) delay = document.hidden ? 1200 : 100;
      if (refreshAfter && !pending.length) { refreshAfter = false; refreshing = true; delay = 0; }
      schedule(pending.length ? 0 : delay);
    }
  }
  window.addEventListener("online", reconnect);
  window.addEventListener("offline", interrupt);
  window.addEventListener("pagehide", interrupt);
  window.addEventListener("pageshow", event => { if (event.persisted) reconnect(); });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) interrupt(); else reconnect();
  });

  // Mount only visible cells plus one overscan row. Limit thumbnail traffic
  // to leave connections available for changes, mark requests and playback.
  const tiles = new Map(), cache = new Map(), tasks = new Map();
  let cols = 3, pitch = 0, frame = 0, cachedBytes = 0;
  function header() {
    const inside = viewing();
    $("brand").toggleAttribute("hidden", inside); $("help").hidden = inside; $("back").hidden = !inside;
    $("title").textContent = inside ? current().name : title || "手机选片";
    $("subtitle").textContent = inside ? (position + 1) + " / " + shown.length +
      (current().paired ? " · RAW 配对" : current().kind === "video" ? " · 视频" : " · 照片") :
      "拾光 · 手机选片";
  }
  function refreshGrid(reset = false) {
    if (viewing() || frozen) return;
    header();
    const counts = { all:0, pick:0, reject:0, none:0 };
    let photos = 0;
    const search = filters.search.toLowerCase();
    shown = [];
    for (const item of rows) {
      if (item.kind === "photo") photos++;
      if (item.kind !== kind) continue;
      if (filters.min > item.stars || (filters.pair && !item.paired) ||
          (search && !item.name.toLowerCase().includes(search))) continue;
      counts.all++; counts[item.flag]++;
      if (scope === "all" || scope === item.flag) shown.push(item.id);
    }
    if (filters.sort === "stars") shown.sort((a,b) => rows[b].stars - rows[a].stars || a - b);
    if (filters.sort === "reverse") shown.reverse();
    $("photos").textContent = photos;
    $("videos").textContent = rows.length - photos;
    for (const el of buttons("kind")) pressed(el, el.dataset.val === kind);
    for (const el of buttons("scope")) {
      const val = el.dataset.val, count = counts[val];
      pressed(el, val === scope);
      el.querySelector("b").textContent = count ? (count > 999 ? "999+" : count) : "";
      el.setAttribute("aria-label", scopeNames[val] + " " + count + " 项");
    }
    const terms = [filters.search, filters.pair ? "RAW 配对" : "", filters.min ? filters.min + " 星以上" : "",
      filters.sort === "stars" ? "按星级" : filters.sort === "reverse" ? "倒序" : ""].filter(Boolean);
    $("queryText").textContent = [shown.length + " 项", ...terms].join(" · ");
    $("query").hidden = revision < 0 || !terms.length;
    $("filter").classList.toggle("on", !!terms.length);
    $("tools").hidden = $("scopes").hidden = revision < 0;
    $("blank").hidden = !!shown.length;
    grid.hidden = !shown.length;
    if (!shown.length) {
      const initial = revision < 0, failed = initial && failures > 0;
      $("intro").textContent = initial ? (expired ? "共享已结束" : failed ? "暂时无法连接" : "正在连接电脑") :
        !rows.length ? "图库还没有素材" : "没有符合条件的" + (kind === "photo" ? "照片" : "视频");
      $("hint").textContent = expired ? "请从电脑重新开启共享，然后扫描新的二维码" :
        initial ? "请检查共享是否开启，并让两台设备保持连接同一网络" :
        !rows.length ? "请在电脑打开照片或视频文件夹" : "试试切换分类或调整筛选条件";
      $("showAll").hidden = initial || !rows.length || (!terms.length && scope === "all");
      $("tryAgain").hidden = !failed || expired;
    }
    if (reset) grid.scrollTop = 0;
    layout();
  }
  function drawBadges(el, item) {
    const marks = el.querySelector(".marks");
    if (el.dataset.flag === item.flag && +el.dataset.stars === item.stars) return;
    el.dataset.flag = item.flag; el.dataset.stars = item.stars;
    marks.replaceChildren();
    if (item.flag !== "none") {
      const marker = icon(item.flag);
      marker.classList.add(item.flag); marks.append(marker);
    }
    if (item.stars) marks.append(element("span", "star", "★" + item.stars));
    el.setAttribute("aria-label", [item.name, item.paired ? "RAW 配对" : "", names[item.flag],
      item.stars ? item.stars + " 星" : ""].filter(Boolean).join("，"));
  }
  function mount(id) {
    const item = rows[id], el = element("button", "tile" + (item.paired ? " paired" : ""));
    el.dataset.id = id; el.dataset.act = "view";
    const chip = element("span", "chip", item.paired ? "RAW +" : "");
    if (item.kind === "video") chip.append(icon("video"));
    el.append(icon(item.kind), element("span","shade"), chip, element("span","marks"), element("span","name",item.name));
    tiles.set(id, el); host.append(el);
    if (cache.has(id)) paintImage(id);
    return el;
  }
  function layout() {
    const width = grid.clientWidth;
    cols = Math.max(3, Math.floor(width / 132)); pitch = (width + 3) / cols;
    host.style.height = Math.ceil(shown.length / cols) * pitch + "px";
    paint();
  }
  function paint() {
    frame = 0;
    if (viewing() || frozen) return;
    const start = Math.max(0, Math.floor(grid.scrollTop / pitch) - 1) * cols;
    const end = (Math.ceil((grid.scrollTop + grid.clientHeight) / pitch) + 1) * cols;
    const visible = new Set(shown.slice(start, end));
    for (const [id, el] of tiles) {
      if (visible.has(id)) continue;
      tasks.get(id)?.abort(); el.remove(); tiles.delete(id);
    }
    let i = start;
    for (const id of visible) {
      const el = tiles.get(id) || mount(id);
      el.dataset.index = i;
      el.style.cssText = "top:" + Math.floor(i / cols) * pitch + "px;left:" + i % cols * pitch +
        "px;width:" + (pitch - 3) + "px;height:" + (pitch - 3) + "px";
      drawBadges(el, rows[id]); i++;
    }
    loadTiles();
  }
  grid.onscroll = () => { if (!frame) frame = requestAnimationFrame(paint); };
  new ResizeObserver(() => { if (!viewing()) layout(); }).observe(grid);
  function paintImage(id) {
    const el = tiles.get(id), entry = cache.get(id);
    if (!el || !entry || el.querySelector("img")) return;
    cache.delete(id); cache.set(id, entry);
    const img = new Image();
    img.alt = ""; img.draggable = false; img.decoding = "async"; img.src = entry.src;
    el.insertBefore(img, el.querySelector(".shade"));
  }
  async function image(path, controller, timeout) {
    const time = setTimeout(() => controller.abort(), timeout);
    try {
      const response = await fetch(path, { ...request, signal:controller.signal });
      if (!response.ok) throw new Error();
      const blob = await response.blob();
      if (!blob.size || !blob.type.startsWith("image/")) throw new Error();
      return blob;
    } finally { clearTimeout(time); }
  }
  function trim() {
    for (const [id, entry] of cache) {
      if (cache.size <= 84 && cachedBytes <= 8388608) break;
      if (tiles.has(id) || current()?.id === id) continue;
      URL.revokeObjectURL(entry.src); cachedBytes -= entry.size; cache.delete(id);
    }
  }
  // Outside the initial grid, warm just one adjacent thumbnail after the
  // current photo is decoded. Full previews and movies remain on demand.
  let warm = null;
  function warmNext() {
    if (!viewing() || !connected || frozen || document.hidden || navigator.connection?.saveData) return;
    const id = shown[position + 1];
    if (id == null || rows[id]?.kind !== "photo" || cache.has(id) || tasks.has(id)) return;
    warm = id;
    thumbnail(id);
  }
  async function thumbnail(id) {
    const controller = new AbortController();
    tasks.set(id, controller);
    try {
      const blob = await image("thumb/" + id, controller, 15000);
      if ((!tiles.has(id) && warm !== id) || controller.signal.aborted) return;
      cache.set(id, { src:URL.createObjectURL(blob), size:blob.size });
      cachedBytes += blob.size; paintImage(id); trim();
    } catch {
      const el = tiles.get(id);
      if (el && !viewing()) el.dataset.failed = "1";
    } finally {
      tasks.delete(id); loadTiles();
    }
  }
  function loadTiles() {
    if (viewing() || !connected || document.hidden || tasks.size >= 3) return;
    for (const [id,el] of tiles) {
      if (!cache.has(id) && !tasks.has(id) && !el.dataset.failed) thumbnail(id);
      if (tasks.size >= 3) break;
    }
  }
  function resetMedia() {
    clearScene();
    for (const request of tasks.values()) request.abort();
    for (const entry of cache.values()) URL.revokeObjectURL(entry.src);
    cache.clear(); tiles.clear(); cachedBytes = 0; host.replaceChildren();
  }
  function dialog(guide) {
    $("sheetTitle").textContent = guide ? "手机选片" : "筛选与排序";
    $("guide").hidden = !guide; $("filters").hidden = guide;
    $("search").value = filters.search; $("minimum").value = filters.min;
    $("sort").value = filters.sort; $("paired").checked = filters.pair;
    $("rawRow").hidden = kind === "video";
    $("sheet").showModal();
  }
  function resetFilters() {
    filters = emptyFilters(); scope = "all"; $("sheet").close(); refreshGrid(true);
  }

  let mediaRequest = null, previewUrl = "", zoom = 1, x = 0, y = 0;
  function clearScene() {
    if (warm !== null) {
      tasks.get(warm)?.abort();
      warm = null;
    }
    mediaRequest?.abort(); mediaRequest = null;
    const video = scene.querySelector("video");
    if (video) {
      video.onerror = null; video.pause(); video.removeAttribute("src"); video.load();
    }
    if (previewUrl) URL.revokeObjectURL(previewUrl);
    previewUrl = ""; scene.replaceChildren(); zoom = 1; x = y = 0;
  }
  function problem(message) {
    if (scene.querySelector(".problem")) return;
    scene.querySelector(".load")?.remove();
    const el = element("div", "problem", message);
    const retry = element("button", "", "重新加载");
    retry.dataset.act = "reload"; el.append(retry); scene.append(el);
  }
  async function showMedia() {
    clearScene();
    const item = current();
    if (!item) return;
    const id = item.id, poster = cache.get(id)?.src;
    scene.classList.toggle("photo", item.kind === "photo");
    $("zoom").hidden = item.kind === "video";
    $("zoom").replaceChildren(icon("zoom"));
    if (item.kind === "video") {
      const video = document.createElement("video");
      video.controls = true; video.muted = true; video.autoplay = true; video.playsInline = true;
      video.disablePictureInPicture = true; video.disableRemotePlayback = true;
      video.setAttribute("controlslist", "nodownload noremoteplayback");
      video.setAttribute("aria-label", item.name);
      if (poster) video.poster = poster;
      video.onerror = () => problem("无法播放，设备可能不支持此编码");
      scene.append(video); video.src = "video/" + id;
      return;
    }
    if (poster) {
      const thumb = new Image();
      thumb.alt = ""; thumb.src = poster; thumb.className = "low"; scene.append(thumb);
    }
    const spinner = element("div", "load");
    spinner.setAttribute("aria-label", "正在读取预览"); scene.append(spinner);
    const controller = new AbortController();
    mediaRequest = controller;
    try {
      const blob = await image("preview/" + id, controller, 24000);
      if (mediaRequest !== controller) return;
      const img = new Image();
      img.src = previewUrl = URL.createObjectURL(blob);
      img.alt = item.name; img.draggable = false;
      await img.decode();
      if (mediaRequest !== controller) return;
      scene.replaceChildren(img); transform(); warmNext();
    } catch {
      if (mediaRequest === controller) problem("无法加载大图，仍可切换素材");
    }
  }
  function viewControls() {
    const item = current();
    if (!item) return;
    const { flag, stars } = effects(item);
    $("prev").disabled = position === 0;
    $("next").disabled = position === shown.length - 1;
    $("label").className = "grow " + flag;
    $("label").textContent = names[flag] + (stars ? " · " + stars + " 星" : "");
    for (const el of flags) {
      pressed(el, flag === el.dataset.val); el.disabled = !canEdit();
    }
    for (const el of ratings) {
      const n = +el.dataset.val;
      el.classList.toggle("filled", n > 0 && n <= stars);
      pressed(el, n === stars); el.disabled = !canEdit();
    }
  }
  function open(i) {
    if (frozen || !Number.isInteger(i) || !rows[shown[i]]) return;
    const first = !viewing();
    position = i;
    if (first) {
      $("library").hidden = true; $("viewer").hidden = false;
      $("toast").hidden = true;
      for (const req of tasks.values()) req.abort();
    }
    header(); viewControls(); showMedia();
  }
  function step(delta) { if (viewing()) open(position + delta); }
  function back() {
    const id = current()?.id, previous = position;
    clearScene(); position = -1;
    $("viewer").hidden = true; $("library").hidden = false;
    $("toast").hidden = true;
    refreshGrid();
    let index = shown.indexOf(id);
    if (index < 0) index = Math.min(previous, shown.length - 1);
    const top = Math.floor(index / cols) * pitch;
    if (top < grid.scrollTop || top + pitch > grid.scrollTop + grid.clientHeight) {
      grid.scrollTop = top - (grid.clientHeight - pitch) / 2;
      paint();
    }
  }
  function transform() {
    const img = scene.querySelector("img");
    if (!img) return;
    const dx = scene.clientWidth * (zoom - 1) / 2, dy = scene.clientHeight * (zoom - 1) / 2;
    x = clamp(x, -dx, dx); y = clamp(y, -dy, dy);
    img.style.transform = "translate(" + x + "px," + y + "px) scale(" + zoom + ")";
  }
  function toggleZoom(dx = 0, dy = 0) {
    if (current()?.kind !== "photo") return;
    zoom = zoom === 1 ? 2.5 : 1;
    x = -dx * (zoom - 1); y = -dy * (zoom - 1);
    transform();
    $("zoom").replaceChildren(icon(zoom > 1 ? "shrink" : "zoom"));
    $("zoom").setAttribute("aria-label", zoom > 1 ? "还原照片" : "放大照片");
  }
  let gesture, tap = 0;
  scene.addEventListener("touchstart", event => {
    const p = event.touches[0];
    gesture = event.touches.length === 1 && !event.target.closest("button") ?
      { x:p.clientX, y:p.clientY, tx:x, ty:y, id:current().id } : null;
  }, { passive:true });
  scene.addEventListener("touchmove", event => {
    if (!gesture || zoom === 1) return;
    x = gesture.tx + event.touches[0].clientX - gesture.x;
    y = gesture.ty + event.touches[0].clientY - gesture.y;
    transform();
  }, { passive:true });
  scene.addEventListener("touchcancel", () => gesture = null);
  scene.addEventListener("touchend", event => {
    const start = gesture; gesture = null;
    if (!start || event.touches.length || current()?.id !== start.id) return;
    const point = event.changedTouches[0];
    const dx = point.clientX - start.x, dy = point.clientY - start.y;
    const video = current().kind === "video";
    if (!video && Math.abs(dx) < 10 && Math.abs(dy) < 10) {
      const now = Date.now();
      if (now - tap < 300) {
        const r = scene.getBoundingClientRect();
        toggleZoom(start.x - r.left - r.width / 2, start.y - r.top - r.height / 2);
        tap = 0;
      } else tap = now;
    } else if (zoom === 1) {
      if (Math.abs(dx) > 45 && Math.abs(dx) > Math.abs(dy) * 1.35) {
        if (!video || start.y < scene.getBoundingClientRect().bottom - 64) step(dx < 0 ? 1 : -1);
      } else if (!video && Math.abs(dy) > 96 && Math.abs(dy) > Math.abs(dx) * 1.7) {
        enqueue("flag", dy < 0 ? "pick" : "reject");
      }
    }
  }, { passive:true });
  scene.addEventListener("contextmenu", event => event.preventDefault());
  $("sheet").addEventListener("click", e => {
    if (e.target === $("sheet") && e.clientY < $("sheet").getBoundingClientRect().top) $("sheet").close();
  });
  document.addEventListener("click", event => {
    const el = event.target.closest("button[data-act]");
    if (!el || el.disabled || (frozen && el.dataset.act !== "retry")) return;
    const value = el.dataset.val;
    switch (el.dataset.act) {
      case "kind":
        kind = value; filters = emptyFilters(); scope = "all"; refreshGrid(true); break;
      case "scope": scope = value; refreshGrid(true); break;
      case "filter": dialog(false); break;
      case "help": dialog(true); break;
      case "close": $("sheet").close(); break;
      case "reset": resetFilters(); break;
      case "apply":
        filters = { search:$("search").value.trim(), min:+$("minimum").value,
          sort:$("sort").value, pair:kind === "photo" && $("paired").checked };
        $("sheet").close(); refreshGrid(true); break;
      case "retry": reconnect(); break;
      case "reload": showMedia(); break;
      case "view": open(+el.dataset.index); break;
      case "next": step(1); break;
      case "prev": step(-1); break;
      case "back": back(); break;
      case "zoom": toggleZoom(); break;
      case "advance": advance = !advance; pressed(el, advance); break;
      case "mark": enqueue("flag", value); break;
      case "rate": enqueue("stars", +value); break;
      case "undo": undo(); break;
    }
  });
  const flagKeys = { a:"pick", s:"reject", d:"none", p:"pick", x:"reject", u:"none" };
  document.addEventListener("keydown", event => {
    if (frozen || $("sheet").open || !viewing() || event.isComposing || event.altKey ||
        event.target.isContentEditable || ["INPUT", "SELECT", "TEXTAREA"].includes(event.target.tagName)) return;
    const k = event.key.toLowerCase();
    if (event.ctrlKey || event.metaKey) {
      if (k === "z") { event.preventDefault(); undo(); }
      return;
    }
    if (k === "escape") back();
    else if (k === "arrowleft" || k === "arrowright") step(k === "arrowleft" ? -1 : 1);
    else if (!event.repeat && !event.shiftKey && Object.hasOwn(flagKeys, k)) enqueue("flag", flagKeys[k]);
    else if (/^[0-5]$/.test(k)) enqueue("stars", +k);
  });
  schedule(0);
})();
