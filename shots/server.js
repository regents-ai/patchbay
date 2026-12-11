// Takes a picture of a public web page for Patchbay's gallery cards.
//
// POST /shot with {"url": "https://..."} answers with a WebP picture of the
// page at 1600×1000, or an error status. A page that answers with an error
// status of its own (4xx or 5xx) is not pictured: the answer is 422 with
// {"page_status": N}. Pictures are taken one at a time, and one that takes
// longer than 40 seconds restarts the machine.
// This machine holds no keys, and start.sh stops the browser from reaching
// anything but public addresses.

import crypto from "node:crypto";
import http from "node:http";
import puppeteer from "puppeteer-core";

const PORT = 8080;
const SHOTS_TOKEN = process.env.PATCHBAY_SHOTS_TOKEN || "";
const SHOTS_TOKEN_HASH = SHOTS_TOKEN
  ? crypto.createHash("sha256").update(SHOTS_TOKEN, "utf8").digest()
  : null;

function authorizedShotRequest(req) {
  if (!SHOTS_TOKEN_HASH) return true;
  const raw = req.headers["x-shots-token"];
  if (typeof raw !== "string" || raw.length === 0) return false;
  const candidateHash = crypto.createHash("sha256").update(raw, "utf8").digest();
  return crypto.timingSafeEqual(candidateHash, SHOTS_TOKEN_HASH);
}
const WIDTH = 1600;
const HEIGHT = 1000;
const LOAD_TIMEOUT_MS = 25_000;
// Time for late fonts, images and cookie banners to settle after the load.
const SETTLE_MS = 1_500;
// The longest one picture may take once the browser is up, start to finish.
// Patchbay stops waiting for its answer at 90 seconds (cold start + this limit).
const PICTURE_LIMIT_MS = 40_000;
const MAX_BODY_BYTES = 4_096;

// The browser takes about 20 seconds to start on this machine, longer than
// Fly's proxy waits for the port after waking it, so the port opens first and
// the first picture waits for the browser.
const launching = puppeteer.launch({
  executablePath: "/usr/bin/chromium",
  pipe: true,
  args: [
    "--disable-dev-shm-usage",
    "--disable-gpu",
    "--disable-3d-apis",
    "--disable-webgl",
    "--disable-webgl2",
    "--hide-scrollbars",
    "--mute-audio",
  ],
});

// The page answered with an error status, so a picture would show its error page.
class PageRefused extends Error {
  constructor(status) {
    super(`the page answered ${status}`);
    this.status = status;
  }
}

// A browser that fails to start or goes away takes no more pictures; the
// machine restarts.
launching.then(
  (browser) => browser.on("disconnected", () => process.exit(1)),
  (error) => {
    console.error(`the browser did not start: ${error.message}`);
    process.exit(1);
  },
);

let queue = Promise.resolve();

// Runs `work` after every picture asked for before it.
function inTurn(work) {
  const turn = queue.then(work);
  queue = turn.catch(() => {});
  return turn;
}

async function shoot(url, onStuck) {
  const browser = await launching;
  let step = "opening a tab";

  // A page can leave the browser unable to answer, and every picture after it
  // would wait behind this one. Answer this call as a page failure so Fly does
  // not log a broken upstream connection and Patchbay backs off for a day, then
  // restart the machine so the next site starts with a fresh browser.
  const stuck = setTimeout(() => {
    console.error(`no picture of ${url}: stuck ${step} for ${PICTURE_LIMIT_MS / 1000} s, restarting`);
    onStuck();
  }, PICTURE_LIMIT_MS);

  try {
    const context = await browser.createBrowserContext();

    try {
      const page = await context.newPage();
      await page.setViewport({ width: WIDTH, height: HEIGHT });
      await page.emulateMediaFeatures([{ name: "prefers-reduced-motion", value: "reduce" }]);
      step = "loading the page";
      // The answer to the last address in any chain of redirects.
      const response = await page.goto(url, { waitUntil: "load", timeout: LOAD_TIMEOUT_MS });
      if (!response) throw new Error("no response");
      if (response.status() >= 400) throw new PageRefused(response.status());
      await new Promise((resolve) => setTimeout(resolve, SETTLE_MS));
      // Freeze active media, animations, network streams, and script execution
      // (including continuous WebGL requestAnimationFrame shader loops) so the
      // single-vCPU software compositor can complete Page.captureScreenshot.
      await page
        .evaluate(() => {
          window.stop();
          for (const video of document.querySelectorAll("video")) video.pause();
          if (typeof document.getAnimations === "function") {
            for (const anim of document.getAnimations()) anim.pause();
          }
        })
        .catch(() => {});
      await page.setJavaScriptEnabled(false).catch(() => {});
      step = "taking the picture";
      return await page.screenshot({ type: "webp", quality: 80 });
    } finally {
      step = "closing the tab";
      await context.close();
    }
  } finally {
    clearTimeout(stuck);
  }
}

function pageUrl(body) {
  const { url } = JSON.parse(body);
  const parsed = new URL(url);
  if (parsed.protocol !== "https:") throw new Error("not https");
  return parsed.href;
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let body = "";
    req.setEncoding("utf8");
    req.on("data", (chunk) => {
      body += chunk;
      if (body.length > MAX_BODY_BYTES) {
        reject(new Error("too large"));
        req.destroy();
      }
    });
    req.on("end", () => resolve(body));
    req.on("error", reject);
  });
}

const server = http.createServer(async (req, res) => {
  if (req.method !== "POST" || req.url !== "/shot") {
    res.writeHead(404).end();
    return;
  }

  if (!authorizedShotRequest(req)) {
    res.writeHead(401, { "content-type": "application/json" }).end(JSON.stringify({ error: "unauthorized" }));
    return;
  }

  let url;
  try {
    url = pageUrl(await readBody(req));
  } catch {
    res.writeHead(400).end();
    return;
  }

  let exiting = false;
  const restartAfterPageFailure = () => {
    if (exiting) return;
    exiting = true;
    server.close();
    // Guarantee the process restarts even if the client already disconnected.
    setTimeout(() => process.exit(1), 1_000).unref();
    if (!res.headersSent) {
      res.writeHead(502, { "x-shots-result": "page-failed", connection: "close" });
      res.end(() => process.exit(1));
    } else {
      process.exit(1);
    }
  };

  try {
    const image = await inTurn(() => shoot(url, restartAfterPageFailure));
    if (exiting || res.headersSent) return;
    res.writeHead(200, { "content-type": "image/webp", "content-length": image.length });
    res.end(image);
  } catch (error) {
    if (exiting || res.headersSent) return;
    console.error(`no picture of ${url}: ${error.message}`);

    if (error instanceof PageRefused) {
      res.writeHead(422, { "content-type": "application/json" }).end(JSON.stringify({ page_status: error.status }));
    } else {
      // Marks a 502 from a live screenshot machine whose browser could not load
      // the target page (vs a Fly proxy 502 when the machine itself crashed),
      // without leaking internal error details or distinguishing blocked IPs.
      res.writeHead(502, { "x-shots-result": "page-failed" }).end();
    }
  }
});

server.listen(PORT, "::", () => console.log(`taking pictures on port ${PORT}`));
