//! How much memory and processor time fxmp uses now, for "About".
//!
//! The figures follow the system's own monitor: the memory footprint and the share
//! of one core on macOS (Activity Monitor); private memory and the share of the
//! whole computer on Windows (Task Manager), with the WebView2 processes that draw
//! the window.

use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::{i18n, lock};

#[derive(Debug, Clone, Copy, PartialEq)]
struct Sample {
    /// Bytes.
    memory: u64,
    /// Processor time used since the start.
    cpu: Duration,
}

/// The processor time at the last look; the share is the difference to it.
static LAST: Mutex<Option<(Instant, Duration)>> = Mutex::new(None);
/// An older look is from an earlier visit to "About".
const FRESH: Duration = Duration::from_secs(5);

/// "Memory 62 MB · CPU 1.3%" in the app's language, over the time since the last
/// call (the first one has no share yet); `None` where the system does not tell.
pub fn text() -> Option<String> {
    let sample = system::sample()?;
    let now = Instant::now();
    let last = lock(&LAST).replace((now, sample.cpu));
    let share = last
        .map(|(at, cpu)| (now - at, sample.cpu.saturating_sub(cpu)))
        .filter(|(passed, _)| *passed < FRESH)
        .and_then(|(passed, used)| percent(used, passed, system::cores()));
    let cpu = share.map_or("–".into(), |share| {
        let text = format!("{share:.1}");
        if i18n::current() == "hr" {
            text.replace('.', ",")
        } else {
            text
        }
    });
    let memory = (sample.memory as f64 / 1_048_576.0).round().to_string();
    Some(i18n::tf(
        "about.usage",
        &[("memory", &memory), ("cpu", &cpu)],
    ))
}

fn percent(used: Duration, passed: Duration, cores: usize) -> Option<f64> {
    (!passed.is_zero()).then(|| 100.0 * used.as_secs_f64() / passed.as_secs_f64() / cores as f64)
}

/// The web view processes under `me`: `(pid, parent, is a web view)` of each process.
#[cfg_attr(not(windows), allow(dead_code))]
fn web_views(me: u32, processes: &[(u32, u32, bool)]) -> Vec<u32> {
    let mut found = vec![me];
    let mut next = 0;
    while let Some(&parent) = found.get(next) {
        for &(pid, of, web_view) in processes {
            if web_view && of == parent && !found.contains(&pid) {
                found.push(pid);
            }
        }
        next += 1;
    }
    found.split_off(1)
}

#[cfg(target_os = "macos")]
mod system {
    use super::{Duration, Sample};

    pub fn cores() -> usize {
        1
    }

    // libc marks the timebase as deprecated in favour of another crate.
    #[allow(deprecated)]
    pub fn sample() -> Option<Sample> {
        // SAFETY: zeroed out-structs of the types the calls fill.
        unsafe {
            let mut info: libc::rusage_info_v2 = std::mem::zeroed();
            let out = (&mut info as *mut libc::rusage_info_v2).cast();
            if libc::proc_pid_rusage(libc::getpid(), libc::RUSAGE_INFO_V2, out) != 0 {
                return None;
            }
            let mut base = libc::mach_timebase_info { numer: 1, denom: 1 };
            libc::mach_timebase_info(&mut base);
            // In Mach time units, which are not nanoseconds on Apple silicon.
            let ticks = (info.ri_user_time + info.ri_system_time) as u128;
            let ns = ticks * base.numer as u128 / base.denom.max(1) as u128;
            Some(Sample {
                memory: info.ri_phys_footprint,
                cpu: Duration::from_nanos(ns as u64),
            })
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "android"))]
mod system {
    use super::{Duration, Sample};

    pub fn cores() -> usize {
        1
    }

    pub fn sample() -> Option<Sample> {
        // Its share of the memory it has in common with others: every Android app has
        // 100 MB of the system in it. Older systems tell only the whole.
        let kb = figure("/proc/self/smaps_rollup", "Pss:")
            .or_else(|| figure("/proc/self/status", "VmRSS:"))?;
        // SAFETY: a zeroed out-struct of the type the call fills.
        let used = unsafe {
            let mut used: libc::rusage = std::mem::zeroed();
            if libc::getrusage(libc::RUSAGE_SELF, &mut used) != 0 {
                return None;
            }
            used
        };
        let time = |t: libc::timeval| {
            Duration::from_secs(t.tv_sec as u64) + Duration::from_micros(t.tv_usec as u64)
        };
        Some(Sample {
            memory: kb * 1024,
            cpu: time(used.ru_utime) + time(used.ru_stime),
        })
    }

    fn figure(file: &str, name: &str) -> Option<u64> {
        let text = std::fs::read_to_string(file).ok()?;
        let line = text.lines().find(|l| l.starts_with(name))?;
        line.split_whitespace().nth(1)?.parse().ok()
    }
}

#[cfg(windows)]
mod system {
    use super::{web_views, Duration, Sample};
    use windows_sys::Win32::Foundation::{CloseHandle, FILETIME, HANDLE, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    };
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS_EX,
    };
    use windows_sys::Win32::System::Threading::{
        GetCurrentProcess, GetProcessTimes, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
    };

    pub fn cores() -> usize {
        std::thread::available_parallelism().map_or(1, |n| n.get())
    }

    pub fn sample() -> Option<Sample> {
        // SAFETY: the pseudo handle of this process is always valid.
        let mut all = of(unsafe { GetCurrentProcess() })?;
        for pid in web_views(std::process::id(), &processes()) {
            // SAFETY: a handle that opened is closed once, after its last use.
            unsafe {
                let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
                if handle.is_null() {
                    continue;
                }
                if let Some(one) = of(handle) {
                    all.memory += one.memory;
                    all.cpu += one.cpu;
                }
                CloseHandle(handle);
            }
        }
        Some(all)
    }

    fn of(process: HANDLE) -> Option<Sample> {
        // SAFETY: zeroed out-structs, the memory one with its size.
        unsafe {
            let mut memory: PROCESS_MEMORY_COUNTERS_EX = std::mem::zeroed();
            let size = std::mem::size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32;
            memory.cb = size;
            let mut times: [FILETIME; 4] = std::mem::zeroed();
            let [created, exited, kernel, user] = &mut times;
            if K32GetProcessMemoryInfo(process, (&raw mut memory).cast(), size) == 0
                || GetProcessTimes(process, created, exited, kernel, user) == 0
            {
                return None;
            }
            // In steps of 100 ns.
            let ns =
                |t: &FILETIME| ((t.dwHighDateTime as u64) << 32 | t.dwLowDateTime as u64) * 100;
            Some(Sample {
                memory: memory.PrivateUsage as u64,
                cpu: Duration::from_nanos(ns(kernel) + ns(user)),
            })
        }
    }

    fn processes() -> Vec<(u32, u32, bool)> {
        let mut list = Vec::new();
        // SAFETY: the entry carries its size; the snapshot is closed at the end.
        unsafe {
            let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if snapshot == INVALID_HANDLE_VALUE {
                return list;
            }
            let mut entry: PROCESSENTRY32W = std::mem::zeroed();
            entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
            let mut more = Process32FirstW(snapshot, &mut entry);
            while more != 0 {
                let name = String::from_utf16_lossy(&entry.szExeFile);
                let web_view = name.to_ascii_lowercase().starts_with("msedgewebview2.exe");
                list.push((entry.th32ProcessID, entry.th32ParentProcessID, web_view));
                more = Process32NextW(snapshot, &mut entry);
            }
            CloseHandle(snapshot);
        }
        list
    }
}

#[cfg(not(any(
    target_os = "macos",
    target_os = "linux",
    target_os = "android",
    windows
)))]
mod system {
    pub fn cores() -> usize {
        1
    }

    pub fn sample() -> Option<super::Sample> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn this_process_is_measured() {
        let before = system::sample().unwrap();
        assert!(before.memory > 1_000_000, "{before:?}");
        let start = Instant::now();
        while start.elapsed() < Duration::from_millis(300) {
            std::hint::black_box(start);
        }
        let used = system::sample().unwrap().cpu - before.cpu;
        // Other tests run beside this one, and a busy computer gives it less.
        assert!(used > Duration::from_millis(50), "{used:?}");
        assert!(used < Duration::from_secs(60), "wrong unit: {used:?}");
    }

    #[test]
    fn the_share_is_of_the_time_that_passed() {
        let ms = Duration::from_millis;
        assert_eq!(percent(ms(50), ms(1000), 1), Some(5.0));
        assert_eq!(percent(ms(2000), ms(1000), 8), Some(25.0));
        assert_eq!(percent(ms(1), ms(0), 1), None);
    }

    #[test]
    fn only_our_own_web_views_count() {
        let list = [
            (10, 1, false),
            (11, 10, true),
            (12, 11, true),
            (13, 10, false),
            (14, 13, true),
            (20, 2, true),
        ];
        assert_eq!(web_views(10, &list), [11, 12]);
    }
}
