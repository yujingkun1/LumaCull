/**
 * Run through qa/live_e2e.py. The URL comes only from an app-generated QR
 * decoded against the disposable test desktop. Only requests to its loopback
 * origin are allowed. The real UI, background poll and desktop actions run.
 */
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const playwright = require("playwright");

const root = process.argv[2];
const base = new URL(fs.readFileSync(path.join(root, "scanned-url.txt"), "utf8").trim());
assert.equal(base.protocol, "http:");
assert.equal(base.hostname, "127.0.0.1");
assert(base.port && base.pathname.endsWith("/"));

async function command(action) {
  const file = path.join(root, "command.txt");
  assert(!fs.existsSync(file));
  fs.writeFileSync(file + ".new", action);
  fs.renameSync(file + ".new", file);
  for (let i = 0; i < 200; i++) {
    if (!fs.existsSync(file)) return;
    await delay(40);
  }
  throw new Error("Desktop did not complete " + action);
}

async function withBrowser(engine, run) {
  const options = {};
  if (engine === "chromium") {
    const executable = process.env.CHROMIUM_EXECUTABLE_PATH || process.env.CHEAD;
    if (executable) options.executablePath = executable;
  }
  const browser = await playwright[engine].launch(options);
  try {
    const device = engine === "webkit" ? "iPhone 13" : "Pixel 7";
    const context = await browser.newContext({ ...playwright.devices[device], serviceWorkers: "block" });
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const errors = [];
    page.on("pageerror", e => errors.push(e.message));
    await page.route("**/*", route => {
      const url = new URL(route.request().url());
      if (url.origin === base.origin) return route.continue();
      errors.push("A request left the test origin");
      return route.abort();
    });
    await run({ context, page });
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}

async function check(engine) {
  await withBrowser(engine, async ({ page, context }) => {
    const find = selector => page.locator(selector);
    const tile = id => find('.tile[data-id="' + id + '"]');
    const action = (name, value) => find('[data-act="' + name + '"]' +
        (value === undefined ? "" : '[data-val="' + value + '"]') + ':visible');
    const tap = (name, value) => action(name, value).tap();
    const ready = () => find('#sync[data-state="ready"]').waitFor();
    const waitPreview = () => page.waitForFunction(() => {
      const image = document.querySelector("#scene img");
      return image && image.complete && image.naturalHeight > 1000;
    });
    async function record(id, flag, stars) {
      const response = await context.request.get(new URL("catalog", base).href);
      assert(response.ok());
      const item = (await response.json()).items[id];
      assert.deepEqual([item.flag, item.stars], [flag, stars]);
    }
    async function mark(name, value, code = 200) {
      const [response] = await Promise.all([
        page.waitForResponse(r => r.request().method() === "POST" && r.url().includes("/mark/")),
        tap(name, value),
      ]);
      assert.equal(response.status(), code);
      if (code === 200) await ready();
    }

    await page.goto(base.href);
    await ready();
    assert.equal(await find("#photos").innerText(), "3");
    assert.equal(await find("#videos").innerText(), "1");
    assert.equal(await find(".tile").count(), 3);
    await find('.tile.paired[data-id="1"]').waitFor();
    await page.waitForFunction(() => [...document.querySelectorAll(".tile img")].filter(i => i.naturalWidth).length === 3);
    await tap("filter");
    await find("#paired").check();
    await tap("apply");
    assert.equal(await find(".tile").count(), 1);
    await tile(1).waitFor();
    await tap("reset");
    await tile(1).tap();
    await waitPreview();
    const portrait = page.viewportSize();
    await page.setViewportSize({width:568,height:320});
    await page.waitForFunction(() => {
      const photo = document.querySelector("#scene").getBoundingClientRect();
      const controls = document.querySelector("#flags").getBoundingClientRect();
      return photo.height >= 210 && photo.width >= 245 && photo.right <= controls.left + 1 &&
        controls.right <= innerWidth && controls.bottom <= innerHeight;
    });
    await page.setViewportSize(portrait);
    assert((await find("#safe").innerText()).includes("电脑确认"));
    assert((await find("#title").innerText()).includes("DSC_2"));
    await tap("prev");
    await find("#title").filter({ hasText: "DSC_1." }).waitFor();
    await tap("next");
    await find("#title").filter({ hasText: "DSC_2" }).waitFor();
    await mark("rate", 4);
    async function flagKey(key, flag) {
      const [response] = await Promise.all([
        page.waitForResponse(r => r.request().method() === "POST" && r.url().includes("/mark/")),
        page.keyboard.press(key),
      ]);
      assert.equal(response.status(), 200);
      await ready();
      await record(1, flag, 4);
    }
    await page.keyboard.press("Shift+s");
    await page.keyboard.press("Control+a");
    await flagKey("a", "pick");
    await find("#title").filter({ hasText: "DSC_10" }).waitFor();
    await page.keyboard.press("ArrowLeft");
    await flagKey("d", "none");
    await flagKey("s", "reject");
    await record(1, "reject", 4);
    await find("#title").filter({ hasText: "DSC_10" }).waitFor();
    await tap("back");
    await tap("scope", "reject");
    await tile(1).waitFor();
    assert.equal(await find(".tile").count(), 1);
    await command("undo");
    await tile(1).waitFor({ state: "hidden" });
    await record(1, "none", 4);
    await tap("scope", "all");
    await tile(1).tap();
    await mark("mark", "pick");
    await record(1, "pick", 4);
    await mark("undo");
    await record(1, "none", 4);
    console.log(engine, "passed pairing, filter, navigation, ratings, reject, phone and desktop undo");

    await tap("back");
    await tile(1).tap();
    await waitPreview();
    // Insert a real desktop edit between the user's touch and POST delivery.
    // A stale phone selection must yield to the newer desktop decision.
    await page.route("**/mark/1/flag/none/pick", async route => {
      await command("flag 1 reject");
      await route.continue();
    }, { times: 1 });
    await mark("mark", "pick", 409);
    await ready();
    await record(1, "reject", 4);
    await action("mark", "reject").and(find('[aria-pressed="true"]')).waitFor();
    await command("review");
    try {
      await mark("rate", 2, 423);
      await record(1, "reject", 4);
    } finally {
      await command("cancel");
    }
    await ready();
    await waitPreview();
    await context.setOffline(true);
    await find('#sync[data-state="offline"]').waitFor();
    await find("#notice").waitFor();
    await find("#lockout").waitFor();
    assert(await find("#viewer").isHidden() && await find("#library").isHidden());
    assert.equal(await find("#tiles img, #scene img, #scene video").count(), 0);
    assert.equal(await find("#flags button:enabled, #rating [data-act=rate]:enabled").count(), 0);
    await command("stars 1 3");
    await context.setOffline(false);
    await ready();
    await waitPreview();
    assert(await find("#lockout").isHidden());
    await record(1, "reject", 3);
    await action("rate", 3).and(find('[aria-pressed="true"]')).waitFor();
    await mark("rate", 5);
    await record(1, "reject", 5);

    // A dropped POST must not be replayed over a decision from the desktop.
    await page.route("**/mark/1/stars/5/2", route => route.abort(), { times: 1 });
    await tap("rate", 2);
    await find("#lockout").waitFor();
    await command("stars 1 4");
    await ready();
    await action("rate", 4).and(find('[aria-pressed="true"]')).waitFor();
    await record(1, "reject", 4);
    await tap("back");
    await tap("scope", "reject");
    assert.equal(await find(".tile").count(), 1);
    await tile(1).waitFor();
    console.log(engine, "passed stale conflict, desktop confirmation lock, offline controls, reconnection and dropped edits");

    await tap("scope", "all");
    await tap("kind", "video");
    await tile(3).tap();
    await find("#scene video").waitFor();
    const playable = await find("#scene video").evaluate(v => v.canPlayType('video/mp4; codecs="avc1.42E01E"'));
    if (playable && fs.existsSync(path.join(root, "h264"))) {
      await find("#scene video").evaluate(async video => {
        video.muted = true;
        await video.play();
        video.currentTime = 1;
      });
      await page.waitForFunction(() => document.querySelector("#scene video")?.currentTime > 1.05);
      console.log(engine, "passed H.264 playback and seek");
    } else {
      console.log(engine, "did not advertise H.264 decoding or fixture used MPEG-4");
    }
    await mark("rate", 2);
    await record(3, "none", 2);
    await tap("back");
    await command("stars 3 0");
    await command("flag 1 none");
    await command("stars 1 0");
    await record(1, "none", 0);
  });
}

// Keep both devices connected. The last item starts off screen and must only
// be loaded after scrolling. Report timings without machine-specific limits.
async function openLarge(page, engine) {
  let requests = 0;
  page.on("request", r => { if (r.url().includes("/thumb/")) requests++; });
  const started = Date.now();
  await page.goto(base.href);
  await page.locator('#sync[data-state="ready"]').waitFor();
  assert.equal(await page.locator("#photos").innerText(), "5000");
  await page.locator('.tile[data-id="0"] img').waitFor();
  const first = await page.locator(".tile").count();
  assert(first > 0 && first < 100);
  assert.equal(await page.locator('.tile[data-id="4999"]').count(), 0);
  const firstMs = Date.now() - started;
  await page.locator("#scroll").evaluate(el => { el.scrollTop = el.scrollHeight; });
  const tile = page.locator('.tile.paired[data-id="4999"]');
  await tile.locator("img").waitFor();
  const last = await page.locator(".tile").count();
  assert(last < 100 && requests < 200);
  console.log(engine, { first, last, requests, firstMs, totalMs: Date.now() - started });
  return tile;
}

async function large() {
  await withBrowser("webkit", async ({ page: a }) => {
    const firstPhone = await openLarge(a, "webkit");
    await withBrowser("chromium", async ({ page: b }) => {
      const secondPhone = await openLarge(b, "chromium");
      await firstPhone.tap();
      await a.locator("#scene img:not(.low)").waitFor();
      await a.locator('[data-act="rate"][data-val="5"]').tap();
      await b.locator('.tile[data-id="4999"][data-stars="5"]').waitFor();
      await secondPhone.tap();
      await b.locator('[data-act="mark"][data-val="reject"]').tap();
      await a.locator('[data-act="mark"][data-val="reject"][aria-pressed="true"]').waitFor();
      for (const page of [a, b]) {
        await page.locator("#back").tap();
        await page.locator('[data-act="scope"][data-val="reject"]').tap();
        await page.locator('.tile[data-id="4999"][data-stars="5"][data-flag="reject"]').waitFor();
        assert.equal(await page.locator(".tile").count(), 1);
      }
    });
  });
}

async function main() {
  const engines = process.argv.slice(3);
  if (engines[0] === "--large") return large();
  for (const engine of engines.length ? engines : ["webkit", "chromium"]) await check(engine);
}
main().catch(error => { console.error(error); process.exitCode = 1; });
