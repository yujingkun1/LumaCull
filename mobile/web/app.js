(() => {
  "use strict";
  const M = window.LumaMedia, R = window.LumaRender, looks = window.LUMA_LOOKS;
  // WebKit file:// origins cannot load a PWA manifest. Activate it on web origins only.
  const manifestLink = document.querySelector('link[rel="manifest"]');
  if (!window.lumaNative && /^https?:$/.test(location.protocol)) manifestLink.href = manifestLink.dataset.href;
  const $ = id => document.getElementById(id);
  const esc = value => String(value ?? "").replace(/[&<>"']/g, c =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const copy = item => JSON.parse(JSON.stringify(item));
  const tick = () => new Promise(resolve => setTimeout(resolve, 0));
  const paths = {
    grid: "M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
    pick: "M5 21V4q4-2 8 0t7 0v10q-3 2-7 0t-8 0",
    reject: "M3 6h18M9 6V3h6v3M5 6l1.3 14a1 1 0 001 1h9.4a1 1 0 001-1L19 6m-9 5v5m4-5v5",
    preset: "M3 8l9-5 9 5-9 5zM3 12l9 5 9-5M3 16l9 5 9-5",
    add: "M12 4v16M4 12h16", undo: "M4 10h10a6 6 0 010 12h-2M9 5l-5 5 5 5",
    more: "M5 12a1 1 0 110 .01M12 12a1 1 0 110 .01M19 12a1 1 0 110 .01",
    right: "M9 5l7 7-7 7", left: "M15 5l-7 7 7 7",
    lock: "M6 10h12q2 0 2 2v7q0 2-2 2H6q-2 0-2-2v-7q0-2 2-2zM8 10V7a4 4 0 018 0v3M12 14v3",
    adjust: "M3 7h2m6 0h10M3 17h10m6 0h2M11 7a3 3 0 11-6 0 3 3 0 016 0m8 10a3 3 0 11-6 0 3 3 0 016 0",
    frame: "M3 4h18v16H3zM6 7h12v9H6z",
    photo: "M3 4h18v16H3zM3 17l5-5 4 3 4-5 5 6M10 9a1.4 1.4 0 11-2.8 0 1.4 1.4 0 012.8 0",
    video: "M5 3v18l15-9z", check: "M5 12l5 5L20 6", close: "M5 5l14 14M19 5L5 19",
    star: "M12 2l3 6.4 7 .9-5 5 1.3 7-6.3-3.4-6.3 3.4 1.3-7-5-5 7-.9z",
    heart: "M12 21L3.5 12C-1.5 5.2 7.2 0 12 6.3 16.8 0 25.5 5.2 20.5 12z",
    info: "M22 12A10 10 0 112 12a10 10 0 0120 0M12 11v5m0-9v.2",
    ask: "M22 12A10 10 0 112 12a10 10 0 0120 0M9 9a3 3 0 116 0c0 2-3 2-3 4m0 3v.2",
    filter: "M3 5h18M6 12h12M9 19h6",
    save: "M12 3v11m-5-4 5 5 5-5M4 15v5h16v-5",
    open: "M3 6h7l2 2h9v12H3zM3 6V4h6l2 2",
    export: "M12 15V3M7 8l5-5 5 5M5 11H3v10h18V11h-2",
    spark: "M10 4q1 8 8 8-7 1-8 9-1-8-8-9 7 0 8-8zM19 2v6m-3-3h6",
    compare: "M12 2v20M9 5H3v14h6M15 5h6v14h-6",
    reset: "M4 10a8 8 0 118 10M4 4v6h6",
    list: "M5 5h14M5 12h14M5 19h14",
    edit: "M4 20l1-5L17 3l4 4L9 19zM14 6l4 4"
  };
  const ic = k => '<svg class="i" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="' + paths[k] + '"/></svg>';
  for (const el of document.querySelectorAll("[data-icon]")) el.outerHTML = ic(el.dataset.icon);
  function button(action, label, cls = "", key = "", value = "", extra = "") {
    const icon = cls.split(" ").includes("icon");
    return '<button type="button" data-act="' + action + '" data-val="' + esc(value) + '" class="' + cls +
      '" aria-label="' + esc(label) + '" ' + extra + '>' + (key ? ic(key) : "") + (icon ? "" : esc(label)) + "</button>";
  }
  const icon = (act, label, key, cls = "", disabled = false) =>
    button(act, label, "icon " + cls, key, "", disabled ? "disabled" : "");
  const hint = s => '<p class="hint">' + esc(s) + "</p>";
  const options = (items, selected) => items.map(([k, label]) =>
    '<option value="' + esc(k) + '"' + (String(selected) === String(k) ? " selected" : "") + ">" + esc(label) + "</option>").join("");
  const check = (id, label, on) => '<label class="toggle"><input id="' + id + '" type="checkbox"' +
    (on ? " checked" : "") + ">" + esc(label) + "</label>";
  const field = (label, input) => '<label class="line">' + esc(label) + input + "</label>";
  const actions = (act, label, back = "close") => '<div class="row actions">' +
    button(back, "取消", "soft") + button(act, label, "primary") + "</div>";
  const sizeLabel = v => v ? v + " px" : "原图尺寸";
  const bytes = n => n < 1048576 ? (n / 1024).toFixed(1) + " KB" : (n / 1048576).toFixed(1) + " MB";
  const clock = seconds => Number.isFinite(seconds) ? Math.floor(seconds / 60) + ":" + String(Math.floor(seconds) % 60).padStart(2, "0") : "";
  let toastTimer;
  function toast(s) {
    if ($("sheet").open) { $("message").textContent = s; return; }
    $("toast").textContent = s;
    $("toast").className = editor ? "editing" : viewer ? "viewing" : "";
    $("toast").hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => $("toast").hidden = true, 2450);
  }
  let busy = null;
  function sheet(title, content, locked = false) {
    const node = $("sheet");
    $("toast").hidden = true;
    node.innerHTML = '<div class="row between sheetHead"><h2 id="sheetTitle">' + esc(title) + "</h2>" +
      (locked ? "" : icon("close", "关闭", "close")) + '</div><div id="message" class="error" role="alert"></div>' + content;
    if (!node.open) node.showModal();
    node.scrollTop = 0;
  }
  function close() { if (!busy) $("sheet").close(); }
  $("sheet").addEventListener("cancel", event => {
    if (busy) { event.preventDefault(); busy.cancelled = true; }
  });
  $("sheet").addEventListener("click", e => {
    if (e.target === $("sheet") && e.clientY < $("sheet").getBoundingClientRect().top) close();
  });
  const presetKey = "lumacull.presets.v1", marksKey = "lumacull.flags.v1";
  const load = (key, fallback) => {
    try { return JSON.parse(localStorage.getItem(key)) || fallback; } catch { return fallback; }
  };
  let presets = [], marks = new Map();
  try { presets = load(presetKey, []).map(R.validate); } catch {}
  try { marks = new Map(load(marksKey, [])); } catch {}
  function storePresets(list) {
    if (list.length > 500) throw new Error("最多可保存 500 个预设");
    const valid = list.map(R.validate);
    try { localStorage.setItem(presetKey, JSON.stringify(valid)); }
    catch { throw new Error("本机存储不可用，请检查浏览器的存储权限"); }
    presets = valid;
  }
  let markTimer;
  function storeMarks() {
    clearTimeout(markTimer);
    try { localStorage.setItem(marksKey, JSON.stringify([...marks])); }
    catch { toast("存储空间不足，标记只在本次打开期间保留"); }
  }
  function remember(item) {
    marks.delete(item.id);
    if (item.flag || item.stars) marks.set(item.id, [item.flag, item.stars]);
    clearTimeout(markTimer);
    markTimer = setTimeout(storeMarks, 300);
  }
  window.addEventListener("pagehide", storeMarks);
  const cleanFilters = () => ({ sort: "name", search: "", flag: false, raw: false, min: 0 });
  let all = [], shown = [], kind = "photo", page = "grid", filters = cleanFilters(), ranked = null;
  let multi = false, selected = new Set(), history = [], viewer = null, editor = null, grouping = null;
  const tabs = { grid: "素材", pick: "保留", reject: "待复核", preset: "预设" };
  const nameOf = item => item.files.length === 2 ? item.name + " · " + M.ext(item.file).toUpperCase() + " + RAW" : item.file.name;
  const marked = type => all.filter(s => s.flag === type);
  const filtered = () => !!ranked || JSON.stringify(filters) !== JSON.stringify(cleanFilters());
  function addFiles(files) {
    if (!files.length) return;
    const old = new Map(all.map(s => [s.key, s]));
    const byFile = new Map(all.flatMap(s => s.files.map(f => [M.key(f), s])));
    const next = M.index([...all.flatMap(i => i.files), ...files]).map(item => {
      if (old.has(item.key)) return old.get(item.key);
      const previous = item.files.map(f => byFile.get(M.key(f))).find(Boolean);
      const [flag, stars] = marks.get(item.id) || [previous?.flag, previous?.stars];
      if (flag === "reject" || flag === "pick") item.flag = flag;
      if (Number.isInteger(stars) && stars >= 0 && stars <= 5) item.stars = stars;
      if (previous) remember(item);
      return item;
    });
    const added = next.filter(i => !old.has(i.key));
    if (!added.length) { toast("没有新素材，请检查文件类型或是否重复"); return; }
    all = next;
    history = [];
    kind = added.some(item => item.type === "photo") ? "photo" : "video";
    go("grid");
    toast("新增 " + added.length + " 项" + (added.some(i => i.files.length === 2)
      ? " · 已配对 " + added.filter(i => i.files.length === 2).length + " 组" : ""));
  }
  function importFiles(input) {
    input.onchange = () => {
      const files = Array.from(input.files || []);
      input.value = "";
      addFiles(files);
    };
  }
  importFiles($("files")); importFiles($("picker"));
  const folder = document.createElement("input");
  if (!window.lumaNative && "webkitdirectory" in folder) {
    folder.type = "file"; folder.multiple = true; folder.webkitdirectory = true; folder.hidden = true;
    document.body.append(folder);
    importFiles(folder);
  }
  window.addEventListener("dragover", e => e.preventDefault());
  window.addEventListener("drop", e => {
    e.preventDefault();
    if (!viewer && !editor && !$("sheet").open) addFiles(Array.from(e.dataTransfer.files));
  });
  function group(list) { return page === "grid" ? list : list.filter(s => s.flag === page); }
  function refreshList() {
    let list = group(all).filter(x => x.type === kind);
    if (ranked) {
      const current = new Set(list);
      list = ranked.filter(x => current.has(x));
    }
    if (filters.search) list = list.filter(s => s.files.some(f => f.name.toLowerCase().includes(filters.search.toLowerCase())));
    if (filters.min) list = list.filter(s => s.stars >= filters.min);
    if (filters.raw) list = list.filter(s => s.raw);
    if (filters.flag) list = list.filter(s => !s.flag);
    if (filters.sort === "time") list.sort((a, b) => b.file.lastModified - a.file.lastModified || M.compare(a, b));
    if (filters.sort === "size") list.sort((a, b) => b.size - a.size || M.compare(a, b));
    if (filters.sort === "stars") list.sort((a, b) => b.stars - a.stars || M.compare(a, b));
    shown = list;
  }
  function go(target, type) {
    page = target;
    const subset = group(all);
    kind = type || (subset.some(s => s.type === kind) ? kind : subset[0]?.type || "photo");
    multi = false; selected.clear(); filters = cleanFilters(); ranked = null; grouping = null;
    home(true);
  }
  function nav() {
    if (multi) {
      $("nav").innerHTML = button("all", selected.size === shown.length ? "取消全选" : "全选", "", "check") +
        button("mark", "保留", "pick", "pick", "pick", selected.size ? "" : "disabled") +
        button("mark", "待复核", "reject", "reject", "reject", selected.size ? "" : "disabled") +
        (kind === "photo" ? button("edit", "调色导出", "primary", "adjust", "", selected.size ? "" : "disabled")
          : button("mark", "清除标记", "", "reset", "", selected.size ? "" : "disabled"));
      return;
    }
    $("nav").innerHTML = Object.entries(tabs).map(([k, name]) => {
      const n = k === "pick" || k === "reject" ? marked(k).length : 0;
      return '<button data-act="page" data-val="' + k + '" class="' + (page === k ? "on" : "") +
        '" aria-pressed="' + (page === k) + '">' + ic(k) + name + (n ? "<b>" + n + "</b>" : "") + "</button>";
    }).join("");
  }
  function header() {
    const title = multi ? "已选 " + selected.size + " 项" : page === "grid" ? "拾光" : page === "preset" ? "我的预设" : tabs[page];
    $("homeHead").innerHTML = '<img src="apple-touch-icon.png" class="mark" alt=""><div class="title"><h2>' + title +
      "</h2>" + (!multi && page === "grid" ? "<small>LumaCull</small>" : "") + "</div>" +
      (multi ? button("multi", "完成", "gold") :
        (page !== "preset" && all.length ? icon("undo", "撤销", "undo", "", !history.length) +
          icon("add", "添加照片和视频", "add", "gold") : "") + icon("menu", "更多操作", "more"));
  }
  function empty(key, title, detail, action = "") {
    return '<div class="blank">' + ic(key) + "<h2>" + esc(title) + "</h2><p>" + esc(detail) + "</p>" + action + "</div>";
  }
  function home(reset = false) {
    header(); nav();
    const welcome = !all.length && page === "grid", library = page !== "preset" && !welcome;
    $("intro").hidden = !welcome;
    $("tools").innerHTML = "";
    if (library) {
      refreshList();
      const set = group(all), count = set.filter(i => i.type === "photo").length;
      const seg = (k, name, n) => '<button data-act="kind" data-val="' + k + '" class="' + (kind === k ? "on" : "") +
        '" aria-pressed="' + (kind === k) + '">' + name + "<span>" + n + "</span></button>";
      $("tools").innerHTML = '<div class="row"><div class="segment">' + seg("photo", "照片", count) +
        seg("video", "视频", set.length - count) + '</div><div class="grow"></div>' +
        (!multi ? icon("filter", "筛选与排序", "filter", filtered() ? "gold" : "") +
          button("multi", "选择", "soft small", "", "", shown.length ? "" : "disabled") :
          button("mark", "清除标记", "soft small", "", "", selected.size ? "" : "disabled")) + "</div>" +
        (filtered() || page === "reject" && shown.length ? '<div class="note row between">' +
          (filtered() ? button("clearFilter", grouping ? "相似照片 · " + shown.length + " 张" :
            ranked ? "精选前 " + shown.length + " 张" : "重置 · 当前 " + shown.length + " 项", "small gold", "close")
            : '<span class="hint">移出列表不影响原片</span>') +
          (grouping && !multi ? button("alternates", "选择备选", "small soft", "check") : "") +
          (page === "reject" && shown.length ? button("review", "移出" + (multi ? "所选" : "列表"), "reject small", "",
            "", multi && !selected.size ? "disabled" : "") : "") + "</div>" : "");
    } else shown = [];
    $("grid").hidden = !library || !shown.length;
    $("shelf").hidden = welcome || !!shown.length;
    if (reset) { $("grid").scrollTop = 0; $("shelf").scrollTop = 0; }
    if (page === "preset") presetShelf();
    else if (library && !shown.length) {
      $("shelf").innerHTML = filtered() ? empty("filter", "没有符合条件的素材", "请调整筛选条件或切换分类", button("clearFilter", "全部显示", "soft"))
        : page === "grid" ? empty(kind, kind === "photo" ? "还没有照片" : "还没有视频", "继续导入素材，或切换上方分类", button("add", "添加素材", "primary", "add"))
        : empty(page, "暂无" + tabs[page] + (kind === "photo" ? "照片" : "视频"), page === "pick" ? "浏览时点按「保留」，方便集中调色导出。" :
          "标记为待复核的素材会集中在这里。", button("page", "浏览素材", "soft", "", "grid"));
    }
    layout(true);
  }

  // The virtual grid never mounts more than the viewport and a few spare rows.
  const tiles = new Map(), thumbs = new Map(), queued = new Map(), running = new Set();
  const scroll = $("grid"), host = $("tiles");
  let columns = 3, pitch = 0, painting = 0;
  function scoreLabel(item) {
    const group = grouping?.get(item);
    return group ? group.id + " · " + (group.first ? "优选" : "备选") : ranked ? item.score + " 分" : "";
  }
  function stopThumbs() {
    for (const src of thumbs.values()) if (src) URL.revokeObjectURL(src);
    thumbs.clear(); queued.clear();
  }
  function paintTile(el, item, source) {
    const has = selected.has(item), video = item.type === "video";
    el.className = "tile" + (has ? " selected" : "");
    el.setAttribute("aria-label", nameOf(item) + (ranked ? " " + scoreLabel(item) : "") + (item.flag ? " " + tabs[item.flag] : "") +
      (item.stars ? " " + item.stars + " 星" : ""));
    if (multi) el.setAttribute("aria-pressed", has);
    const chip = video ? ic("video") + clock(item.duration) :
      item.raw ? item.files.length === 2 ? "RAW +" : "RAW" : "";
    el.innerHTML = (source ? '<img draggable="false" alt="" src="' + esc(source) + '">' :
      '<span class="fallback">' + ic(item.type) + (source === null ? esc(M.ext(item.file).toUpperCase()) : "") + "</span>") +
      (chip ? '<span class="chip">' + chip + "</span>" : "") +
      (item.flag ? '<span class="flag ' + item.flag + '">' + ic(item.flag) + "</span>" : "") +
      (ranked ? '<span class="score ' + (grouping?.get(item)?.first ? "pick" : "") + '">' + scoreLabel(item) + "</span>" : "") +
      (item.stars ? '<span class="badge">' + ic("star") + item.stars + "</span>" : "") +
      (multi ? '<span class="circle">' + (has ? ic("check") : "") + "</span>" : "");
  }
  function queue() {
    if (viewer || editor || busy) return;
    while (running.size < 2 && queued.size) {
      const item = queued.keys().next().value;
      queued.delete(item);
      if (running.has(item) || !tiles.has(item)) continue;
      running.add(item);
      thumb(item).finally(() => { running.delete(item); queue(); });
    }
  }
  async function thumb(item) {
    let image, src = null;
    try {
      image = await M.photo(item, 324);
      src = URL.createObjectURL(await M.jpg(image, 83));
    } catch { /* individual files can lack a supported preview */ }
    finally { M.free(image); }
    if (!tiles.has(item)) { if (src) URL.revokeObjectURL(src); return; }
    thumbs.set(item, src);
    paintTile(tiles.get(item), item, src);
    for (const [key, url] of thumbs) {
      if (thumbs.size <= 108) break;
      if (!tiles.has(key)) { thumbs.delete(key); if (url) URL.revokeObjectURL(url); }
    }
  }
  function paint() {
    painting = 0;
    if (scroll.hidden || !pitch || !shown.length) return;
    const first = Math.max(0, Math.floor(scroll.scrollTop / pitch) - 2) * columns;
    const end = (Math.ceil((scroll.scrollTop + scroll.clientHeight) / pitch) + 2) * columns;
    const visible = new Set(shown.slice(first, end));
    for (const [item, el] of tiles) {
      if (visible.has(item)) continue;
      el.remove(); tiles.delete(item); queued.delete(item);
    }
    let i = first;
    for (const item of visible) {
      const index = i++;
      if (tiles.has(item)) continue;
      const el = document.createElement("button");
      el.dataset.act = "view"; el.dataset.val = index;
      el.style.cssText = "left:" + (index % columns * pitch) + "px;top:" + (Math.floor(index / columns) * pitch) +
        "px;width:" + (pitch - 3) + "px;height:" + (pitch - 3) + "px";
      tiles.set(item, el);
      const src = thumbs.get(item);
      paintTile(el, item, src);
      if (src === undefined) queued.set(item, true);
      else { thumbs.delete(item); thumbs.set(item, src); }
      host.append(el);
    }
    queue();
  }
  function layout(reset) {
    const width = scroll.clientWidth;
    const n = Math.max(3, Math.floor(width / 132));
    const next = (width + 3) / n;
    if (reset || next !== pitch) {
      host.replaceChildren(); tiles.clear(); queued.clear(); pitch = next; columns = n;
    }
    host.style.height = Math.ceil(shown.length / n) * pitch + "px";
    paint();
  }
  scroll.onscroll = () => { if (!painting) painting = requestAnimationFrame(paint); };
  new ResizeObserver(() => layout(false)).observe(scroll);
  function updateSelected(item) {
    if (item) {
      if (selected.has(item)) selected.delete(item); else selected.add(item);
      paintTile(tiles.get(item), item, thumbs.get(item));
    } else {
      selected = new Set(selected.size === shown.length ? [] : shown);
      for (const [i, el] of tiles) paintTile(el, i, thumbs.get(i));
    }
    header(); nav();
    for (const button of $("tools").querySelectorAll('[data-act="mark"],[data-act="review"]')) button.disabled = !selected.size;
  }
  function record(change) {
    history.push(change);
    if (history.length > 70) history.shift();
  }
  function mark(flag) {
    const targets = viewer ? [viewer.item] : [...selected];
    if (!targets.length) return;
    const next = viewer && viewer.item.flag === flag ? "" : flag;
    const changed = targets.filter(s => s.flag !== next);
    if (changed.length) {
      record({ list: changed.map(s => [s, s.flag, s.stars]) });
      for (const s of changed) { s.flag = next; remember(s); }
    }
    if (viewer) {
      const advance = next && viewer.index < viewer.list.length - 1;
      if (advance) { step(1); toast("已标为" + tabs[next]); }
      else viewTools();
    } else {
      selected.clear(); multi = false; home();
      toast("已更新 " + changed.length + " 项标记");
    }
  }
  function rate(n) {
    if (!viewer) return;
    const item = viewer.item;
    record({ list: [[item, item.flag, item.stars]] });
    item.stars = n === item.stars ? 0 : n;
    remember(item); viewTools();
  }
  function undo() {
    const last = history.pop();
    if (!last) return;
    if (last.removed) {
      all = [...all, ...last.removed].sort(M.compare);
      for (const s of last.removed) remember(s);
    } else {
      for (const [s, flag, stars] of last.list) {
        s.flag = flag; s.stars = stars; remember(s);
      }
    }
    if (viewer) {
      const index = viewer.list.indexOf(last.list?.[0][0]);
      if (index >= 0 && index !== viewer.index) openView(index);
      else viewTools();
    } else home();
    toast("已撤销上一次操作");
  }
  function review() {
    const items = multi ? [...selected] : shown;
    const count = items.reduce((n, i) => n + i.files.length, 0);
    sheet("移出 " + items.length + " 项待复核素材？",
      hint("包含 " + count + " 个文件。配对的 JPG 和 RAW 会一起移出本次选片列表，相册和文件夹里的原片不会删除。") +
      actions("remove", "确认移出"));
  }
  function remove() {
    if (page !== "reject") return;
    const target = new Set((multi ? [...selected] : shown).filter(s => s.flag === "reject"));
    record({ removed: [...target] });
    all = all.filter(s => !target.has(s));
    for (const item of target) {
      marks.delete(item.id);
      const url = thumbs.get(item);
      if (url) URL.revokeObjectURL(url);
      thumbs.delete(item);
    }
    storeMarks();
    close(); go("reject"); toast("已移出 " + target.size + " 项，可撤销");
  }
  function filterSheet() {
    sheet("筛选与排序",
      field("文件名", '<input id="query" type="search" placeholder="输入关键词" value="' + esc(filters.search) + '">') +
      field("排序", '<select id="sort">' + options([["name", "文件名顺序"], ["time", "最近修改"], ["stars", "星级从高到低"], ["size", "文件从大到小"]], filters.sort) + "</select>") +
      field("星级", '<select id="minStars">' + options([0, 1, 2, 3, 4, 5].map(n => [n, n ? n + " 星及以上" : "全部星级"]), filters.min) + "</select>") +
      (page === "grid" ? check("unmarked", "仅未标记", filters.flag) : "") +
      (kind === "photo" ? check("rawOnly", "包含 RAW", filters.raw) : "") +
      (kind === "photo" && page !== "reject" ? button("rank", "按日期精选照片", "option gold", "spark") : "") +
      (kind === "photo" && page !== "reject" ? button("similar", "查找相似照片", "option gold", "compare") : "") +
      '<div class="row actions">' + button("clearFilter", "重置", "soft") + button("apply", "应用筛选", "primary") + "</div>");
  }
  function menu() {
    sheet("拾光 · LumaCull",
      button("add", "选择照片和视频", "option", "photo") + button("files", "从文件导入 RAW 等素材", "option", "open") +
      (folder.webkitdirectory ? button("folder", "导入文件夹", "option", "grid") : "") +
      (all.some(s => s.type === "photo") ? button("rank", "按日期精选照片", "option", "spark") : "") +
      (all.some(s => s.type === "photo") ? button("similar", "查找相似照片", "option", "compare") : "") +
      (all.length ? button("manifest", "导出标记清单", "option", "list") : "") +
      button("importPreset", "导入预设文件", "option", "preset") +
      button("help", "选片与调色指南", "option", "ask") +
      (all.length ? button("empty", "清空本次列表", "option reject", "close") : "") +
      hint("版本 1.5.1 · 本机处理，无需登录。文件仅在本次打开期间可用，预设和标记保存在本机。"));
  }
  function help() {
    sheet("选片与调色指南", "<h3>01　导入</h3>" +
      hint("同一目录里，同名且唯一的 JPG 或 HEIF 与 RAW 配成一组。优先展示 JPG 或 HEIF，单独的 RAW 尝试读取相机内嵌的预览图。格式支持取决于设备。") +
      "<h3>02　浏览</h3>" + hint("左右滑动切换。向上保留，向下标待复核。再次点按同一星级或标记可取消。外接键盘用 ← → 翻片，A 保留，S 待复核，D 清除标记，0 至 5 评星。") +
      "<h3>03　精选</h3>" + hint("照片筛选中可按日期和明暗、细节得分排序。选中多张照片，可统一调色和添加相框。视频支持浏览和标记。") +
      "<h3>04　导出</h3>" + hint("单张保存为 JPEG，批量打包成 ZIP。预设可通过 JSON 文件在拾光手机和电脑端之间传递。") +
      "<h3>05　把选片结果带回电脑</h3>" +
      hint("点按「更多」→「导出标记清单」，发送 TXT 给电脑。在电脑打开同一原片文件夹，通过「手机选片」的「导入手机选片清单」预览确认。") +
      hint("只导入唯一同名同大小素材的保留和更高星级，不转移待复核。") +
      "<h3>06　隐私</h3>" + hint("不会修改或删除相册原片。相机参数仅读取真实 EXIF，地点由你填写。") +
      hint("本地开源组件 · exifr 7.1.3 · fflate 0.8.2 · MIT"));
  }

  // Viewing keeps a stable sequence so marking does not shift the swipe target.
  const scene = $("scene");
  let viewToken = 0, videoUrl = "";
  function clearView() {
    ++viewToken;
    if (videoUrl) {
      const video = scene.querySelector("video");
      if (video) { video.pause(); video.removeAttribute("src"); video.load(); }
      URL.revokeObjectURL(videoUrl); videoUrl = "";
    }
    M.free(scene.querySelector("canvas"));
    scene.replaceChildren();
  }
  function viewTools() {
    const { item, index, list, raw } = viewer;
    $("viewHead").innerHTML = icon("back", "返回列表", "left") +
      '<div class="title"><strong class="ellipsis">' + esc(item.files.length > 1 ? item.name : item.file.name) +
      '</strong><small class="ellipsis">' + (index + 1) + " / " + list.length +
      (ranked ? " · " + scoreLabel(item) : "") +
      (item.raw && (raw || item.raw === item.file) ? " · RAW 内嵌预览" : item.raw ? " · JPG + RAW" : "") + "</small></div>" +
      (item.files.length > 1 ? button("raw", raw ? "切换 JPG" : "看 RAW", "small soft") : "") +
      icon("undo", "撤销", "undo", "", !history.length) + icon("info", "文件信息", "info");
    $("viewFoot").innerHTML = '<div class="row between">' + icon("prev", "上一张", "left", "", !index) +
      '<div class="row rating">' + [1,2,3,4,5].map(n => button("rate", n + " 星", "icon " +
        (item.stars >= n ? "on" : "subtle"), "star", n, 'aria-pressed="' + (item.stars === n) + '"')).join("") +
      "</div>" + icon("next", "下一张", "right", "", index === list.length - 1) +
      '</div><div class="row actions">' + ["reject", "pick"].map(k =>
        button("mark", tabs[k], "soft " + k + (item.flag === k ? " active" : ""), k, k, 'aria-pressed="' + (item.flag === k) + '"')).join("") +
      (item.type === "photo" ? button("edit", "调色", "primary", "adjust") : "") + "</div>";
  }
  function openView(index, useRaw = false) {
    const list = viewer?.list || shown;
    const item = list[index];
    if (!item) return;
    $("toast").hidden = true;
    clearView();
    const token = viewToken;
    viewer = { list, index, item, raw: useRaw };
    $("library").inert = true;
    $("viewer").hidden = false;
    viewTools();
    if (item.type === "video") {
      const v = document.createElement("video");
      videoUrl = URL.createObjectURL(item.file);
      v.playsInline = true; v.controls = true; v.muted = true; v.autoplay = true;
      v.setAttribute("aria-label", item.file.name);
      v.onerror = () => { if (token === viewToken) scene.innerHTML = hint("设备暂不支持此视频编码，仍可标记和评分"); };
      v.onloadedmetadata = () => {
        item.duration = v.duration;
        item.dimensions = [v.videoWidth, v.videoHeight];
      };
      scene.append(v); v.src = videoUrl;
    } else {
      scene.innerHTML = hint("正在打开照片…");
      M.photo(item, 1920, useRaw).then(c => {
        if (token !== viewToken) { M.free(c); return; }
        c.setAttribute("aria-label", nameOf(item));
        scene.replaceChildren(c);
      }).catch(e => { if (token === viewToken) scene.innerHTML = hint(e.message); });
    }
  }
  function step(amount) { if (viewer) openView(viewer.index + amount); }
  function closeView() {
    const item = viewer.item;
    viewer = null; clearView(); $("viewer").hidden = true; $("library").inert = false;
    home();
    const i = shown.indexOf(item);
    if (i >= 0) {
      const y = Math.floor(i / columns) * pitch;
      if (y < scroll.scrollTop || y + pitch > scroll.scrollTop + scroll.clientHeight)
        scroll.scrollTop = y - (scroll.clientHeight - pitch) / 2;
    }
    queue();
  }
  async function info() {
    const item = viewer.item;
    const meta = await M.info(item);
    if (viewer?.item !== item) return;
    const entries = [
      ...item.files.map(f => [M.ext(f).toUpperCase(), f.name + " · " + bytes(f.size)]),
      ["预览尺寸", item.dimensions?.join(" × ")], ["时长", clock(item.duration)], ["相机品牌", meta.make],
      ["机型", meta.camera], ["镜头", meta.lens], ["焦距", meta.focal], ["光圈", meta.aperture],
      ["快门", meta.shutter], ["感光度", meta.iso], ["拍摄日期", meta.date], ["修改日期", M.localDay(item.file.lastModified)]
    ];
    sheet("文件信息", "<dl>" + entries.filter(([, v]) => v).map(([k, v]) =>
      "<dt>" + esc(k) + "</dt><dd>" + esc(v) + "</dd>").join("") + "</dl>" +
      (item.raw ? hint("RAW 使用相机内嵌的 JPEG 预览，尺寸和色彩可能与显影后的 RAW 不同。") : ""));
  }
  function swipe(node, horizontal, vertical) {
    let origin = null;
    node.addEventListener("touchstart", e => {
      origin = e.touches.length === 1 ? e.touches[0] : null;
    }, { passive: true });
    node.addEventListener("touchcancel", () => { origin = null; });
    node.addEventListener("touchend", e => {
      if (!origin || e.touches.length || window.visualViewport?.scale > 1.02) return;
      const dx = e.changedTouches[0].clientX - origin.clientX, dy = e.changedTouches[0].clientY - origin.clientY;
      origin = null;
      if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy) * 1.35) horizontal(dx < 0 ? 1 : -1);
      else if (vertical && Math.abs(dy) > 90 && Math.abs(dy) > Math.abs(dx) * 1.7 && e.target.tagName !== "VIDEO")
        vertical(dy < 0 ? "pick" : "reject");
    }, { passive: true });
  }
  swipe(scene, step, mark);

  // Colour editing. Only the current preview is full size on screen. Exports decode again.
  const preview = $("preview");
  const unroll = p => {
    const { grade, strength, frame, fields, longEdge, quality } = copy(p);
    return { grade, strength, frame, fields, longEdge, quality };
  };
  const orderedPresets = () => [...presets].sort((a, b) => +b.favorite - +a.favorite);
  const byId = id => presets.find(p => p.id === id);
  const values = (grade, key) => {
    const v = +grade[key].toFixed(2);
    return (v > 0 ? "+" : "") + v + (key === "ev" ? " EV" : "");
  };
  function startEditor(preset) {
    const list = viewer ? [viewer.item] : multi ? shown.filter(s => selected.has(s)) :
      all.filter(i => i.type === "photo" && i.flag !== "reject");
    if (!list.length || list[0].type !== "photo") { toast("请先选择照片"); return; }
    $("toast").hidden = true;
    editor = {
      list: viewer || multi ? list : list.slice(0, 1), index: 0, item: null, raw: !!viewer?.raw,
      settings: preset ? unroll(preset) : R.defaults(), look: preset ? "" : "neutral", saved: preset?.id,
      control: "ev", panel: preset ? "saved" : "look", token: 0, pending: 0
    };
    $("library").inert = true; $("viewer").inert = true;
    $("editor").hidden = false;
    showEditor(0);
  }
  function clearPanel() {
    for (const c of $("editPanel").querySelectorAll("canvas")) M.free(c);
    $("editPanel").replaceChildren();
  }
  function freePreview() {
    const e = editor;
    cancelAnimationFrame(e.pending); e.pending = 0;
    M.free(e.source); M.free(e.image);
    e.source = null; e.image = null; e.comparing = false;
    clearPanel();
    preview.replaceChildren();
  }
  function leaveEditor() {
    freePreview(); editor = null; $("editor").hidden = true;
    $("viewer").inert = false; $("library").inert = !!viewer;
    if (!viewer) home();
    queue();
  }
  function editInfo() {
    const e = editor, n = e.list.length;
    $("editHead").innerHTML = icon("back", "返回", "left") + '<div class="title"><strong class="ellipsis">' +
      esc(e.item.name) + '</strong></div>' + button("savePreset", "存为预设", "small") +
      button("output", n > 1 ? "导出 " + n + " 张" : "导出", "small primary");
    $("editInfo").innerHTML = (n > 1 ? icon("lastEdit", "上一张", "left", "", !e.index) +
      '<small>' + (e.index + 1) + "/" + n + "</small>" + icon("nextEdit", "下一张", "right", "", e.index === n - 1)
        : button("learn", "调色思路", "subtle", "ask")) +
      '<div class="grow"></div>' + button("suggest", "建议", "gold", "spark") +
      '<button id="compare" aria-label="按住查看原图">' + ic("compare") + "按住原图</button>";
    const compare = $("compare");
    compare.onpointerdown = ev => {
      if (!editor?.source) return;
      compare.setPointerCapture(ev.pointerId);
      e.comparing = true; preview.replaceChildren(e.source);
    };
    compare.onpointerup = compare.onlostpointercapture = compare.onpointercancel = () => {
      e.comparing = false; if (e.image && e === editor) preview.replaceChildren(e.image);
    };
    compare.onkeydown = ev => { if (ev.key === " " && e.source) { e.comparing = true; preview.replaceChildren(e.source); } };
    compare.onkeyup = compare.onblur = compare.onpointerup;
    compare.oncontextmenu = ev => ev.preventDefault();
  }
  async function showEditor(index) {
    const e = editor;
    if (!e.list[index]) return;
    freePreview();
    const token = ++e.token;
    e.index = index; e.item = e.list[index];
    editInfo();
    preview.innerHTML = hint("正在准备预览…");
    panel();
    try {
      const m = await M.info(e.item);
      if (e !== editor || e.token !== token) return;
      const src = await M.photo(e.item, 1160, e.raw);
      if (e !== editor || e.token !== token) { M.free(src); return; }
      e.source = src; e.meta = m; e.reading = R.reading(src);
      paintPreview(); panel();
    } catch (err) {
      if (e === editor && e.token === token) preview.innerHTML = hint(err.message);
    }
  }
  function paintPreview() {
    const e = editor;
    if (!e?.source) return;
    e.pending = 0;
    try {
      const c = R.render(e.source, e.settings, e.item, e.meta);
      M.free(e.image); e.image = c;
      c.setAttribute("aria-label", "调色预览");
      if (!e.comparing) preview.replaceChildren(c);
    } catch (err) { toast(err.message); }
  }
  function dirty() {
    if (editor?.source && !editor.pending) editor.pending = requestAnimationFrame(paintPreview);
  }
  function range(id, label, min, max, step, n, display) {
    return '<label class="row range">' + label + '<input id="' + id + '" type="range" min="' + min +
      '" max="' + max + '" step="' + step + '" value="' + n + '" aria-label="' + label + '"><output id="' +
      id + 'Value">' + esc(display) + "</output></label>";
  }
  function samples(type, items) {
    const e = editor, panel = $("editPanel");
    const bar = document.createElement("div"); bar.className = "strip"; bar.id = "samples";
    const thumbSize = Math.max(e.source.width, e.source.height) / 160;
    const c = M.canvas(e.source.width / thumbSize, e.source.height / thumbSize);
    M.context(c).drawImage(e.source, 0, 0, c.width, c.height);
    for (const [id, name, settings, active] of items) {
      const btn = document.createElement("button");
      btn.className = "sample " + type + (active ? " on" : "");
      btn.setAttribute("aria-pressed", active); btn.setAttribute("aria-label", name);
      btn.dataset.act = type; btn.dataset.val = id;
      const thumb = R.render(c, settings, e.item, e.meta);
      const span = document.createElement("span"); span.className = "ellipsis"; span.textContent = name;
      btn.append(thumb, span); bar.append(btn);
    }
    M.free(c); panel.append(bar);
  }
  function panel() {
    const e = editor;
    if (!e) return;
    const p = $("editPanel"), s = e.settings;
    clearPanel();
    const entries = [["look","风格","photo"], ["tune","调节","adjust"], ["frames","边框","frame"], ["saved","预设","preset"]];
    $("editTabs").innerHTML = entries.map(([id,label,key]) =>
      button("panel", label, id === e.panel ? "on" : "", key, id, 'aria-pressed="' + (id === e.panel) + '"')).join("");
    if (!e.source) return;
    if (e.panel === "look") {
      samples("look", looks.map(l => [l.id, l.name, { ...R.defaults(), grade: l.params }, e.look === l.id]));
      p.insertAdjacentHTML("beforeend", range("strength", "强度", 0, 100, 1, s.strength * 100, Math.round(s.strength * 100) + "%"));
      $("strength").oninput = ev => {
        s.strength = +ev.target.value / 100; e.saved = null;
        $("strengthValue").textContent = ev.target.value + "%"; dirty();
      };
    } else if (e.panel === "tune") {
      const [label, lo, hi, step, note] = R.controls[e.control];
      p.innerHTML = '<div class="strip">' + Object.entries(R.controls).map(([id,[name]]) =>
        button("control", name, id === e.control ? "on" : "", "", id)).join("") + "</div>" +
        range("control", label, lo, hi, step, s.grade[e.control], values(s.grade, e.control)) +
        '<div class="row between">' + hint(note) + button("resetControl", "归零", "small gold") + "</div>";
      $("control").oninput = ev => {
        s.grade[e.control] = +ev.target.value;
        $("controlValue").textContent = values(s.grade, e.control);
        e.saved = e.look = null;
        dirty();
      };
    } else if (e.panel === "frames") {
      samples("frame", Object.entries(R.frames).map(([id, [name]]) => [id, name, { ...s, frame: id }, s.frame === id]));
      p.insertAdjacentHTML("beforeend", '<div class="row between">' + button("fields", "参数和文字", "gold", "adjust") +
        '<small class="ellipsis">' + esc([e.meta.camera, e.meta.aperture, e.meta.iso].filter(Boolean).join(" · ") || "手动添加标题或署名") +
        "</small></div>");
    } else {
      if (presets.length) {
        const list = orderedPresets();
        const first = Math.max(0, list.findIndex(p => p.id === e.saved));
        const start = Math.floor(first / 24) * 24;
        samples("saved", list.slice(start, start + 24).map(p => [p.id, p.name, p, e.saved === p.id]));
        p.insertAdjacentHTML("beforeend", '<div class="row between">' + button("choosePreset", "全部预设 · " + presets.length, "gold", "list") +
          button("savePreset", "另存为", "", "add") + "</div>");
      } else {
        p.innerHTML = hint("把调色、边框和导出设置保存为预设，下次一键应用。") +
          '<div class="row">' + button("savePreset", "新建预设", "gold", "add") + button("importPreset", "导入预设", "", "open") + "</div>";
      }
    }
    const active = p.querySelector(".strip .on");
    if (active) active.parentElement.scrollLeft = active.offsetLeft - (active.parentElement.clientWidth - active.clientWidth) / 2;
  }
  function choose(type, value) {
    const e = editor;
    if (!e?.source) return;
    if (type === "saved") {
      const p = byId(value);
      if (!p) return;
      e.settings = unroll(p); e.saved = value; e.look = "";
      close(); panel();
    } else {
      if (type === "look") {
        e.look = value;
        e.settings.grade = copy(looks.find(l => l.id === value).params);
      } else e.settings.frame = value;
      e.saved = null;
      for (const el of $("samples").children) {
        const on = el.dataset.val === value;
        el.classList.toggle("on", on);
        el.setAttribute("aria-pressed", on);
      }
    }
    dirty();
  }
  function fields() {
    const s = editor.settings, f = s.fields;
    sheet("相框内容", hint("只显示文件中已有的拍摄参数。地点和文字由你填写，不读取定位。") +
      '<div class="toggles">' + Object.entries(R.switches).map(([k,label]) => check("f-" + k, label, f[k])).join("") + "</div>" +
      Object.entries(R.custom).map(([k,[label, max]]) =>
        field(label, '<input type="text" id="f-' + k + '" placeholder="可选，最多 ' + max + ' 字" value="' + esc(f[k]) + '">')).join("") +
      (s.frame === "none" ? hint("完成后将启用「相机签名」边框。") : "") + actions("setFields", "完成"));
  }
  function setFields() {
    const next = {};
    for (const k of Object.keys(R.switches)) next[k] = $("f-" + k).checked;
    for (const [k,[label,max]] of Object.entries(R.custom)) {
      next[k] = $("f-" + k).value.trim();
      if ([...next[k]].length > max || /[\x00-\x1f\x7f-\x9f\u2028\u2029]/.test(next[k])) {
        toast(label + "最多 " + max + " 字，请勿换行"); return;
      }
    }
    editor.settings.fields = next;
    if (editor.settings.frame === "none") editor.settings.frame = "signature";
    editor.saved = null; close(); panel(); dirty();
  }
  function suggest(lesson) {
    const e = editor;
    if (!e.source) { toast("请先打开可预览的照片"); return; }
    const l = looks.find(l => l.id === e.look) || looks[0];
    const { grade, reason, bins, tags } = e.reading;
    const rows = g => "<dl>" + Object.entries(g).filter(([, v]) => !!v).map(([k]) =>
      "<dt>" + R.controls[k][0] + "</dt><dd>" + values(g, k) + "</dd>").join("") + "</dl>";
    const max = Math.max(...bins);
    const graph = '<div class="hist" role="img" aria-label="照片亮度直方图，由暗到亮">' +
      bins.map(n => '<i style="height:' + Math.ceil(100 * Math.sqrt(n / max)) + '%"></i>').join("") +
      '</div><small class="row between"><span>暗部</span><span>亮度分布</span><span>亮部</span></small>';
    const score = l => l.tags.filter(t => tags.includes(t)).length;
    const ideas = looks.filter(l => l.id !== e.look && score(l)).sort((a,b) => score(b) - score(a)).slice(0, 3);
    const suggested = '<div class="row ideas">' + ideas.map(l => button("tryLook", l.name, "small soft", "", l.id)).join("") + "</div>";
    sheet(lesson ? l.name + " · 调色思路" : "本机调色建议",
      (lesson ? hint(l.lesson) + "<h3>当前参数</h3>" + rows(e.settings.grade) +
        hint(l.source + " · 拾光原创调色参考") : graph + hint(reason) + rows(grade) +
        "<h3>按明暗与色调推荐</h3>" + suggested +
        hint("点按风格或应用建议会替换当前调色参数，保留边框与输出设置。" +
          (e.list.length > 1 ? "整组将使用这张照片的建议。" : "")) + actions("auto", "应用建议")));
  }
  swipe(preview, amount => showEditor(editor.index + amount));

  // Portable presets use exactly the same versioned JSON schema as the desktop applications.
  function presetShelf() {
    $("shelf").innerHTML = '<div class="row">' + button("importPreset", "导入 JSON", "soft", "open") +
      button("exportPresets", "导出全部", "soft", "export", "", presets.length ? "" : "disabled") + "</div>" +
      (presets.length ? hint("共 " + presets.length + " 个预设 · 点按名称预览，收藏的预设会排在前面。") +
        orderedPresets().map(p => '<div class="row entry">' +
          iconPreset("favorite", p.favorite ? "取消收藏" : "收藏", "heart", p) +
          '<button class="grow use" data-act="preset" data-val="' + p.id + '"><strong class="ellipsis">' + esc(p.name) +
          '</strong><small>' + R.frames[p.frame][0] + " · " + sizeLabel(p.longEdge) + " · JPEG " + p.quality + "</small></button>" +
          iconPreset("presetMenu", "管理 " + p.name, "more", p) + "</div>").join("")
        : empty("preset", "还没有保存的预设", "在调色时点按「存为预设」，或从电脑导入拾光预设文件。", button("page", "选择照片", "soft", "", "grid")));
  }
  function iconPreset(action, label, key, p) {
    return button(action, label, "icon " + (action === "favorite" && p.favorite ? "on" : "subtle"), key, p.id);
  }
  function presetMenu(id) {
    const p = byId(id);
    sheet("管理预设", hint(p.name) + button("preset", "应用到照片", "option", "adjust", id) +
      button("rename", "重命名", "option", "edit", id) + button("exportOne", "导出 JSON", "option", "export", id) +
      button("deletePreset", "删除预设", "option reject", "reject", id));
  }
  function sharePresets(id) {
    const list = id ? [byId(id)] : presets;
    const personal = list.some(p => Object.keys(R.custom).some(k => !!p.fields[k]));
    if (!personal) {
      close(); return save(R.dump(list), "LumaCull-presets.json");
    }
    sheet("导出 " + list.length + " 个预设",
      hint("为保护隐私，默认清空预设中的地点、摄影署名和短标题。本机保存的内容不变。") +
      check("includeText", "在 JSON 中保留这些文字", false) +
      '<div class="row actions">' + button("close", "取消", "soft") +
      button("confirmShare", "导出 JSON", "primary", "", id) + "</div>");
  }
  function savePreset(id = "") {
    const p = byId(id), s = p || editor.settings;
    sheet(p ? "重命名预设" : "存为预设",
      field("名称", '<input id="presetName" type="text" placeholder="输入 1 至 48 个字" value="' + esc(p?.name) + '">') +
      check("favorite", "收藏并置顶", p?.favorite) +
      hint("包含当前调色、边框、文字和导出参数。") +
      field("长边", '<select id="presetSize">' + options(R.sizes.map(n => [n, sizeLabel(n)]), s.longEdge) + "</select>") +
      range("presetQuality", "JPEG 质量", 60, 100, 1, s.quality, s.quality) +
      '<div class="row actions">' + button("close", "取消", "soft") + button("insert", "保存", "primary", "", id) + "</div>");
    $("presetQuality").oninput = ev => $("presetQualityValue").textContent = ev.target.value;
  }
  function insert(id) {
    const name = $("presetName").value.trim();
    if (!name || [...name].length > 48) throw new Error("请填写 1 至 48 个字的名称");
    if (presets.some(p => p.id !== id && p.name.toLowerCase() === name.toLowerCase())) throw new Error("已有同名预设，请换个名称");
    const row = R.validate({ ...unroll(byId(id) || editor.settings), id: id || R.uuid(), name,
      favorite: $("favorite").checked, longEdge: +$("presetSize").value, quality: +$("presetQuality").value });
    storePresets(id ? presets.map(p => p.id === id ? row : p) : [...presets, row]);
    close();
    if (editor) { editor.saved = row.id; editor.settings = unroll(row); panel(); }
    else home();
    toast("已保存「" + name + "」");
  }
  $("presets").onchange = async ev => {
    const file = ev.target.files[0]; ev.target.value = "";
    if (!file) return;
    try {
      if (file.size > 2097152) throw new Error("预设文件不能超过 2 MiB");
      const imported = R.parse(await file.text(), presets);
      storePresets([...presets, ...imported]);
      if (editor) { editor.panel = "saved"; panel(); }
      else go("preset");
      toast("已导入 " + imported.length + " 个预设");
    } catch (err) { toast(err.message); }
  };
  async function save(blob, name) {
    const ok = await window.lumaSave(blob, name);
    if (ok) toast(window.lumaNative ? "已完成导出" : "已请求下载 " + name);
    else toast("已取消导出");
  }

  // Export sequentially and never write back to a source File handle.
  function output() {
    const e = editor, s = e.settings;
    sheet(e.list.length > 1 ? "批量导出 · " + e.list.length + " 张" : "导出 JPEG",
      field("长边", '<select id="edge">' + options(R.sizes.map(n => [n, sizeLabel(n)]), s.longEdge) + "</select>") +
      range("quality", "JPEG 质量", 60, 100, 1, s.quality, s.quality) +
      hint("长边按加边框前的尺寸计算，不放大原图。输出不附带定位或原始 EXIF。" +
        (e.list.some(i => i.raw === i.file) || e.raw ? " 单独的 RAW 使用内嵌预览。" : "")) +
      (e.list.length > 1 ? hint("对所有照片套用相同调色与边框，逐张读取拍摄参数，最后打包为一个 ZIP。") : "") +
      actions("render", e.list.length > 1 ? "导出 ZIP" : "保存图片"));
    $("quality").oninput = ev => $("qualityValue").textContent = ev.target.value;
  }
  function task(title, n) {
    busy = { cancelled: false };
    sheet(title, '<progress id="progress" value="0" max="' + n + '"></progress><p id="status" class="hint"></p>' +
      '<div class="row actions">' + button("cancel", "取消", "soft") + "</div>", true);
    return busy;
  }
  function update(n, text) {
    $("progress").value = n;
    $("status").textContent = text;
  }
  function finish() {
    busy = null; close(); queue();
  }
  function jpegName(item, taken) {
    const stem = [...item.name.normalize("NFC").replace(/[\x00-\x1f\\/:*?"<>|\x7f]/g, "_")
      .replace(/^[. ]+/, "").trim()].slice(0, 53).join("") || "Photo";
    let suffix = 1, name;
    do { name = stem + "-Luma" + (suffix === 1 ? "" : "-" + suffix) + ".jpg"; suffix++; }
    while (taken.has(name.toLowerCase()));
    taken.add(name.toLowerCase());
    return name;
  }
  async function renderExport() {
    const e = editor, s = e.settings, n = e.list.length;
    s.longEdge = +$("edge").value; s.quality = +$("quality").value;
    const job = task("正在生成 JPEG", n);
    const used = new Set(), failed = [];
    let single, name, ready = 0, total = 0, firstError;
    try {
      const zip = n > 1 ? M.archive() : null;
      for (const item of e.list) {
        if (job.cancelled) break;
        update(ready + failed.length, (ready + failed.length + 1) + " / " + n + " · " + item.file.name);
        await tick();
        let input, result, blob;
        try {
          const meta = await M.info(item);
          input = await M.photo(item, s.longEdge, e.raw);
          if (job.cancelled) break;
          result = R.render(input, s, item, meta, true);
          blob = await M.jpg(result, s.quality);
        } catch (err) {
          failed.push(item.file.name);
          firstError ||= err.message;
          continue;
        } finally { M.free(input); M.free(result); }
        if (job.cancelled) break;
        total += blob.size;
        if (zip && total > 512 * 1048576) throw new Error("压缩包超过 512 MB，请分批导出或选择较小尺寸");
        name = jpegName(item, used);
        if (zip) await zip.add(name, blob);
        else single = blob;
        ready++;
      }
      if (job.cancelled) { finish(); toast("已取消导出"); return; }
      if (!ready) throw new Error(firstError || "没有能够导出的照片");
      const data = zip ? zip.finish() : single;
      name = zip ? "LumaCull-" + ready + ".zip" : name;
      update(n, "正在保存 " + bytes(data.size) + "…");
      $("sheet").querySelector('[data-act="cancel"]').disabled = true;
      const saved = await window.lumaSave(data, name);
      finish();
      if (failed.length) {
        sheet(saved ? "已导出 " + ready + " 张" : "已取消保存",
          hint(failed.length + " 张未能生成，" + firstError) + hint(failed.slice(0, 8).join("、")));
      } else toast(saved ? (window.lumaNative ? "已导出 " + ready + " 张" : "已请求下载 " + name) : "已取消保存");
    } catch (err) {
      finish(); sheet("未能导出", hint(err.message) + actions("output", "调整设置"));
    }
  }
  async function manifest() {
    const lines = all.flatMap(i => i.files.map(f => [f.webkitRelativePath || f.name, tabs[i.flag] || "未标记", i.stars,
      i.type === "photo" ? "照片" : "视频", f.size].map(s => String(s).replace(/[\t\n\r]/g, " ")).join("\t")));
    const blob = new Blob(["\ufeff文件名\t标记\t星级\t类型\t字节数\r\n" + lines.join("\r\n")], { type: "text/plain" });
    await save(blob, "LumaCull-list.txt");
  }

  // Local, explainable screening. Never change picks or rejects based on scores alone.
  function rankSheet(similar) {
    sheet(similar ? "查找相似照片" : "按日期精选", hint(similar ?
      "按构图和色彩寻找相近照片。每组优先保留你已标记或星级较高的照片，再按亮度和细节推荐。仅供核对，不会自动更改标记。" :
      "在全部未标为待复核的照片中，按亮度分布、细节和反差从高到低挑选。仅提供参考，不改变已有标记。") +
      field("日期", '<input type="date" id="day">') + hint("留空表示全部日期。优先使用拍摄日期，缺少时按文件修改日期。") +
      (similar ? hint("不分析待复核的照片。「选择备选」会跳过已保留或已评星的照片。") :
        field("前几张", '<input type="number" id="count" min="1" max="500" value="10" inputmode="numeric">')) +
      actions(similar ? "startSimilar" : "startRank", similar ? "开始比对" : "开始精选"));
  }
  async function rank(similar) {
    const day = $("day").value, count = similar ? 1 : +$("count").value;
    if (!Number.isInteger(count) || count < 1 || count > 500) throw new Error("请输入 1 至 500 之间的整数");
    const items = all.filter(i => i.type === "photo" && i.flag !== "reject"), list = [];
    if (!items.length) throw new Error("没有符合条件的照片");
    const job = task("正在本机分析", items.length);
    let skipped = 0;
    try {
      for (const [i, item] of items.entries()) {
        if (job.cancelled) break;
        update(i, (i + 1) + " / " + items.length + " · " + item.file.name);
        if (!(i % 10)) await tick();
        let img;
        try {
          if (day && ((await M.info(item)).date || M.localDay(item.file.lastModified)) !== day) continue;
          if (item.score == null || !item.fingerprint) {
            img = await M.photo(item, 300);
            item.score = R.reading(img).quality;
            item.fingerprint = R.fingerprint(img);
          }
          list.push(item);
        } catch { skipped++; }
        finally { M.free(img); }
      }
    } finally { finish(); }
    if (job.cancelled) { toast("已停止分析"); return; }
    if (!list.length) { toast("没有找到可分析的照片"); return; }
    let message;
    if (similar) {
      const groups = R.similarGroups(list);
      if (!groups.length) { toast("没有找到明显相似的照片"); return; }
      grouping = new Map();
      groups.forEach((group, i) => group.forEach((item, j) => grouping.set(item, { id: i + 1, first: !j })));
      ranked = groups.flat();
      message = "找到 " + groups.length + " 组相似照片";
    } else {
      grouping = null;
      ranked = list.sort((a, b) => b.score - a.score || M.compare(a, b)).slice(0, count);
      message = "已按得分展示前 " + ranked.length + " 张";
    }
    page = "grid"; kind = "photo"; filters = cleanFilters(); multi = false; selected.clear();
    home(true);
    toast(message + (skipped ? "，跳过 " + skipped + " 张" : ""));
  }

  window.lumaBack = () => {
    if (busy) { busy.cancelled = true; return true; }
    if ($("sheet").open) close();
    else if (editor) leaveEditor();
    else if (viewer) closeView();
    else if (multi) { multi = false; selected.clear(); home(); }
    else if (filtered()) go(page, kind);
    else if (page !== "grid") go("grid");
    else return false;
    return true;
  };
  async function handle(action, value) {
    switch (action) {
      case "close": close(); break;
      case "back": window.lumaBack(); break;
      case "cancel": if (busy) busy.cancelled = true; break;
      case "menu": menu(); break;
      case "help": help(); break;
      case "add": case "files": case "folder":
        close();
        (action === "folder" ? folder : action === "files" ? $("files") : $("picker")).click();
        break;
      case "filter": filterSheet(); break;
      case "apply":
        filters = { search: $("query").value.trim(), sort: $("sort").value, min: +$("minStars").value,
          flag: !!$("unmarked")?.checked, raw: !!$("rawOnly")?.checked };
        ranked = null; grouping = null; close(); home(true); break;
      case "rank": case "similar": rankSheet(action === "similar"); break;
      case "startRank": case "startSimilar": await rank(action === "startSimilar"); break;
      case "alternates":
        selected = new Set(shown.filter(s => !s.stars && !s.flag && grouping?.get(s)?.first === false));
        if (!selected.size) toast("备选照片已有标记或星级，请手动选择");
        else { multi = true; home(); }
        break;
      case "clearFilter": close(); go(page, kind); break;
      case "page": go(value); break;
      case "kind": go(page, value); break;
      case "multi": multi = !multi; selected.clear(); home(); break;
      case "view": if (multi) updateSelected(shown[+value]); else openView(+value); break;
      case "all": updateSelected(); break;
      case "mark": mark(value); break;
      case "undo": undo(); break;
      case "rate": rate(+value); break;
      case "prev": step(-1); break;
      case "next": step(1); break;
      case "raw": openView(viewer.index, !viewer.raw); break;
      case "info": await info(); break;
      case "review": review(); break;
      case "remove": remove(); break;
      case "manifest": close(); await manifest(); break;
      case "empty": sheet("清空本次列表？", hint("将释放本次导入的照片和视频。相册原片、已保存的预设和标记不受影响。") + actions("clear", "清空列表")); break;
      case "clear":
        all = []; history = []; stopThumbs(); close(); go("grid"); break;
      case "edit": startEditor(); break;
      case "lastEdit": showEditor(editor.index - 1); break;
      case "nextEdit": showEditor(editor.index + 1); break;
      case "panel": editor.panel = value; panel(); break;
      case "look": case "frame": case "saved": choose(action, value); break;
      case "control": editor.control = value; panel(); break;
      case "resetControl":
        editor.settings.grade[editor.control] = 0; editor.saved = editor.look = null; panel(); dirty(); break;
      case "learn": case "suggest": suggest(action === "learn"); break;
      case "tryLook":
        editor.panel = "look"; editor.look = value; editor.saved = null;
        editor.settings.grade = copy(looks.find(l => l.id === value).params);
        editor.settings.strength = 1;
        close(); panel(); dirty(); break;
      case "auto":
        editor.settings.grade = copy(editor.reading.grade); editor.settings.strength = 1;
        editor.saved = editor.look = null; editor.panel = "tune"; close(); panel(); dirty(); break;
      case "fields": fields(); break;
      case "setFields": setFields(); break;
      case "savePreset": savePreset(); break;
      case "insert": insert(value); break;
      case "favorite":
        storePresets(presets.map(p => p.id === value ? { ...p, favorite: !p.favorite } : p));
        presetShelf(); break;
      case "presetMenu": presetMenu(value); break;
      case "rename": savePreset(value); break;
      case "preset":
        close();
        if (!all.some(i => i.type === "photo" && i.flag !== "reject")) {
          sheet("需要一张照片", hint("请先导入照片，或取消已有照片的待复核标记，再应用预设。") + button("add", "选择照片", "primary", "add"));
        } else startEditor(byId(value));
        break;
      case "deletePreset":
        sheet("删除这个预设？", hint("「" + byId(value).name + "」将从本机移除。") +
          '<div class="row actions">' + button("close", "取消", "soft") + button("delete", "确认删除", "reject soft", "", value) + "</div>");
        break;
      case "delete":
        storePresets(presets.filter(p => p.id !== value)); close(); presetShelf(); break;
      case "choosePreset":
        sheet("选择预设", orderedPresets().map(p => button("saved", p.name, "option", p.favorite ? "heart" : "preset", p.id)).join(""));
        break;
      case "importPreset": close(); $("presets").click(); break;
      case "exportPresets": case "exportOne": await sharePresets(value); break;
      case "confirmShare": {
        const list = copy(value ? [byId(value)] : presets);
        if (!$("includeText").checked) for (const p of list) for (const key of Object.keys(R.custom)) p.fields[key] = "";
        close(); await save(R.dump(list), "LumaCull-presets.json"); break;
      }
      case "output": output(); break;
      case "render": await renderExport(); break;
    }
  }
  document.addEventListener("click", ev => {
    const button = ev.target.closest("button[data-act]");
    if (!button || button.disabled) return;
    handle(button.dataset.act, button.dataset.val || "").catch(err => toast(err.message || "操作未完成，请重试"));
  });
  const flagKeys = { a: "pick", s: "reject", d: "", p: "pick", x: "reject", u: "" };
  document.addEventListener("keydown", ev => {
    if (ev.isComposing || ev.target.isContentEditable || $("sheet").open || ["INPUT", "SELECT", "TEXTAREA"].includes(ev.target.tagName)) return;
    if (ev.key === "Escape") { window.lumaBack(); return; }
    if ((ev.metaKey || ev.ctrlKey) && ev.key.toLowerCase() === "z" && !editor) {
      ev.preventDefault(); undo(); return;
    }
    if (editor && ["ArrowLeft", "ArrowRight"].includes(ev.key)) {
      showEditor(editor.index + (ev.key === "ArrowRight" ? 1 : -1)); return;
    }
    if (!viewer || editor || ev.altKey || ev.ctrlKey || ev.metaKey) return;
    const k = ev.key.toLowerCase();
    if (k === "arrowright" || k === "arrowleft") step(k === "arrowright" ? 1 : -1);
    else if (!ev.repeat && !ev.shiftKey && Object.hasOwn(flagKeys, k)) mark(flagKeys[k]);
    else if (/^[0-5]$/.test(k)) rate(+k);
  });
  home(true);
})();
