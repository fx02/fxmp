//! When an app starts at login and what to do with the system's entry for it.

/// Passed by the login item, so a start at login keeps the window hidden.
pub const LAUNCH_ARG: &str = "--autostart";

/// Whether these arguments are a start at login.
pub fn is_autostart_launch<S: AsRef<str>>(args: impl IntoIterator<Item = S>) -> bool {
    args.into_iter().any(|a| a.as_ref() == LAUNCH_ARG)
}

/// What to do with the login item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LoginItemAction {
    /// Leave it alone.
    Keep,
    /// (Re)write it for the running executable.
    Enable,
    Disable,
    /// Debug build: never touch it (it would point at `target/debug`); only log.
    SkipDebug,
}

/// `wanted` is the setting, `current` whether the login item exists. At startup an
/// existing item is rewritten, so it points at where the app is now.
pub fn login_item_action(
    debug: bool,
    wanted: bool,
    current: bool,
    at_startup: bool,
) -> LoginItemAction {
    match (debug, wanted, current) {
        (true, ..) => LoginItemAction::SkipDebug,
        (false, true, false) => LoginItemAction::Enable,
        (false, true, true) if at_startup => LoginItemAction::Enable,
        (false, false, true) => LoginItemAction::Disable,
        _ => LoginItemAction::Keep,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn debug_builds_never_touch_the_login_item() {
        for wanted in [false, true] {
            for current in [false, true] {
                for at_startup in [false, true] {
                    assert_eq!(
                        login_item_action(true, wanted, current, at_startup),
                        LoginItemAction::SkipDebug
                    );
                }
            }
        }
    }

    #[test]
    fn release_rewrites_an_enabled_login_item_at_startup() {
        use LoginItemAction::*;
        assert_eq!(login_item_action(false, true, true, true), Enable);
        assert_eq!(login_item_action(false, true, false, true), Enable);
        assert_eq!(login_item_action(false, false, true, true), Disable);
        assert_eq!(login_item_action(false, false, false, true), Keep);
    }

    #[test]
    fn release_save_changes_the_login_item_only_when_needed() {
        use LoginItemAction::*;
        assert_eq!(login_item_action(false, true, true, false), Keep);
        assert_eq!(login_item_action(false, true, false, false), Enable);
        assert_eq!(login_item_action(false, false, true, false), Disable);
        assert_eq!(login_item_action(false, false, false, false), Keep);
    }

    #[test]
    fn autostart_launch_is_recognised_by_its_argument() {
        assert!(is_autostart_launch(["/Applications/x", "--autostart"]));
        assert!(!is_autostart_launch(["/Applications/x"]));
        assert!(!is_autostart_launch(["/Applications/x", "--autostart=no"]));
    }
}
