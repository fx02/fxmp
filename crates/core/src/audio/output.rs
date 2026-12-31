//! Audio output: the `Sink` abstraction the player writes to, and its cpal implementation
//! (feature `device`; the web version has a sink of its own instead).

use std::sync::atomic::{AtomicBool, Ordering};

use crate::Result;

/// Spread stereo over all the speakers of a multichannel output (see [`upmix`]).
static FILL_SPEAKERS: AtomicBool = AtomicBool::new(true);

/// Turns spreading stereo over all speakers on or off; applies at once.
pub fn set_fill_speakers(on: bool) {
    FILL_SPEAKERS.store(on, Ordering::Relaxed);
}

/// -3 dB: the copies on the centre and rear speakers, so the sum is not louder.
const SIDE_GAIN: f32 = 0.707;

/// One output frame of `out.len()` channels from a stereo frame. Mono gets the
/// average; front left/right get the stereo pair. With `fill`, the other speakers
/// of the usual Windows layouts get it too: quad (back L/R), 5.1 (centre, LFE,
/// back L/R) and 7.1 (as 5.1 plus side L/R); the centre gets the average and the
/// LFE stays silent (the driver routes bass to the subwoofer). Without `fill`, or
/// on other layouts, the extra channels are silent.
pub fn upmix(lr: [f32; 2], fill: bool, out: &mut [f32]) {
    let [l, r] = lr;
    match out.len() {
        0 => {}
        1 => out[0] = (l + r) * 0.5,
        n => {
            out[0] = l;
            out[1] = r;
            out[2..].fill(0.0);
            if !fill {
                return;
            }
            let (sl, sr, c) = (l * SIDE_GAIN, r * SIDE_GAIN, (l + r) * 0.5 * SIDE_GAIN);
            match n {
                4 => out[2..4].copy_from_slice(&[sl, sr]),
                6 => out[2..6].copy_from_slice(&[c, 0.0, sl, sr]),
                8 => out[2..8].copy_from_slice(&[c, 0.0, sl, sr, sl, sr]),
                _ => {}
            }
        }
    }
}

/// Result of handing samples to a sink.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SinkWrite {
    /// This many samples (whole stereo frames) were accepted; the rest did not fit.
    Ok(usize),
    /// The device failed or disappeared; the sink is unusable.
    DeviceLost,
    /// The device's format changed (its sample rate, set by another app or by
    /// fxmp after a call): open the same device again.
    Reopen,
}

/// Where the player's interleaved stereo output goes.
pub trait Sink: Send {
    fn sample_rate(&self) -> u32;
    /// Queues as much of `stereo` as fits without blocking.
    fn write(&mut self, stereo: &[f32]) -> SinkWrite;
    /// Stereo frames written but not heard yet, about: queued here and in the device.
    fn frames_behind(&self) -> usize {
        0
    }
}

/// Opens sinks by device name (`None` = system default). Returns the sink and the
/// actual device name.
pub trait SinkFactory: Send {
    fn open(&mut self, device: Option<&str>) -> Result<(Box<dyn Sink>, String)>;
}

#[cfg(feature = "device")]
mod device;
#[cfg(feature = "device")]
pub use device::{default_output_device, list_output_devices, CpalSink, CpalSinkFactory};

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(n: usize, fill: bool) -> Vec<f32> {
        let mut out = vec![9.0; n];
        upmix([0.8, 0.4], fill, &mut out);
        out
    }

    fn near(a: &[f32], b: &[f32]) -> bool {
        a.len() == b.len() && a.iter().zip(b).all(|(x, y)| (x - y).abs() < 1e-3)
    }

    #[test]
    fn stereo_and_mono_are_unchanged() {
        assert_eq!(frame(2, true), [0.8, 0.4]);
        assert!(near(&frame(1, true), &[0.6]));
    }

    #[test]
    fn five_one_fills_centre_and_rears_but_not_the_lfe() {
        let c = 0.6 * SIDE_GAIN;
        let (l, r) = (0.8 * SIDE_GAIN, 0.4 * SIDE_GAIN);
        assert!(near(&frame(6, true), &[0.8, 0.4, c, 0.0, l, r]));
        assert!(near(&frame(8, true), &[0.8, 0.4, c, 0.0, l, r, l, r]));
        assert!(near(&frame(4, true), &[0.8, 0.4, l, r]));
    }

    #[test]
    fn without_fill_only_the_front_pair_plays() {
        assert_eq!(frame(6, false), [0.8, 0.4, 0.0, 0.0, 0.0, 0.0]);
        // An unknown layout is never guessed at.
        assert_eq!(frame(3, true), [0.8, 0.4, 0.0]);
    }
}
