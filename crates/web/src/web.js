// The page's bridge to fxmp-web, in place of Tauri's: commands are POSTs, events
// one long answer, and the sound another one, played with Web Audio.

const PAGE = Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => b.toString(16)).join("");
const RATE = 48000;
/** The sound held ready before it starts, and the most that may pile up (s). */
const START = 0.15;
const MOST = 1;
const RETRY_MS = 1500;
/** The server writes at least every 10 s: silent for longer, it is gone. */
const SILENT_MS = 25000;
/** Commands that start music: the page plays it when no other one does. */
const PLAYS = new Set([
  "toggle_pause", "next", "previous", "play_genres", "play_album", "play_track", "playlist_jump",
  "playlist_play_filtered",
]);

document.body.classList.add("web");

// Without the user and password an address may carry, which fetch() refuses.
const HERE = location.origin + location.pathname;
const post = (path, body, signal) =>
  fetch(new URL(path, HERE), { method: "POST", headers: { "X-Fxmp-Page": PAGE, "Content-Type": "application/json" }, body, signal });
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

async function* chunks(response) {
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const reader = response.body.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return;
    yield value;
  }
}

// ---------- commands ----------

async function ask(cmd, args) {
  const response = await post(`api/${cmd}`, JSON.stringify(args ?? {})).catch((e) => {
    throw texts["web.gone"] ?? String(e);
  });
  const value = await response.json();
  if (!response.ok) throw value;
  return value;
}

function openPage(url) {
  if (url) window.open(url, "_blank", "noopener");
}

function saveFile(name, text) {
  const link = document.createElement("a");
  link.href = URL.createObjectURL(new Blob([text], { type: "audio/x-mpegurl" }));
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 10000);
}

async function invoke(cmd, args) {
  if (PLAYS.has(cmd) && !listener) playHere();
  if (cmd === "visual_start") return startVisual(args.samples);
  if (cmd === "visual_stop") return clearInterval(visualTimer);
  if (cmd === "visual_fullscreen") {
    if (args.on) await document.documentElement.requestFullscreen?.();
    else if (document.fullscreenElement) await document.exitFullscreen();
    return null;
  }
  if (cmd === "open_project_page") return openPage((await ask("app_about")).url);
  const value = await ask(cmd, args);
  if (cmd === "set_language") loadTexts();
  if (cmd.startsWith("lookup_") && cmd !== "lookup_services") return openPage(value);
  if (cmd === "playlist_export_save") {
    saveFile(args.file_name, value.text);
    return { count: value.count, path: args.file_name };
  }
  return value;
}

// ---------- events ----------

const handlers = new Map();
async function listen(name, handler) {
  if (!handlers.has(name)) handlers.set(name, []);
  handlers.get(name).push(handler);
}

/** The server does not answer. */
let gone = false;
function setGone(now) {
  if (gone === now) return;
  gone = now;
  document.body.classList.toggle("gone", gone);
  showBar();
}

async function followEvents() {
  for (;;) {
    const silent = new AbortController();
    const heard = () => {
      clearTimeout(silent.timer);
      silent.timer = setTimeout(() => silent.abort(), SILENT_MS);
    };
    try {
      heard();
      const decoder = new TextDecoder();
      let rest = "";
      for await (const chunk of chunks(await post("events", undefined, silent.signal))) {
        heard();
        setGone(false);
        const lines = (rest + decoder.decode(chunk, { stream: true })).split("\n");
        rest = lines.pop();
        for (const line of lines) {
          if (!line) continue;
          const { event, payload } = JSON.parse(line);
          for (const handler of handlers.get(event) ?? []) handler({ payload });
        }
      }
    } catch (e) {
      console.warn("events", e);
      setGone(true);
    }
    clearTimeout(silent.timer);
    await wait(RETRY_MS);
  }
}

// ---------- sound ----------

/** The page that plays the sound (its id), as the server says; "" when none does. */
let listener = "";
/** This page plays, or tries to. */
let playing = false;
let paused = true;
let audio = null;
let analysers = [];
/** When the sound received so far ends, in the clock of `audio`. */
let end = 0;

function playHere() {
  if (!audio) {
    audio = new AudioContext({ sampleRate: RATE, latencyHint: "playback" });
    const split = audio.createChannelSplitter(2);
    analysers = [0, 1].map((channel) => {
      const analyser = audio.createAnalyser();
      split.connect(analyser, channel);
      return analyser;
    });
    audio.input = audio.createGain();
    audio.input.connect(audio.destination);
    audio.input.connect(split);
  }
  audio.resume();
  if (!playing) followSound();
  syncMediaKeys();
}

// ---------- media keys ----------

/** Browsers give the media keys to a page with a playing media element, which Web
 *  Audio is not: this one plays silence beside it. */
let silence = null;

function makeSilence() {
  const rate = 8000;
  const size = rate * 10;
  const wav = new DataView(new ArrayBuffer(44 + size));
  const text = (at, s) => [...s].forEach((c, i) => wav.setUint8(at + i, c.charCodeAt(0)));
  text(0, "RIFF");
  wav.setUint32(4, 36 + size, true);
  text(8, "WAVEfmt ");
  wav.setUint32(16, 16, true);
  wav.setUint16(20, 1, true);
  wav.setUint16(22, 1, true);
  wav.setUint32(24, rate, true);
  wav.setUint32(28, rate, true);
  wav.setUint16(32, 1, true);
  wav.setUint16(34, 8, true);
  text(36, "data");
  wav.setUint32(40, size, true);
  new Uint8Array(wav.buffer, 44).fill(128);
  const element = new Audio(URL.createObjectURL(new Blob([wav.buffer], { type: "audio/wav" })));
  element.loop = true;
  const keys = {
    play: () => paused && invoke("toggle_pause"),
    pause: () => !paused && invoke("toggle_pause"),
    nexttrack: () => invoke("next"),
    previoustrack: () => invoke("previous"),
  };
  for (const [key, press] of Object.entries(keys)) {
    navigator.mediaSession.setActionHandler(key, () => Promise.resolve(press()).catch((e) => console.warn(key, e)));
  }
  return element;
}

function syncMediaKeys() {
  if (!navigator.mediaSession || !playing) return silence?.pause();
  silence ??= makeSilence();
  navigator.mediaSession.playbackState = paused ? "paused" : "playing";
  if (paused) silence.pause();
  else silence.play().catch((e) => console.warn("media keys", e));
}

async function followSound() {
  playing = true;
  while (playing) {
    let taken = false;
    try {
      let rest = new Uint8Array(0);
      for await (const chunk of chunks(await post("sound"))) {
        const bytes = new Uint8Array(rest.length + chunk.length);
        bytes.set(rest);
        bytes.set(chunk, rest.length);
        const whole = bytes.length - (bytes.length % 4);
        rest = bytes.slice(whole);
        if (whole) schedule(new DataView(bytes.buffer, 0, whole));
      }
      // The server ended it: another page plays now.
      taken = true;
    } catch (e) {
      console.warn("sound", e);
    }
    if (taken || (listener && listener !== PAGE)) playing = false;
    else await wait(RETRY_MS);
  }
  syncMediaKeys();
}

function schedule(data) {
  const frames = data.byteLength / 4;
  const now = audio.currentTime;
  // The two clocks drift apart: too much ahead, this piece is left out.
  if (end - now > MOST) return;
  if (end < now) end = now + START;
  const buffer = audio.createBuffer(2, frames, RATE);
  for (const channel of [0, 1]) {
    const out = buffer.getChannelData(channel);
    for (let i = 0; i < frames; i += 1) out[i] = data.getInt16(i * 4 + channel * 2, true) / 32768;
  }
  const source = audio.createBufferSource();
  source.buffer = buffer;
  source.connect(audio.input);
  source.start(end);
  end += buffer.duration;
}

const bar = document.createElement("div");
bar.className = "web-sound";
bar.hidden = true;
const barText = document.createElement("span");
const barButton = document.createElement("button");
barButton.type = "button";
barButton.addEventListener("click", playHere);
bar.append(barText, barButton);
document.querySelector("header.now").after(bar);

let texts = {};
async function loadTexts() {
  const { language } = await ask("get_settings");
  texts = await ask("get_locale", { lang: language });
  showBar();
}

function showBar() {
  bar.hidden = !gone && (paused || listener === PAGE);
  barButton.hidden = gone;
  barText.textContent = texts[gone ? "web.gone" : listener ? "web.elsewhere" : "web.nowhere"] ?? "";
  barButton.textContent = texts["web.play_here"] ?? "";
}

listen("listener", ({ payload }) => {
  listener = payload;
  showBar();
});
listen("now-playing", ({ payload }) => {
  paused = !payload || payload.paused;
  if (navigator.mediaSession) {
    const { title, artist, album } = payload ?? {};
    navigator.mediaSession.metadata = new MediaMetadata({ title: title ?? "", artist: artist ?? "", album: album ?? "" });
  }
  // What was received waits with the music, instead of playing on.
  if (audio && playing) paused ? audio.suspend() : audio.resume();
  syncMediaKeys();
  showBar();
});
listen("alert", ({ payload }) => window.alert(payload));

// ---------- visualization ----------

let visualTimer = 0;
/** The samples the desktop apps send: 1,024 bytes a channel, before the volume. */
function startVisual(channel) {
  clearInterval(visualTimer);
  const wave = new Float32Array(2048);
  visualTimer = setInterval(() => {
    const out = new Uint8Array(2048).fill(128);
    const volume = Math.max(0.05, Number(document.getElementById("volume").value) / 100);
    analysers.forEach((analyser, side) => {
      analyser.getFloatTimeDomainData(wave);
      for (let i = 0; i < 1024; i += 1) {
        out[side * 1024 + i] = Math.max(0, Math.min(255, 128 + (wave[i] / volume) * 128));
      }
    });
    channel.onmessage?.(out.buffer);
  }, 33);
}

window.__TAURI__ = { core: { invoke, Channel: class {} }, event: { listen } };
loadTexts().catch((e) => console.warn("texts", e));
followEvents();
