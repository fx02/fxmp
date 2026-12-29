//! Windows only: one running app, its hidden window for the system's messages,
//! start at login and notifications.

use std::ffi::c_void;
use std::ptr::null_mut;

use auto_launch::{AutoLaunch, WindowsEnableMode};
use fxmp_app::login_item::{is_autostart_launch, login_item_action, LoginItemAction, LAUNCH_ARG};
use tauri_winrt_notification::Toast;
use windows_sys::w;
use windows_sys::Win32::Foundation::{
    GetLastError, ERROR_ALREADY_EXISTS, HWND, LPARAM, LRESULT, WPARAM,
};
use windows_sys::Win32::System::DataExchange::COPYDATASTRUCT;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Threading::CreateMutexW;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    AllowSetForegroundWindow, CreateWindowExW, DefWindowProcW, FindWindowW,
    GetWindowThreadProcessId, RegisterClassW, SendMessageTimeoutW, PBT_APMRESUMEAUTOMATIC,
    SMTO_NORMAL, WM_COPYDATA, WM_ENDSESSION, WM_POWERBROADCAST, WNDCLASSW, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_POPUP,
};

use crate::view::later;

const APP_ID: &str = "hr.pvt.fxmp";
/// The arguments of a second start, NUL between them: the message of Tauri's
/// single-instance plugin. The names below are its names too, so this app and the
/// web-view one never run on the same library at once.
const SECOND_START: usize = 1543;

/// Hands over to an app already running: `false` when there is none.
pub fn hand_over() -> bool {
    // SAFETY: plain system calls with static strings; the mutex is held until the
    // process ends, on purpose.
    unsafe {
        CreateMutexW(std::ptr::null(), 1, w!("hr.pvt.fxmp-sim"));
        if GetLastError() != ERROR_ALREADY_EXISTS {
            return false;
        }
        let other = FindWindowW(w!("hr.pvt.fxmp-sic"), w!("hr.pvt.fxmp-siw"));
        if other.is_null() {
            return false;
        }
        let mut pid = 0;
        GetWindowThreadProcessId(other, &mut pid);
        AllowSetForegroundWindow(pid);
        let args: Vec<String> = std::iter::once(String::new())
            .chain(std::env::args())
            .collect();
        let text = args.join("\0");
        let data = COPYDATASTRUCT {
            dwData: SECOND_START,
            cbData: text.len() as u32,
            lpData: text.as_ptr() as *mut c_void,
        };
        let data = &data as *const COPYDATASTRUCT as LPARAM;
        SendMessageTimeoutW(other, WM_COPYDATA, 0, data, SMTO_NORMAL, 10_000, null_mut());
    }
    true
}

/// The hidden window other starts and the system send their messages to.
pub fn message_window() -> Option<*mut c_void> {
    // SAFETY: the class and the window live as long as the process.
    let window = unsafe {
        let module = GetModuleHandleW(std::ptr::null());
        let class = WNDCLASSW {
            lpfnWndProc: Some(on_message),
            hInstance: module,
            lpszClassName: w!("hr.pvt.fxmp-sic"),
            ..std::mem::zeroed()
        };
        RegisterClassW(&class);
        CreateWindowExW(
            WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
            w!("hr.pvt.fxmp-sic"),
            w!("hr.pvt.fxmp-siw"),
            WS_POPUP,
            0,
            0,
            0,
            0,
            null_mut(),
            null_mut(),
            module,
            std::ptr::null(),
        )
    };
    if window.is_null() {
        log::warn!("no message window: {}", std::io::Error::last_os_error());
        return None;
    }
    Some(window)
}

unsafe extern "system" fn on_message(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        WM_COPYDATA => {
            // SAFETY: the system passes a valid COPYDATASTRUCT that lives during the call.
            let data = unsafe { &*(lparam as *const COPYDATASTRUCT) };
            if data.dwData != SECOND_START || data.lpData.is_null() {
                return 0;
            }
            // SAFETY: as above; `cbData` bytes were copied into this process.
            let text = unsafe {
                std::slice::from_raw_parts(data.lpData as *const u8, data.cbData as usize)
            };
            if !is_autostart_launch(String::from_utf8_lossy(text).split('\0')) {
                later(|v| crate::shell::show_window(v));
            }
            1
        }
        WM_POWERBROADCAST if wparam as u32 == PBT_APMRESUMEAUTOMATIC => {
            later(|v| v.app().system_woke());
            1
        }
        // The process is ended once this returns.
        WM_ENDSESSION if wparam != 0 => {
            crate::view::shut_down();
            0
        }
        // SAFETY: the arguments are passed on as they came.
        _ => unsafe { DefWindowProcW(window, message, wparam, lparam) },
    }
}

/// Makes start at login match the setting (the entry the Tauri app writes too).
pub fn set_autostart(enabled: bool, at_startup: bool) -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    // Quoted: the entry is a command line, and the path may hold spaces.
    let exe = format!("\"{}\"", exe.display());
    let entry = AutoLaunch::new("fxmp", &exe, WindowsEnableMode::CurrentUser, &[LAUNCH_ARG]);
    let debug = cfg!(debug_assertions);
    let current = !debug && entry.is_enabled().map_err(|e| e.to_string())?;
    let done = match login_item_action(debug, enabled, current, at_startup) {
        LoginItemAction::Keep | LoginItemAction::SkipDebug => return Ok(()),
        LoginItemAction::Enable => entry.enable(),
        LoginItemAction::Disable => entry.disable(),
    };
    done.map_err(|e| e.to_string())
}

/// Windows shows notifications only of apps it knows; the portable app has no
/// Start-menu entry that would tell it.
fn register_for_notifications() -> windows_registry::Result<()> {
    windows_registry::CURRENT_USER
        .create(format!(r"Software\Classes\AppUserModelId\{APP_ID}"))?
        .set_string("DisplayName", "fxmp")
}

pub fn notify(title: &str, body: &str) {
    static REGISTERED: std::sync::Once = std::sync::Once::new();
    REGISTERED.call_once(|| {
        if let Err(e) = register_for_notifications() {
            log::warn!("notifications: {e}");
        }
    });
    let mut toast = Toast::new(APP_ID).title(title).sound(None);
    if !body.is_empty() {
        toast = toast.text1(body);
    }
    if let Err(e) = toast.show() {
        log::warn!("notification: {e}");
    }
}
