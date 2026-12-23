//! Puts the output device back to a music sample rate after a call.
//!
//! A call app (Teams, for one) that uses a headset's microphone drops the whole
//! device to 8 or 16 kHz and leaves it there after the call, so fxmp, which opens
//! the output at the device's own rate, plays as through a phone line. While its
//! output device is at such a rate, fxmp checks every few seconds whether any app
//! records; once none does, it sets the device back to the last music rate it saw
//! on it (else 48 kHz). The player reopens the output at the new rate by itself.
//! macOS only: elsewhere an app does not set the device's rate.

use std::collections::{HashMap, HashSet};
#[cfg(target_os = "macos")]
use std::time::Duration;

/// Below this the device runs at a call rate (8, 11.025, 16, 22.05, 24 kHz).
pub const CALL_RATE_BELOW: u32 = 32_000;
/// The usual music rate, taken when no other was seen on the device.
pub const PREFERRED_RATE: u32 = 48_000;
/// How often, while the device is at a call rate, it is checked whether an app records.
#[cfg(target_os = "macos")]
const POLL: Duration = Duration::from_secs(5);

pub fn is_call_rate(rate: u32) -> bool {
    rate > 0 && rate < CALL_RATE_BELOW
}

/// The device offers `rate`: `ranges` are its available rates as (min, max)
/// pairs (a fixed rate is a pair of equal values).
pub fn supports(ranges: &[(f64, f64)], rate: u32) -> bool {
    let rate = f64::from(rate);
    ranges
        .iter()
        .any(|&(lo, hi)| rate >= lo - 0.5 && rate <= hi + 0.5)
}

/// The rate to put the device back to: the last music rate seen on it, else
/// 48 kHz, else its highest music rate up to 48 kHz; `None` if it has none.
pub fn target_rate(last_normal: Option<u32>, ranges: &[(f64, f64)]) -> Option<u32> {
    if let Some(rate) = last_normal.filter(|&r| !is_call_rate(r) && supports(ranges, r)) {
        return Some(rate);
    }
    if supports(ranges, PREFERRED_RATE) {
        return Some(PREFERRED_RATE);
    }
    ranges
        .iter()
        .filter_map(|&(lo, hi)| {
            let top = hi.min(f64::from(PREFERRED_RATE));
            (top >= lo && top > 0.0).then_some(top.round() as u32)
        })
        .filter(|&r| !is_call_rate(r))
        .max()
}

/// A restore that waits for the apps to stop recording.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pending {
    pub device: String,
    pub from: u32,
    pub target: u32,
}

/// What an opened output means for the restore.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Opened {
    /// At a music rate (remembered for that device).
    Normal,
    /// At a call rate: restored once no app records.
    Waiting(Pending),
    /// At a call rate, waiting already (the output was opened again).
    StillWaiting,
    /// At a call rate, but the device offers no music rate.
    NoTarget,
    /// At a call rate, but setting its rate failed before: not tried again
    /// until the device is back at a music rate.
    GaveUp,
}

/// The decisions; the CoreAudio calls are left to the caller.
#[derive(Debug, Default)]
pub struct Restorer {
    /// The last music rate seen on each device in this run.
    normal: HashMap<String, u32>,
    pending: Option<Pending>,
    /// Devices whose rate could not be set: not tried again (no loop on a failing set).
    gave_up: HashSet<String>,
}

impl Restorer {
    /// fxmp opened its output on `device`, which runs at `rate` and offers `ranges`.
    /// Any restore waiting for another device is dropped.
    pub fn opened(&mut self, device: &str, rate: u32, ranges: &[(f64, f64)]) -> Opened {
        if !is_call_rate(rate) {
            self.normal.insert(device.to_owned(), rate);
            self.gave_up.remove(device);
            self.pending = None;
            return Opened::Normal;
        }
        if self.gave_up.contains(device) {
            self.pending = None;
            return Opened::GaveUp;
        }
        let Some(target) = target_rate(self.normal.get(device).copied(), ranges) else {
            self.pending = None;
            return Opened::NoTarget;
        };
        let pending = Pending {
            device: device.to_owned(),
            from: rate,
            target,
        };
        if self.pending.as_ref() == Some(&pending) {
            return Opened::StillWaiting;
        }
        self.pending = Some(pending.clone());
        Opened::Waiting(pending)
    }

    pub fn waiting(&self) -> bool {
        self.pending.is_some()
    }

    /// One check: whether the restore is on and whether some app records (`None`:
    /// cannot tell). Hands out the restore to carry out now, once: only when it is
    /// on and no app is known to record.
    pub fn due(&mut self, enabled: bool, recording: Option<bool>) -> Option<Pending> {
        if !enabled || recording != Some(false) {
            return None;
        }
        self.pending.take()
    }

    /// Setting the rate of `device` failed: not tried again in this run until the
    /// device is seen at a music rate.
    pub fn failed(&mut self, device: &str) {
        self.gave_up.insert(device.to_owned());
        if self.pending.as_ref().is_some_and(|p| p.device == device) {
            self.pending = None;
        }
    }
}

#[cfg(target_os = "macos")]
static SENDER: std::sync::OnceLock<std::sync::Mutex<std::sync::mpsc::Sender<String>>> =
    std::sync::OnceLock::new();

/// The player opened its output on `device` (each open, so also after a rate change).
pub fn device_opened(device: &str) {
    #[cfg(target_os = "macos")]
    if let Some(tx) = SENDER.get() {
        let _ = crate::state::lock(tx).send(device.to_owned());
    }
    #[cfg(not(target_os = "macos"))]
    let _ = device;
}

/// Watches fxmp's output device for the app's lifetime (macOS; elsewhere nothing).
pub fn start(app: &tauri::AppHandle) {
    #[cfg(target_os = "macos")]
    {
        let (tx, rx) = std::sync::mpsc::channel();
        if SENDER.set(std::sync::Mutex::new(tx)).is_err() {
            return;
        }
        let app = app.clone();
        let spawned = std::thread::Builder::new()
            .name("rate-restore".into())
            .spawn(move || watch(&app, &rx));
        if let Err(e) = spawned {
            log::warn!("cannot watch the output sample rate: {e}");
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = app;
}

#[cfg(target_os = "macos")]
fn watch(app: &tauri::AppHandle, rx: &std::sync::mpsc::Receiver<String>) {
    use std::sync::mpsc::RecvTimeoutError;
    use tauri::Manager;

    let mut restorer = Restorer::default();
    loop {
        let msg = if restorer.waiting() {
            rx.recv_timeout(POLL)
        } else {
            rx.recv().map_err(|_| RecvTimeoutError::Disconnected)
        };
        match msg {
            Ok(name) => {
                let Some(device) = mac::find_output(&name) else {
                    log::debug!("output device {name}: not found in CoreAudio");
                    continue;
                };
                let Some(rate) = mac::nominal_rate(device) else {
                    continue;
                };
                let ranges = mac::available_rates(device);
                match restorer.opened(&name, rate, &ranges) {
                    Opened::Waiting(p) => log::info!(
                        "output device {name} at {} Hz (call rate), restoring to {} Hz once no app records",
                        p.from,
                        p.target
                    ),
                    Opened::NoTarget => {
                        log::info!("output device {name} at {rate} Hz (call rate), offers no music rate")
                    }
                    Opened::GaveUp => log::info!(
                        "output device {name} at {rate} Hz (call rate), not restoring: it failed before"
                    ),
                    Opened::Normal | Opened::StillWaiting => {}
                }
            }
            Err(RecvTimeoutError::Timeout) => {
                let enabled = app
                    .state::<crate::state::AppState>()
                    .settings
                    .get()
                    .restore_rate;
                let recording = if enabled {
                    crate::mic::recording_anywhere()
                } else {
                    None
                };
                if let Some(p) = restorer.due(enabled, recording) {
                    match mac::set_rate(&p.device, p.target) {
                        Ok(()) => log::info!(
                            "restored output device {} from {} to {} Hz",
                            p.device,
                            p.from,
                            p.target
                        ),
                        Err(e) => {
                            log::warn!("restore failed: {}: {e}", p.device);
                            restorer.failed(&p.device);
                        }
                    }
                }
            }
            Err(RecvTimeoutError::Disconnected) => return,
        }
    }
}

#[cfg(target_os = "macos")]
pub(crate) mod mac {
    use objc2_core_audio::{
        kAudioDevicePropertyAvailableNominalSampleRates, kAudioDevicePropertyNominalSampleRate,
        kAudioDevicePropertyStreams, kAudioHardwarePropertyDevices,
        kAudioObjectPropertyElementMain, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyScopeOutput, kAudioObjectSystemObject, AudioObjectGetPropertyData,
        AudioObjectGetPropertyDataSize, AudioObjectPropertyAddress, AudioObjectSetPropertyData,
    };
    use objc2_core_foundation::{CFRetained, CFString};
    use std::ptr::NonNull;
    use std::time::{Duration, Instant};

    const SYSTEM: u32 = kAudioObjectSystemObject as u32;
    /// How long a set rate may take to show.
    const SETTLE: Duration = Duration::from_secs(2);

    fn address(selector: u32, scope: u32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress {
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain,
        }
    }

    fn size_of_property(object: u32, address: &AudioObjectPropertyAddress) -> Option<u32> {
        let mut size = 0u32;
        // SAFETY: valid pointers to a property address and a size that outlive the call.
        let status = unsafe {
            AudioObjectGetPropertyDataSize(
                object,
                NonNull::from(address),
                0,
                std::ptr::null(),
                NonNull::from(&mut size),
            )
        };
        (status == 0).then_some(size)
    }

    /// A property read into a vector of `T` (plain data: ids, f64 pairs).
    fn get_vec<T: Default + Copy>(object: u32, selector: u32, scope: u32) -> Option<Vec<T>> {
        let address = address(selector, scope);
        let mut size = size_of_property(object, &address)?;
        let mut items = vec![T::default(); size as usize / std::mem::size_of::<T>()];
        if items.is_empty() {
            return Some(items);
        }
        // SAFETY: `items` has room for `size` bytes, which CoreAudio may not exceed.
        let status = unsafe {
            AudioObjectGetPropertyData(
                object,
                NonNull::from(&address),
                0,
                std::ptr::null(),
                NonNull::from(&mut size),
                NonNull::new(items.as_mut_ptr()).expect("non-empty").cast(),
            )
        };
        if status != 0 {
            return None;
        }
        items.truncate(size as usize / std::mem::size_of::<T>());
        Some(items)
    }

    fn name(device: u32) -> Option<String> {
        let address = address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal);
        let mut name: *const CFString = std::ptr::null();
        let mut size = std::mem::size_of::<*const CFString>() as u32;
        // SAFETY: CoreAudio writes one CFString pointer (+1 retained) into `name`.
        let status = unsafe {
            AudioObjectGetPropertyData(
                device,
                NonNull::from(&address),
                0,
                std::ptr::null(),
                NonNull::from(&mut size),
                NonNull::from(&mut name).cast(),
            )
        };
        if status != 0 {
            return None;
        }
        let name = NonNull::new(name as *mut CFString)?;
        // SAFETY: the property is returned under the create rule: we own the reference.
        Some(unsafe { CFRetained::from_raw(name) }.to_string())
    }

    /// The output device of this name (as cpal names it), if there is one.
    pub fn find_output(wanted: &str) -> Option<u32> {
        get_vec::<u32>(
            SYSTEM,
            kAudioHardwarePropertyDevices,
            kAudioObjectPropertyScopeGlobal,
        )?
        .into_iter()
        .find(|&d| {
            name(d).as_deref() == Some(wanted)
                && get_vec::<u32>(
                    d,
                    kAudioDevicePropertyStreams,
                    kAudioObjectPropertyScopeOutput,
                )
                .is_some_and(|s| !s.is_empty())
        })
    }

    pub fn nominal_rate(device: u32) -> Option<u32> {
        get_vec::<f64>(
            device,
            kAudioDevicePropertyNominalSampleRate,
            kAudioObjectPropertyScopeGlobal,
        )?
        .first()
        .map(|r| r.round() as u32)
    }

    /// The rates the device offers, as (min, max) pairs.
    pub fn available_rates(device: u32) -> Vec<(f64, f64)> {
        get_vec::<f64>(
            device,
            kAudioDevicePropertyAvailableNominalSampleRates,
            kAudioObjectPropertyScopeGlobal,
        )
        .unwrap_or_default()
        .as_chunks::<2>()
        .0
        .iter()
        .map(|&[lo, hi]| (lo, hi))
        .collect()
    }

    /// Sets the nominal rate of the output device `name` and waits until it shows.
    pub fn set_rate(name: &str, rate: u32) -> Result<(), String> {
        let device = find_output(name).ok_or("device gone")?;
        let address = address(
            kAudioDevicePropertyNominalSampleRate,
            kAudioObjectPropertyScopeGlobal,
        );
        let value = f64::from(rate);
        // SAFETY: a valid property address and one f64, both outliving the call.
        let status = unsafe {
            AudioObjectSetPropertyData(
                device,
                NonNull::from(&address),
                0,
                std::ptr::null(),
                std::mem::size_of::<f64>() as u32,
                NonNull::from(&value).cast(),
            )
        };
        if status != 0 {
            return Err(format!("CoreAudio error {status}"));
        }
        let start = Instant::now();
        loop {
            let now = nominal_rate(device);
            if now == Some(rate) {
                return Ok(());
            }
            if start.elapsed() >= SETTLE {
                return Err(format!("still at {now:?} Hz"));
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A device with a list of fixed rates, as most USB headsets have.
    fn fixed(rates: &[u32]) -> Vec<(f64, f64)> {
        rates
            .iter()
            .map(|&r| (f64::from(r), f64::from(r)))
            .collect()
    }

    const HEADSET: &[u32] = &[8000, 11025, 16000, 22050, 24000, 32000, 44100, 48000];

    #[test]
    fn call_rates_are_below_32_khz() {
        for r in [8000, 11025, 16000, 22050, 24000] {
            assert!(is_call_rate(r), "{r}");
        }
        for r in [0, 32000, 44100, 48000, 96000] {
            assert!(!is_call_rate(r), "{r}");
        }
    }

    #[test]
    fn the_target_is_the_last_music_rate_else_48_khz() {
        let ranges = fixed(HEADSET);
        assert_eq!(target_rate(Some(44100), &ranges), Some(44100));
        assert_eq!(target_rate(None, &ranges), Some(48000));
        // A remembered rate the device no longer offers, or a call rate, is skipped.
        assert_eq!(target_rate(Some(96000), &ranges), Some(48000));
        assert_eq!(target_rate(Some(16000), &ranges), Some(48000));
        // A continuous range.
        assert_eq!(target_rate(None, &[(8000.0, 192000.0)]), Some(48000));
    }

    #[test]
    fn without_48_khz_the_highest_music_rate_up_to_it() {
        assert_eq!(
            target_rate(None, &fixed(&[8000, 16000, 44100, 96000])),
            Some(44100)
        );
        assert_eq!(target_rate(None, &[(8000.0, 44100.0)]), Some(44100));
        assert_eq!(target_rate(None, &fixed(&[8000, 16000])), None);
        assert_eq!(target_rate(None, &fixed(&[8000, 96000])), None);
        assert_eq!(target_rate(None, &[]), None);
    }

    #[test]
    fn restores_after_the_call_to_the_rate_it_had() {
        let ranges = fixed(HEADSET);
        let mut r = Restorer::default();
        assert_eq!(r.opened("Arctis", 44100, &ranges), Opened::Normal);
        assert!(!r.waiting());
        let pending = Pending {
            device: "Arctis".into(),
            from: 8000,
            target: 44100,
        };
        assert_eq!(
            r.opened("Arctis", 8000, &ranges),
            Opened::Waiting(pending.clone())
        );
        assert_eq!(r.opened("Arctis", 8000, &ranges), Opened::StillWaiting);
        // A call still records, or it cannot be told: wait.
        assert_eq!(r.due(true, Some(true)), None);
        assert_eq!(r.due(true, None), None);
        // Switched off: wait too, and act once it is on again.
        assert_eq!(r.due(false, Some(false)), None);
        assert_eq!(r.due(true, Some(false)), Some(pending));
        assert_eq!(r.due(true, Some(false)), None, "once");
        assert!(!r.waiting());
    }

    #[test]
    fn another_device_or_a_music_rate_ends_the_wait() {
        let ranges = fixed(HEADSET);
        let mut r = Restorer::default();
        assert!(matches!(
            r.opened("Arctis", 16000, &ranges),
            Opened::Waiting(_)
        ));
        assert_eq!(r.opened("Speakers", 48000, &ranges), Opened::Normal);
        assert_eq!(r.due(true, Some(false)), None);
        assert!(matches!(
            r.opened("Arctis", 16000, &ranges),
            Opened::Waiting(_)
        ));
        assert_eq!(
            r.opened("Arctis", 48000, &ranges),
            Opened::Normal,
            "set by hand"
        );
        assert!(!r.waiting());
    }

    #[test]
    fn a_failed_set_is_not_tried_again_until_the_device_is_fine() {
        let ranges = fixed(HEADSET);
        let mut r = Restorer::default();
        assert!(matches!(
            r.opened("Arctis", 8000, &ranges),
            Opened::Waiting(_)
        ));
        let p = r.due(true, Some(false)).unwrap();
        r.failed(&p.device);
        assert_eq!(r.opened("Arctis", 8000, &ranges), Opened::GaveUp);
        assert!(!r.waiting());
        assert_eq!(r.opened("Arctis", 48000, &ranges), Opened::Normal);
        assert!(matches!(
            r.opened("Arctis", 8000, &ranges),
            Opened::Waiting(_)
        ));
    }

    #[test]
    fn a_device_without_a_music_rate_is_left_alone() {
        let mut r = Restorer::default();
        assert_eq!(
            r.opened("Phone", 8000, &fixed(&[8000, 16000])),
            Opened::NoTarget
        );
        assert!(!r.waiting());
    }
}

/// Against a real device (macOS): lists the output devices; with
/// `FXMP_RATE_TEST_DEVICE=<name>` sets that device to 8 kHz, lets the restore put
/// it back and leaves it at the rate it had. Use a device nobody plays through.
/// `cargo test -p fxmp live_rate_restore -- --ignored --nocapture`
#[cfg(all(test, target_os = "macos"))]
mod live {
    use super::*;

    #[test]
    #[ignore]
    fn live_rate_restore() {
        eprintln!("an app records: {:?}", crate::mic::recording_anywhere());
        let Ok(name) = std::env::var("FXMP_RATE_TEST_DEVICE") else {
            return;
        };
        let device = mac::find_output(&name).expect("no such output device");
        let original = mac::nominal_rate(device).expect("rate");
        let ranges = mac::available_rates(device);
        eprintln!("{name}: {original} Hz, offers {ranges:?}");
        let mut restorer = Restorer::default();
        assert_eq!(restorer.opened(&name, original, &ranges), Opened::Normal);
        // 8 kHz, or the lowest rate it offers (built-in speakers offer no call
        // rate: the restore is then told it runs at 8 kHz).
        let low = ranges
            .iter()
            .map(|&(lo, _)| lo.round() as u32)
            .min()
            .expect("rates")
            .max(8000);
        mac::set_rate(&name, low).expect("set the low rate");
        let now = mac::nominal_rate(device).unwrap();
        eprintln!("{name}: set to {now} Hz");
        let seen = if is_call_rate(now) { now } else { 8000 };
        let result = (|| {
            let Opened::Waiting(p) = restorer.opened(&name, seen, &ranges) else {
                return Err("not waiting".to_string());
            };
            eprintln!("waiting: {p:?}");
            let recording = crate::mic::recording_anywhere();
            let p = restorer
                .due(true, recording)
                .ok_or(format!("not due, an app records: {recording:?}"))?;
            mac::set_rate(&p.device, p.target)?;
            Ok(p.target)
        })();
        // Always leave the device as it was.
        if mac::nominal_rate(device) != Some(original) {
            mac::set_rate(&name, original).expect("put back");
        }
        eprintln!(
            "{name}: restore {result:?}, now {:?} Hz",
            mac::nominal_rate(device)
        );
        assert_eq!(result, Ok(original));
        assert_eq!(mac::nominal_rate(device), Some(original));
    }
}
