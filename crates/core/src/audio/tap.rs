//! The audio tap: what the player plays, for a visualization.
//!
//! The engine thread writes the mix (before the volume, so the picture moves at any
//! volume) into a ring of atomics and says how much of it is not heard yet; a reader
//! gets the samples heard at a moment, by the clock. Nobody ever waits for anybody:
//! no lock, no allocation on the engine's side, and with no reader the engine only
//! checks one atomic. The device callback does nothing for the tap.

use std::sync::atomic::{fence, AtomicI64, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Instant;

/// Frames kept: more than what is queued ahead of the ear (the 200 ms ring and a
/// Bluetooth device's delay) at 192 kHz, plus the longest window read.
const FRAMES: usize = 1 << 17;
/// The end of the ring being overwritten while a window is read.
const MARGIN: u64 = 1 << 12;
/// A corrected clock moves at once beyond this, below it smoothly (the queue
/// shrinks in steps of the device's buffer, which is not the sound jumping).
const JUMP_NS: i64 = 40_000_000;

/// The ring and its clock, shared by the engine (one writer) and the readers.
pub struct Tap {
    listeners: AtomicUsize,
    /// Two `f32` per frame. Made by the first listener.
    ring: OnceLock<Box<[AtomicU64]>>,
    /// Frames written since the start.
    written: AtomicU64,
    /// Frames before this one belong to an earlier listener's time.
    valid_from: AtomicU64,
    rate: AtomicU32,
    /// When frame 0 would have been heard, in ns after `base`; `i64::MAX`: unknown.
    origin: AtomicI64,
    base: Instant,
}

impl Default for Tap {
    fn default() -> Self {
        Self {
            listeners: AtomicUsize::new(0),
            ring: OnceLock::new(),
            written: AtomicU64::new(0),
            valid_from: AtomicU64::new(0),
            rate: AtomicU32::new(0),
            origin: AtomicI64::new(i64::MAX),
            base: Instant::now(),
        }
    }
}

fn pack([l, r]: [f32; 2]) -> u64 {
    (l.to_bits() as u64) << 32 | r.to_bits() as u64
}

fn unpack(v: u64) -> [f32; 2] {
    [f32::from_bits((v >> 32) as u32), f32::from_bits(v as u32)]
}

impl Tap {
    /// Somebody listens.
    pub fn on(&self) -> bool {
        self.listeners.load(Ordering::Relaxed) > 0
    }

    /// The output rate, in Hz (0: no output opened yet).
    pub fn rate(&self) -> u32 {
        self.rate.load(Ordering::Relaxed)
    }

    pub(super) fn set_rate(&self, rate: u32) {
        self.rate.store(rate, Ordering::Relaxed);
        self.origin.store(i64::MAX, Ordering::Relaxed);
    }

    /// Engine: `stereo` was mixed and goes to the output next.
    pub(super) fn push(&self, stereo: &[f32]) {
        let Some(ring) = self.ring.get() else { return };
        let mut at = self.written.load(Ordering::Relaxed);
        for frame in stereo.as_chunks::<2>().0 {
            ring[at as usize % FRAMES].store(pack(*frame), Ordering::Relaxed);
            at += 1;
        }
        self.written.store(at, Ordering::Release);
    }

    /// Engine: the last `behind` frames written are not heard yet.
    pub(super) fn behind(&self, behind: usize) {
        self.behind_at(behind, Instant::now());
    }

    fn behind_at(&self, behind: usize, now: Instant) {
        let rate = self.rate() as i64;
        if rate == 0 {
            return;
        }
        let heard = self.written.load(Ordering::Relaxed) as i64 - behind as i64;
        let new = self.ns(now) - frames_to_ns(heard, rate);
        let old = self.origin.load(Ordering::Relaxed);
        let origin = if old == i64::MAX || (new - old).abs() > JUMP_NS {
            new
        } else {
            old + (new - old) / 8
        };
        self.origin.store(origin, Ordering::Relaxed);
    }

    fn ns(&self, at: Instant) -> i64 {
        at.saturating_duration_since(self.base).as_nanos() as i64
    }

    /// Fills `out` with the frames heard up to `at`. Silence where there are none:
    /// nothing plays, it is paused, or the output ran dry.
    fn read(&self, at: Instant, out: &mut [[f32; 2]]) {
        out.fill([0.0; 2]);
        let (Some(ring), origin, rate) = (
            self.ring.get(),
            self.origin.load(Ordering::Relaxed),
            self.rate() as i64,
        ) else {
            return;
        };
        if origin == i64::MAX || rate == 0 {
            return;
        }
        let end = ns_to_frames(self.ns(at) - origin, rate);
        let start = end - out.len() as i64;
        let written = self.written.load(Ordering::Acquire);
        let oldest = |written: u64| {
            written
                .saturating_sub(FRAMES as u64 - MARGIN)
                .max(self.valid_from.load(Ordering::Relaxed)) as i64
        };
        let first = oldest(written);
        for (i, frame) in (start..end).zip(out.iter_mut()) {
            if i >= first && i < written as i64 {
                *frame = unpack(ring[i as usize % FRAMES].load(Ordering::Relaxed));
            }
        }
        // Overwritten while reading (this thread was held up): not a picture of the
        // sound any more.
        fence(Ordering::Acquire);
        let now = self.written.load(Ordering::Relaxed);
        if now.saturating_sub(FRAMES as u64) as i64 > start.max(first) {
            out.fill([0.0; 2]);
        }
    }
}

fn frames_to_ns(frames: i64, rate: i64) -> i64 {
    (frames as i128 * 1_000_000_000 / rate as i128) as i64
}

fn ns_to_frames(ns: i64, rate: i64) -> i64 {
    ((ns as i128 * rate as i128 + 500_000_000).div_euclid(1_000_000_000)) as i64
}

/// Reads the [`Tap`]; the engine feeds it only while one of these exists.
pub struct Listener(Arc<Tap>);

impl Listener {
    pub fn new(tap: Arc<Tap>) -> Self {
        tap.ring
            .get_or_init(|| (0..FRAMES).map(|_| AtomicU64::new(0)).collect());
        if tap.listeners.load(Ordering::Relaxed) == 0 {
            tap.valid_from
                .store(tap.written.load(Ordering::Relaxed), Ordering::Relaxed);
            tap.origin.store(i64::MAX, Ordering::Relaxed);
        }
        tap.listeners.fetch_add(1, Ordering::Relaxed);
        Self(tap)
    }

    /// The output rate, in Hz (0: no output opened yet).
    pub fn rate(&self) -> u32 {
        self.0.rate()
    }

    /// The last `out.len()` frames heard by now (silence where there are none).
    pub fn read(&self, out: &mut [[f32; 2]]) {
        self.0.read(Instant::now(), out);
    }
}

impl Drop for Listener {
    fn drop(&mut self) {
        self.0.listeners.fetch_sub(1, Ordering::Relaxed);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    const RATE: u32 = 48_000;

    /// Frames counting up from `from`, left positive, right negative.
    fn count(from: usize, n: usize) -> Vec<f32> {
        (from..from + n)
            .flat_map(|i| [i as f32, -(i as f32)])
            .collect()
    }

    fn tap() -> (Arc<Tap>, Listener) {
        let tap = Arc::new(Tap::default());
        tap.set_rate(RATE);
        let listener = Listener::new(tap.clone());
        (tap, listener)
    }

    #[test]
    fn off_until_somebody_listens_and_off_again_after() {
        let tap = Arc::new(Tap::default());
        assert!(!tap.on());
        assert!(tap.ring.get().is_none(), "no memory without a listener");
        let (a, b) = (Listener::new(tap.clone()), Listener::new(tap.clone()));
        assert!(tap.on());
        drop(a);
        assert!(tap.on());
        drop(b);
        assert!(!tap.on());
    }

    #[test]
    fn a_window_ends_at_what_is_heard_not_at_what_is_queued() {
        let (tap, _l) = tap();
        let now = tap.base + Duration::from_secs(5);
        tap.push(&count(0, 10_000));
        tap.behind_at(9_600, now);
        let mut out = [[0.0; 2]; 100];
        tap.read(now, &mut out);
        assert_eq!(out[0], [300.0, -300.0]);
        assert_eq!(out[99], [399.0, -399.0]);
        // 10 ms later 480 frames more were heard.
        tap.read(now + Duration::from_millis(10), &mut out);
        assert_eq!(out[99], [879.0, -879.0]);
    }

    #[test]
    fn past_the_last_frame_written_there_is_silence() {
        let (tap, _l) = tap();
        let now = tap.base + Duration::from_secs(5);
        tap.push(&count(1, 1_000));
        tap.behind_at(0, now);
        let mut out = [[9.0; 2]; 200];
        // Half of the window was heard, the rest is a pause.
        tap.read(now + Duration::from_nanos(2_083_334), &mut out);
        assert_eq!(out[99], [1_000.0, -1_000.0]);
        assert_eq!(out[100], [0.0, 0.0]);
        tap.read(now + Duration::from_secs(1), &mut out);
        assert!(out.iter().all(|f| *f == [0.0; 2]));
    }

    #[test]
    fn the_clock_follows_small_corrections_smoothly_and_jumps_after_a_pause() {
        let (tap, _l) = tap();
        let now = tap.base + Duration::from_secs(5);
        let origin = || tap.origin.load(Ordering::Relaxed);
        tap.push(&count(0, 48_000));
        tap.behind_at(4_800, now);
        let first = origin();
        tap.behind_at(4_800 - 480, now);
        assert_eq!(origin(), first - 10_000_000 / 8);
        tap.behind_at(4_800, now + Duration::from_secs(3));
        assert!((origin() - first - 3_000_000_000).abs() < 1_000_000);
    }

    #[test]
    fn the_ring_wraps_and_a_new_listener_does_not_get_old_sound() {
        let (tap, l) = tap();
        let now = tap.base + Duration::from_secs(5);
        for i in 0..200 {
            tap.push(&count(i * 1_000, 1_000));
        }
        tap.behind_at(0, now);
        let mut out = [[0.0; 2]; 2_000];
        tap.read(now, &mut out);
        assert_eq!(out[0], [198_000.0, -198_000.0]);
        assert_eq!(out[1_999], [199_999.0, -199_999.0]);
        drop(l);
        let _l = Listener::new(tap.clone());
        tap.push(&count(7, 10));
        tap.behind_at(0, now);
        tap.read(now, &mut out);
        assert_eq!(out[1_989], [0.0, 0.0]);
        assert_eq!(out[1_990], [7.0, -7.0]);
    }

    #[test]
    fn a_reader_beside_a_writer_only_sees_whole_frames_in_order() {
        let (tap, l) = tap();
        let writer = {
            let tap = tap.clone();
            std::thread::spawn(move || {
                for i in 0..2_000 {
                    tap.push(&count(i * 512, 512));
                    tap.behind(0);
                }
            })
        };
        let mut out = vec![[0.0; 2]; 2_048];
        while !writer.is_finished() {
            l.read(&mut out);
            for w in out.windows(2) {
                assert_eq!(w[0][0], -w[0][1]);
                assert!(
                    w[1][0] == w[0][0] + 1.0 || w[1][0] == 0.0 || w[0][0] == 0.0,
                    "{w:?}"
                );
            }
        }
        writer.join().unwrap();
    }
}
