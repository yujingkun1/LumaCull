/**
 * Browser acceptance for the mobile UI. Run with Playwright and its browser
 * binaries installed, e.g. node qa/mobile_ui.cjs webkit chromium
 * Optional CHROMIUM_EXECUTABLE_PATH selects an existing Chromium binary.
 * All images are generated in memory. Only repository web assets are served.
 */
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const playwright = require("playwright");

const assets = path.join(__dirname, "..", "mobile", "web");
const mime = {
  ".html": "text/html", ".js": "text/javascript", ".css": "text/css",
  ".webmanifest": "application/manifest+json", ".png": "image/png",
};
const server = http.createServer((request, response) => {
  const name = new URL(request.url, "http://127.0.0.1").pathname.slice(1) || "index.html";
  const file = path.join(assets, name);
  if (!/^(vendor\/)?[\w.-]+$/.test(name) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    response.writeHead(404).end();
    return;
  }
  response.writeHead(200, { "Content-Type": mime[path.extname(name)] || "text/plain" });
  fs.createReadStream(file).pipe(response);
});

async function check(engine) {
  const config = {};
  if (engine === "chromium" && process.env.CHROMIUM_EXECUTABLE_PATH) {
    config.executablePath = process.env.CHROMIUM_EXECUTABLE_PATH;
  }
  const browser = await playwright[engine].launch(config);
  try {
    const device = engine === "webkit" ? "iPhone 13" : "Pixel 7";
    const context = await browser.newContext({ ...playwright.devices[device], acceptDownloads: true });
    const page = await context.newPage();
    const origin = "http://127.0.0.1:" + server.address().port;
    const errors = [];
    page.setDefaultTimeout(12000);
    page.on("pageerror", err => errors.push(err.message));
    page.on("request", req => {
      if (/^https?:/.test(req.url()) && new URL(req.url()).origin !== origin) errors.push(req.url());
    });
    const el = selector => page.locator(selector);
    const tap = (area, act, value) => {
      const match = value == null ? "" : '[data-val="' + value + '"]';
      return el("#" + area + ' [data-act="' + act + '"]' + match).tap();
    };
    async function download(action) {
      const [file] = await Promise.all([page.waitForEvent("download"), action()]);
      assert.equal(await file.failure(), null);
      return fs.readFileSync(await file.path());
    }
    const readLibrary = () => page.evaluate(() => JSON.parse(localStorage.getItem("lumacull.presets.v1") || "[]"));
    await page.goto(origin);
    await el("#nav button").first().waitFor();
    const jpg = await page.evaluate(() => {
      const c = document.createElement("canvas");
      c.width = 1440;
      c.height = 960;
      const ctx = c.getContext("2d");
      const fill = ctx.createLinearGradient(0, 0, 1440, 960);
      fill.addColorStop(0, "#436485");
      fill.addColorStop(1, "#ffdf79");
      ctx.fillStyle = fill;
      ctx.fillRect(0, 0, c.width, c.height);
      return c.toDataURL("image/jpeg", .98).split(",")[1];
    });
    const files = [10, 2, 3, 12, 11].map(i => ({
      name: "旅行_" + i + ".JPG", mimeType: "image/jpeg", buffer: Buffer.from(jpg, "base64"),
    }));
    files.push({ name: "旅行_2.NEF", mimeType: "application/octet-stream", buffer: Buffer.from("synthetic") });
    const importPhotos = async () => {
      await el("#files").setInputFiles(files);
      await el(".tile img").first().waitFor();
    };
    await importPhotos();
    const names = await el(".tile").evaluateAll(nodes => nodes.map(n => n.getAttribute("aria-label")));
    assert.equal(names.length, 5);
    assert(names[0].includes("旅行_2") && names[0].includes("RAW") && names[2].includes("旅行_10"));

    await tap("tiles", "view", 0);
    await el("#scene canvas").waitFor();
    await tap("viewFoot", "rate", 4);
    await page.keyboard.down("a");
    await page.keyboard.down("a"); // Auto-repeat must not mark the next frame.
    await page.keyboard.up("a");
    assert((await el("#viewHead").innerText()).includes("旅行_3"));
    await page.keyboard.press("ArrowLeft");
    await el('#viewFoot [data-act="mark"][data-val="pick"][aria-pressed="true"]').waitFor();
    await page.keyboard.press("d");
    assert.equal(await el('#viewFoot [data-act="mark"][aria-pressed="true"]').count(), 0);
    await page.keyboard.press("s");
    assert((await el("#viewHead").innerText()).includes("旅行_3"));
    await tap("viewHead", "back");
    await tap("nav", "page", "reject");
    await tap("tools", "review");
    assert((await el("#sheet").innerText()).includes("2 个文件"));
    await tap("sheet", "remove");
    await tap("homeHead", "undo");
    assert.equal(await el(".tile").count(), 1);
    await tap("homeHead", "menu");
    const manifest = (await download(() => tap("sheet", "manifest"))).toString("utf8");
    for (const format of ["JPG", "NEF"]) assert(manifest.includes("旅行_2." + format + "\t待复核\t4"));

    // All five items are visually identical. Keep the earlier reject out of
    // the group, and protect the pick and the five-star shot from bulk actions.
    await tap("nav", "page", "grid");
    await tap("tiles", "view", 1);
    await tap("viewFoot", "mark", "pick");
    await tap("viewFoot", "rate", 5);
    await tap("viewHead", "back");
    await tap("tools", "filter");
    await tap("sheet", "similar");
    await tap("sheet", "startSimilar");
    await tap("tools", "alternates");
    assert.equal(await el(".tile").count(), 4);
    const selected = await el(".tile.selected").evaluateAll(nodes => nodes.map(n => n.getAttribute("aria-label")));
    assert.equal(selected.length, 2);
    for (const number of [11, 12]) assert(selected.some(label => label.includes("旅行_" + number + ".")));
    await tap("homeHead", "multi");

    await tap("nav", "page", "preset");
    const example = JSON.parse(fs.readFileSync(path.join(__dirname, "presets.json"), "utf8"));
    const sample = example.presets[0];
    sample.fields.caption = "河畔 · 试片";
    sample.longEdge = 1080;
    const upload = payload => el("#presets").setInputFiles({
      name: "测试.json", mimeType: "application/json", buffer: Buffer.from(JSON.stringify(payload)),
    });
    await upload(example);
    await el("#shelf .entry").waitFor();
    const [saved] = await readLibrary();
    assert.notEqual(saved.id.toLowerCase(), sample.id.toLowerCase());
    assert.deepEqual({ ...saved, id: sample.id }, sample);
    await upload({ ...example, presets: [sample, { ...sample, quality: 101 }] });
    await el("#toast").filter({ hasText: "未保存" }).waitFor();
    assert.deepEqual(await readLibrary(), [saved]);
    await tap("shelf", "exportPresets");
    assert.equal(await el("#includeText").isChecked(), false);
    const hidden = JSON.parse(await download(() => tap("sheet", "confirmShare")));
    assert.equal(hidden.presets[0].fields.caption, "");
    assert.deepEqual(await readLibrary(), [saved]);

    await tap("nav", "page", "grid");
    await tap("tools", "multi");
    for (const i of [1, 2]) await tap("tiles", "view", i);
    await tap("nav", "edit");
    await el("#preview canvas").waitFor();
    await tap("editTabs", "panel", "saved");
    await tap("editPanel", "saved", saved.id);
    await tap("editHead", "output");
    assert.equal(await el("#edge").inputValue(), "1080");
    const zip = await download(() => tap("sheet", "render"));
    const copies = await page.evaluate(async data => {
      const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
      const files = window.fflate.unzipSync(bytes);
      const sizes = {};
      for (const [name, raw] of Object.entries(files)) {
        const img = new Image();
        img.src = URL.createObjectURL(new Blob([raw], { type: "image/jpeg" }));
        try {
          await img.decode();
          sizes[name] = [img.naturalWidth, img.naturalHeight];
        } finally {
          URL.revokeObjectURL(img.src);
        }
      }
      return sizes;
    }, zip.toString("base64"));
    assert.equal(Object.keys(copies).length, 2);
    for (const [w, h] of Object.values(copies)) assert(w === 1080 && h > 720);

    await page.waitForFunction(() => navigator.serviceWorker.controller != null);
    await context.setOffline(true);
    await page.reload();
    await el("#nav button").first().waitFor();
    assert.deepEqual(await readLibrary(), [saved]);
    await importPhotos();
    assert.deepEqual(errors, []);
    console.log(engine + " passed pairing, review, undo, manifest, similar photos, presets, ZIP and offline restart");
  } finally {
    await browser.close();
  }
}

async function run() {
  const engines = process.argv.length > 2 ? process.argv.slice(2) : ["webkit", "chromium"];
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  try {
    for (const engine of engines) await check(engine);
  } finally {
    server.close();
  }
}
run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
