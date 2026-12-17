#!/usr/bin/env bun
// Zero-dependency Chromium CDP stdio driver for Neovim Charm Browser.
// Streams live PNG screencast frames (double-buffered) and forwards full GUI mouse/keyboard input.
// Communicates via newline-delimited JSON on stdin/stdout.

import { spawn } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";

const CHROME_CANDIDATES = [
  process.env.CHROME_BIN,
  "google-chrome",
  "google-chrome-stable",
  "brave",
  "brave-browser",
  "chromium",
  "chromium-browser",
].filter(Boolean);

const KEY_TABLE = {
  Enter: { key: "Enter", code: "Enter", keyCode: 13, text: "\r" },
  Backspace: { key: "Backspace", code: "Backspace", keyCode: 8 },
  Delete: { key: "Delete", code: "Delete", keyCode: 46 },
  Escape: { key: "Escape", code: "Escape", keyCode: 27 },
  Tab: { key: "Tab", code: "Tab", keyCode: 9 },
  ArrowUp: { key: "ArrowUp", code: "ArrowUp", keyCode: 38 },
  ArrowDown: { key: "ArrowDown", code: "ArrowDown", keyCode: 40 },
  ArrowLeft: { key: "ArrowLeft", code: "ArrowLeft", keyCode: 37 },
  ArrowRight: { key: "ArrowRight", code: "ArrowRight", keyCode: 39 },
  PageUp: { key: "PageUp", code: "PageUp", keyCode: 33 },
  PageDown: { key: "PageDown", code: "PageDown", keyCode: 34 },
  Home: { key: "Home", code: "Home", keyCode: 36 },
  End: { key: "End", code: "End", keyCode: 35 },
  Space: { key: " ", code: "Space", keyCode: 32, text: " " },
};

const BUTTON_BIT = {
  left: 1,
  right: 2,
  middle: 4,
};

function emit(obj) {
  try {
    process.stdout.write(JSON.stringify(obj) + "\n");
  } catch {
    // stdout closed
  }
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function whichSync(bin) {
  if (typeof Bun !== "undefined" && typeof Bun.which === "function") {
    return Bun.which(bin);
  }
  const pathEnv = process.env.PATH || "";
  for (const dir of pathEnv.split(path.delimiter)) {
    if (!dir) continue;
    const full = path.join(dir, bin);
    try {
      fs.accessSync(full, fs.constants.X_OK);
      return full;
    } catch {
      // continue
    }
  }
  return null;
}

function findChrome() {
  for (const candidate of CHROME_CANDIDATES) {
    if (candidate.includes("/") && fs.existsSync(candidate)) {
      return candidate;
    }
    const resolved = whichSync(candidate);
    if (resolved) return resolved;
  }
  return null;
}

function findFreePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.on("error", reject);
    srv.listen(0, "127.0.0.1", () => {
      const addr = srv.address();
      const port = typeof addr === "object" && addr ? addr.port : 0;
      srv.close(() => resolve(port));
    });
  });
}

async function waitForPageTarget(port, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs;
  const listUrl = `http://127.0.0.1:${port}/json/list`;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(listUrl);
      if (res.ok) {
        const targets = await res.json();
        const page = targets.find(
          (t) => t && t.type === "page" && typeof t.webSocketDebuggerUrl === "string"
        );
        if (page) return page.webSocketDebuggerUrl;
      }
    } catch {
      // Chrome still booting
    }
    await sleep(100);
  }
  throw new Error("Timed out waiting for Chromium CDP target");
}

class CDPClient {
  constructor(ws) {
    this.ws = ws;
    this.nextId = 1;
    this.pending = new Map();
    this.listeners = new Map();

    ws.addEventListener("message", (event) => {
      let msg;
      try {
        msg = JSON.parse(typeof event.data === "string" ? event.data : String(event.data));
      } catch {
        return;
      }
      if (msg.id !== undefined) {
        const entry = this.pending.get(msg.id);
        if (entry) {
          this.pending.delete(msg.id);
          if (msg.error) {
            entry.reject(new Error(msg.error.message || JSON.stringify(msg.error)));
          } else {
            entry.resolve(msg.result || {});
          }
        }
      } else if (msg.method) {
        const set = this.listeners.get(msg.method);
        if (set) {
          for (const fn of [...set]) {
            try {
              fn(msg.params || {});
            } catch {
              // ignore listener errors
            }
          }
        }
      }
    });

    ws.addEventListener("close", () => {
      for (const [, entry] of this.pending) {
        entry.reject(new Error("CDP WebSocket closed"));
      }
      this.pending.clear();
    });
  }

  send(method, params = {}, timeoutMs = 15000) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pending.has(id)) {
          this.pending.delete(id);
          reject(new Error(`CDP timeout: ${method}`));
        }
      }, timeoutMs);

      this.pending.set(id, {
        resolve: (val) => {
          clearTimeout(timer);
          resolve(val);
        },
        reject: (err) => {
          clearTimeout(timer);
          reject(err);
        },
      });

      try {
        this.ws.send(JSON.stringify({ id, method, params }));
      } catch (err) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(err);
      }
    });
  }

  on(method, fn) {
    if (!this.listeners.has(method)) {
      this.listeners.set(method, new Set());
    }
    this.listeners.get(method).add(fn);
    return () => {
      const set = this.listeners.get(method);
      if (set) set.delete(fn);
    };
  }

  once(method, timeoutMs = 6000) {
    return new Promise((resolve) => {
      let done = false;
      const finish = (val) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        const set = this.listeners.get(method);
        if (set) set.delete(handler);
        resolve(val);
      };
      const handler = (params) => finish(params);
      if (!this.listeners.has(method)) {
        this.listeners.set(method, new Set());
      }
      this.listeners.get(method).add(handler);
      const timer = setTimeout(() => finish(null), timeoutMs);
    });
  }

  close() {
    try {
      this.ws.close();
    } catch {
      // ignore
    }
  }
}

function connectWebSocket(url, timeoutMs = 10000) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    const timer = setTimeout(() => {
      try {
        ws.close();
      } catch {
        // ignore
      }
      reject(new Error("Timed out connecting to CDP WebSocket"));
    }, timeoutMs);

    ws.addEventListener("open", () => {
      clearTimeout(timer);
      resolve(new CDPClient(ws));
    });
    ws.addEventListener("error", (err) => {
      clearTimeout(timer);
      reject(new Error(`CDP WebSocket error: ${err?.message || "connection failed"}`));
    });
  });
}

// Driver state
let chromeProc = null;
let tmpProfile = null;
let cdp = null;
let viewportWidth = 1280;
let viewportHeight = 800;
let curUrl = "about:blank";
let curTitle = "";
let screencastActive = false;
let frameToggle = false;
let frameWriting = false;
let mouseButtonsMask = 0;
let cleanedUp = false;

function cleanup(exitCode = null) {
  if (cleanedUp) {
    if (exitCode !== null) process.exit(exitCode);
    return;
  }
  cleanedUp = true;

  if (cdp) {
    if (screencastActive) {
      cdp.send("Page.stopScreencast").catch(() => {});
      screencastActive = false;
    }
    cdp.close();
    cdp = null;
  }

  if (chromeProc && !chromeProc.killed) {
    try {
      chromeProc.kill("SIGTERM");
    } catch {
      // ignore
    }
    const proc = chromeProc;
    setTimeout(() => {
      try {
        if (!proc.killed) proc.kill("SIGKILL");
      } catch {
        // ignore
      }
    }, 400).unref();
  }
  chromeProc = null;

  if (tmpProfile) {
    try {
      fs.rmSync(tmpProfile, { recursive: true, force: true });
    } catch {
      // ignore
    }
    tmpProfile = null;
  }

  if (exitCode !== null) {
    process.exit(exitCode);
  }
}

process.on("SIGTERM", () => cleanup(0));
process.on("SIGINT", () => cleanup(0));
process.on("SIGHUP", () => cleanup(0));
process.on("exit", () => cleanup(null));

function clampX(val) {
  return Math.max(0, Math.min(viewportWidth - 1, Math.round(Number(val) || 0)));
}

function clampY(val) {
  return Math.max(0, Math.min(viewportHeight - 1, Math.round(Number(val) || 0)));
}

function writeFrameAtomic(base64Data, customPath) {
  const dir = tmpProfile || os.tmpdir();
  let targetPath = customPath;
  if (!targetPath) {
    frameToggle = !frameToggle;
    targetPath = path.join(dir, frameToggle ? "frame_a.png" : "frame_b.png");
  }
  fs.mkdirSync(path.dirname(targetPath), { recursive: true });
  const buf = Buffer.from(base64Data || "", "base64");
  const tmpOut = `${targetPath}.tmp.${process.pid}`;
  fs.writeFileSync(tmpOut, buf);
  fs.renameSync(tmpOut, targetPath);
  return targetPath;
}

async function refreshPageInfo() {
  if (!cdp || cleanedUp) return { url: curUrl, title: curTitle };
  try {
    const res = await cdp.send(
      "Runtime.evaluate",
      {
        expression: "({ url: location.href, title: document.title || '' })",
        returnByValue: true,
      },
      3000
    );
    const val = res?.result?.value;
    if (val && typeof val === "object") {
      if (val.url) curUrl = String(val.url);
      curTitle = String(val.title || "");
    }
  } catch {
    // keep cached values
  }
  return { url: curUrl, title: curTitle };
}

async function capturePng(outPath) {
  const shot = await cdp.send("Page.captureScreenshot", { format: "png" }, 20000);
  const targetPath = writeFrameAtomic(shot.data || "", outPath);
  await refreshPageInfo();
  return {
    url: curUrl,
    title: curTitle,
    png: targetPath,
    width: viewportWidth,
    height: viewportHeight,
  };
}

async function startScreencast() {
  if (!cdp || cleanedUp) return;
  if (screencastActive) {
    try {
      await cdp.send("Page.stopScreencast");
    } catch {
      // ignore
    }
    screencastActive = false;
  }
  await cdp.send("Page.startScreencast", {
    format: "png",
    maxWidth: viewportWidth,
    maxHeight: viewportHeight,
    everyNthFrame: 1,
  });
  screencastActive = true;
}

async function setViewport(w, h, restartStream = false) {
  const nextW = Math.max(200, Math.min(1440, Math.round(Number(w) || 1280)));
  const nextH = Math.max(150, Math.min(900, Math.round(Number(h) || 800)));
  const changed = nextW !== viewportWidth || nextH !== viewportHeight;
  viewportWidth = nextW;
  viewportHeight = nextH;
  await cdp.send("Emulation.setDeviceMetricsOverride", {
    width: viewportWidth,
    height: viewportHeight,
    deviceScaleFactor: 1,
    mobile: false,
  });
  if (restartStream && changed) {
    await startScreencast();
  }
}

async function checkInputFocus() {
  if (!cdp || cleanedUp) return;
  try {
    const res = await cdp.send(
      "Runtime.evaluate",
      {
        expression: `(() => {
          const el = document.activeElement;
          if (!el) return false;
          if (el.isContentEditable) return true;
          const tag = (el.tagName || "").toUpperCase();
          if (tag === "TEXTAREA") return !el.disabled && !el.readOnly;
          if (tag === "INPUT") {
            const t = (el.type || "text").toLowerCase();
            const nonText = new Set([
              "button", "submit", "reset", "checkbox", "radio",
              "file", "image", "range", "color", "hidden"
            ]);
            return !nonText.has(t) && !el.disabled && !el.readOnly;
          }
          return false;
        })()`,
        returnByValue: true,
      },
      1500
    );
    if (res?.result?.value === true) {
      emit({ event: "focus_input" });
    }
  } catch {
    // ignore evaluation errors during navigation
  }
}

async function dispatchKey(keyName) {
  const spec = KEY_TABLE[keyName] || {
    key: String(keyName || ""),
    code: String(keyName || ""),
    keyCode: String(keyName || "").length === 1 ? String(keyName).charCodeAt(0) : 0,
    text: String(keyName || "").length === 1 ? String(keyName) : undefined,
  };
  await cdp.send("Input.dispatchKeyEvent", {
    type: spec.text ? "keyDown" : "rawKeyDown",
    key: spec.key,
    code: spec.code,
    windowsVirtualKeyCode: spec.keyCode,
    nativeVirtualKeyCode: spec.keyCode,
    text: spec.text,
    unmodifiedText: spec.text,
  });
  await cdp.send("Input.dispatchKeyEvent", {
    type: "keyUp",
    key: spec.key,
    code: spec.code,
    windowsVirtualKeyCode: spec.keyCode,
    nativeVirtualKeyCode: spec.keyCode,
  });
}

async function collectLinks() {
  const expression = `(() => {
    const out = [];
    const seen = new Set();
    const anchors = document.querySelectorAll("a[href]");
    for (const a of anchors) {
      if (out.length >= 100) break;
      const href = a.href || "";
      if (!href || href.startsWith("javascript:") || seen.has(href)) continue;
      const rect = a.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      const style = window.getComputedStyle(a);
      if (style.visibility === "hidden" || style.display === "none") continue;
      seen.add(href);
      const rawText = (a.innerText || a.textContent || a.getAttribute("aria-label") || a.title || href)
        .replace(/\\s+/g, " ")
        .trim();
      out.push({ text: rawText.slice(0, 120) || href, href });
    }
    return out;
  })()`;
  const res = await cdp.send("Runtime.evaluate", {
    expression,
    returnByValue: true,
  });
  return Array.isArray(res?.result?.value) ? res.result.value : [];
}

async function handleCommand(msg) {
  const id = msg.id;
  const cmd = msg.cmd;
  try {
    switch (cmd) {
      case "mousemove": {
        const x = clampX(msg.x);
        const y = clampY(msg.y);
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mouseMoved",
          x,
          y,
          buttons: mouseButtonsMask,
        });
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "mousedown": {
        const x = clampX(msg.x);
        const y = clampY(msg.y);
        const button = BUTTON_BIT[msg.button] ? msg.button : "left";
        mouseButtonsMask |= BUTTON_BIT[button];
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mouseMoved",
          x,
          y,
          buttons: mouseButtonsMask,
        });
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mousePressed",
          x,
          y,
          button,
          buttons: mouseButtonsMask,
          clickCount: Number(msg.clickCount) || 1,
        });
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "mouseup": {
        const x = clampX(msg.x);
        const y = clampY(msg.y);
        const button = BUTTON_BIT[msg.button] ? msg.button : "left";
        mouseButtonsMask &= ~BUTTON_BIT[button];
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mouseReleased",
          x,
          y,
          button,
          buttons: mouseButtonsMask,
          clickCount: Number(msg.clickCount) || 1,
        });
        if (button === "left") {
          await checkInputFocus();
        }
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "click": {
        const x = clampX(msg.x);
        const y = clampY(msg.y);
        const button = BUTTON_BIT[msg.button] ? msg.button : "left";
        const bit = BUTTON_BIT[button];
        const clickCount = Number(msg.clickCount) || 1;
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mouseMoved",
          x,
          y,
          buttons: mouseButtonsMask,
        });
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mousePressed",
          x,
          y,
          button,
          buttons: mouseButtonsMask | bit,
          clickCount,
        });
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mouseReleased",
          x,
          y,
          button,
          buttons: mouseButtonsMask,
          clickCount,
        });
        if (button === "left") {
          await checkInputFocus();
        }
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "scroll": {
        const x = msg.x !== undefined ? clampX(msg.x) : Math.floor(viewportWidth / 2);
        const y = msg.y !== undefined ? clampY(msg.y) : Math.floor(viewportHeight / 2);
        const deltaX = Number(msg.deltaX) || 0;
        const deltaY = Number(msg.deltaY) || 0;
        await cdp.send("Input.dispatchMouseEvent", {
          type: "mouseWheel",
          x,
          y,
          deltaX,
          deltaY,
        });
        try {
          await cdp.send(
            "Runtime.evaluate",
            {
              expression: `(() => {
                const x = ${x}, y = ${y}, dx = ${deltaX}, dy = ${deltaY};
                let el = document.elementFromPoint(x, y);
                let innerScrollable = false;
                while (el && el !== document.body && el !== document.documentElement) {
                  const st = window.getComputedStyle(el);
                  const canY = dy !== 0 && (st.overflowY === "auto" || st.overflowY === "scroll") && el.scrollHeight > el.clientHeight + 1;
                  const canX = dx !== 0 && (st.overflowX === "auto" || st.overflowX === "scroll") && el.scrollWidth > el.clientWidth + 1;
                  if (canY || canX) {
                    innerScrollable = true;
                    break;
                  }
                  el = el.parentElement;
                }
                if (!innerScrollable) {
                  window.scrollBy(dx, dy);
                }
              })()`,
            },
            1500
          );
        } catch {
          // ignore transient evaluate errors during navigation
        }
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "char": {
        const text = String(msg.text ?? "");
        if (text.length > 0) {
          await cdp.send("Input.insertText", { text });
        }
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "type": {
        const text = String(msg.text ?? "");
        if (text.length > 0) {
          await cdp.send("Input.insertText", { text });
        }
        if (msg.submit) {
          await dispatchKey("Enter");
        }
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "key": {
        await dispatchKey(msg.key || "Enter");
        if (id !== undefined) emit({ id, ok: true });
        break;
      }

      case "navigate": {
        const url = String(msg.url || "about:blank");
        if (msg.width && msg.height) {
          await setViewport(msg.width, msg.height, true);
        }
        curUrl = url;
        const navRes = await cdp.send("Page.navigate", { url });
        if (navRes?.errorText) {
          throw new Error(navRes.errorText);
        }
        if (id !== undefined) {
          emit({
            id,
            ok: true,
            url: curUrl,
            title: curTitle,
            width: viewportWidth,
            height: viewportHeight,
          });
        }
        break;
      }

      case "resize": {
        await setViewport(msg.width, msg.height, true);
        if (id !== undefined) {
          emit({
            id,
            ok: true,
            url: curUrl,
            title: curTitle,
            width: viewportWidth,
            height: viewportHeight,
          });
        }
        break;
      }

      case "back": {
        const hist = await cdp.send("Page.getNavigationHistory");
        const idx = hist.currentIndex ?? 0;
        if (idx > 0 && Array.isArray(hist.entries) && hist.entries[idx - 1]) {
          await cdp.send("Page.navigateToHistoryEntry", {
            entryId: hist.entries[idx - 1].id,
          });
        }
        if (id !== undefined) {
          emit({
            id,
            ok: true,
            url: curUrl,
            title: curTitle,
            width: viewportWidth,
            height: viewportHeight,
          });
        }
        break;
      }

      case "forward": {
        const hist = await cdp.send("Page.getNavigationHistory");
        const idx = hist.currentIndex ?? 0;
        if (Array.isArray(hist.entries) && idx < hist.entries.length - 1 && hist.entries[idx + 1]) {
          await cdp.send("Page.navigateToHistoryEntry", {
            entryId: hist.entries[idx + 1].id,
          });
        }
        if (id !== undefined) {
          emit({
            id,
            ok: true,
            url: curUrl,
            title: curTitle,
            width: viewportWidth,
            height: viewportHeight,
          });
        }
        break;
      }

      case "reload": {
        await cdp.send("Page.reload", { ignoreCache: Boolean(msg.ignoreCache) });
        if (id !== undefined) {
          emit({
            id,
            ok: true,
            url: curUrl,
            title: curTitle,
            width: viewportWidth,
            height: viewportHeight,
          });
        }
        break;
      }

      case "links": {
        const links = await collectLinks();
        if (id !== undefined) emit({ id, ok: true, links });
        break;
      }

      case "dark": {
        const enabled = Boolean(msg.enabled);
        await cdp.send("Emulation.setEmulatedMedia", {
          features: [
            {
              name: "prefers-color-scheme",
              value: enabled ? "dark" : "light",
            },
          ],
        });
        if (id !== undefined) emit({ id, ok: true, dark: enabled });
        break;
      }

      case "screenshot": {
        const data = await capturePng(msg.out_path);
        if (id !== undefined) emit({ id, ok: true, ...data });
        break;
      }

      case "quit": {
        if (id !== undefined) emit({ id, ok: true });
        cleanup(0);
        break;
      }

      default:
        if (id !== undefined) emit({ id, ok: false, error: `Unknown command: ${cmd}` });
    }
  } catch (err) {
    if (id !== undefined) {
      emit({ id, ok: false, error: err?.message || String(err) });
    }
  }
}

async function boot() {
  const chrome = findChrome();
  if (!chrome) {
    emit({
      event: "error",
      error: "No Chromium browser found (tried google-chrome, google-chrome-stable, brave, chromium)",
    });
    process.exit(1);
  }

  const port = await findFreePort();
  tmpProfile = fs.mkdtempSync(path.join(os.tmpdir(), "charm-browser-"));

  const args = [
    "--headless=new",
    `--remote-debugging-port=${port}`,
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-gpu",
    "--hide-scrollbars",
    `--user-data-dir=${tmpProfile}`,
    "about:blank",
  ];

  chromeProc = spawn(chrome, args, {
    stdio: ["ignore", "ignore", "ignore"],
    detached: false,
  });

  chromeProc.on("exit", () => {
    if (!cleanedUp) {
      cleanup(0);
    }
  });

  const wsUrl = await waitForPageTarget(port);
  cdp = await connectWebSocket(wsUrl);
  await cdp.send("Page.enable");
  await cdp.send("Runtime.enable");
  await setViewport(viewportWidth, viewportHeight, false);
  await cdp.send("Emulation.setEmulatedMedia", {
    features: [{ name: "prefers-color-scheme", value: "dark" }],
  });

  // Track URL / title / loading state continuously
  cdp.on("Page.frameStartedLoading", () => {
    emit({ event: "meta", url: curUrl, title: curTitle, loading: true });
  });

  cdp.on("Page.frameNavigated", (params) => {
    if (params?.frame && !params.frame.parentId && params.frame.url) {
      curUrl = String(params.frame.url);
      emit({ event: "meta", url: curUrl, title: curTitle });
    }
  });

  cdp.on("Page.navigatedWithinDocument", (params) => {
    if (params?.url) {
      curUrl = String(params.url);
      refreshPageInfo().then(() => {
        emit({ event: "meta", url: curUrl, title: curTitle });
      });
    }
  });

  cdp.on("Page.domContentEventFired", () => {
    refreshPageInfo().then(() => {
      emit({ event: "meta", url: curUrl, title: curTitle });
    });
  });

  cdp.on("Page.loadEventFired", () => {
    refreshPageInfo().then(() => {
      emit({ event: "meta", url: curUrl, title: curTitle, loading: false });
    });
  });

  cdp.on("Page.frameStoppedLoading", () => {
    refreshPageInfo().then(() => {
      emit({ event: "meta", url: curUrl, title: curTitle, loading: false });
    });
  });

  // Real-time live screencast stream (double-buffered frame_a.png / frame_b.png)
  // Drops stale frames if a frame write is already in progress so no backlog queues up.
  cdp.on("Page.screencastFrame", (params) => {
    if (cleanedUp || !cdp) return;
    if (params?.sessionId !== undefined) {
      cdp.send("Page.screencastFrameAck", { sessionId: params.sessionId }).catch(() => {});
    }
    if (!params?.data || frameWriting) return;
    frameWriting = true;
    const data = params.data;
    const dir = tmpProfile || os.tmpdir();
    frameToggle = !frameToggle;
    const targetPath = path.join(dir, frameToggle ? "frame_a.png" : "frame_b.png");
    const tmpOut = `${targetPath}.tmp.${process.pid}`;
    const buf = Buffer.from(data, "base64");
    fs.promises
      .writeFile(tmpOut, buf)
      .then(() => fs.promises.rename(tmpOut, targetPath))
      .then(() => {
        if (!cleanedUp) {
          emit({
            event: "frame",
            png: targetPath,
            url: curUrl,
            title: curTitle,
            width: viewportWidth,
            height: viewportHeight,
          });
        }
      })
      .catch(() => {
        // ignore transient write errors during shutdown
      })
      .finally(() => {
        frameWriting = false;
      });
  });

  await startScreencast();

  emit({
    event: "ready",
    chrome,
    width: viewportWidth,
    height: viewportHeight,
  });
}

let queue = Promise.resolve();
const readyPromise = boot().catch((err) => {
  emit({ event: "error", error: err?.message || String(err) });
  cleanup(1);
});

const rl = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});

rl.on("line", (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let msg;
  try {
    msg = JSON.parse(trimmed);
  } catch (err) {
    emit({ ok: false, error: `Invalid JSON: ${err.message}` });
    return;
  }
  if (msg.cmd === "quit") {
    if (msg.id !== undefined) emit({ id: msg.id, ok: true });
    cleanup(0);
    return;
  }
  queue = queue.then(async () => {
    await readyPromise;
    if (!cleanedUp && cdp) {
      await handleCommand(msg);
    }
  });
});

rl.on("close", () => {
  queue = queue.finally(() => {
    cleanup(0);
  });
});
