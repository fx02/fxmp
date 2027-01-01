//! fxmp for a server: serves the web UI, runs the player and sends its sound to
//! the browser. One player: every open page shows and controls the same music, and
//! one of them plays it.
//!
//! Settings from the environment (`/etc/default/fxmp-web` in the Debian package):
//! `FXMP_WEB_LISTEN` (default `0.0.0.0:8337`) and `FXMP_WEB_DATA` (else systemd's
//! `STATE_DIRECTORY`). The password to log in is in `web-password` in the data
//! folder, made at the first start.

mod commands;
mod passwords;
mod sound;

use std::io::{self, Read, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Arc, Mutex};
use std::time::Duration;

use fxmp_app::state::Platform;
use fxmp_app::{lock, App, Host};
use serde_json::{json, Value};
use tiny_http::{Header, Method, Request, Response, Server};

use sound::{Sound, ToBrowserFactory};

const LOG_FILTER: &str = "info,smb=warn";
const LISTEN: &str = "0.0.0.0:8337";
const USER: &str = "fxmp";
/// Only this page's own scripts can send it, so no other site can give commands
/// with the browser's saved login.
const PAGE_HEADER: &str = "X-Fxmp-Page";
const MAX_BODY: u64 = 4 << 20;
const PING_EVERY: Duration = Duration::from_secs(10);
/// After a wrong password.
const WRONG_WAIT: Duration = Duration::from_secs(1);
const CSP: &str = "default-src 'self'; script-src 'self' 'unsafe-eval'; img-src 'self'; \
                   media-src blob:; object-src 'none'; base-uri 'none'; form-action 'none'; \
                   frame-ancestors 'self'";

/// (path, type, content)
const FILES: &[(&str, &str, &[u8])] = &[
    ("/app.js", JS, include_bytes!("../../../ui/app.js")),
    ("/lib.mjs", JS, include_bytes!("../../../ui/lib.mjs")),
    ("/visual.mjs", JS, include_bytes!("../../../ui/visual.mjs")),
    ("/style.css", CSS, include_bytes!("../../../ui/style.css")),
    ("/web.js", JS, include_bytes!("web.js")),
    ("/web.css", CSS, include_bytes!("web.css")),
    (
        "/vendor/butterchurn/butterchurn.min.js",
        JS,
        include_bytes!("../../../ui/vendor/butterchurn/butterchurn.min.js"),
    ),
    (
        "/vendor/butterchurn/butterchurnPresets.min.js",
        JS,
        include_bytes!("../../../ui/vendor/butterchurn/butterchurnPresets.min.js"),
    ),
    (
        "/vendor/butterchurn/clouds2.jpg",
        "image/jpeg",
        include_bytes!("../../../ui/vendor/butterchurn/clouds2.jpg"),
    ),
    (
        "/third-party-licenses.txt",
        "text/plain; charset=utf-8",
        include_bytes!("../../../ui/third-party-licenses.txt"),
    ),
    (
        "/icon.png",
        "image/png",
        include_bytes!("../../../src-tauri/icons/128x128.png"),
    ),
];
const JS: &str = "text/javascript; charset=utf-8";
const CSS: &str = "text/css; charset=utf-8";

/// The desktop's page with the bridge to this server in front of its script.
fn index() -> String {
    let page = include_str!("../../../ui/index.html");
    page.replace(
        r#"<script type="module" src="app.js"></script>"#,
        r#"<link rel="stylesheet" href="web.css">
<link rel="icon" href="icon.png">
<script type="module" src="web.js"></script>
<script type="module" src="app.js"></script>"#,
    )
}

/// The open pages, and what they are told.
#[derive(Default)]
struct Pages {
    open: Mutex<Vec<mpsc::Sender<String>>>,
    /// A warning no page has shown yet.
    unseen: Mutex<Option<String>>,
    sound: Arc<Sound>,
}

fn event(name: &str, payload: &Value) -> String {
    format!("{}\n", json!({ "event": name, "payload": payload }))
}

impl Pages {
    fn tell(&self, name: &str, payload: &Value) -> bool {
        let line = event(name, payload);
        let mut open = lock(&self.open);
        open.retain(|page| page.send(line.clone()).is_ok());
        !open.is_empty()
    }

    fn tell_listener(&self) {
        self.tell("listener", &self.sound.listener().into());
    }
}

struct WebHost(Arc<Pages>);

impl Host for WebHost {
    fn emit(&self, event: &str, payload: Value) {
        if event == "now-playing" {
            let paused = payload.get("paused").and_then(Value::as_bool);
            self.0.sound.set_paused(paused.unwrap_or(true));
        }
        self.0.tell(event, &payload);
    }

    fn alert(&self, text: &str) {
        log::warn!("{text}");
        if !self.0.tell("alert", &text.into()) {
            *lock(&self.0.unseen) = Some(text.into());
        }
    }

    fn notify(&self, _title: &str, _body: &str) {}

    fn set_autostart(&self, _enabled: bool) -> Result<(), String> {
        Ok(())
    }
}

/// `Authorization: Basic` for `password`.
fn login(password: &str) -> String {
    const ABC: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let text = format!("{USER}:{password}");
    let mut out = String::from("Basic ");
    for three in text.as_bytes().chunks(3) {
        let bits = (0..3).fold(0u32, |n, i| n << 8 | u32::from(*three.get(i).unwrap_or(&0)));
        for i in 0..4 {
            out.push(if i <= three.len() {
                ABC[(bits >> (18 - 6 * i) & 63) as usize] as char
            } else {
                '='
            });
        }
    }
    out
}

/// Equal, in a time that does not tell where they differ.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0, |d, (x, y)| d | (x ^ y)) == 0
}

/// The password in `web-password`, made at the first start.
fn web_password(data: &Path) -> io::Result<String> {
    let path = data.join("web-password");
    match std::fs::read_to_string(&path) {
        Ok(text) if !text.trim().is_empty() => return Ok(text.trim().to_string()),
        Ok(_) => {}
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    // Without letters that look alike.
    const LETTERS: &[u8] = b"abcdefghijkmnpqrstuvwxyz23456789";
    let new: String = (0..16)
        .map(|_| LETTERS[rand::random::<usize>() % LETTERS.len()] as char)
        .collect();
    passwords::write_private(&path, &format!("{new}\n"))?;
    log::info!("a new password to log in is in {}", path.display());
    Ok(new)
}

fn header(name: &str, value: &str) -> Header {
    Header::from_bytes(name, value).expect("a header of plain text")
}

fn sent<'a>(request: &'a Request, name: &'static str) -> Option<&'a str> {
    let found = request.headers().iter().find(|h| h.field.equiv(name))?;
    Some(found.value.as_str())
}

fn answer(request: Request, status: u16, kind: &str, body: impl Into<Vec<u8>>) -> io::Result<()> {
    let mut response = Response::from_data(body)
        .with_status_code(status)
        .with_header(header("Content-Type", kind))
        .with_header(header("Cache-Control", "no-cache"))
        .with_header(header("X-Content-Type-Options", "nosniff"))
        .with_header(header("Referrer-Policy", "no-referrer"))
        .with_header(header("Content-Security-Policy", CSP));
    if status == 401 {
        response.add_header(header(
            "WWW-Authenticate",
            r#"Basic realm="fxmp", charset="UTF-8""#,
        ));
    }
    request.respond(response)
}

/// An answer that goes on until one side ends it, each write sent at once.
struct Endless(Box<dyn Write + Send>);

impl Endless {
    fn start(request: Request, kind: &str) -> io::Result<Self> {
        let mut out = request.into_writer();
        write!(
            out,
            "HTTP/1.1 200 OK\r\nContent-Type: {kind}\r\nCache-Control: no-store\r\n\
             X-Accel-Buffering: no\r\nTransfer-Encoding: chunked\r\n\r\n"
        )?;
        out.flush()?;
        Ok(Self(out))
    }

    fn end(mut self) -> io::Result<()> {
        self.0.write_all(b"0\r\n\r\n")?;
        self.0.flush()
    }
}

impl Write for Endless {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if !data.is_empty() {
            write!(self.0, "{:x}\r\n", data.len())?;
            self.0.write_all(data)?;
            self.0.write_all(b"\r\n")?;
        }
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        self.0.flush()
    }
}

struct Web {
    app: App,
    pages: Arc<Pages>,
    login: String,
}

impl Web {
    fn handle(&self, mut request: Request) -> io::Result<()> {
        if !sent(&request, "Authorization").is_some_and(|given| same(given, &self.login)) {
            // The first request of every browser comes without one.
            if sent(&request, "Authorization").is_some() {
                log::warn!("a wrong password from {:?}", request.remote_addr());
                std::thread::sleep(WRONG_WAIT);
            }
            return answer(request, 401, "text/plain", "fxmp: log in");
        }
        let path = request.url().split('?').next().unwrap_or("").to_string();
        if *request.method() == Method::Get {
            if path == "/" {
                return answer(request, 200, "text/html; charset=utf-8", index());
            }
            return match FILES.iter().find(|(name, ..)| *name == path) {
                Some((_, kind, content)) => answer(request, 200, kind, *content),
                None => answer(request, 404, "text/plain", "not found"),
            };
        }
        let page = sent(&request, PAGE_HEADER).unwrap_or("").to_string();
        if *request.method() != Method::Post || page.is_empty() {
            return answer(request, 403, "text/plain", "forbidden");
        }
        match path.as_str() {
            "/events" => self.events(request),
            "/sound" => {
                let mut out = Endless::start(request, "application/octet-stream")?;
                let tell = || self.pages.tell_listener();
                self.pages.sound.play_to(&page, &mut out, &tell)?;
                out.end()
            }
            _ => {
                let mut body = String::new();
                let read = request.as_reader().take(MAX_BODY).read_to_string(&mut body);
                let result = read
                    .map_err(|e| e.to_string())
                    .and_then(|_| serde_json::from_str(&body).map_err(|e| e.to_string()))
                    .and_then(|args: Value| {
                        let name = path.strip_prefix("/api/").unwrap_or("");
                        commands::call(&self.app, name, &args)
                    });
                let (status, body) = match result {
                    Ok(value) => (200, value),
                    Err(e) => (400, e.into()),
                };
                answer(request, status, "application/json", body.to_string())
            }
        }
    }

    /// One JSON line per event.
    fn events(&self, request: Request) -> io::Result<()> {
        let mut out = Endless::start(request, "application/x-ndjson")?;
        let (page, lines) = mpsc::channel();
        lock(&self.pages.open).push(page);
        for (name, payload) in commands::catch_up(&self.app) {
            out.write_all(event(name, &payload).as_bytes())?;
        }
        let listener = self.pages.sound.listener();
        out.write_all(event("listener", &listener.into()).as_bytes())?;
        if let Some(text) = lock(&self.pages.unseen).take() {
            out.write_all(event("alert", &text.into()).as_bytes())?;
        }
        loop {
            out.flush()?;
            match lines.recv_timeout(PING_EVERY) {
                Ok(line) => out.write_all(line.as_bytes())?,
                Err(mpsc::RecvTimeoutError::Timeout) => out.write_all(b"\n")?,
                Err(mpsc::RecvTimeoutError::Disconnected) => return out.end(),
            }
        }
    }
}

/// Ends the connection of a device that vanished (a phone out of reach) after two
/// minutes, which otherwise stays open for good. The accepted connections take these
/// settings over from the listener.
#[cfg(target_os = "linux")]
fn drop_vanished(listener: &TcpListener) -> io::Result<()> {
    use std::os::fd::AsRawFd;
    for (level, name, value) in [
        (libc::SOL_SOCKET, libc::SO_KEEPALIVE, 1),
        (libc::IPPROTO_TCP, libc::TCP_KEEPIDLE, 60),
        (libc::IPPROTO_TCP, libc::TCP_KEEPINTVL, 15),
        (libc::IPPROTO_TCP, libc::TCP_KEEPCNT, 4),
    ] {
        let value: libc::c_int = value;
        // SAFETY: the value is a c_int, as its length says, and outlives the call.
        let result = unsafe {
            libc::setsockopt(
                listener.as_raw_fd(),
                level,
                name,
                std::ptr::from_ref(&value).cast(),
                size_of_val(&value) as libc::socklen_t,
            )
        };
        if result != 0 {
            return Err(io::Error::last_os_error());
        }
    }
    Ok(())
}

#[cfg(not(target_os = "linux"))]
fn drop_vanished(_: &TcpListener) -> io::Result<()> {
    Ok(())
}

fn data_dir() -> Result<PathBuf, String> {
    ["FXMP_WEB_DATA", "STATE_DIRECTORY"]
        .iter()
        .find_map(|name| std::env::var_os(name).filter(|v| !v.is_empty()))
        .map(PathBuf::from)
        .ok_or_else(|| "set FXMP_WEB_DATA to the folder for fxmp's data".into())
}

/// Set by SIGTERM and SIGINT: the playlist's place is saved before the end.
static STOP: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

extern "C" fn stop(_: libc::c_int) {
    STOP.store(true, std::sync::atomic::Ordering::Relaxed);
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or(LOG_FILTER)).init();
    let data = data_dir()?;
    std::fs::create_dir_all(&data)?;
    let login = login(&web_password(&data)?);
    let pages = Arc::new(Pages::default());
    pages.sound.set_paused(true);
    let dir = data.clone();
    let platform = Platform {
        default_dirs: Box::new(move || Ok((dir.clone(), dir))),
        credentials: Some(Box::new(|data| {
            Arc::new(passwords::FileStore::new(data.join("passwords.json")))
        })),
        fixed_dirs: true,
        sinks: Some(Box::new(ToBrowserFactory(pages.sound.clone()))),
    };
    let listen = std::env::var("FXMP_WEB_LISTEN").unwrap_or_else(|_| LISTEN.into());
    // Before the app: a second copy must not touch the first one's data.
    let server = TcpListener::bind(&listen)
        .and_then(|listener| {
            drop_vanished(&listener)?;
            Server::from_listener(listener, None).map_err(io::Error::other)
        })
        .map_err(|e| format!("cannot listen on {listen}: {e}"))?;
    let app = App::start(Arc::new(WebHost(pages.clone())), platform)?;
    log::info!(
        "fxmp-web {} on http://{listen}, user {USER}, password in {}",
        env!("CARGO_PKG_VERSION"),
        data.join("web-password").display()
    );
    let handler = stop as extern "C" fn(libc::c_int);
    // SAFETY: the handler only stores a flag.
    unsafe {
        libc::signal(libc::SIGTERM, handler as libc::sighandler_t);
        libc::signal(libc::SIGINT, handler as libc::sighandler_t);
    }
    let web = Arc::new(Web { app, pages, login });
    while !STOP.load(std::sync::atomic::Ordering::Relaxed) {
        let Some(request) = server.recv_timeout(Duration::from_millis(300))? else {
            continue;
        };
        let web = web.clone();
        // A command may wait for the music server, and two answers never end.
        std::thread::Builder::new()
            .name("request".into())
            .spawn(move || {
                if let Err(e) = web.handle(request) {
                    log::debug!("request: {e}");
                }
            })?;
    }
    web.app.shutdown();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_login_is_the_one_a_browser_sends() {
        assert_eq!(login("a"), "Basic ZnhtcDph");
        assert_eq!(login("ab"), "Basic ZnhtcDphYg==");
        assert_eq!(login("abc"), "Basic ZnhtcDphYmM=");
        assert!(same("abc", "abc") && !same("abc", "abd") && !same("abc", "ab"));
    }

    #[test]
    fn the_page_loads_the_bridge_before_the_app() {
        let page = index();
        assert!(page.find("web.js").unwrap() < page.find("app.js").unwrap());
    }
}
