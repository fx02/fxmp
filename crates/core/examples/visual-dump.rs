//! Writes the visualization's frames (`Frame::to_bytes`) for raw 48 kHz stereo `f32`
//! samples on stdin to stdout, 60 a second: input for `apple/macos/Tests/visual-frames.sh`.
//!
//!     ffmpeg -i song.flac -f f32le -ar 48000 -ac 2 - | cargo run -p fxmp-core --example visual-dump > song.frames

use std::io::{Read, Write};

use fxmp_core::audio::visual::Analyzer;

const RATE: usize = 48_000;
const WINDOW: usize = 2048;

fn main() -> std::io::Result<()> {
    let mut raw = Vec::new();
    std::io::stdin().read_to_end(&mut raw)?;
    let samples: Vec<[f32; 2]> = raw
        .as_chunks::<8>()
        .0
        .iter()
        .map(|b| {
            let at = |i: usize| f32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]]);
            [at(0), at(4)]
        })
        .collect();
    let mut analyzer = Analyzer::default();
    let mut out = std::io::stdout().lock();
    for end in (WINDOW..samples.len()).step_by(RATE / 60) {
        let frame = analyzer.frame(&samples[end - WINDOW..end], RATE as f32, 1.0 / 60.0);
        out.write_all(&frame.to_bytes())?;
    }
    Ok(())
}
