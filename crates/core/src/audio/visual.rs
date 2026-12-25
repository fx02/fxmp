//! What a visualization draws from the [`Tap`]: the waveform, a spectrum, how loud
//! the bass, the middle and the treble are compared with the last seconds, and the
//! beat. Computed once per picture, only while a [`Visual`] is asked for one.

use std::sync::Arc;
use std::time::Instant;

use realfft::num_complex::Complex32;
use realfft::{RealFftPlanner, RealToComplex};

use super::tap::{Listener, Tap};

/// Points of the waveform (left and right).
pub const WAVE: usize = 512;
/// Bars of the spectrum, evenly spaced by pitch from [`LOWEST`] to [`HIGHEST`] Hz.
pub const BANDS: usize = 64;
const LOWEST: f32 = 35.0;
const HIGHEST: f32 = 15_000.0;

/// Samples analysed, at 44.1 or 48 kHz (higher rates are averaged down to that).
const WINDOW: usize = 2048;
/// Samples under the waveform (two per point).
const SHOWN: usize = WAVE * 2;

/// The spectrum's range: this many dB below full scale is an empty bar, and full.
const FLOOR_DB: f32 = -66.0;
const TOP_DB: f32 = -16.0;
/// Music falls by some 3 dB an octave; without this only the left bars would move.
const TILT_DB_PER_OCTAVE: f32 = 3.0;
const TILT_FROM: f32 = 200.0;

/// Seconds the "usual" loudness is averaged over.
const USUAL_SECS: f32 = 4.0;
/// A beat: the bass this much above its usual level, and rising, at least this long
/// after the last one.
const BEAT_OVER: f32 = 1.35;
const BEAT_GAP_SECS: f32 = 0.24;
const BEAT_FADE_SECS: f32 = 0.22;
/// Quieter than this (about -70 dB) is silence, not a quiet passage to magnify.
const SILENCE: f32 = 3e-4;

/// One picture's worth of sound.
#[derive(Debug, Clone, PartialEq)]
pub struct Frame {
    /// About 21 ms, -1..1 (not clipped); starts where the wave crosses zero upwards,
    /// so a steady tone stands still.
    pub wave: [[f32; 2]; WAVE],
    /// 0..1, rising fast and falling slowly.
    pub bands: [f32; BANDS],
    /// Loudness of the bass, the middle and the treble; 1 is what was usual in the
    /// last seconds, 0 silence.
    pub bass: f32,
    pub mid: f32,
    pub treble: f32,
    /// 1 on a beat, falling to 0.
    pub beat: f32,
    /// RMS, 0..1.
    pub level: f32,
}

impl Default for Frame {
    fn default() -> Self {
        Self {
            wave: [[0.0; 2]; WAVE],
            bands: [0.0; BANDS],
            bass: 0.0,
            mid: 0.0,
            treble: 0.0,
            beat: 0.0,
            level: 0.0,
        }
    }
}

impl Frame {
    /// The frame as little-endian `f32`s for a user interface: bass, mid, treble,
    /// beat, level, then the bands, then the wave (left, right, left …).
    pub fn to_bytes(&self) -> Vec<u8> {
        let head = [self.bass, self.mid, self.treble, self.beat, self.level];
        head.iter()
            .chain(&self.bands)
            .chain(self.wave.as_flattened())
            .flat_map(|v| v.to_le_bytes())
            .collect()
    }
}

/// How much a value moves towards its target in `dt` with time constant `tau`.
fn towards(dt: f32, tau: f32) -> f32 {
    1.0 - (-dt / tau).exp()
}

/// A part of the spectrum's loudness against its usual one.
#[derive(Default)]
struct Part {
    usual: f32,
    now: f32,
}

impl Part {
    fn update(&mut self, energy: f32, dt: f32) {
        if self.usual == 0.0 {
            self.usual = energy;
        }
        // Up faster than down: a track that gets louder does not stay "loud".
        let tau = if energy > self.usual { 0.5 } else { 1.0 } * USUAL_SECS;
        self.usual += (energy - self.usual) * towards(dt, tau);
        let ratio = if self.usual > SILENCE * 0.1 {
            (energy / self.usual).min(3.0)
        } else {
            0.0
        };
        let tau = if ratio > self.now { 0.02 } else { 0.12 };
        self.now += (ratio - self.now) * towards(dt, tau);
    }
}

/// Turns samples into [`Frame`]s.
pub struct Analyzer {
    fft: Arc<dyn RealToComplex<f32>>,
    window: Vec<f32>,
    input: Vec<f32>,
    output: Vec<Complex32>,
    scratch: Vec<Complex32>,
    bass: Part,
    mid: Part,
    treble: Part,
    last_bass: f32,
    since_beat: f32,
    frame: Frame,
}

impl Default for Analyzer {
    fn default() -> Self {
        let fft = RealFftPlanner::<f32>::new().plan_fft_forward(WINDOW);
        let window = (0..WINDOW)
            .map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / WINDOW as f32).cos())
            .collect();
        Self {
            window,
            input: fft.make_input_vec(),
            output: fft.make_output_vec(),
            scratch: fft.make_scratch_vec(),
            fft,
            bass: Part::default(),
            mid: Part::default(),
            treble: Part::default(),
            last_bass: 0.0,
            since_beat: 1.0,
            frame: Frame::default(),
        }
    }
}

impl Analyzer {
    /// The frame for the [`WINDOW`] samples up to now at `rate` Hz, `dt` seconds after
    /// the last one.
    pub fn frame(&mut self, heard: &[[f32; 2]], rate: f32, dt: f32) -> &Frame {
        assert_eq!(heard.len(), WINDOW);
        let dt = dt.clamp(0.001, 0.25);
        self.wave(heard);
        for ((x, s), w) in self.input.iter_mut().zip(heard).zip(&self.window) {
            *x = (s[0] + s[1]) * 0.5 * w;
        }
        let done =
            self.fft
                .process_with_scratch(&mut self.input, &mut self.output, &mut self.scratch);
        debug_assert!(done.is_ok(), "the buffers are the plan's own");
        self.bands(rate, dt);
        self.loudness(heard, rate, dt);
        &self.frame
    }

    /// The waveform, from a rising zero crossing in the first half of the window.
    fn wave(&mut self, heard: &[[f32; 2]]) {
        let mono = |i: usize| heard[i][0] + heard[i][1];
        let start = (1..WINDOW - SHOWN)
            .rev()
            .find(|&i| mono(i - 1) < 0.0 && mono(i) >= 0.0)
            .unwrap_or(WINDOW - SHOWN);
        for (point, pair) in self
            .frame
            .wave
            .iter_mut()
            .zip(heard[start..start + SHOWN].as_chunks::<2>().0)
        {
            *point = [
                (pair[0][0] + pair[1][0]) * 0.5,
                (pair[0][1] + pair[1][1]) * 0.5,
            ];
        }
    }

    /// Amplitude (a full-scale sine is 1) at the bin position `at`, between bins.
    fn amplitude(&self, at: f32) -> f32 {
        let i = (at as usize).min(self.output.len() - 2);
        let t = (at - i as f32).clamp(0.0, 1.0);
        let (a, b) = (self.output[i].norm(), self.output[i + 1].norm());
        (a + (b - a) * t) * 4.0 / WINDOW as f32
    }

    fn bands(&mut self, rate: f32, dt: f32) {
        let per_hz = WINDOW as f32 / rate;
        let edge = |i: usize| LOWEST * (HIGHEST / LOWEST).powf(i as f32 / BANDS as f32);
        for i in 0..BANDS {
            let (from, to) = (edge(i) * per_hz, edge(i + 1) * per_hz);
            // The loudest bin of the bar; a bar narrower than a bin is read between two.
            let mut peak = self.amplitude((from + to) * 0.5);
            for bin in from.ceil() as usize..=(to as usize).min(self.output.len() - 1) {
                peak = peak.max(self.output[bin].norm() * 4.0 / WINDOW as f32);
            }
            let hz = (from + to) * 0.5 / per_hz;
            let db = 20.0 * peak.max(1e-9).log10()
                + TILT_DB_PER_OCTAVE * (hz / TILT_FROM).log2().max(0.0);
            let target = ((db - FLOOR_DB) / (TOP_DB - FLOOR_DB)).clamp(0.0, 1.0);
            let bar = &mut self.frame.bands[i];
            let tau = if target > *bar { 0.015 } else { 0.16 };
            *bar += (target - *bar) * towards(dt, tau);
        }
    }

    fn loudness(&mut self, heard: &[[f32; 2]], rate: f32, dt: f32) {
        let per_hz = WINDOW as f32 / rate;
        let energy = |from: f32, to: f32| {
            // At a low rate (a headset after a call) the spectrum ends below `to`.
            let bin = |hz: f32| ((hz * per_hz) as usize).min(self.output.len());
            let bins = &self.output[bin(from)..bin(to)];
            (bins.iter().map(|c| c.norm_sqr()).sum::<f32>()).sqrt() * 4.0 / WINDOW as f32
        };
        let (bass, mid, treble) = (
            energy(30.0, 180.0),
            energy(180.0, 2_500.0),
            energy(2_500.0, 12_000.0),
        );
        self.bass.update(bass, dt);
        self.mid.update(mid, dt);
        self.treble.update(treble, dt);
        self.since_beat += dt;
        let beat = bass > SILENCE
            && bass > self.bass.usual * BEAT_OVER
            && bass > self.last_bass * 1.05
            && self.since_beat >= BEAT_GAP_SECS;
        self.last_bass = bass;
        let sum: f32 = heard.iter().map(|s| s[0] * s[0] + s[1] * s[1]).sum();
        let frame = &mut self.frame;
        frame.beat = if beat {
            self.since_beat = 0.0;
            1.0
        } else {
            frame.beat * (-dt / BEAT_FADE_SECS).exp()
        };
        (frame.bass, frame.mid, frame.treble) = (self.bass.now, self.mid.now, self.treble.now);
        frame.level = (sum / (2 * WINDOW) as f32).sqrt().min(1.0);
    }
}

/// Listens to the player for one visualization; dropped when it is not shown.
pub struct Visual {
    listener: Listener,
    heard: Vec<[f32; 2]>,
    analyzer: Analyzer,
    last: Instant,
}

impl Visual {
    pub fn new(tap: Arc<Tap>) -> Self {
        Self {
            listener: Listener::new(tap),
            heard: vec![[0.0; 2]; WINDOW],
            analyzer: Analyzer::default(),
            last: Instant::now(),
        }
    }

    /// The last [`WINDOW`] samples heard, at 44.1 to 48 kHz (whatever the output's
    /// rate); returns their rate.
    fn hear(&mut self) -> f32 {
        let rate = self.listener.rate().max(1);
        let n = (rate as usize / 44_100).max(1);
        self.heard.resize(WINDOW * n, [0.0; 2]);
        self.listener.read(&mut self.heard);
        if n > 1 {
            for i in 0..WINDOW {
                let group = &self.heard[i * n..(i + 1) * n];
                let sum = group
                    .iter()
                    .fold([0.0; 2], |a, s| [a[0] + s[0], a[1] + s[1]]);
                self.heard[i] = [sum[0] / n as f32, sum[1] / n as f32];
            }
            self.heard.truncate(WINDOW);
        }
        rate as f32 / n as f32
    }

    /// The picture for now.
    pub fn frame(&mut self) -> &Frame {
        let rate = self.hear();
        let now = Instant::now();
        let dt = now.duration_since(self.last).as_secs_f32();
        self.last = now;
        self.analyzer.frame(&self.heard, rate, dt)
    }

    /// The last 1024 samples heard as a Web Audio analyser gives them (bytes, 128 is
    /// silence): the left channel, then the right one. What Butterchurn takes.
    pub fn bytes(&mut self) -> Vec<u8> {
        self.hear();
        let heard = &self.heard[WINDOW - 1024..];
        let byte = |x: f32| (128.0 * (1.0 + x)).clamp(0.0, 255.0) as u8;
        heard
            .iter()
            .map(|s| byte(s[0]))
            .chain(heard.iter().map(|s| byte(s[1])))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const RATE: f32 = 48_000.0;

    fn sine(hz: f32, amp: f32, from: usize) -> Vec<[f32; 2]> {
        (from..from + WINDOW)
            .map(|i| [amp * (std::f32::consts::TAU * hz * i as f32 / RATE).sin(); 2])
            .collect()
    }

    fn settle(a: &mut Analyzer, heard: &[[f32; 2]]) -> Frame {
        for _ in 0..100 {
            a.frame(heard, RATE, 0.016);
        }
        a.frame.clone()
    }

    #[test]
    fn silence_is_an_empty_picture() {
        let mut a = Analyzer::default();
        let f = settle(&mut a, &vec![[0.0; 2]; WINDOW]);
        assert_eq!(f, Frame::default());
    }

    #[test]
    fn a_tone_lights_its_own_bar() {
        for hz in [60.0, 440.0, 5_000.0] {
            let f = settle(&mut Analyzer::default(), &sine(hz, 0.1, 0));
            let loudest = (0..BANDS)
                .max_by(|a, b| f.bands[*a].total_cmp(&f.bands[*b]))
                .unwrap();
            let want = (hz / LOWEST).ln() / (HIGHEST / LOWEST).ln() * BANDS as f32;
            assert!(
                (loudest as f32 + 0.5 - want).abs() < 2.0,
                "{hz} Hz: bar {loudest}, not {want}"
            );
            assert!(f.bands[loudest] > 0.6, "{hz} Hz: {}", f.bands[loudest]);
        }
    }

    #[test]
    fn a_steady_tone_stands_still() {
        let mut a = Analyzer::default();
        let first = a.frame(&sine(300.0, 0.5, 0), RATE, 0.016).wave;
        let later = a.frame(&sine(300.0, 0.5, 777), RATE, 0.016).wave;
        let apart = first
            .iter()
            .zip(&later)
            .map(|(x, y)| (x[0] - y[0]).abs())
            .fold(0.0, f32::max);
        assert!(apart < 0.06, "moved by {apart}");
    }

    #[test]
    fn steady_sound_is_usual_and_a_kick_is_a_beat() {
        let mut a = Analyzer::default();
        let f = settle(&mut a, &sine(80.0, 0.1, 0));
        assert!((f.bass - 1.0).abs() < 0.1, "bass {}", f.bass);
        assert!(f.beat < 0.01, "beat {}", f.beat);
        let f = a.frame(&sine(80.0, 0.5, 0), RATE, 0.016).clone();
        assert_eq!(f.beat, 1.0);
        assert!(f.bass > 1.2, "bass {}", f.bass);
        // The same kick is not a second beat.
        let f = a.frame(&sine(80.0, 0.6, 0), RATE, 0.016).clone();
        assert!(f.beat < 1.0);
    }

    #[test]
    fn bytes_are_what_an_analyser_node_gives() {
        let tap = Arc::new(Tap::default());
        let mut v = Visual::new(tap);
        assert_eq!(v.bytes(), vec![128; 2048], "nothing plays: silence");
    }

    #[test]
    fn a_frame_is_all_numbers_in_a_fixed_order() {
        let mut f = Frame {
            beat: 0.5,
            ..Frame::default()
        };
        f.bands[0] = 0.25;
        f.wave[0] = [0.1, 0.2];
        let v: Vec<f32> = f
            .to_bytes()
            .as_chunks::<4>()
            .0
            .iter()
            .map(|b| f32::from_le_bytes(*b))
            .collect();
        assert_eq!(v.len(), 5 + BANDS + 2 * WAVE);
        assert_eq!((v[3], v[5], v[69], v[70]), (0.5, 0.25, 0.1, 0.2));
    }

    /// No output opened yet (rate 0), or a headset left at a call's rate: half the
    /// rate is below the bands' and the treble's upper edge.
    #[test]
    fn a_low_or_unknown_rate_gives_a_frame() {
        for rate in [0, 1, 8_000, 16_000, 22_050] {
            let tap = Arc::new(Tap::default());
            tap.set_rate(rate);
            let frame = Visual::new(tap).frame().clone();
            assert!(frame.bands.iter().all(|b| *b == 0.0), "{rate} Hz");

            let tone: Vec<[f32; 2]> = (0..WINDOW).map(|i| [(i as f32 * 0.8).sin(); 2]).collect();
            let frame = Analyzer::default()
                .frame(&tone, rate.max(1) as f32, 0.02)
                .clone();
            assert!(frame
                .to_bytes()
                .as_chunks::<4>()
                .0
                .iter()
                .all(|b| f32::from_le_bytes(*b).is_finite()));
        }
    }
}
