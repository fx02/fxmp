//! The visualization, painted by the processor: every picture is the last one,
//! moved and faded, with the sound drawn on top. Small pictures, scaled up by the
//! window, keep it cheap.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use fxmp_app::{lock, App};
use fxmp_core::audio::visual::{Frame, BANDS, WAVE};
use slint::{Rgb8Pixel, SharedPixelBuffer};

use crate::view::later;

const PICTURE_EVERY: Duration = Duration::from_millis(33);
const EFFECT_FOR: Duration = Duration::from_secs(30);
/// The pictures have at most this many pixels.
const MOST_PIXELS: f32 = 200_000.0;
/// Pictures painted after the music stops: they fade to black.
const FADE_PICTURES: u32 = 150;

/// In the order "next" goes through them; the names of `viz.effect_…`.
pub const EFFECTS: [&str; 6] = [
    "tunnel",
    "nebula",
    "kaleidoscope",
    "orbits",
    "liquid",
    "galaxy",
];

/// What the window asks for; read before every picture.
#[derive(Clone, Copy)]
struct Wanted {
    effect: usize,
    since: Instant,
    size: (f32, f32),
}

/// A running visualization; it ends when this is dropped.
pub struct Running {
    wanted: Arc<Mutex<Wanted>>,
    stop: Arc<AtomicBool>,
}

impl Drop for Running {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

impl Running {
    pub fn start(app: Arc<App>, effect: usize) -> Running {
        let wanted = Arc::new(Mutex::new(Wanted {
            effect,
            since: Instant::now(),
            size: (320.0, 240.0),
        }));
        let stop = Arc::new(AtomicBool::new(false));
        let running = Running {
            wanted: wanted.clone(),
            stop: stop.clone(),
        };
        std::thread::spawn(move || paint(&app, &wanted, &stop));
        running
    }

    pub fn set_size(&self, width: f32, height: f32) {
        lock(&self.wanted).size = (width, height);
    }

    /// Goes `by` effects on; returns the new one.
    pub fn move_on(&self, by: isize) -> usize {
        let mut wanted = lock(&self.wanted);
        wanted.effect = (wanted.effect as isize + by).rem_euclid(EFFECTS.len() as isize) as usize;
        wanted.since = Instant::now();
        wanted.effect
    }
}

fn paint(app: &App, wanted: &Mutex<Wanted>, stop: &AtomicBool) {
    let mut sound = app.visual();
    let mut painter = Painter::default();
    let shown = Arc::new(AtomicBool::new(true));
    let mut fading = 0;
    while !stop.load(Ordering::Relaxed) {
        let started = Instant::now();
        let now = *lock(wanted);
        if now.since.elapsed() > EFFECT_FOR {
            later(|v| v.command("visual-next", ""));
        }
        let frame = sound.frame();
        fading = if frame.level > 0.0 { 0 } else { fading + 1 };
        // Nothing to paint in silence, and never ahead of the window.
        if fading < FADE_PICTURES && shown.swap(false, Ordering::Relaxed) {
            painter.resize(now.size);
            painter.step(EFFECTS[now.effect], frame);
            let picture = painter.picture(EFFECTS[now.effect]);
            let shown = shown.clone();
            later(move |v| {
                v.ui.set_visual(slint::Image::from_rgb8(picture));
                shown.store(true, Ordering::Relaxed);
            });
        }
        std::thread::sleep(PICTURE_EVERY.saturating_sub(started.elapsed()));
    }
}

type Light = [f32; 3];

#[derive(Default)]
struct Painter {
    width: usize,
    height: usize,
    now: Vec<Light>,
    before: Vec<Light>,
    time: f32,
}

/// A colour of the rainbow; `hue` goes round once per 1.
fn hue(hue: f32) -> Light {
    [0.0, 0.33, 0.67].map(|part| 0.5 + 0.5 * (std::f32::consts::TAU * (hue + part)).cos())
}

impl Painter {
    fn resize(&mut self, (width, height): (f32, f32)) {
        let scale = (MOST_PIXELS / (width * height).max(1.0)).sqrt().min(1.0);
        let size = ((width * scale) as usize).max(16);
        let size = (size, ((height * scale) as usize).max(16));
        if size != (self.width, self.height) {
            (self.width, self.height) = size;
            self.now = vec![[0.0; 3]; size.0 * size.1];
            self.before = self.now.clone();
        }
    }

    /// Where the light at `x`, `y` (0 in the middle, 1 at the nearer edge) was one
    /// picture ago.
    fn origin(&self, effect: &str, x: f32, y: f32, frame: &Frame) -> (f32, f32) {
        let t = self.time;
        let push = 1.0 + 0.03 * frame.beat;
        let turned = |angle: f32, zoom: f32| {
            let (sin, cos) = angle.sin_cos();
            let zoom = zoom / push;
            ((x * cos - y * sin) * zoom, (x * sin + y * cos) * zoom)
        };
        match effect {
            "tunnel" => turned(0.025 * (t * 0.3).sin(), 0.955),
            "kaleidoscope" => turned(0.03, 0.97),
            "orbits" => turned(-0.012, 0.99),
            "galaxy" => turned(0.05 / (0.35 + (x * x + y * y).sqrt()), 0.985),
            "liquid" => (
                x + 0.012 * (y * 5.0 + t * 1.3).sin(),
                y / push + 0.012 * (x * 4.0 - t).sin(),
            ),
            _ => {
                let (a, b) = turned(0.004, 0.982);
                (
                    a + 0.01 * (y * 3.1 + t * 0.7).sin(),
                    b + 0.01 * (x * 2.7 - t * 0.9).cos(),
                )
            }
        }
    }

    fn step(&mut self, effect: &str, frame: &Frame) {
        self.time += PICTURE_EVERY.as_secs_f32();
        std::mem::swap(&mut self.now, &mut self.before);
        let (w, h) = (self.width, self.height);
        let unit = w.min(h) as f32 / 2.0;
        let (cx, cy) = (w as f32 / 2.0, h as f32 / 2.0);
        let mut now = std::mem::take(&mut self.now);
        for (i, light) in now.iter_mut().enumerate() {
            let x = ((i % w) as f32 - cx) / unit;
            let y = ((i / w) as f32 - cy) / unit;
            let (x, y) = self.origin(effect, x, y, frame);
            // Less than one step of a screen's 8 bits is gone.
            *light = self
                .sample(x * unit + cx, y * unit + cy)
                .map(|c| (c * 0.965 - 0.002).max(0.0));
        }
        self.now = now;
        self.draw(effect, frame, unit);
    }

    /// The light of the last picture between its pixels.
    fn sample(&self, x: f32, y: f32) -> Light {
        let x = x.clamp(0.0, self.width as f32 - 1.001);
        let y = y.clamp(0.0, self.height as f32 - 1.001);
        let (fx, fy) = (x.fract(), y.fract());
        let i = y as usize * self.width + x as usize;
        let [a, b] = [self.before[i], self.before[i + 1]];
        let [c, d] = [self.before[i + self.width], self.before[i + self.width + 1]];
        std::array::from_fn(|k| {
            (a[k] * (1.0 - fx) + b[k] * fx) * (1.0 - fy) + (c[k] * (1.0 - fx) + d[k] * fx) * fy
        })
    }

    /// The sound: its wave as a ring or a line, or its bands as dots going round.
    fn draw(&mut self, effect: &str, frame: &Frame, unit: f32) {
        if frame.level <= 0.0 {
            return;
        }
        let t = self.time;
        let (cx, cy) = (self.width as f32 / 2.0, self.height as f32 / 2.0);
        let strength = 0.35 + 0.4 * frame.beat;
        if effect == "orbits" {
            for (i, band) in frame.bands.iter().enumerate().step_by(2) {
                let part = i as f32 / BANDS as f32;
                let angle = t * (1.4 - part) + part * 40.0;
                let away = unit * (0.15 + 0.75 * part);
                let (sin, cos) = angle.sin_cos();
                let size = 1.0 + unit * 0.05 * band;
                self.dot(
                    cx + away * cos,
                    cy + away * sin,
                    size,
                    hue(part + t * 0.03),
                    *band,
                );
            }
            return;
        }
        for i in 0..WAVE {
            let [left, right] = frame.wave[i];
            let part = i as f32 / WAVE as f32;
            let color = hue(t * 0.05 + part * 0.5 + 0.2 * frame.treble);
            let (x, y) = if effect == "liquid" {
                (part * cx * 2.0, cy + unit * 0.8 * left)
            } else {
                // The ends of the wave meet: its edges are flattened.
                let edge = (part * std::f32::consts::PI).sin();
                let away =
                    unit * (0.35 + 0.1 * frame.bass.min(2.0) + 0.5 * edge * (left + right) / 2.0);
                let (sin, cos) = (part * std::f32::consts::TAU + t * 0.4).sin_cos();
                (cx + away * cos, cy + away * sin)
            };
            self.dot(x, y, unit * 0.012 + 0.6, color, strength);
        }
    }

    /// A soft dot of light.
    fn dot(&mut self, x: f32, y: f32, size: f32, color: Light, strength: f32) {
        let range = |middle: f32, end: usize| {
            let from = (middle - size).floor().max(0.0) as usize;
            from..((middle + size).ceil().max(0.0) as usize + 1).min(end)
        };
        for row in range(y, self.height) {
            for column in range(x, self.width) {
                let (dx, dy) = (column as f32 - x, row as f32 - y);
                let light = (1.0 - (dx * dx + dy * dy).sqrt() / (size + 0.5)).max(0.0) * strength;
                let pixel = &mut self.now[row * self.width + column];
                for k in 0..3 {
                    pixel[k] = (pixel[k] + color[k] * light).min(1.5);
                }
            }
        }
    }

    fn picture(&self, effect: &str) -> SharedPixelBuffer<Rgb8Pixel> {
        let (w, h) = (self.width, self.height);
        let mut out = SharedPixelBuffer::new(w as u32, h as u32);
        for (i, pixel) in out.make_mut_slice().iter_mut().enumerate() {
            let (mut x, mut y) = (i % w, i / w);
            if effect == "kaleidoscope" {
                (x, y) = (x.min(w - 1 - x), y.min(h - 1 - y));
            }
            let [r, g, b] = self.now[y * w + x].map(|c| (c.min(1.0) * 255.0) as u8);
            *pixel = Rgb8Pixel { r, g, b };
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_effect_lights_up_with_sound_and_goes_dark_without() {
        let loud = Frame {
            wave: std::array::from_fn(|i| [(i as f32 / 9.0).sin(); 2]),
            bands: [0.8; BANDS],
            bass: 3.0,
            beat: 1.0,
            level: 0.5,
            ..Default::default()
        };
        for effect in EFFECTS {
            let mut painter = Painter::default();
            painter.resize((90.0, 60.0));
            let brightest = |p: &Painter| p.now.iter().flatten().fold(0.0_f32, |a, c| a.max(*c));
            (0..20).for_each(|_| painter.step(effect, &loud));
            assert!(brightest(&painter) > 0.3, "{effect}");
            assert!(
                painter.now.iter().flatten().all(|c| c.is_finite()),
                "{effect}"
            );
            let silence = Frame::default();
            (0..FADE_PICTURES).for_each(|_| painter.step(effect, &silence));
            assert_eq!(brightest(&painter), 0.0, "{effect}");
            assert_eq!(painter.picture(effect).width(), 90);
            let key = format!("viz.effect_{effect}");
            assert_ne!(fxmp_app::i18n::t(&key), key);
        }
    }
}
