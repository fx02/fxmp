//! The sound on its way to the browser: the player's mix as 16-bit stereo at
//! 48 kHz, handed out in real time to the one page that plays it.

use std::collections::VecDeque;
use std::io::{self, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use fxmp_app::lock;
use fxmp_core::audio::output::{Sink, SinkFactory, SinkWrite};

pub const RATE: u32 = 48_000;
/// How much the server holds ready.
const RING_FRAMES: usize = RATE as usize / 5;
/// How far the browser is kept ahead of what is heard: covers a slow moment of
/// the network, and is the delay of a skip or a seek.
const LEAD: Duration = Duration::from_millis(400);
const TICK: Duration = Duration::from_millis(20);
/// A page that went away is noticed by writing to it, so also while paused.
const ALIVE_EVERY: Duration = Duration::from_secs(2);

#[derive(Default)]
pub struct Sound {
    ring: Mutex<VecDeque<[i16; 2]>>,
    /// The page that plays the sound (its own id); empty: none.
    listener: Mutex<(u64, String)>,
    paused: AtomicBool,
}

impl Sound {
    pub fn set_paused(&self, paused: bool) {
        self.paused.store(paused, Ordering::Relaxed);
    }

    pub fn listener(&self) -> String {
        lock(&self.listener).1.clone()
    }

    /// Writes the sound to page `id` until it goes away or another page takes
    /// over. `changed` is called when the listener is another one.
    pub fn play_to(&self, id: &str, out: &mut dyn Write, changed: &dyn Fn()) -> io::Result<()> {
        let mine = {
            let mut listener = lock(&self.listener);
            *listener = (listener.0 + 1, id.to_string());
            listener.0
        };
        changed();
        let result = self.stream(mine, out);
        {
            let mut listener = lock(&self.listener);
            if listener.0 != mine {
                return result;
            }
            listener.1.clear();
        }
        changed();
        result
    }

    fn stream(&self, mine: u64, out: &mut dyn Write) -> io::Result<()> {
        // Frames the browser should have heard by now, and those sent to it.
        let mut heard = 0.0;
        let mut sent = 0.0;
        let mut last = Instant::now();
        let mut wrote = Instant::now();
        while lock(&self.listener).0 == mine {
            let now = Instant::now();
            // A paused page holds what it has, so its clock stands still too.
            if !self.paused.load(Ordering::Relaxed) {
                heard += (now - last).as_secs_f64() * f64::from(RATE);
            }
            last = now;
            // After a gap (the server was late) it goes on from here.
            sent = f64::max(sent, heard);
            let room = heard + LEAD.as_secs_f64() * f64::from(RATE) - sent;
            let mut bytes: Vec<u8> = {
                let mut ring = lock(&self.ring);
                let n = (room.max(0.0) as usize).min(ring.len());
                ring.drain(..n)
                    .flat_map(|[l, r]| {
                        let ([a, b], [c, d]) = (l.to_le_bytes(), r.to_le_bytes());
                        [a, b, c, d]
                    })
                    .collect()
            };
            if bytes.is_empty() && now - wrote >= ALIVE_EVERY {
                bytes = vec![0; 4];
            }
            if !bytes.is_empty() {
                sent += (bytes.len() / 4) as f64;
                out.write_all(&bytes)?;
                out.flush()?;
                wrote = now;
            }
            std::thread::sleep(TICK);
        }
        Ok(())
    }
}

struct ToBrowser(Arc<Sound>);

impl Sink for ToBrowser {
    fn sample_rate(&self) -> u32 {
        RATE
    }

    /// Full while no page listens: the music waits.
    fn write(&mut self, stereo: &[f32]) -> SinkWrite {
        let mut ring = lock(&self.0.ring);
        let n = (RING_FRAMES - ring.len().min(RING_FRAMES)).min(stereo.len() / 2);
        let sample = |s: f32| (s.clamp(-1.0, 1.0) * 32767.0) as i16;
        ring.extend(
            stereo.as_chunks::<2>().0[..n]
                .iter()
                .map(|[l, r]| [sample(*l), sample(*r)]),
        );
        SinkWrite::Ok(n * 2)
    }

    fn frames_behind(&self) -> usize {
        lock(&self.0.ring).len() + (LEAD.as_secs_f64() * f64::from(RATE)) as usize
    }
}

pub struct ToBrowserFactory(pub Arc<Sound>);

impl SinkFactory for ToBrowserFactory {
    fn open(&mut self, _: Option<&str>) -> fxmp_core::Result<(Box<dyn Sink>, String)> {
        Ok((Box::new(ToBrowser(self.0.clone())), "browser".into()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_sound_goes_out_in_real_time_to_the_newest_page() {
        let sound = Arc::new(Sound::default());
        let mut sink = ToBrowser(sound.clone());
        let chunk = vec![0.5f32; 2 * 960];
        assert_eq!(
            sink.write(&vec![0.0; 100_000]),
            SinkWrite::Ok(RING_FRAMES * 2)
        );
        assert_eq!(sink.write(&chunk), SinkWrite::Ok(0), "nobody listens: full");
        let to = sound.clone();
        let first = std::thread::spawn(move || {
            let mut out = Vec::new();
            to.play_to("a", &mut out, &|| {}).unwrap();
            out.len() / 4
        });
        let start = Instant::now();
        while start.elapsed() < Duration::from_millis(500) {
            // Filled up each time, as a slow machine comes here late.
            while sink.write(&chunk) != SinkWrite::Ok(0) {}
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(sound.listener(), "a");
        struct Gone;
        impl Write for Gone {
            fn write(&mut self, _: &[u8]) -> io::Result<usize> {
                Err(io::ErrorKind::BrokenPipe.into())
            }
            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }
        assert!(sound.play_to("b", &mut Gone, &|| {}).is_err());
        assert_eq!(sound.listener(), "", "the page that went away");
        let seconds = first.join().unwrap() as f64 / f64::from(RATE);
        assert!((0.7..1.1).contains(&seconds), "{seconds}");
    }
}
