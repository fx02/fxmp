// UI wiring: Tauri commands/events <-> DOM. Pure helpers live in lib.mjs.
import {
  formatCount,
  connStatusText,
  connProblem,
  CONN_PROBLEMS,
  isConnecting,
  genreSections,
  trackLabel,
  filterGenres,
  limitMatches,
  debounce,
  scanProgressText,
  scanDoneText,
  connMessage,
  libraryName,
  libraryFromForm,
  statusTooltip,
  serverFromForm,
  noServerOn,
  missingUsername,
  passwordRequired,
  mergeChoices,
  makeT,
  albumLabel,
  reasonText,
  unreadableTabLabel,
  copyAllText,
  formatWhen,
  formatTime,
  positionText,
  progressFraction,
  seekTarget,
  SEEK_STEPS,
  queueFilter,
  exportFileName,
  windowRange,
  pageOffsets,
  sameItems,
  keepExpanded,
  genresSummary,
  patchPlan,
  retryDelay,
  sliderFollows,
} from "./lib.mjs";

const { invoke, Channel } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;

const ARTIST_LIMIT = 300;
const UNKNOWN_KEY = "_none";
const BAN_CONFIRM_MS = 3000;

const $ = (id) => document.getElementById(id);

// Android hides what only the desktop has (see style.css).
if (/Android/i.test(navigator.userAgent)) document.body.classList.add("mobile");

/** Line icons for the player buttons (paths from Lucide, ISC licence). */
const ICONS = {
  prev: '<path d="M19 20 9 12l10-8z"/><path d="M5 19V5"/>',
  next: '<path d="m5 4 10 8-10 8z"/><path d="M19 5v14"/>',
  play: '<path d="M6 3l14 9-14 9z"/>',
  pause: '<rect x="14" y="4" width="4" height="16" rx="1"/><rect x="6" y="4" width="4" height="16" rx="1"/>',
  ban: '<circle cx="12" cy="12" r="10"/><path d="m4.9 4.9 14.2 14.2"/>',
  gear: '<path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/>',
  shrink: '<path d="M4 14h6v6"/><path d="M20 10h-6V4"/><path d="m14 10 7-7"/><path d="m3 21 7-7"/>',
  expand: '<path d="M15 3h6v6"/><path d="M9 21H3v-6"/><path d="m21 3-7 7"/><path d="m3 21 7-7"/>',
  left: '<path d="m15 18-6-6 6-6"/>',
  right: '<path d="m9 18 6-6-6-6"/>',
  maximize: '<path d="M8 3H5a2 2 0 0 0-2 2v3"/><path d="M21 8V5a2 2 0 0 0-2-2h-3"/><path d="M3 16v3a2 2 0 0 0 2 2h3"/><path d="M16 21h3a2 2 0 0 0 2-2v-3"/>',
  locate: '<path d="M2 12h3M19 12h3M12 2v3M12 19v3"/><circle cx="12" cy="12" r="7"/><circle cx="12" cy="12" r="3"/>',
};
function setIcon(button, name) {
  button.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`;
}
for (const [id, name] of [["btn-prev", "prev"], ["btn-pause", "pause"], ["btn-next", "next"], ["btn-ban", "ban"], ["btn-mini", "shrink"], ["pl-current", "locate"], ["btn-more", "gear"], ["viz-prev", "left"], ["viz-next", "right"], ["viz-full", "maximize"]]) {
  setIcon($(id), name);
}

// Translation: `t(key, params)` in the current language (see lib.mjs, locales/).
let t = (key) => key;

const state = {
  tab: null,
  settings: null,
  /** The libraries (`get_libraries`), the first (SMB) one first. */
  libraries: [],
  /** The library being edited: `{ id (0 = new), type, saved }`, or null. */
  editing: null,
  configured: false,
  nowPlaying: null,
  genres: [],
  knownGenres: null,
  selected: new Set(),
  artists: null,
  artistsStale: true,
  // The songs that match the search: `{ query, songs, total }`.
  songs: null,
  callQuality: null,
  scanning: false,
  rescanIfCancelled: false,
  // Last connection-status payload and scan texts, re-worded on a language change.
  status: null,
  statusChecking: false,
  scanText: null,
  // "Unreadable" tab: the count on the tab and the rows (loaded when shown).
  unreadableCount: 0,
  unreadable: null,
  // The last `position` event.
  position: null,
  // Lookup sites: [{ id, name }].
  lookupServices: [],
  // "About": name, version, commit, build date, project URL, version line.
  about: null,
  // When the volume slider was last moved here (ms), so the tray does not fight it.
  volumeTouched: null,
  // Artists tab: open artists (their albums shown) and open albums (their tracks
  // shown, keyed artist + NUL + album), kept across re-renders.
  expanded: new Set(),
  openAlbums: new Set(),
  albumCache: new Map(),
  trackCache: new Map(),
};

// ---------- helpers ----------

let toastTimer = null;
function toast(msg) {
  const el = $("toast");
  el.textContent = msg;
  el.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (el.hidden = true), 4000);
}

/** Runs a command; on failure shows the error and returns undefined. */
async function run(cmd, args) {
  try {
    return await invoke(cmd, args);
  } catch (e) {
    toast(String(e));
    return undefined;
  }
}

/** Puts `text` on the clipboard; resolves to whether it worked. */
async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    // Fallback for a webview without the async clipboard.
    const area = el("textarea", { value: text });
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.append(area);
    area.select();
    let ok = false;
    try {
      ok = document.execCommand("copy");
    } catch {
      ok = false;
    }
    area.remove();
    return ok;
  }
}

async function copyAndTell(text) {
  toast((await copyText(text)) ? t("unreadable.copied") : t("unreadable.copy_failed"));
}

function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  Object.assign(node, props);
  node.append(...children);
  return node;
}

// ---------- tabs ----------

// ---------- look: slider style, player skin (this device only) ----------

const LOOK_KEY = "fxmp.look";

function readLook() {
  try {
    return JSON.parse(localStorage.getItem(LOOK_KEY)) || {};
  } catch {
    return {};
  }
}

/** Puts the slider style and (Android) the player skin on the page. */
function applyLook(look) {
  const body = document.body;
  for (const c of [...body.classList]) if (c.startsWith("sl-") || c.startsWith("skin-")) body.classList.remove(c);
  const sliders = look.sliders || "classic";
  const skin = look.skin || "classic";
  body.classList.add(`sl-${sliders}`, `skin-${skin}`);
  $("slider-style").value = sliders;
  $("player-skin").value = skin;
  fill($("np-seek"));
  fill($("volume"));
}

function setLook(change) {
  const look = { ...readLook(), ...change };
  try {
    localStorage.setItem(LOOK_KEY, JSON.stringify(look));
  } catch {
    // Not kept (private storage off): the look still applies until restart.
  }
  applyLook(look);
}

/** How far a styled slider is filled (its colour up to the knob). */
function fill(input) {
  const min = Number(input.min) || 0;
  const max = Number(input.max) || 100;
  input.style.setProperty("--fill", `${((Number(input.value) - min) / (max - min || 1)) * 100}%`);
}

/** Android: the tabs are a menu behind the gear (only Genres stays in view). */
function setTabMenu(open) {
  document.body.classList.toggle("tab-menu", open);
  $("btn-more").setAttribute("aria-expanded", String(open));
}

const MOBILE = document.body.classList.contains("mobile");
/** Android: whether a view was opened over the player (Back closes it). */
let overPlayer = false;

function showTab(name) {
  // Android: "home" is the player alone, full screen; a view opened from the
  // gear menu sits over it, and the phone's Back button returns to it.
  if (MOBILE && name === "home" && overPlayer) {
    history.back();
    return;
  }
  if (MOBILE && name !== "home" && state.tab === "home") {
    history.pushState({ view: name }, "");
    overPlayer = true;
  }
  state.tab = name;
  if (name === "visual") loadVisual();
  document.body.classList.toggle("home", name === "home");
  setTabMenu(false);
  for (const b of document.querySelectorAll(".tab")) {
    const active = b.dataset.tab === name;
    b.classList.toggle("active", active);
    b.setAttribute("aria-selected", String(active));
  }
  for (const p of document.querySelectorAll(".panel")) p.hidden = p.id !== `tab-${name}`;
  document.querySelector("main").classList.toggle("fills", name === "visual");
  $("menu").hidden = true;
  if (name === "artists") loadArtists();
  if (name === "playlist") showPlaylist();
  if (name === "unreadable") loadUnreadable();
  if (name === "about") showUsage();
  if (name === "settings") {
    loadDevices();
    loadBanned();
    loadMerges();
    loadLibraries();
  }
}

// ---------- visualization ----------

/** visual.mjs, once its tab was shown; before that nothing of it is loaded. */
let visual = null;
let visualLoading = false;

async function loadVisual() {
  if (visual || visualLoading) return;
  visualLoading = true;
  try {
    const { createVisual } = await import("./visual.mjs");
    visual = createVisual({
      t: (key, params) => t(key, params),
      invoke,
      Channel,
      mobile: MOBILE,
      paused: () => !state.nowPlaying || state.nowPlaying.paused,
      song: () => trackLabel(state.nowPlaying),
    });
  } catch (e) {
    toast(t("viz.failed", { error: String(e) }));
  }
  visualLoading = false;
}

// ---------- now playing ----------

function lookupServiceName(id) {
  const s = state.lookupServices.find((x) => x.id === id) || state.lookupServices[0];
  return s ? s.name : "";
}

/** The playing track; "Connecting…" while nothing plays and the music is still being reached. */
function renderNowLabel() {
  const connecting = !state.nowPlaying && state.configured && isConnecting(state.status);
  $("np-label").textContent = connecting ? t("conn.connecting") : trackLabel(state.nowPlaying);
}

function renderNowPlaying(np) {
  const changed = (np && np.id) !== (state.nowPlaying && state.nowPlaying.id);
  state.nowPlaying = np;
  const label = $("np-label");
  renderNowLabel();
  label.disabled = !np;
  const id = state.settings && state.settings.lookup_service;
  const hint = id === "none" ? "" : t("player.lookup_hint", { service: lookupServiceName(id) });
  label.title = np ? [trackLabel(np), np.album, hint].filter(Boolean).join(" · ") : "";
  label.classList.toggle("no-lookup", id === "none");
  label.classList.toggle("paused", Boolean(np && np.paused));
  renderPosition();
  const chip = $("np-genre");
  chip.textContent = (np && np.genre_display) || "";
  chip.title = chip.textContent;
  chip.hidden = !chip.textContent;
  $("btn-pause").title = np && np.paused ? t("player.resume") : t("player.pause");
  setIcon($("btn-pause"), np && !np.paused ? "pause" : "play");
  $("btn-ban").disabled = !np;
  // A pending ban confirmation was for the previous track.
  if (changed) resetBan();
  // The playlist's cursor moved (or the pause changed nothing there).
  if (changed) playlistMoved();
  if (visual) visual.changed(changed);
}

/** Elapsed / total time and the progress bar, from the last `position` event. */
function renderPosition() {
  const np = state.nowPlaying;
  $("np-progress").hidden = !np;
  if (!np) return;
  const p = state.position && state.position.id === np.id ? state.position : null;
  const ms = p ? p.position_ms : 0;
  const total = (p && p.duration_ms) || np.duration_ms || null;
  const f = progressFraction(ms, total);
  const slider = $("np-seek");
  slider.disabled = f === null;
  // While dragged (and just after), the slider shows where it was let go.
  if (state.seekDragging || !sliderFollows(state.seekTouched, Date.now())) return;
  $("np-time").textContent = positionText(ms, total);
  $("np-time").title = total ? "" : t("player.no_length");
  slider.value = Math.round((f === null ? 0 : f) * SEEK_STEPS);
  fill(slider);
}

/** The length of the playing track, if known. */
function trackLength() {
  const np = state.nowPlaying;
  const p = np && state.position && state.position.id === np.id ? state.position : null;
  return (p && p.duration_ms) || (np && np.duration_ms) || null;
}

function onSeekInput(e) {
  const total = trackLength();
  if (!total) return;
  state.seekDragging = true;
  $("np-time").textContent = positionText(seekTarget(Number(e.target.value), total), total);
}

function onSeekChange(e) {
  state.seekDragging = false;
  const total = trackLength();
  if (!total) return;
  state.seekTouched = Date.now();
  run("seek", { ms: seekTarget(Number(e.target.value), total) });
}

function onPosition(p) {
  state.position = p;
  renderPosition();
}

/** The mini player (only the now-playing bar) on or off; the window follows. */
async function setMini(on) {
  document.body.classList.toggle("mini", on);
  setIcon($("btn-mini"), on ? "expand" : "shrink");
  if (state.settings) state.settings.mini = on;
  if (on) await fitMini();
  else await run("set_mini", { on: false, height: 0 });
}

let fitting = false;
/** Sizes the mini window to the bar: again whenever the bar changes height (a
 * track starts and its position slider shows, the microphone bar comes). */
async function fitMini() {
  if (fitting || !document.body.classList.contains("mini")) return;
  fitting = true;
  try {
    const need = Math.ceil(document.querySelector("header.now").getBoundingClientRect().height);
    let height = need;
    await run("set_mini", { on: true, height });
    // The window may come out shorter than asked (a title bar counted in a
    // limit): grow it by what is missing, so no row is ever cut off.
    for (let i = 0; i < 2; i++) {
      await new Promise((r) => setTimeout(r, 150));
      const missing = need - window.innerHeight;
      if (missing <= 0 || !document.body.classList.contains("mini")) break;
      height += missing;
      await run("set_mini", { on: true, height });
    }
  } finally {
    fitting = false;
  }
}

new ResizeObserver(() => fitMini()).observe(document.querySelector("header.now"));

let banTimer = null;
function resetBan() {
  clearTimeout(banTimer);
  const b = $("btn-ban");
  b.classList.remove("confirm");
  setIcon(b, "ban");
}

async function onBan() {
  const b = $("btn-ban");
  if (!b.classList.contains("confirm")) {
    b.classList.add("confirm");
    b.textContent = t("player.ban_confirm");
    banTimer = setTimeout(resetBan, BAN_CONFIRM_MS);
    return;
  }
  const label = trackLabel(state.nowPlaying);
  resetBan();
  try {
    await invoke("ban_current");
    toast(t("player.banned", { track: label }));
    if (state.tab === "settings") loadBanned();
  } catch (e) {
    toast(String(e));
  }
}

const sendVolume = debounce((v) => run("set_volume", { v }), 60);

/** The volume or the output device changed (the tray, or this window). */
function onAudioChanged({ volume, device }) {
  if (state.settings) Object.assign(state.settings, { volume, device });
  if (sliderFollows(state.volumeTouched, Date.now())) {
    $("volume").value = Math.round(volume * 100);
    fill($("volume"));
  }
  if (state.tab === "settings") {
    const sel = $("device");
    const want = device || "";
    if ([...sel.options].some((o) => o.value === want)) sel.value = want;
    else loadDevices();
  }
}

// ---------- about ----------

function renderAbout() {
  const a = state.about;
  if (!a) return;
  $("about-name").textContent = a.name;
  $("about-version").textContent = t("about.version", { version: a.version });
  $("about-build").textContent = t("about.build", { commit: a.commit, date: a.build_date });
  $("btn-github").title = a.url;
}

/** Memory and CPU, every second while "About" is in view. */
let usageTimer = 0;
async function showUsage() {
  clearTimeout(usageTimer);
  if (state.tab !== "about") return;
  if (!document.hidden && $("about-usage").offsetParent) {
    $("about-usage").textContent = (await invoke("app_usage").catch(() => null)) || "";
  }
  clearTimeout(usageTimer);
  usageTimer = setTimeout(showUsage, 1000);
}

// ---------- track context menu ----------
// The app's own menu (not WebKit's) on every track row and the now-playing bar.
// Items: `{ label, run }`, `{ label, sub: [items] }` (opens in place) or `"-"`.

function closeCtx() {
  const box = $("ctx");
  box.hidden = true;
  box.replaceChildren();
}

function ctxButton(label, onClick, className = "") {
  const b = el("button", { type: "button", textContent: label, className });
  b.setAttribute("role", "menuitem");
  b.addEventListener("click", (e) => {
    e.stopPropagation();
    onClick(b);
  });
  return b;
}

function ctxItems(items, className = "") {
  const out = [];
  for (const item of items) {
    if (item === "-") {
      out.push(el("hr"));
    } else if (item.sub) {
      const sub = el("div", { className: "submenu", hidden: true }, ...ctxItems(item.sub, "indent"));
      const head = ctxButton(`${item.label} ▸`, () => {
        sub.hidden = !sub.hidden;
        head.textContent = `${item.label} ${sub.hidden ? "▸" : "▾"}`;
        placeCtx();
      });
      out.push(head, sub);
    } else {
      out.push(
        ctxButton(
          item.label,
          () => {
            closeCtx();
            item.run();
          },
          className,
        ),
      );
    }
  }
  return out;
}

let ctxAt = { x: 0, y: 0 };
function placeCtx() {
  const box = $("ctx");
  box.style.left = `${Math.max(4, Math.min(ctxAt.x, window.innerWidth - box.offsetWidth - 4))}px`;
  box.style.top = `${Math.max(4, Math.min(ctxAt.y, window.innerHeight - box.offsetHeight - 4))}px`;
}

function openCtx(items, x, y) {
  $("menu").hidden = true;
  const box = $("ctx");
  box.replaceChildren(...ctxItems(items));
  box.hidden = false;
  ctxAt = { x, y };
  placeCtx();
}

/** "Artist – Title (Year)" on the clipboard, with a toast. */
async function copySong(track) {
  const text = trackLabel(track);
  toast((await copyText(text)) ? t("menu.copied", { text }) : t("unreadable.copy_failed"));
}

async function addToPlaylist(ids, at) {
  const n = await run("playlist_add", { ids, at });
  if (n !== undefined) toast(t("playlist.added", { n }));
}

/**
 * The menu of a track `{ id, artist, title, year }`: copy, look up, and (with an
 * id, unless `noAdd`) Play next / Add to end, then `extra` items; `play` puts
 * Play at the top.
 */
function trackMenu(track, { noAdd = false, play = false, extra = [] } = {}) {
  const artist = track.artist || "";
  const title = track.title || "";
  const items = [{ label: t("menu.copy_song"), run: () => copySong(track) }];
  if (play) items.unshift({ label: t("menu.play_track"), run: () => run("play_track", { id: track.id }) }, "-");
  items.push({
    label: t("menu.lookup_on"),
    sub: state.lookupServices.map((s) => ({
      label: s.name,
      run: () => run("lookup_track", { service: s.id, artist, title }),
    })),
  });
  if (artist.trim()) items.push({ label: t("menu.lookup_artist"), run: () => run("lookup_artist", { artist }) });
  if (!noAdd && track.id !== undefined) {
    items.push(
      "-",
      { label: t("menu.play_next"), run: () => addToPlaylist([track.id], "next") },
      { label: t("menu.add_to_end"), run: () => addToPlaylist([track.id], "end") },
    );
  }
  if (extra.length) items.push("-", ...extra);
  return items;
}

/** Right-click / ⋯ on the now-playing bar. */
function nowPlayingMenu(x, y) {
  const np = state.nowPlaying;
  if (!np) return;
  openCtx(
    trackMenu(np, {
      noAdd: true,
      extra: [{ label: t("menu.ban"), run: () => banFromMenu(np) }],
    }),
    x,
    y,
  );
}

async function banFromMenu(np) {
  const track = trackLabel(np);
  const ok = await confirmDialog({ title: t("menu.ban_title", { track }), text: t("menu.ban_text"), okLabel: t("menu.ban") });
  if (!ok) return;
  // The track may have changed while the dialog was open: ban only that one.
  if (!state.nowPlaying || state.nowPlaying.id !== np.id) return;
  try {
    await invoke("ban_current");
    toast(t("player.banned", { track }));
    if (state.tab === "settings") loadBanned();
  } catch (e) {
    toast(String(e));
  }
}

// ---------- playlist ----------
// A windowed list: only the rows in view (plus a margin) are in the page, fetched
// in pages of PL_PAGE rows. The backend's playlist is the only copy of the list.

const PL_ROW_H = 28;
const PL_PAGE = 200;
const PL_OVERSCAN = 12;

const pl = {
  // The last page's header: title, count, total, current_row, version, ….
  meta: null,
  // Row number (in the filtered list) -> row.
  rows: new Map(),
  // Page offsets asked for since the last refresh.
  fetched: new Set(),
  // Bumped by every refresh; answers of older refreshes are dropped.
  gen: 0,
  // Whether the rows were replaced since the last refresh.
  fresh: false,
  version: "",
  filter: null,
  facets: null,
  genres: [],
  // Scroll to the current track once the next page arrives.
  scrollToCurrent: false,
  stale: true,
  // Bumped whenever `rows` change; with the window it says whether the drawn
  // rows are still right (rows are not rebuilt under a click for nothing).
  stamp: 0,
  drawn: "",
  // The playlist version the facets were read for ("" = read them again).
  facetsFor: "",
  // Failed page fetches in a row (they are retried with a back-off).
  retries: 0,
};

function plWindow(total) {
  const main = document.querySelector("main");
  const top = $("pl-list").getBoundingClientRect().top - main.getBoundingClientRect().top;
  return windowRange(top, main.clientHeight, PL_ROW_H, total, PL_OVERSCAN);
}

function rowVisible(row) {
  if (row === null || row === undefined) return false;
  const { start, end } = plWindow(pl.meta ? pl.meta.total : 0);
  return row >= start + PL_OVERSCAN && row < end - PL_OVERSCAN;
}

function showPlaylist() {
  pl.scrollToCurrent = pl.stale || pl.scrollToCurrent;
  pl.stale = false;
  // The facets are read again once a page shows the playlist changed.
  refreshPlaylist();
}

/** Fetches the rows in view again (the list or the cursor changed). */
function refreshPlaylist() {
  pl.gen += 1;
  pl.fresh = false;
  pl.fetched = new Set();
  ensurePages();
}

const refreshPlaylistSoon = debounce(refreshPlaylist, 120);

/** The cursor moved: refresh, following the current track if it was in view. */
function playlistMoved() {
  if (state.tab !== "playlist") {
    pl.stale = true;
    return;
  }
  if (pl.meta && rowVisible(pl.meta.current_row)) pl.scrollToCurrent = true;
  refreshPlaylistSoon();
}

function onPlaylistChanged() {
  if (state.tab !== "playlist") {
    pl.stale = true;
    return;
  }
  refreshPlaylistSoon();
}

function ensurePages() {
  const total = pl.meta ? pl.meta.total : PL_PAGE;
  const { start, end } = plWindow(total);
  const offsets = pageOffsets(start, Math.max(end, start + 1), PL_PAGE);
  for (const offset of offsets) if (!pl.fetched.has(offset)) fetchPage(offset);
}

async function fetchPage(offset) {
  const gen = pl.gen;
  pl.fetched.add(offset);
  const page = await run("get_playlist", { offset, limit: PL_PAGE, filter: pl.filter });
  if (gen !== pl.gen) return;
  if (!page) {
    // Asked again after a pause (a few times), unless a refresh comes first.
    pl.fetched.delete(offset);
    pl.retries += 1;
    const wait = retryDelay(pl.retries);
    if (wait !== null) setTimeout(() => gen === pl.gen && ensurePages(), wait);
    return;
  }
  pl.retries = 0;
  const version = page.version.join(".");
  if (!pl.fresh || version !== pl.version) {
    // First answer since the refresh (or the list changed): start from it.
    pl.rows = new Map();
    pl.fetched = new Set([offset]);
    pl.fresh = true;
    pl.version = version;
  }
  page.rows.forEach((row, i) => pl.rows.set(offset + i, row));
  pl.stamp += 1;
  pl.meta = page;
  if (pl.facetsFor !== version) {
    pl.facetsFor = version;
    if (pl.facets) loadFacetsSoon();
    else loadFacets();
  }
  renderPlaylistHead();
  if (pl.scrollToCurrent) {
    pl.scrollToCurrent = false;
    if (scrollToCurrent()) return;
  }
  renderPlaylistRows();
}

/** Scrolls the current track into view (a third from the top); false if none. */
function scrollToCurrent() {
  const row = pl.meta && pl.meta.current_row;
  if (row === null || row === undefined) return false;
  const main = document.querySelector("main");
  const listTop = $("pl-list").getBoundingClientRect().top - main.getBoundingClientRect().top + main.scrollTop;
  main.scrollTop = Math.max(0, listTop + row * PL_ROW_H - main.clientHeight / 3);
  renderPlaylistRows();
  return true;
}

function renderPlaylistHead() {
  const m = pl.meta;
  if (!m) return;
  $("pl-title").textContent = m.title;
  $("pl-title").title = m.title;
  $("pl-count").textContent = pl.filter
    ? t("playlist.count_filtered", { shown: m.total, n: m.count })
    : t("playlist.count", { n: m.count });
  const empty = $("pl-empty");
  empty.hidden = m.total > 0;
  empty.textContent = m.count ? t("playlist.no_match") : t("playlist.empty");
  $("pl-play-filtered").disabled = !pl.filter || !m.total;
  $("pl-export").disabled = !m.total;
}

function playlistRow(row, pos) {
  const last = pl.meta ? pl.meta.count - 1 : 0;
  const actions = el(
    "span",
    { className: "row-actions" },
    el("button", { type: "button", className: "up", textContent: "↑", title: t("playlist.move_up"), disabled: row.index === 0 }),
    el("button", { type: "button", className: "down", textContent: "↓", title: t("playlist.move_down"), disabled: row.index >= last }),
    el("button", { type: "button", className: "remove", textContent: "×", title: t("playlist.remove") }),
  );
  const label = trackLabel(row);
  const node = el(
    "div",
    { className: `pl-row ${row.state}` },
    el("span", { className: "name", textContent: label, title: label }),
    row.manual ? el("span", { className: "badge", textContent: "+", title: t("playlist.manual_row") }) : "",
    el("span", { className: "dur", textContent: row.duration_ms ? formatTime(row.duration_ms) : "" }),
    actions,
  );
  node.setAttribute("role", "listitem");
  node.style.top = `${pos * PL_ROW_H}px`;
  node.dataset.pos = String(pos);
  return node;
}

function renderPlaylistRows() {
  const list = $("pl-list");
  const total = pl.meta ? pl.meta.total : 0;
  list.style.height = `${total * PL_ROW_H}px`;
  const { start, end } = plWindow(total);
  const drawn = `${start}:${end}:${pl.stamp}:${document.documentElement.lang}`;
  if (drawn !== pl.drawn) {
    pl.drawn = drawn;
    const nodes = [];
    for (let pos = start; pos < end; pos += 1) {
      const row = pl.rows.get(pos);
      if (row) nodes.push(playlistRow(row, pos));
    }
    list.replaceChildren(...nodes);
  }
  ensurePages();
}

let plFrame = 0;
function onMainScroll() {
  if (state.tab !== "playlist" || plFrame) return;
  plFrame = requestAnimationFrame(() => {
    plFrame = 0;
    renderPlaylistRows();
  });
}

function plRowAt(target) {
  const node = target.closest(".pl-row");
  return node ? pl.rows.get(Number(node.dataset.pos)) : null;
}

async function onPlaylistClick(e) {
  const row = plRowAt(e.target);
  if (!row) return;
  const button = e.target.closest("button");
  if (!button) {
    run("playlist_jump", { index: row.index, id: row.id });
  } else if (button.classList.contains("remove")) {
    run("playlist_remove", { index: row.index, id: row.id });
  } else if (button.classList.contains("up") || button.classList.contains("down")) {
    const to = row.index + (button.classList.contains("up") ? -1 : 1);
    run("playlist_move", { from: row.index, to, id: row.id });
  }
}

function onPlaylistMenu(e) {
  const row = plRowAt(e.target);
  if (!row) return;
  e.preventDefault();
  openCtx(
    trackMenu(row, {
      extra: [{ label: t("playlist.remove"), run: () => run("playlist_remove", { index: row.index, id: row.id }) }],
    }),
    e.clientX,
    e.clientY,
  );
}

// Filters: they narrow what is shown (and exported), never the play order.

const filterTyped = debounce(() => applyFilter(), 250);

async function loadFacets() {
  const facets = await run("playlist_facets");
  if (!facets) return;
  pl.facets = facets;
  const keys = new Set(facets.genres.map((g) => g.key));
  const kept = pl.genres.filter((k) => keys.has(k));
  renderFacets();
  if (kept.length !== pl.genres.length) {
    pl.genres = kept;
    applyFilter();
  }
}

const loadFacetsSoon = debounce(loadFacets, 400);

function genreFacetView() {
  return (pl.facets ? pl.facets.genres : []).map((g) =>
    g.key === UNKNOWN_KEY ? { ...g, display: t("genres.unknown") } : g,
  );
}

function renderFacets() {
  const genres = genreFacetView();
  const chosen = new Set(pl.genres);
  $("pl-genre-list").replaceChildren(
    ...genres.map((g) => {
      const box = el("input", { type: "checkbox", checked: chosen.has(g.key) });
      box.dataset.key = g.key;
      return el("label", {}, box, el("span", { className: "name", textContent: g.display }), el("span", { className: "count", textContent: formatCount(g.count) }));
    }),
  );
  $("pl-genres-label").textContent = genresSummary(pl.genres, genres, t);
  const years = pl.facets ? pl.facets.years.map((y) => y.year).sort((a, b) => a - b) : [];
  for (const [id, key] of [["pl-year-from", "playlist.year_from"], ["pl-year-to", "playlist.year_to"]]) {
    const sel = $(id);
    const was = sel.value;
    sel.replaceChildren(
      el("option", { value: "", textContent: t(key) }),
      ...years.map((y) => el("option", { value: String(y), textContent: String(y) })),
    );
    sel.value = years.includes(Number(was)) ? was : "";
  }
}

function readFilter() {
  const year = (id) => ($(id).value ? Number($(id).value) : null);
  return queueFilter({
    text: $("pl-filter").value,
    genres: pl.genres,
    from: year("pl-year-from"),
    to: year("pl-year-to"),
    unknownYear: $("pl-unknown-year").checked,
  });
}

function applyFilter() {
  pl.filter = readFilter();
  $("pl-genres-label").textContent = genresSummary(pl.genres, genreFacetView(), t);
  pl.meta = null;
  pl.rows = new Map();
  pl.stamp += 1;
  $("pl-list").replaceChildren();
  pl.scrollToCurrent = true;
  refreshPlaylist();
}

function clearFilters() {
  $("pl-filter").value = "";
  $("pl-year-from").value = "";
  $("pl-year-to").value = "";
  $("pl-unknown-year").checked = false;
  pl.genres = [];
  renderFacets();
  applyFilter();
}

async function onPlayFiltered() {
  const filter = pl.filter;
  if (!filter || !(await mayReplacePlaylist())) return;
  try {
    await invoke("playlist_play_filtered", { filter });
  } catch (e) {
    toast(String(e));
    return;
  }
  // The new playlist is the filtered tracks: show all of it.
  clearFilters();
}

async function onNewPlaylist() {
  const ok = await confirmDialog({
    title: t("playlist.new_title"),
    text: t("playlist.new_text"),
    okLabel: t("playlist.new_button"),
    danger: false,
  });
  if (ok) run("playlist_new");
}

async function onExport() {
  // What was typed last counts, even within the filter's debounce.
  filterTyped.flush();
  const hint = await run("playlist_export_hint");
  if (!hint) return;
  let filtered = null;
  if (pl.filter) {
    const page = await run("get_playlist", { offset: 0, limit: 1, filter: pl.filter });
    if (!page) return;
    filtered = page.total;
    if (!filtered) {
      toast(t("err.filter_empty"));
      return;
    }
  }
  const answer = await confirmDialog({
    title: t("playlist.export_title"),
    text: t("playlist.export_text", { folder: hint.music_folder }),
    okLabel: t("playlist.export_save"),
    danger: false,
    check: filtered === null ? null : { label: t("playlist.export_only_filtered", { n: filtered }), note: () => "", checked: true },
  });
  if (!answer) return;
  const filter = answer.checked ? pl.filter : null;
  try {
    const done = await invoke("playlist_export_save", {
      file_name: exportFileName(hint.file_stem, new Date()),
      filter,
    });
    if (done) toast(t("playlist.exported", { n: done.count, path: done.path }));
  } catch (e) {
    toast(String(e));
  }
}

// ---------- connection status ----------

function renderStatus(payload, checking = false) {
  state.status = payload;
  state.statusChecking = checking;
  renderNowLabel();
  const dot = $("conn-dot");
  dot.className = "dot" + (payload ? ` ${payload.status}` : "");
  $("conn-text").textContent = payload
    ? connStatusText(payload, t, state.libraries)
    : state.configured || checking
      ? t("conn.checking")
      : t("conn.not_set_up");
  // Each library's state, also when several are fine.
  const tip = statusTooltip(payload, t, state.libraries);
  dot.title = tip;
  $("conn-text").title = tip;
  // A share that did not answer (or a disk that is not there) can be tried again,
  // and the status line opens what is wrong.
  const problem = Boolean(payload) && CONN_PROBLEMS.includes(payload.status);
  $("btn-retry").hidden = !problem;
  $("conn-text").classList.toggle("problem", problem);
  if (!checking) maybeShowConnProblem(payload);
  if (state.libraries.length) renderLibraries();
}

/** The output device runs at a call's sample rate (null: it does not). */
function renderCallQuality(quality) {
  state.callQuality = quality;
  $("call-quality").hidden = !quality;
  $("call-quality").textContent = quality ? t("audio.call_quality", quality) : "";
}

// ---------- connection problems ----------

/** The problem last shown on its own: not shown again until it changes. */
let connProblemShown = "";

function problemLibraries(payload) {
  return payload ? (payload.libraries || []).filter((l) => CONN_PROBLEMS.includes(l.status)) : [];
}

/** A new problem (another library, status or server) opens the popup once. */
function maybeShowConnProblem(payload) {
  const libs = problemLibraries(payload);
  const key = libs.map((l) => `${l.id}:${l.status}:${l.failed ? l.failed.host : ""}`).join("|");
  if (key === connProblemShown) return;
  connProblemShown = key;
  if (key) showConnProblem(payload);
  else closeConnProblem();
}

/** The popup: what is wrong with each library, and what can be done. */
function showConnProblem(payload = state.status) {
  const libs = problemLibraries(payload);
  if (!libs.length) return;
  const items = libs.map((l) => {
    const li = document.createElement("li");
    const text = connProblem(l, t, state.libraries);
    const full = state.libraries.find((k) => k.id === l.id);
    li.textContent = libs.length > 1 ? `${libraryName(full || l, t)}: ${text}` : text;
    return li;
  });
  $("conn-problem-list").replaceChildren(...items);
  const auth = libs.find((l) => l.status === "auth");
  const pw = $("conn-problem-password");
  pw.hidden = !auth;
  pw.onclick = () => {
    closeConnProblem();
    changePassword(auth);
  };
  // macOS: a server on the local network is blocked until fxmp is allowed there.
  $("conn-problem-network").hidden = !(libs.some((l) => l.status === "noroute") && /Mac OS X/.test(navigator.userAgent));
  $("conn-problem").hidden = false;
  (auth ? pw : $("conn-problem-retry")).focus();
}

function closeConnProblem() {
  $("conn-problem").hidden = true;
}

/** Opens the settings at the password of the server that refused it. */
async function changePassword(lib) {
  showTab("settings");
  await loadLibraries();
  const which = lib.failed && lib.failed.which === "secondary" ? "secondary" : "primary";
  let input = null;
  if (lib.id === 1) {
    input = fieldset(which) && fieldset(which).elements.password;
  } else {
    const full = state.libraries.find((k) => k.id === lib.id);
    if (full) {
      openLibraryForm(full, "smb");
      input = libFieldset(which) && libFieldset(which).elements.password;
    }
  }
  if (input) {
    input.scrollIntoView({ block: "center" });
    input.focus();
  }
}

/** "Retry": fresh connections to every library, checked again now. */
async function retryConnection() {
  $("btn-retry").hidden = true;
  $("conn-text").textContent = t("conn.checking");
  $("conn-dot").className = "dot";
  await run("retry_connection");
}

// ---------- scan ----------

let scanNoteTimer = null;
function renderScanProgress(progress) {
  const started = !state.scanning;
  state.scanning = true;
  if (started) renderGenres();
  const text = scanProgressText(progress, t);
  state.scanText = { progress };
  clearTimeout(scanNoteTimer);
  $("genre-scan").textContent = text;
  $("genre-scan").hidden = false;
  $("scan-status").textContent = text;
  $("btn-scan").disabled = true;
  $("btn-scan-cancel").hidden = false;
}

function renderScanDone(done) {
  state.scanning = false;
  const text = scanDoneText(done, t);
  state.scanText = { done };
  $("genre-scan").textContent = text;
  $("scan-status").textContent = text;
  $("btn-scan").disabled = false;
  $("btn-scan-cancel").hidden = true;
  clearTimeout(scanNoteTimer);
  scanNoteTimer = setTimeout(() => ($("genre-scan").hidden = true), 8000);
  renderGenres();
  if (state.tab === "settings") loadLibraries();
  const rescan = state.rescanIfCancelled && done.cancelled && Boolean(done.cancel_reason);
  state.rescanIfCancelled = false;
  if (rescan) startScan();
}

function renderScanIdle() {
  state.scanning = false;
  $("genre-scan").hidden = true;
  $("btn-scan").disabled = false;
  $("btn-scan-cancel").hidden = true;
  renderGenres();
}

/** Re-reads the scan state from the backend (after a failed start, say). */
async function syncScanStatus() {
  const scan = await run("get_scan_status");
  if (!scan) return;
  if (scan.scanning) renderScanProgress(scan.progress);
  else renderScanIdle();
}

// Shown before the request: the scan's own events (`scan-progress`, then
// `scan-done`) may arrive before the reply and must have the last word.
async function startScan() {
  renderScanProgress(null);
  try {
    await invoke("start_scan");
  } catch (e) {
    toast(String(e));
    syncScanStatus();
  }
}

// ---------- genres ----------

async function loadGenres() {
  const genres = await run("get_genres");
  if (!genres) return;
  state.genres = genres;
  const keys = new Set(genres.map((g) => g.key));
  for (const k of state.selected) if (!keys.has(k)) state.selected.delete(k);
  renderGenres();
}

const refreshGenres = debounce(loadGenres, 500);

/** The genres as shown: Unknown in the current language. */
function genreView() {
  return state.genres.map((g) => (g.key === UNKNOWN_KEY ? { ...g, display: t("genres.unknown") } : g));
}

function renderGenres() {
  const shown = filterGenres(genreView(), $("genre-filter").value);
  const { known, unsupported, unknown } = genreSections(shown);
  const frag = document.createDocumentFragment();
  for (const g of [...known, null, ...unsupported, ...unknown]) {
    // The "Unsupported genres" heading: names from the tags, and Unknown.
    if (g === null) {
      if (unsupported.length + unknown.length && known.length) {
        frag.append(el("li", { className: "group-head", textContent: t("genres.unsupported") }));
      }
      continue;
    }
    const li = el(
      "li",
      {},
      el("input", { type: "checkbox", checked: state.selected.has(g.key), title: t("genres.select") }),
      el("span", { className: "name", textContent: g.display, title: t("genres.play", { name: g.display }) }),
      el("span", { className: "count", textContent: formatCount(g.count) }),
    );
    // Unknown cannot be merged: it holds the tracks with no known genre.
    if (g.key !== UNKNOWN_KEY) li.append(el("button", { className: "more", textContent: "⋯", title: t("genres.merge_into") }));
    li.dataset.key = g.key;
    frag.append(li);
  }
  $("genre-list").replaceChildren(frag);

  const empty = $("genre-empty");
  if (!state.genres.length) {
    empty.textContent = state.scanning
      ? t("genres.empty_scanning")
      : state.configured
        ? t("genres.empty_configured")
        : t("genres.empty_unconfigured");
  } else if (!shown.length) {
    empty.textContent = t("genres.no_match");
  }
  empty.hidden = Boolean(shown.length);
  // An empty library offers the refresh right here.
  $("btn-empty-scan").hidden = Boolean(state.genres.length) || !state.configured || state.scanning;
  $("btn-play-all").disabled = !state.genres.length;
  renderSelection();
}

function renderSelection() {
  const n = state.selected.size;
  const b = $("btn-play-selected");
  b.disabled = n === 0;
  b.textContent = n ? t("genres.play_selected_n", { n }) : t("genres.play_selected");
  const add = $("btn-add-selected");
  add.disabled = n === 0;
  add.textContent = n ? t("genres.add_selected_n", { n }) : t("genres.add_selected");
}

/** Adds the genres' tracks to the playing playlist, without stopping it. */
async function addGenres(keys) {
  if (!keys.length) return;
  const n = await run("playlist_add_genres", { keys });
  if (n !== undefined) toast(t("playlist.added", { n }));
}

/** Whether the playlist may be replaced: asks when tracks added by hand would go. */
async function mayReplacePlaylist() {
  if (!(await run("playlist_asks_replace"))) return true;
  return Boolean(
    await confirmDialog({
      title: t("playlist.replace_title"),
      text: t("playlist.replace_text"),
      okLabel: t("playlist.replace_button"),
      danger: false,
    }),
  );
}

async function playGenres(keys) {
  if (await mayReplacePlaylist()) run("play_genres", { keys });
}

async function playAlbum(artist, album) {
  if (await mayReplacePlaylist()) run("play_album", { artist, album });
}

function genreOf(key) {
  return state.genres.find((g) => g.key === key);
}

function openMenu(key, x, y) {
  const menu = $("menu");
  menu.dataset.key = key;
  // "Unknown" cannot be merged, only added.
  menu.querySelector('[data-action="merge"]').hidden = key === UNKNOWN_KEY;
  menu.hidden = false;
  const w = menu.offsetWidth;
  const h = menu.offsetHeight;
  menu.style.left = `${Math.min(x, window.innerWidth - w - 4)}px`;
  menu.style.top = `${Math.min(y, window.innerHeight - h - 4)}px`;
}

/** The known genre names (loaded once; the list is fixed in the app). */
async function knownGenres() {
  if (!state.knownGenres) state.knownGenres = (await run("known_genres")) || null;
  return state.knownGenres || [];
}

/** Asks which genre to merge `from` into; resolves to its name, or null if cancelled. */
function askMergeTarget(from, known) {
  return new Promise((resolve) => {
    const overlay = $("dialog");
    const form = $("dialog-form");
    const filter = $("dialog-filter");
    const choices = $("dialog-choices");
    const fill = () => {
      const names = mergeChoices(known, state.genres, from.key, filter.value);
      choices.replaceChildren(...names.map((n) => el("option", { value: n, textContent: n })));
      if (names.length) choices.selectedIndex = 0;
    };
    $("dialog-title").textContent = t("merge.title", { name: from.display });
    filter.value = "";
    fill();
    overlay.hidden = false;
    filter.focus();
    const finish = (value) => {
      overlay.hidden = true;
      form.onsubmit = null;
      filter.oninput = null;
      choices.ondblclick = null;
      $("dialog-cancel").onclick = null;
      overlay.onkeydown = null;
      resolve(value);
    };
    filter.oninput = fill;
    form.onsubmit = (e) => {
      e.preventDefault();
      finish(choices.value || null);
    };
    choices.ondblclick = () => finish(choices.value || null);
    $("dialog-cancel").onclick = () => finish(null);
    overlay.onkeydown = (e) => {
      if (e.key === "Escape") finish(null);
      // Arrow keys in the filter move through the list.
      else if (e.target === filter && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
        e.preventDefault();
        const i = choices.selectedIndex + (e.key === "ArrowDown" ? 1 : -1);
        if (i >= 0 && i < choices.options.length) choices.selectedIndex = i;
      }
    };
  });
}

async function onMenuAction(action) {
  const menu = $("menu");
  menu.hidden = true;
  const g = genreOf(menu.dataset.key);
  if (g && action === "add") return addGenres([g.key]);
  if (!g || action !== "merge") return;
  const into = await askMergeTarget(g, await knownGenres());
  if (!into) return;
  try {
    await invoke("merge_genre", { from_key: g.key, into_display: into });
    state.selected.delete(g.key);
    toast(t("merge.done", { from: g.display, into }));
  } catch (e) {
    toast(String(e));
  }
}

// ---------- artists ----------
// Re-renders (a scan reports new genres every few seconds) keep the open artists
// and albums, the search text and what is in view. They draw from the albums and
// tracks already loaded; then the open ones are read again and only rows that
// changed are replaced, so nothing flickers.

const albumKey = (artist, album) => `${artist}\u0000${album}`;
const rowKey = (x) => JSON.stringify(x);

/**
 * Runs `change` (a DOM change in the list) keeping the first artist in view where
 * it was on screen: rows added or removed above it do not move the view.
 */
function keepAnchor(change) {
  const main = document.querySelector("main");
  const top = main.getBoundingClientRect().top;
  const artists = () => [...$("artist-list").children].filter((li) => li.classList.contains("artist"));
  const anchor = artists().find((li) => li.getBoundingClientRect().bottom > top);
  const name = anchor ? anchor.dataset.artist : null;
  const before = anchor ? anchor.getBoundingClientRect().top : 0;
  const scroll = main.scrollTop;
  change();
  const now = name === null ? null : artists().find((li) => li.dataset.artist === name);
  if (now) main.scrollTop += now.getBoundingClientRect().top - before;
  else main.scrollTop = scroll;
}

async function loadArtists() {
  if (state.artists && !state.artistsStale) return;
  state.artistsStale = false;
  const artists = await run("list_artists");
  if (!artists) return;
  if (!sameItems(state.artists, artists)) {
    state.artists = artists;
    state.expanded = keepExpanded(state.expanded, artists);
    keepAnchor(renderArtists);
  }
  searchSongs();
  // The library changed: open artists and albums may have more (or fewer) rows.
  for (const li of document.querySelectorAll("#artist-list > li.artist.open")) refreshAlbums(li);
}

const reloadArtists = debounce(loadArtists, 1000);

/**
 * Draws the artist list from what is loaded: open artists keep their drawn
 * albums and tracks (`reuse`, off after a language change) or are drawn from
 * the cache.
 */
function renderArtists(reuse = true) {
  const drawn = new Map(
    reuse ? [...document.querySelectorAll("#artist-list > li.albums-wrap")].map((w) => [w.dataset.artist, w]) : [],
  );
  const all = state.artists || [];
  const { items, total, truncated } = limitMatches(all, $("artist-filter").value, ARTIST_LIMIT);
  const frag = document.createDocumentFragment();
  for (const name of items) {
    const open = state.expanded.has(name);
    const li = el("li", { className: open ? "artist open" : "artist" }, el("span", { className: "name", textContent: name || t("artists.unknown"), title: name }));
    li.dataset.artist = name;
    frag.append(li);
    const albums = open && state.albumCache.get(name);
    if (albums) frag.append(drawn.get(name) || albumsWrap(name, albums));
  }
  const { songs, total: songTotal } = state.songs || { songs: [], total: 0 };
  if (songs.length) {
    const heading =
      songTotal > songs.length ? t("artists.songs_truncated", { shown: songs.length, total: songTotal }) : t("artists.songs");
    frag.append(
      el("li", { className: "group-head", textContent: heading }),
      el("li", { className: "tracks-wrap" }, el("ul", { className: "album-tracks songs" }, ...songs.map((s) => trackRow({ ...s, track_no: null }, "")))),
    );
  }
  $("artist-list").replaceChildren(frag);
  const note = $("artist-note");
  if (!all.length) note.textContent = t("artists.none");
  else if (!total && !songs.length) note.textContent = t("artists.no_match");
  else if (truncated)
    note.textContent = t("artists.truncated", { shown: items.length, total });
  note.hidden = Boolean(total || songs.length) && !truncated;
  // Open artists whose albums are not loaded yet.
  for (const li of document.querySelectorAll("#artist-list > li.artist.open")) {
    if (!state.albumCache.has(li.dataset.artist)) refreshAlbums(li);
  }
}

/** Finds the songs for the search text (two letters or more) and shows them. */
async function searchSongs() {
  const text = $("artist-filter").value.trim();
  const found = text.length < 2 ? null : await run("search_songs", { text });
  // Typed on meanwhile, or nothing new.
  if (text !== $("artist-filter").value.trim() || rowKey(found || null) === rowKey(state.songs)) return;
  state.songs = found || null;
  keepAnchor(renderArtists);
}

/** An artist's albums; `tracks` (album name -> drawn tracks) are reused. */
function albumsWrap(artist, albums, tracks = new Map()) {
  const ul = el("ul", { className: "albums" });
  for (const album of albums) {
    const a = el(
      "li",
      { className: "album" },
      el("span", { className: "name", textContent: albumLabel(album, t), title: t("albums.play") }),
      el("button", { type: "button", className: "tracks", textContent: "▾", title: t("albums.tracks") }),
      el("button", { type: "button", className: "add", textContent: "+", title: t("albums.more") }),
    );
    a.dataset.artist = artist;
    a.dataset.album = album.name;
    ul.append(a);
    if (state.openAlbums.has(albumKey(artist, album.name))) {
      a.classList.add("open");
      ul.append(tracks.get(album.name) || tracksWrap(a));
    }
  }
  if (!albums.length) ul.append(el("li", { className: "note", textContent: t("albums.none") }));
  const wrap = el("li", { className: "albums-wrap" }, ul);
  wrap.dataset.artist = artist;
  return wrap;
}

/** Reads an open artist's albums; redraws them only if they changed, then
 * refreshes the tracks of its open albums. */
async function refreshAlbums(li) {
  const artist = li.dataset.artist;
  const albums = await run("list_albums", { artist });
  if (!albums || !li.isConnected || !state.expanded.has(artist)) return;
  const changed = rowKey(albums) !== rowKey(state.albumCache.get(artist));
  state.albumCache.set(artist, albums);
  const next = li.nextElementSibling;
  const wrap = next && next.classList.contains("albums-wrap") ? next : null;
  if (changed || !wrap) {
    // The tracks already drawn under open albums are moved over, not redrawn.
    const drawn = new Map();
    for (const tw of wrap ? wrap.querySelectorAll("li.tracks-wrap") : []) {
      const album = tw.previousElementSibling;
      if (album && album.dataset.album !== undefined) drawn.set(album.dataset.album, tw);
    }
    keepAnchor(() => {
      const fresh = albumsWrap(artist, albums, drawn);
      if (wrap) wrap.replaceWith(fresh);
      else li.after(fresh);
    });
  }
  for (const a of li.nextElementSibling.querySelectorAll("li.album.open")) {
    const tracks = a.nextElementSibling && a.nextElementSibling.querySelector("ul.album-tracks");
    if (tracks) loadTracks(artist, a.dataset.album, tracks);
  }
}

function toggleAlbums(li) {
  const artist = li.dataset.artist;
  if (state.expanded.has(artist)) {
    state.expanded.delete(artist);
    const next = li.nextElementSibling;
    if (next && next.classList.contains("albums-wrap")) next.remove();
    li.classList.remove("open");
    return;
  }
  state.expanded.add(artist);
  li.classList.add("open");
  const cached = state.albumCache.get(artist);
  if (cached) li.after(albumsWrap(artist, cached));
  // Read again on every open (the library may have changed).
  refreshAlbums(li);
}

/** The tracks under an open album: from the cache at once, else when they arrive. */
function tracksWrap(albumLi) {
  const { artist, album } = albumLi.dataset;
  const ul = el("ul", { className: "album-tracks" });
  const cached = state.trackCache.get(albumKey(artist, album));
  if (cached) patchTracks(ul, cached, artist);
  else loadTracks(artist, album, ul);
  return el("li", { className: "tracks-wrap" }, ul);
}

async function loadTracks(artist, album, ul) {
  const tracks = await run("list_album_tracks", { artist, album });
  if (!tracks || !ul.isConnected) return;
  state.trackCache.set(albumKey(artist, album), tracks);
  keepAnchor(() => patchTracks(ul, tracks, artist));
}

/** Makes `ul` show `tracks`, replacing only the rows that changed. */
function patchTracks(ul, tracks, artist) {
  const keys = tracks.map(rowKey);
  const plan = patchPlan([...ul.children].map((li) => li.dataset.key || ""), keys);
  for (const i of plan.replace) ul.children[i].replaceWith(trackRow(tracks[i], artist));
  for (let n = 0; n < plan.remove; n += 1) ul.lastElementChild.remove();
  for (let i = keys.length - plan.add; i < keys.length; i += 1) ul.append(trackRow(tracks[i], artist));
}

function trackRow(tr, artist) {
  const label = [tr.track_no ? `${tr.track_no}.` : "", trackLabel({ ...tr, artist: tr.artist === artist ? "" : tr.artist })]
    .filter(Boolean)
    .join(" ");
  const li = el(
    "li",
    { className: "track" },
    el("span", { className: "name", textContent: label, title: trackLabel(tr) }),
    el("span", { className: "dur", textContent: tr.duration_ms ? formatTime(tr.duration_ms) : "" }),
    el("button", { type: "button", className: "more", textContent: "⋯", title: t("albums.more") }),
  );
  li.dataset.key = rowKey(tr);
  trackOf.set(li, tr);
  return li;
}

/** Track rows (Artists) -> their track. */
const trackOf = new WeakMap();

function toggleTracks(albumLi) {
  const { artist, album } = albumLi.dataset;
  const key = albumKey(artist, album);
  const next = albumLi.nextElementSibling;
  if (state.openAlbums.has(key)) {
    state.openAlbums.delete(key);
    albumLi.classList.remove("open");
    if (next && next.classList.contains("tracks-wrap")) next.remove();
    return;
  }
  state.openAlbums.add(key);
  albumLi.classList.add("open");
  const wrap = tracksWrap(albumLi);
  albumLi.after(wrap);
  // Shown from the cache: read again in case the album changed.
  if (state.trackCache.has(key)) loadTracks(artist, album, wrap.firstElementChild);
}

function albumMenu(artist, album) {
  const add = (at) => async () => {
    const n = await run("playlist_add_album", { artist, album, at });
    if (n !== undefined) toast(t("playlist.added", { n }));
  };
  return [
    { label: t("menu.play_album"), run: () => playAlbum(artist, album) },
    "-",
    { label: t("menu.play_next"), run: add("next") },
    { label: t("menu.add_to_end"), run: add("end") },
  ];
}

function onArtistClick(e) {
  const li = e.target.closest("li");
  if (!li) return;
  const button = e.target.closest("button");
  if (li.classList.contains("artist")) {
    toggleAlbums(li);
  } else if (li.classList.contains("album")) {
    const { artist, album } = li.dataset;
    if (button && button.classList.contains("tracks")) toggleTracks(li);
    else if (button && button.classList.contains("add")) {
      e.stopPropagation();
      const r = button.getBoundingClientRect();
      openCtx(albumMenu(artist, album), r.left, r.bottom);
    } else playAlbum(artist, album);
  } else if (li.classList.contains("track") && trackOf.has(li)) {
    e.stopPropagation();
    openCtx(trackMenu(trackOf.get(li), { play: true }), e.clientX, e.clientY);
  }
}

function onArtistMenu(e) {
  const li = e.target.closest("li");
  if (!li) return;
  if (li.classList.contains("album")) {
    e.preventDefault();
    openCtx(albumMenu(li.dataset.artist, li.dataset.album), e.clientX, e.clientY);
  } else if (li.classList.contains("track") && trackOf.has(li)) {
    e.preventDefault();
    openCtx(trackMenu(trackOf.get(li), { play: true }), e.clientX, e.clientY);
  }
}

// ---------- unreadable files ----------

function renderUnreadableTab() {
  $("tab-btn-unreadable").textContent = unreadableTabLabel(state.unreadableCount, t);
}

async function loadUnreadableCount() {
  const n = await run("unreadable_count");
  if (n === undefined) return;
  state.unreadableCount = n;
  renderUnreadableTab();
}

async function loadUnreadable() {
  const rows = await run("list_unreadable");
  if (!rows) return;
  state.unreadable = rows;
  state.unreadableCount = rows.length;
  renderUnreadableTab();
  renderUnreadable();
}

function renderUnreadable() {
  const rows = state.unreadable || [];
  const lang = document.documentElement.lang || "en";
  const frag = document.createDocumentFragment();
  for (const row of rows) {
    const reason = reasonText(row.code, t);
    const meta = el("div", { className: "meta" });
    const parts = [reason, t("unreadable.fails", { n: row.fail_count }), formatWhen(row.at, lang)].filter(Boolean);
    meta.append(parts.join(" · "));
    if (row.excluded) meta.append(" · ", el("span", { className: "excluded", textContent: t("unreadable.excluded") }));
    if (row.message) meta.title = row.message;
    const li = el(
      "li",
      {},
      el("div", { className: "info" }, el("span", { className: "path", textContent: row.path, title: row.path }), meta),
      el(
        "div",
        { className: "actions" },
        el("button", { className: "copy", textContent: t("unreadable.copy") }),
        el("button", { className: "retry", textContent: t("unreadable.retry") }),
      ),
    );
    li.dataset.id = row.id;
    frag.append(li);
  }
  $("unreadable-list").replaceChildren(frag);
  $("unreadable-empty").hidden = rows.length > 0;
  $("btn-copy-all").disabled = !rows.length;
  $("btn-retry-all").disabled = !rows.length;
}

/** After `unreadable-changed`: the count always, the list when it is on screen. */
const refreshUnreadable = debounce(() => {
  if (state.tab === "unreadable") loadUnreadable();
  else loadUnreadableCount();
}, 300);

async function retryUnreadable(id) {
  try {
    await invoke("retry_unreadable", { id });
  } catch (e) {
    toast(String(e));
  }
  loadUnreadable();
}

// ---------- danger zone ----------

/**
 * Asks for confirmation. `check` (optional) adds a checkbox: `{ label, note(checked),
 * checked }`. `danger: false` makes the button a plain one. Resolves to
 * `{ checked }` when confirmed, null when cancelled.
 */
function confirmDialog({ title, text, okLabel, check, danger = true }) {
  return new Promise((resolve) => {
    const overlay = $("confirm");
    const box = $("confirm-check");
    const note = $("confirm-note");
    $("confirm-title").textContent = title;
    $("confirm-text").textContent = text;
    $("confirm-ok").textContent = okLabel;
    $("confirm-ok").className = danger ? "danger-solid" : "primary";
    $("confirm-check-row").hidden = !check;
    box.checked = Boolean(check && check.checked);
    const renderNote = () => {
      const value = check ? check.note(box.checked) : "";
      note.hidden = !value;
      note.textContent = value;
    };
    if (check) $("confirm-check-label").textContent = check.label;
    renderNote();
    overlay.hidden = false;
    $("confirm-cancel").focus();
    const finish = (value) => {
      overlay.hidden = true;
      $("confirm-form").onsubmit = null;
      $("confirm-cancel").onclick = null;
      box.onchange = null;
      overlay.onkeydown = null;
      resolve(value);
    };
    box.onchange = renderNote;
    $("confirm-form").onsubmit = (e) => {
      e.preventDefault();
      finish({ checked: box.checked });
    };
    $("confirm-cancel").onclick = () => finish(null);
    overlay.onkeydown = (e) => {
      if (e.key === "Escape") finish(null);
    };
  });
}

async function onReset() {
  const answer = await confirmDialog({
    title: t("settings.reset_title"),
    text: t("settings.reset_text"),
    okLabel: t("settings.reset_button"),
    check: {
      label: t("settings.reset_forget"),
      note: (forget) => t(forget ? "settings.reset_forget_text" : "settings.reset_keep_servers"),
    },
  });
  if (!answer) return;
  let settings;
  try {
    settings = await invoke("reset_settings", { forget_servers: answer.checked });
  } catch (e) {
    toast(String(e));
    // Part of it may have happened (passwords deleted): show what is saved now.
    settings = await run("get_settings");
    if (!settings) return;
  }
  state.settings = settings;
  state.configured = !missingUsername(settings.primary) || settings.libraries.length > 0;
  renderSettings(settings);
  closeLibraryForm();
  loadLibraries();
  loadDevices();
  if (!state.configured) renderStatus(null);
  renderGenres();
  toast(t("settings.reset_done"));
}

async function onClear() {
  const answer = await confirmDialog({
    title: t("settings.clear_title"),
    text: t("settings.clear_text"),
    okLabel: t("settings.clear_button"),
  });
  if (!answer) return;
  try {
    await invoke("clear_library");
  } catch (e) {
    toast(String(e));
    return;
  }
  state.genres = [];
  state.selected.clear();
  state.artists = null;
  state.artistsStale = true;
  state.songs = null;
  state.albumCache.clear();
  state.trackCache.clear();
  state.unreadable = null;
  state.unreadableCount = 0;
  if (state.settings) state.settings.last_selection = [];
  renderUnreadableTab();
  renderArtists();
  loadBanned();
  loadLibraries();
  showTab("genres");
  renderGenres();
  toast(t("settings.clear_done"));
}

// ---------- settings ----------

const serverFields = ["host", "share", "root", "username", "domain"];

function fieldset(which) {
  return document.querySelector(`fieldset[data-server="${which}"]`);
}

/** The saved config of a server (null if not saved). */
function savedServer(which) {
  const s = state.settings;
  return s ? (which === "primary" ? s.primary : s.secondary) : null;
}

function updatePasswordHint(which) {
  const pw = fieldset(which).elements.password;
  pw.placeholder = passwordRequired(savedServer(which), readServer(which))
    ? t("settings.password_required")
    : t("settings.password_keep");
}

function fillServer(which, cfg) {
  const fs = fieldset(which);
  for (const f of serverFields) fs.elements[f].value = cfg[f] || "";
  fs.elements.enabled.checked = cfg.enabled !== false;
  fs.elements.password.value = "";
  fs.querySelector(".test-result").textContent = "";
  updatePasswordHint(which);
}

function readServer(which) {
  const fs = fieldset(which);
  const values = { enabled: fs.elements.enabled.checked };
  for (const f of serverFields) values[f] = fs.elements[f].value;
  return serverFromForm(values);
}

function renderSettings(s) {
  fillServer("primary", s.primary);
  // A backup server usually has the same share and folder: only those are filled in.
  fillServer("secondary", s.secondary || { ...s.primary, host: "", username: "", domain: null });
  $("use-secondary").checked = Boolean(s.secondary);
  fieldset("secondary").hidden = !s.secondary;
  $("notify").checked = s.notify;
  $("autostart").checked = s.autostart;
  $("crossfade-on").checked = s.crossfade_enabled;
  $("crossfade-secs").value = s.crossfade_secs;
  $("crossfade-secs").disabled = !s.crossfade_enabled;
  $("crossfade-label").textContent = t("settings.seconds", { n: s.crossfade_secs });
  $("normalize").checked = s.normalize;
  $("fill-speakers").checked = s.fill_speakers;
  $("restore-rate").checked = s.restore_rate !== false;
  $("resume-autoplay").checked = s.resume_autoplay;
  $("close-to-tray").checked = s.close_to_tray;
  $("mic-duck").value = s.mic_duck || "lower";
  $("mic-level").value = s.mic_level;
  $("mic-level-label").textContent = t("settings.mic_level", { n: s.mic_level });
  enableMicLevel();
  $("mic-apps").value = s.mic_apps || "";
  renderLookupServices();
  $("volume").value = Math.round(s.volume * 100);
  fill($("volume"));
}

/** Only lowering (at once, or as an answer) uses the level. */
function enableMicLevel() {
  $("mic-level").disabled = !["lower", "ask"].includes($("mic-duck").value);
}

function renderLookupServices() {
  const sel = $("lookup-service");
  sel.replaceChildren(
    ...state.lookupServices.map((s) => el("option", { value: s.id, textContent: s.name })),
    el("option", { value: "none", textContent: t("settings.lookup_none") }),
  );
  if (state.settings) sel.value = state.settings.lookup_service || "lastfm";
}

async function onTest(button) {
  const which = button.dataset.which;
  const fs = fieldset(which);
  const out = fs.querySelector(".test-result");
  const server = readServer(which);
  out.className = "test-result";
  if (!server.host || missingUsername(server)) {
    out.textContent = t("settings.test_missing");
    out.classList.add("bad");
    return;
  }
  out.textContent = t("settings.testing");
  button.disabled = true;
  try {
    const status = await invoke("test_connection", {
      which,
      server,
      password: fs.elements.password.value || null,
    });
    out.textContent = status === "ok" ? t("settings.test_ok") : connMessage(status, t);
    out.classList.add(status === "ok" ? "ok" : "bad");
  } catch (e) {
    out.textContent = String(e);
    out.classList.add("bad");
  } finally {
    button.disabled = false;
  }
}

async function onSave(e) {
  e.preventDefault();
  const result = $("save-result");
  result.className = "result bad";
  const primary = readServer("primary");
  const secondary = $("use-secondary").checked ? readServer("secondary") : null;
  if (noServerOn(primary, secondary)) {
    result.textContent = t("settings.no_server_on");
    fieldset("primary").elements.enabled.focus();
    return;
  }
  for (const [which, srv] of [["primary", primary], ["secondary", secondary]]) {
    if (!srv) continue;
    const els = fieldset(which).elements;
    let missing = null;
    if (!srv.host) {
      missing = "host";
      result.textContent = t(`settings.missing_host_${which}`);
    } else if (missingUsername(srv)) {
      missing = "username";
      result.textContent = t(`settings.missing_user_${which}`);
    } else if (!els.password.value && passwordRequired(savedServer(which), srv)) {
      missing = "password";
      result.textContent = t(`settings.missing_password_${which}`);
    }
    if (missing) {
      els[missing].focus();
      return;
    }
  }
  const submit = e.submitter || document.querySelector("#servers-form button[type=submit]");
  submit.disabled = true;
  result.textContent = "";
  try {
    // Start from the live settings: volume and playback options change outside this form.
    const current = await invoke("get_settings");
    const settings = {
      ...current,
      primary,
      secondary,
      notify: $("notify").checked,
      autostart: $("autostart").checked,
    };
    // The monitor reports the new status right after the save, possibly
    // before the reply: show "checking" first, never after.
    renderStatus(null, true);
    await invoke("save_settings", {
      settings,
      primary_password: fieldset("primary").elements.password.value || null,
      secondary_password: secondary ? fieldset("secondary").elements.password.value || null : null,
    });
    state.settings = settings;
    state.configured = true;
    fillServer("primary", primary);
    if (secondary) fillServer("secondary", secondary);
    result.className = "result";
    result.textContent = t("settings.saved");
    // Empty catalog: fill it straight away. A running scan is cancelled by the
    // backend when the servers changed; start again once it has stopped.
    if (!state.genres.length) {
      if (state.scanning) state.rescanIfCancelled = true;
      else startScan();
    }
  } catch (err) {
    result.textContent = String(err);
    renderStatus((await run("get_connection_status")) || null);
  } finally {
    submit.disabled = false;
  }
}

// ---------- libraries ----------

async function loadLibraries() {
  const libs = await run("get_libraries");
  if (!libs) return;
  state.libraries = libs;
  renderLibraries();
  // The status names unnamed libraries (and unreachable shares) from the list.
  renderStatus(state.status, state.statusChecking);
}

function libraryStatus(id) {
  const libs = (state.status && state.status.libraries) || [];
  const found = libs.find((l) => l.id === id);
  return found ? found.status : null;
}

function renderLibraries() {
  $("libraries-list").replaceChildren(
    ...state.libraries.map((lib) => {
      const status = lib.enabled ? libraryStatus(lib.id) : null;
      const dot = el("span", {
        className: "dot" + (status ? ` ${status}` : ""),
        title: status ? connMessage(status, t) : "",
      });
      const type = t(lib.source.type === "local" ? "libraries.type_local" : "libraries.type_smb");
      const details = `${type} · ${lib.location} · ${t("libraries.tracks", { n: lib.tracks })}`;
      const on = el("input", { type: "checkbox", checked: lib.enabled });
      on.addEventListener("change", () => setLibraryEnabled(lib, on));
      const edit = el("button", { type: "button", textContent: t("libraries.edit") });
      edit.addEventListener("click", () => openLibraryForm(lib, lib.source.type));
      const actions = [el("label", { className: "check" }, on, el("span", { textContent: t("libraries.enabled") })), edit];
      if (lib.id !== 1) {
        const remove = el("button", { type: "button", className: "danger", textContent: t("libraries.remove") });
        remove.addEventListener("click", () => removeLibrary(lib));
        actions.push(remove);
      }
      return el(
        "li",
        { className: "library" + (lib.enabled ? "" : " off") },
        dot,
        el(
          "div",
          { className: "library-text" },
          el("div", { className: "library-name", textContent: libraryName(lib, t) }),
          el("div", { className: "note", textContent: details }),
        ),
        el("div", { className: "library-actions" }, ...actions),
      );
    }),
  );
  if (state.editing) renderLibraryFormTitle();
}

async function setLibraryEnabled(lib, box) {
  box.disabled = true;
  try {
    await invoke("set_library_enabled", { id: lib.id, enabled: box.checked });
  } catch (e) {
    toast(String(e));
    box.checked = !box.checked;
  } finally {
    box.disabled = false;
  }
  loadLibraries();
}

async function removeLibrary(lib) {
  const name = libraryName(lib, t);
  const answer = await confirmDialog({
    title: t("libraries.remove_title", { name }),
    text: t("libraries.remove_text", { tracks: t("libraries.tracks", { n: lib.tracks }) }),
    okLabel: t("libraries.remove_button"),
  });
  if (!answer) return;
  try {
    await invoke("remove_library", { id: lib.id });
    toast(t("libraries.removed"));
    if (state.editing && state.editing.id === lib.id) closeLibraryForm();
  } catch (e) {
    toast(String(e));
  }
  loadLibraries();
}

function libFieldset(which) {
  return document.querySelector(`fieldset[data-libserver="${which}"]`);
}

function readLibServer(which) {
  const fs = libFieldset(which);
  const values = { enabled: fs.elements.enabled.checked };
  for (const f of serverFields) values[f] = fs.elements[f].value;
  return serverFromForm(values);
}

/** The edited library's saved server (null for a new library or server). */
function savedLibServer(which) {
  const lib = state.editing && state.editing.saved;
  if (!lib || lib.source.type !== "smb") return null;
  return which === "primary" ? lib.source.primary : lib.source.secondary;
}

function updateLibPasswordHint(which) {
  const pw = libFieldset(which).elements.password;
  pw.placeholder = passwordRequired(savedLibServer(which), readLibServer(which))
    ? t("settings.password_required")
    : t("settings.password_keep");
}

function fillLibServer(which, cfg) {
  const fs = libFieldset(which);
  for (const f of serverFields) fs.elements[f].value = (cfg && cfg[f]) || "";
  fs.elements.enabled.checked = !cfg || cfg.enabled !== false;
  fs.elements.password.value = "";
  fs.querySelector(".test-result").textContent = "";
  updateLibPasswordHint(which);
}

function renderLibraryFormTitle() {
  const ed = state.editing;
  $("library-form-title").textContent = ed.saved
    ? t("libraries.editing", { name: libraryName(ed.saved, t) })
    : t(ed.type === "local" ? "libraries.new_local" : "libraries.new_smb");
}

/** Opens the editor on `lib` (null: a new library of `type`, "smb" or "local"). */
function openLibraryForm(lib, type) {
  const f = $("library-form");
  state.editing = { id: lib ? lib.id : 0, type, saved: lib };
  const main = Boolean(lib) && lib.id === 1;
  renderLibraryFormTitle();
  f.elements.name.value = lib ? lib.name : "";
  f.elements.library_on.checked = lib ? lib.enabled : true;
  $("library-local").hidden = type !== "local";
  $("library-smb").hidden = type !== "smb" || main;
  $("library-main-note").hidden = !main;
  f.elements.path.value = lib && type === "local" ? lib.source.path : "";
  $("folder-result").textContent = "";
  if (type === "smb" && !main) {
    const src = lib ? lib.source : null;
    fillLibServer("primary", src && src.primary);
    fillLibServer("secondary", src && src.secondary);
    $("lib-use-secondary").checked = Boolean(src && src.secondary);
    libFieldset("secondary").hidden = !(src && src.secondary);
  }
  $("library-result").textContent = "";
  f.hidden = false;
  f.scrollIntoView({ block: "nearest" });
  f.elements.name.focus();
}

function closeLibraryForm() {
  $("library-form").hidden = true;
  state.editing = null;
}

async function onChooseFolder() {
  const input = $("library-form").elements.path;
  const path = await run("pick_folder", { start: input.value.trim() || null });
  if (!path) return;
  input.value = path;
  onTestFolder();
}

async function onTestFolder() {
  const out = $("folder-result");
  const path = $("library-form").elements.path.value.trim();
  out.className = "test-result";
  if (!path) {
    out.textContent = t("err.missing_folder");
    out.classList.add("bad");
    return;
  }
  try {
    const status = await invoke("test_folder", { path });
    out.textContent = status === "ok" ? t("libraries.folder_ok") : connMessage(status, t);
    out.classList.add(status === "ok" ? "ok" : "bad");
  } catch (e) {
    out.textContent = String(e);
    out.classList.add("bad");
  }
}

async function onLibTest(button) {
  const which = button.dataset.which;
  const fs = libFieldset(which);
  const out = fs.querySelector(".test-result");
  const server = readLibServer(which);
  out.className = "test-result";
  if (!server.host || missingUsername(server)) {
    out.textContent = t("settings.test_missing");
    out.classList.add("bad");
    return;
  }
  out.textContent = t("settings.testing");
  button.disabled = true;
  try {
    // A new library (id 0) has no saved password to fall back on.
    const status = await invoke("test_connection", {
      library: state.editing ? state.editing.id : 0,
      which,
      server,
      password: fs.elements.password.value || null,
    });
    out.textContent = status === "ok" ? t("settings.test_ok") : connMessage(status, t);
    out.classList.add(status === "ok" ? "ok" : "bad");
  } catch (e) {
    out.textContent = String(e);
    out.classList.add("bad");
  } finally {
    button.disabled = false;
  }
}

async function onLibrarySave(e) {
  e.preventDefault();
  const ed = state.editing;
  if (!ed) return;
  const f = $("library-form");
  const result = $("library-result");
  result.className = "result bad";
  const main = ed.id === 1;
  let primary = null;
  let secondary = null;
  if (ed.type === "smb" && !main) {
    primary = readLibServer("primary");
    secondary = $("lib-use-secondary").checked ? readLibServer("secondary") : null;
    if (noServerOn(primary, secondary)) {
      result.textContent = t("settings.no_server_on");
      libFieldset("primary").elements.enabled.focus();
      return;
    }
    for (const [which, srv] of [["primary", primary], ["secondary", secondary]]) {
      if (!srv) continue;
      const els = libFieldset(which).elements;
      let missing = null;
      if (!srv.host) {
        missing = "host";
        result.textContent = t(`settings.missing_host_${which}`);
      } else if (missingUsername(srv)) {
        missing = "username";
        result.textContent = t(`settings.missing_user_${which}`);
      } else if (!els.password.value && passwordRequired(savedLibServer(which), srv)) {
        missing = "password";
        result.textContent = t(`settings.missing_password_${which}`);
      }
      if (missing) {
        els[missing].focus();
        return;
      }
    }
  }
  if (ed.type === "local" && !f.elements.path.value.trim()) {
    result.textContent = t("err.missing_folder");
    f.elements.path.focus();
    return;
  }
  const values = { id: ed.id, name: f.elements.name.value, enabled: f.elements.library_on.checked };
  // The main server's servers are the form's above: only its name and switch change here.
  const library = main
    ? { id: 1, name: values.name.trim(), enabled: values.enabled, source: ed.saved.source }
    : libraryFromForm({ ...values, type: ed.type, path: f.elements.path.value, primary, secondary });
  const password = (which, srv) => (srv ? libFieldset(which).elements.password.value || null : null);
  const submit = e.submitter || f.querySelector("button[type=submit]");
  submit.disabled = true;
  result.textContent = "";
  try {
    const saved = await invoke("save_library", {
      library,
      primary_password: password("primary", primary),
      secondary_password: password("secondary", secondary),
    });
    toast(t("libraries.saved"));
    closeLibraryForm();
    state.settings = (await run("get_settings")) || state.settings;
    await loadLibraries();
    // A new library: read it in straight away.
    if (ed.id === 0 && saved.enabled) {
      if (state.scanning) state.rescanIfCancelled = true;
      else startScan();
    }
  } catch (err) {
    result.className = "result bad";
    result.textContent = String(err);
  } finally {
    submit.disabled = false;
  }
}

async function loadDevices() {
  const names = await run("list_devices");
  if (!names) return;
  const saved = state.settings && state.settings.device;
  const sel = $("device");
  const options = [el("option", { value: "", textContent: t("settings.device_default") })];
  for (const n of names) options.push(el("option", { value: n, textContent: n }));
  if (saved && !names.includes(saved))
    options.push(el("option", { value: saved, textContent: t("settings.device_missing", { name: saved }) }));
  sel.replaceChildren(...options);
  sel.value = saved || "";
}

function sendCrossfade() {
  const enabled = $("crossfade-on").checked;
  const secs = Number($("crossfade-secs").value);
  $("crossfade-secs").disabled = !enabled;
  if (state.settings) Object.assign(state.settings, { crossfade_enabled: enabled, crossfade_secs: secs });
  run("set_crossfade", { enabled, secs });
}

async function loadBanned() {
  const rows = await run("list_banned");
  if (!rows) return;
  const frag = document.createDocumentFragment();
  for (const row of rows) {
    const label = trackLabel(row);
    const li = el(
      "li",
      {},
      el("span", { className: "name", textContent: label === "—" ? row.rel_path : label, title: row.rel_path }),
      el("button", { textContent: t("settings.restore") }),
    );
    li.dataset.id = row.id;
    frag.append(li);
  }
  $("banned-list").replaceChildren(frag);
  $("banned-empty").hidden = rows.length > 0;
}

/** The genre merges, each with Remove. */
async function loadMerges() {
  const rows = await run("list_merges");
  if (!rows) return;
  $("merge-list").replaceChildren(
    ...rows.map((row) => {
      const label = `${row.from} → ${row.into}`;
      const button = el("button", { textContent: t("libraries.remove") });
      button.addEventListener("click", async () => {
        button.disabled = true;
        try {
          await invoke("unmerge_genre", { from_key: row.from_key });
          toast(t("settings.merge_removed", { from: row.from }));
        } catch (e) {
          toast(String(e));
        }
        loadMerges();
      });
      return el("li", {}, el("span", { className: "name", textContent: label, title: label }), button);
    }),
  );
  $("merge-empty").hidden = rows.length > 0;
}

const loadMergesSoon = debounce(loadMerges, 500);

// ---------- language ----------

/** Loads the texts of `lang` and applies them to the static markup. */
async function loadLanguage(lang) {
  const dict = (await run("get_locale", { lang })) || {};
  t = makeT(lang, dict, dict);
  document.documentElement.lang = lang;
  for (const node of document.querySelectorAll("[data-i18n]")) node.textContent = t(node.dataset.i18n);
  for (const attr of ["title", "placeholder", "aria-label"]) {
    for (const node of document.querySelectorAll(`[data-i18n-${attr}]`)) {
      node.setAttribute(attr, t(node.getAttribute(`data-i18n-${attr}`)));
    }
  }
}

async function loadLanguages(current) {
  const langs = (await run("list_languages")) || [];
  $("language").replaceChildren(...langs.map((l) => el("option", { value: l.code, textContent: l.name })));
  $("language").value = current;
}

/** Re-words everything already on screen after a language change. */
function rerender() {
  if (visual) visual.texts();
  renderNowPlaying(state.nowPlaying);
  renderStatus(state.status, state.statusChecking);
  renderCallQuality(state.callQuality);
  renderGenres();
  if (state.artists) keepAnchor(() => renderArtists(false));
  renderUnreadableTab();
  if (state.unreadable) renderUnreadable();
  const scan = state.scanText;
  if (scan) {
    const text = scan.done ? scanDoneText(scan.done, t) : scanProgressText(scan.progress, t);
    $("genre-scan").textContent = text;
    $("scan-status").textContent = text;
  }
  $("crossfade-label").textContent = t("settings.seconds", { n: Number($("crossfade-secs").value) });
  for (const which of ["primary", "secondary"]) updatePasswordHint(which);
  for (const which of ["primary", "secondary"]) updateLibPasswordHint(which);
  for (const out of document.querySelectorAll(".test-result, #save-result, #library-result")) out.textContent = "";
  renderLibraries();
  renderAbout();
  if (pl.facets) renderFacets();
  if (pl.meta) {
    renderPlaylistHead();
    renderPlaylistRows();
  }
  if (state.tab === "settings") {
    loadDevices();
    loadBanned();
    loadMerges();
  }
}

async function onLanguage(e) {
  const lang = e.target.value;
  try {
    await invoke("set_language", { lang });
  } catch (err) {
    toast(String(err));
    e.target.value = (state.settings && state.settings.language) || "en";
    return;
  }
  if (state.settings) state.settings.language = lang;
  await loadLanguage(lang);
  rerender();
}

// ---------- wiring ----------

function wire() {
  for (const b of document.querySelectorAll(".tab")) b.addEventListener("click", () => showTab(b.dataset.tab));
  $("btn-more").addEventListener("click", () => setTabMenu(!document.body.classList.contains("tab-menu")));
  $("btn-retry").addEventListener("click", retryConnection);
  $("conn-text").addEventListener("click", () => showConnProblem());
  $("conn-problem-close").addEventListener("click", closeConnProblem);
  $("conn-problem-network").addEventListener("click", () => run("open_local_network_settings"));
  $("conn-problem-retry").addEventListener("click", () => {
    closeConnProblem();
    connProblemShown = "";
    retryConnection();
  });
  $("conn-problem").addEventListener("keydown", (e) => {
    if (e.key === "Escape") closeConnProblem();
  });
  $("slider-style").addEventListener("change", (e) => setLook({ sliders: e.target.value }));
  $("player-skin").addEventListener("change", (e) => setLook({ skin: e.target.value }));
  for (const id of ["np-seek", "volume"]) $(id).addEventListener("input", (e) => fill(e.target));
  applyLook(readLook());
  // Android Back: from a view (or the open menu) back to the player.
  window.addEventListener("popstate", () => {
    if (visual && visual.isFull()) {
      visual.setFull(false);
      return;
    }
    overPlayer = false;
    showTab("home");
  });

  $("btn-prev").addEventListener("click", () => run("previous"));
  $("btn-pause").addEventListener("click", () => run("toggle_pause"));
  $("np-label").addEventListener("click", () => {
    if (state.nowPlaying && !(state.settings && state.settings.lookup_service === "none")) run("lookup_current");
  });
  document.querySelector(".now").addEventListener("contextmenu", (e) => {
    if (e.target.closest("input")) return;
    e.preventDefault();
    nowPlayingMenu(e.clientX, e.clientY);
  });
  $("btn-next").addEventListener("click", () => run("next"));
  $("btn-ban").addEventListener("click", onBan);
  $("np-seek").addEventListener("input", onSeekInput);
  $("np-seek").addEventListener("change", onSeekChange);
  $("volume").addEventListener("input", (e) => {
    state.volumeTouched = Date.now();
    sendVolume(Number(e.target.value) / 100);
  });

  // Genres
  $("genre-filter").addEventListener("input", debounce(renderGenres, 80));
  $("btn-play-selected").addEventListener("click", () => playGenres([...state.selected]));
  $("btn-play-all").addEventListener("click", () => playGenres([]));
  $("btn-add-selected").addEventListener("click", () => addGenres([...state.selected]));
  const list = $("genre-list");
  list.addEventListener("click", (e) => {
    const li = e.target.closest("li");
    if (!li) return;
    if (e.target.classList.contains("name")) playGenres([li.dataset.key]);
    else if (e.target.classList.contains("more")) {
      const r = e.target.getBoundingClientRect();
      e.stopPropagation();
      openMenu(li.dataset.key, r.left, r.bottom);
    }
  });
  list.addEventListener("change", (e) => {
    const li = e.target.closest("li");
    if (!li) return;
    if (e.target.checked) state.selected.add(li.dataset.key);
    else state.selected.delete(li.dataset.key);
    renderSelection();
  });
  list.addEventListener("contextmenu", (e) => {
    const li = e.target.closest("li");
    if (!li || !li.dataset.key) return;
    e.preventDefault();
    openMenu(li.dataset.key, e.clientX, e.clientY);
  });
  $("menu").addEventListener("click", (e) => {
    const action = e.target.dataset.action;
    if (action) onMenuAction(action);
  });
  document.addEventListener("click", (e) => {
    if (!$("menu").contains(e.target)) $("menu").hidden = true;
    if (!$("ctx").contains(e.target)) closeCtx();
    const genres = $("pl-genres");
    if (genres.open && !genres.contains(e.target)) genres.open = false;
  });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      $("menu").hidden = true;
      closeCtx();
      $("pl-genres").open = false;
    }
  });
  document.querySelector("main").addEventListener("scroll", () => {
    $("menu").hidden = true;
    closeCtx();
    onMainScroll();
  });
  window.addEventListener("resize", onMainScroll);
  window.addEventListener("blur", closeCtx);

  // Playlist
  $("pl-filter").addEventListener("input", filterTyped);
  $("pl-genre-list").addEventListener("change", (e) => {
    const key = e.target.dataset.key;
    if (key === undefined) return;
    pl.genres = e.target.checked ? [...pl.genres, key] : pl.genres.filter((k) => k !== key);
    applyFilter();
  });
  for (const id of ["pl-year-from", "pl-year-to", "pl-unknown-year"]) $(id).addEventListener("change", applyFilter);
  $("pl-current").addEventListener("click", () => {
    // With a filter: it is cleared, and the list then shows the current track.
    if (pl.filter && (!pl.meta || pl.meta.current_index !== null)) clearFilters();
    else if (!scrollToCurrent()) toast(t("err.nothing_playing"));
  });
  $("pl-list").addEventListener("click", onPlaylistClick);
  $("pl-list").addEventListener("contextmenu", onPlaylistMenu);
  $("pl-play-filtered").addEventListener("click", onPlayFiltered);
  $("pl-new").addEventListener("click", onNewPlaylist);
  $("pl-randomize").addEventListener("click", () => run("playlist_randomize"));
  $("pl-export").addEventListener("click", onExport);

  // Artists
  const search = debounce(() => {
    renderArtists();
    searchSongs();
  }, 120);
  $("artist-filter").addEventListener("input", search);
  $("artist-list").addEventListener("click", onArtistClick);
  $("artist-list").addEventListener("contextmenu", onArtistMenu);

  // Settings
  $("language").addEventListener("change", onLanguage);
  $("servers-form").addEventListener("submit", onSave);
  for (const b of document.querySelectorAll(".btn-test")) b.addEventListener("click", () => onTest(b));
  $("use-secondary").addEventListener("change", (e) => (fieldset("secondary").hidden = !e.target.checked));
  for (const which of ["primary", "secondary"])
    fieldset(which).addEventListener("input", () => updatePasswordHint(which));
  $("device").addEventListener("change", (e) => {
    const name = e.target.value || null;
    if (state.settings) state.settings.device = name;
    run("set_device", { name });
  });
  $("crossfade-on").addEventListener("change", sendCrossfade);
  $("crossfade-secs").addEventListener("input", (e) => ($("crossfade-label").textContent = t("settings.seconds", { n: Number(e.target.value) })));
  $("crossfade-secs").addEventListener("change", sendCrossfade);
  $("normalize").addEventListener("change", (e) => {
    if (state.settings) state.settings.normalize = e.target.checked;
    run("set_normalize", { b: e.target.checked });
  });
  $("fill-speakers").addEventListener("change", (e) => {
    if (state.settings) state.settings.fill_speakers = e.target.checked;
    run("set_fill_speakers", { b: e.target.checked });
  });
  // macOS only: elsewhere an app does not set the device's sample rate.
  $("restore-rate-row").hidden = !/Mac OS X/.test(navigator.userAgent);
  $("restore-rate").addEventListener("change", (e) => {
    if (state.settings) state.settings.restore_rate = e.target.checked;
    run("set_restore_rate", { b: e.target.checked });
  });
  const sendMic = () => {
    const mic = {
      mode: $("mic-duck").value,
      level: Number($("mic-level").value),
      apps: $("mic-apps").value,
    };
    if (state.settings) Object.assign(state.settings, { mic_duck: mic.mode, mic_level: mic.level, mic_apps: mic.apps });
    enableMicLevel();
    run("set_mic", mic);
  };
  $("mic-duck").addEventListener("change", sendMic);
  $("mic-level").addEventListener("input", (e) =>
    ($("mic-level-label").textContent = t("settings.mic_level", { n: Number(e.target.value) })),
  );
  $("mic-level").addEventListener("change", sendMic);
  $("mic-apps").addEventListener("change", sendMic);
  $("mic-bar").addEventListener("click", (e) => {
    const answer = e.target.dataset && e.target.dataset.answer;
    if (!answer) return;
    $("mic-bar").hidden = true;
    run("mic_respond", { answer });
  });
  $("close-to-tray").addEventListener("change", (e) => {
    if (state.settings) state.settings.close_to_tray = e.target.checked;
    run("set_close_to_tray", { on: e.target.checked });
  });
  $("btn-mini").addEventListener("click", () => setMini(!document.body.classList.contains("mini")));
  $("resume-autoplay").addEventListener("change", (e) => {
    if (state.settings) state.settings.resume_autoplay = e.target.checked;
    run("set_resume_autoplay", { on: e.target.checked });
  });
  $("lookup-service").addEventListener("change", (e) => {
    if (state.settings) state.settings.lookup_service = e.target.value;
    run("set_lookup_service", { service: e.target.value });
    renderNowPlaying(state.nowPlaying);
  });
  $("btn-github").addEventListener("click", () => run("open_project_page"));
  $("btn-scan").addEventListener("click", startScan);
  $("btn-empty-scan").addEventListener("click", startScan);

  // Libraries
  $("btn-add-smb").addEventListener("click", () => openLibraryForm(null, "smb"));
  $("btn-add-local").addEventListener("click", () => openLibraryForm(null, "local"));
  $("library-form").addEventListener("submit", onLibrarySave);
  $("btn-library-cancel").addEventListener("click", closeLibraryForm);
  $("btn-choose-folder").addEventListener("click", onChooseFolder);
  $("btn-test-folder").addEventListener("click", onTestFolder);
  for (const b of document.querySelectorAll(".btn-lib-test")) b.addEventListener("click", () => onLibTest(b));
  $("lib-use-secondary").addEventListener("change", (e) => (libFieldset("secondary").hidden = !e.target.checked));
  for (const which of ["primary", "secondary"])
    libFieldset(which).addEventListener("input", () => updateLibPasswordHint(which));

  // Unreadable files
  $("unreadable-list").addEventListener("click", (e) => {
    const li = e.target.closest("li");
    if (!li || e.target.tagName !== "BUTTON") return;
    const row = (state.unreadable || []).find((r) => r.id === Number(li.dataset.id));
    if (!row) return;
    if (e.target.classList.contains("copy")) copyAndTell(row.url);
    else if (e.target.classList.contains("retry")) retryUnreadable(row.id);
  });
  $("unreadable-list").addEventListener("contextmenu", (e) => {
    const li = e.target.closest("li");
    const row = li && (state.unreadable || []).find((r) => r.id === Number(li.dataset.id));
    if (!row) return;
    e.preventDefault();
    openCtx(trackMenu(row, { extra: [{ label: t("menu.copy_path"), run: () => copyAndTell(row.url) }] }), e.clientX, e.clientY);
  });
  $("btn-copy-all").addEventListener("click", () => copyAndTell(copyAllText(state.unreadable || [], t)));
  $("btn-retry-all").addEventListener("click", () => retryUnreadable(null));

  // Danger zone
  $("btn-reset").addEventListener("click", onReset);
  $("btn-clear").addEventListener("click", onClear);
  $("btn-scan-cancel").addEventListener("click", () => run("cancel_scan"));
  $("banned-list").addEventListener("click", async (e) => {
    if (e.target.tagName !== "BUTTON") return;
    const li = e.target.closest("li");
    try {
      await invoke("unban", { id: Number(li.dataset.id) });
      li.remove();
      $("banned-empty").hidden = $("banned-list").children.length > 0;
    } catch (err) {
      toast(String(err));
    }
  });
}

async function init() {
  wire();
  // Texts first, so nothing is shown untranslated.
  const settings = await run("get_settings");
  const lang = (settings && settings.language) || "en";
  const [, , services, about] = await Promise.all([
    loadLanguage(lang),
    loadLanguages(lang),
    run("lookup_services"),
    run("app_about"),
  ]);
  state.lookupServices = services || [];
  state.about = about || null;
  renderAbout();
  await Promise.all([
    listen("now-playing", (e) => renderNowPlaying(e.payload)),
    listen("connection-status", (e) => renderStatus(e.payload)),
    listen("scan-progress", (e) => renderScanProgress(e.payload)),
    listen("scan-done", (e) => renderScanDone(e.payload)),
    listen("genres-changed", () => {
      refreshGenres();
      // Genre names may have changed (a merge): the playlist's facets are read again.
      pl.facetsFor = "";
      state.artistsStale = true;
      if (state.tab === "artists") reloadArtists();
      if (state.tab === "settings") loadMergesSoon();
    }),
    listen("track-skipped", (e) => console.info("skipped:", e.payload)),
    listen("unreadable-changed", () => refreshUnreadable()),
    listen("position", (e) => onPosition(e.payload)),
    listen("call-quality", (e) => renderCallQuality(e.payload)),
    listen("mic-ask", (e) => ($("mic-bar").hidden = !e.payload)),
    listen("playlist-changed", () => onPlaylistChanged()),
    listen("audio-changed", (e) => onAudioChanged(e.payload)),
    listen("libraries-changed", () => loadLibraries()),
  ]);

  if (settings) {
    state.settings = settings;
    state.configured = !missingUsername(settings.primary) || settings.libraries.length > 0;
    renderSettings(settings);
  }
  await loadLibraries();
  if (MOBILE && settings && settings.libraries.some((l) => l.enabled && l.source.type === "local")) {
    run("music_permission").then((granted) => {
      if (granted === false) toast(t("err.music_permission"));
    });
  }
  // A tab the user already picked while starting up stays.
  if (!state.tab) showTab(state.configured ? (MOBILE ? "home" : "genres") : "settings");

  const [status, scan, np, position, quality] = await Promise.all([
    run("get_connection_status"),
    run("get_scan_status"),
    run("now_playing"),
    run("get_position"),
    run("get_call_quality"),
  ]);
  renderStatus(status || null);
  renderCallQuality(quality || null);
  state.position = position || null;
  renderNowPlaying(np || null);
  if (scan && scan.scanning) renderScanProgress(scan.progress);
  // Back as the mini player if it was left that way.
  if (state.settings && state.settings.mini) setMini(true);
  renderUnreadableTab();
  loadUnreadableCount();
  await loadGenres();
}

init();
