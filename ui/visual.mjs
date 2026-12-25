// The visualization on Windows and Android: Butterchurn (MilkDrop in WebGL), loaded
// when its view is first shown. The samples come from Rust (src-tauri/src/visual.rs)
// about 30 times a second while the music plays and the window can be seen; the
// pictures are drawn only while they come, plus a short fade.
import { VIZ_RATES, VIZ_SECONDS, vizOrder, vizPace, vizSettings, vizSize } from "./lib.mjs";

const KEY = "fxmp.viz";
const VENDOR = "vendor/butterchurn/";
const FIRST_EFFECT = "Flexi, martin + geiss - dedicated to the sherwin maxawow";
/** Samples in one message, per channel. */
const SAMPLES = 1024;
/** Without samples for this long the music counts as stopped … */
const QUIET_MS = 250;
/** … and after the fade (style.css) nothing is drawn. */
const FADE_MS = 1800;
const BLEND_SECONDS = 2.5;
const CONTROLS_MS = 3000;
const SONG_MS = 5000;

const $ = (id) => document.getElementById(id);

function script(src) {
  return new Promise((resolve, reject) => {
    const s = document.createElement("script");
    s.src = src;
    s.onload = resolve;
    s.onerror = () => reject(new Error(src));
    document.head.append(s);
  });
}

function hasWebGl2() {
  const gl = document.createElement("canvas").getContext("webgl2");
  gl?.getExtension("WEBGL_lose_context")?.loseContext();
  return Boolean(gl);
}

/** `t` is asked every time: the language can change. */
export function createVisual({ t, invoke, Channel, mobile, paused, song }) {
  const stage = $("viz-stage");
  let canvas = $("viz-canvas");
  const choice = vizSettings(readChoice(), mobile);

  let engine = null;
  let presets = {};
  let order = [];
  let loading = false;
  let broken = false;

  let streaming = false;
  let drawing = 0;
  let lastFrame = 0;
  let shownFor = 0;
  let pace = vizPace();
  let size = "";
  const silence = new Uint8Array(SAMPLES).fill(128);
  const sound = { mono: new Uint8Array(SAMPLES).fill(128), left: silence, right: silence, at: -Infinity };

  let full = false;
  let controlsTimer = 0;
  let songTimer = 0;
  let wake = null;

  function readChoice() {
    try {
      return JSON.parse(localStorage.getItem(KEY));
    } catch {
      return null;
    }
  }

  function keepChoice() {
    try {
      localStorage.setItem(KEY, JSON.stringify(choice));
    } catch {
      // Not kept (private storage off): it still applies until restart.
    }
  }

  function say(text) {
    $("viz-message").textContent = text;
    $("viz-message").hidden = !text;
  }

  // ---------- Butterchurn ----------

  async function load() {
    if (engine || loading || broken) return;
    if (!hasWebGl2()) {
      broken = true;
      say(t("viz.no_webgl"));
      return;
    }
    loading = true;
    say(t("viz.loading"));
    try {
      if (!window.butterchurn) await script(`${VENDOR}butterchurn.min.js`);
      if (!window.butterchurnPresets) await script(`${VENDOR}butterchurnPresets.min.js`);
      const unwrap = (module) => module.default || module;
      presets = unwrap(window.butterchurnPresets).getPresets();
      const names = Object.keys(presets).sort((a, b) => a.localeCompare(b));
      if (!(choice.effect in presets)) choice.effect = FIRST_EFFECT in presets ? FIRST_EFFECT : names[0];
      order = vizOrder(names, choice.effect);
      $("viz-effect").replaceChildren(...names.map((name) => new Option(name, name)));
      const [width, height] = pictureSize();
      canvas.width = width;
      canvas.height = height;
      engine = unwrap(window.butterchurn).createVisualizer(null, canvas, {
        width,
        height,
        pixelRatio: 1,
        textureRatio: 1,
        ...(mobile ? { meshWidth: 32, meshHeight: 24 } : {}),
      });
      // Its own copy is a data: URL, which the page's CSP blocks.
      engine.loadExtraImages({ clouds2: { data: `${VENDOR}clouds2.jpg`, width: 128, height: 128 } });
      show(choice.effect, 1, 0);
      say("");
    } catch (e) {
      console.error("visualization", e);
      engine = null;
      broken = true;
      say(t("viz.failed", { error: e.message || String(e) }));
    }
    loading = false;
    sync();
  }

  /** Shows `name`; one that does not compile here is left out, and the next one comes. */
  function show(name, direction = 1, blend = BLEND_SECONDS) {
    shownFor = 0;
    if (!engine) return;
    while (order.length) {
      try {
        engine.loadPreset(presets[name], blend);
        choice.effect = name;
        $("viz-effect").value = name;
        $("viz-effect").title = name;
        keepChoice();
        return;
      } catch (e) {
        console.warn("visualization: effect", name, e);
        const at = order.indexOf(name);
        order.splice(at, 1);
        if (order.length) name = order[(direction > 0 ? at : at - 1 + order.length) % order.length];
      }
    }
  }

  function move(by) {
    if (!order.length) return;
    const at = order.indexOf(choice.effect);
    show(order[(at + by + order.length) % order.length], by);
  }

  function pictureSize() {
    return vizSize(stage.clientWidth, stage.clientHeight, window.devicePixelRatio || 1, pace.step, mobile);
  }

  function fit() {
    const [width, height] = pictureSize();
    if (`${width}x${height}` === size) return;
    size = `${width}x${height}`;
    canvas.width = width;
    canvas.height = height;
    engine.setRendererSize(width, height);
  }

  // ---------- when it runs ----------

  /** In view: its tab, no mini player or menu over it, the window not hidden. */
  const inView = () => stage.clientWidth > 0 && stage.clientHeight > 0 && !document.hidden;

  /** Starts or stops the samples (and with them the pictures), as things are now. */
  function sync() {
    const visible = inView();
    if (visible) load();
    const wanted = visible && Boolean(engine) && !paused();
    if (wanted !== streaming) {
      streaming = wanted;
      if (wanted) {
        const samples = new Channel();
        samples.onmessage = heard;
        invoke("visual_start", { samples }).catch((e) => console.warn("visualization", e));
      } else {
        invoke("visual_stop").catch(() => {});
      }
    }
    if (!visible && drawing) stopDrawing();
    if (engine) say(paused() ? t("viz.nothing") : "");
    keepScreenOn();
  }

  function heard(data) {
    if (!streaming) return;
    const bytes = new Uint8Array(data);
    if (bytes.length !== SAMPLES * 2) return;
    sound.left = bytes.subarray(0, SAMPLES);
    sound.right = bytes.subarray(SAMPLES);
    for (let i = 0; i < SAMPLES; i += 1) sound.mono[i] = (sound.left[i] + sound.right[i]) >> 1;
    sound.at = performance.now();
    canvas.classList.remove("quiet");
    if (!drawing) {
      lastFrame = 0;
      drawing = requestAnimationFrame(draw);
    }
  }

  function stopDrawing() {
    cancelAnimationFrame(drawing);
    drawing = 0;
  }

  function draw(now) {
    drawing = requestAnimationFrame(draw);
    const passed = now - lastFrame;
    // A screen may be faster than the rate asked for.
    if (lastFrame && passed < 1000 / choice.fps - 4) return;
    const quietFor = performance.now() - sound.at;
    if (quietFor > QUIET_MS) {
      canvas.classList.add("quiet");
      sound.mono.fill(128);
      sound.left = silence;
      sound.right = silence;
      if (quietFor > QUIET_MS + FADE_MS) {
        stopDrawing();
        return;
      }
    } else if (lastFrame) {
      shownFor += passed / 1000;
      if (choice.auto && shownFor >= choice.seconds) move(1);
      if (pace.took(passed, choice.fps)) console.info("visualization: smaller pictures, step", pace.step);
    }
    fit();
    try {
      engine.render({
        audioLevels: { timeByteArray: sound.mono, timeByteArrayL: sound.left, timeByteArrayR: sound.right },
        elapsedTime: lastFrame ? Math.min(passed / 1000, 0.1) : 1 / choice.fps,
      });
    } catch (e) {
      console.warn("visualization: effect", choice.effect, e);
      move(1);
    }
    lastFrame = now;
  }

  // ---------- full screen ----------

  async function setFull(on) {
    if (on === full || (on && !engine)) return;
    full = on;
    document.body.classList.toggle("viz-full", on);
    // Android's Back leaves it (app.js handles the way back).
    if (mobile && on) history.pushState({ view: "visual-full" }, "");
    texts();
    showControls();
    nameSong();
    try {
      await invoke("visual_fullscreen", { on });
    } catch (e) {
      console.warn("full screen", e);
    }
    keepScreenOn();
  }

  function leaveFull() {
    if (full && mobile) history.back();
    else setFull(false);
  }

  const toggleFull = () => (full ? leaveFull() : setFull(true));

  /** Full screen: the controls and the mouse pointer show for a moment. */
  function showControls() {
    clearTimeout(controlsTimer);
    stage.parentElement.classList.remove("idle");
    if (!full) return;
    controlsTimer = setTimeout(() => {
      // Not :focus-within: a clicked button keeps the focus, and the bar would stay.
      const bar = $("viz-bar");
      if (!mobile && (bar.matches(":hover") || bar.querySelector(":focus-visible"))) showControls();
      else stage.parentElement.classList.add("idle");
    }, CONTROLS_MS);
  }

  /** Full screen: what plays, for a moment. */
  function nameSong() {
    clearTimeout(songTimer);
    const label = full && !paused() ? song() : "";
    $("viz-song").textContent = label;
    $("viz-song").classList.toggle("shown", Boolean(label));
    if (label) songTimer = setTimeout(() => $("viz-song").classList.remove("shown"), SONG_MS);
  }

  /** The screen stays on in full screen (Android does it itself). */
  async function keepScreenOn() {
    const on = full && streaming;
    if (mobile || !navigator.wakeLock || on === Boolean(wake)) return;
    if (!on) {
      wake.then((lock) => lock?.release());
      wake = null;
      return;
    }
    wake = navigator.wakeLock.request("screen").catch(() => null);
    const lock = await wake;
    // Released by the system when the window was hidden.
    lock?.addEventListener("release", () => (wake = null));
  }

  // ---------- wiring ----------

  function texts() {
    $("viz-seconds").replaceChildren(...VIZ_SECONDS.map((n) => new Option(t("viz.seconds", { n }), n)));
    $("viz-seconds").value = choice.seconds;
    $("viz-fps").replaceChildren(...VIZ_RATES.map((n) => new Option(t("viz.rate", { n }), n)));
    $("viz-fps").value = choice.fps;
    const label = full ? t("viz.leave_fullscreen") : t("viz.fullscreen");
    $("viz-full").title = label;
    $("viz-full").setAttribute("aria-label", label);
    canvas.title = full ? "" : t(mobile ? "viz.hint_touch" : "viz.hint");
    if (broken) $("viz-message").hidden = false;
    else sync();
  }

  $("viz-auto").checked = choice.auto;
  $("viz-prev").addEventListener("click", () => move(-1));
  $("viz-next").addEventListener("click", () => move(1));
  $("viz-effect").addEventListener("change", (e) => show(e.target.value));
  $("viz-auto").addEventListener("change", (e) => {
    choice.auto = e.target.checked;
    shownFor = 0;
    keepChoice();
  });
  $("viz-seconds").addEventListener("change", (e) => {
    choice.seconds = Number(e.target.value);
    shownFor = 0;
    keepChoice();
  });
  $("viz-fps").addEventListener("change", (e) => {
    choice.fps = Number(e.target.value);
    pace = vizPace();
    keepChoice();
  });
  $("viz-full").addEventListener("click", toggleFull);

  // A double tap is told from two pointerups: not every WebView makes a dblclick of it.
  let tap = null;
  stage.addEventListener("pointerup", (e) => {
    showControls();
    if (e.pointerType === "mouse") return;
    const near = tap && e.timeStamp - tap.at < 350 && Math.hypot(e.clientX - tap.x, e.clientY - tap.y) < 40;
    tap = near ? null : { at: e.timeStamp, x: e.clientX, y: e.clientY };
    if (near) toggleFull();
  });
  let lastDouble = 0;
  stage.addEventListener("dblclick", (e) => {
    if (e.pointerType === "touch" || mobile || e.timeStamp - lastDouble < 350) return;
    lastDouble = e.timeStamp;
    toggleFull();
  });
  stage.parentElement.addEventListener("pointermove", showControls);
  document.addEventListener("keydown", (e) => {
    if (!inView() || /^(INPUT|SELECT)$/.test(e.target.tagName)) {
      if (!(full && e.key === "Escape")) return;
    }
    if (e.key === "Escape" && full) leaveFull();
    else if (e.key === "ArrowRight") move(1);
    else if (e.key === "ArrowLeft") move(-1);
    else return;
    e.preventDefault();
  });
  // The graphics driver started again, or Android took the memory in the background:
  // the engine starts anew on a new canvas, a few times at most.
  let lost = 0;
  function contextLost() {
    console.warn("visualization: WebGL context lost");
    stopDrawing();
    engine = null;
    size = "";
    const fresh = canvas.cloneNode();
    canvas.replaceWith(fresh);
    canvas = fresh;
    canvas.addEventListener("webglcontextlost", contextLost);
    lost += 1;
    if (lost > 5) {
      broken = true;
      say(t("viz.failed", { error: "WebGL" }));
    }
    sync();
  }
  canvas.addEventListener("webglcontextlost", contextLost);
  document.addEventListener("visibilitychange", () => {
    sync();
    // Android shows its bars again after another app was in front.
    if (mobile && full && !document.hidden) invoke("visual_fullscreen", { on: true }).catch(() => {});
  });
  // The tab, the mini player, Android's menu: the stage gets or loses its size.
  new ResizeObserver(sync).observe(stage);
  texts();

  return {
    /** Another track, or paused or resumed. */
    changed(track) {
      sync();
      if (track) nameSong();
    },
    /** The language changed. */
    texts,
    isFull: () => full,
    setFull,
  };
}
