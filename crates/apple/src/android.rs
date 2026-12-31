//! What only Android needs: passwords sealed by a key in the Android Keystore,
//! and the app's context for the audio library. The app is in `android/`.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use fxmp_app::credentials::CredentialStore;
use fxmp_app::i18n::tf;

/// Seals and opens passwords with a key that never leaves the phone; the app logs
/// why it could not (`None`).
#[uniffi::export(with_foreign)]
pub trait PasswordSeal: Send + Sync {
    fn seal(&self, text: String) -> Option<String>;
    fn open(&self, sealed: String) -> Option<String>;
}

/// Passwords in the file `path` (account → sealed text), the Tauri app's format.
struct SealedStore {
    seal: Arc<dyn PasswordSeal>,
    path: PathBuf,
    /// One read-change-write of the file at a time.
    file: Mutex<()>,
}

impl SealedStore {
    fn read(&self) -> BTreeMap<String, String> {
        std::fs::read(&self.path)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    /// Changes the file; `change` returns whether there is anything to write.
    fn change(
        &self,
        change: impl FnOnce(&mut BTreeMap<String, String>) -> bool,
    ) -> Result<(), String> {
        let _file = self.file.lock().unwrap_or_else(PoisonError::into_inner);
        let mut map = self.read();
        if !change(&mut map) {
            return Ok(());
        }
        let tmp = self.path.with_extension("tmp");
        let json = serde_json::to_vec(&map).map_err(|e| e.to_string())?;
        std::fs::write(&tmp, json)
            .and_then(|_| std::fs::rename(&tmp, &self.path))
            .map_err(|e| tf("err.keychain", &[("error", &e.to_string())]))
    }
}

impl CredentialStore for SealedStore {
    fn get(&self, account: &str) -> Option<String> {
        let sealed = {
            let _file = self.file.lock().unwrap_or_else(PoisonError::into_inner);
            self.read().remove(account)?
        };
        let text = self.seal.open(sealed);
        if text.is_none() {
            log::warn!("cannot read a stored password");
        }
        text
    }

    fn set(&self, account: &str, password: &str) -> Result<(), String> {
        let sealed = self
            .seal
            .seal(password.to_string())
            .ok_or_else(|| tf("err.keychain", &[("error", "Android Keystore")]))?;
        self.change(|map| {
            map.insert(account.to_string(), sealed);
            true
        })
    }

    fn delete(&self, account: &str) -> Result<(), String> {
        self.change(|map| map.remove(account).is_some())
    }
}

#[cfg(target_os = "android")]
mod app {
    use super::*;
    use crate::{failed, guard, EventSink, FxmpCore, Res, SinkHost};
    use fxmp_app::state::Platform;
    use fxmp_app::App;

    #[uniffi::export]
    impl FxmpCore {
        /// [`FxmpCore::new`] on Android: everything in `data_dir`, the passwords in
        /// its `passwords.json`.
        #[uniffi::constructor]
        pub fn on_android(
            data_dir: String,
            seal: Arc<dyn PasswordSeal>,
            sink: Arc<dyn EventSink>,
        ) -> Res<Arc<Self>> {
            guard(|| {
                let dir = PathBuf::from(data_dir);
                let platform = Platform {
                    default_dirs: Box::new(move || Ok((dir.clone(), dir))),
                    credentials: Some(Box::new(move |data_dir| {
                        Arc::new(SealedStore {
                            seal,
                            path: data_dir.join("passwords.json"),
                            file: Mutex::new(()),
                        })
                    })),
                    fixed_dirs: true,
                    sinks: None,
                };
                let app = App::start(Arc::new(SinkHost(sink)), platform).map_err(failed)?;
                Ok(Arc::new(FxmpCore {
                    app,
                    visual: Mutex::new(None),
                }))
            })
        }
    }

    /// `Native.init(context)`: the audio library asks Android through it. Before the core.
    #[no_mangle]
    extern "system" fn Java_hr_pvt_fxmp_Native_init(
        env: jni::JNIEnv,
        _class: jni::objects::JClass,
        context: jni::objects::JObject,
    ) {
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| {
            let (Ok(vm), Ok(context)) = (env.get_java_vm(), env.new_global_ref(context)) else {
                return;
            };
            // SAFETY: both live as long as the process: the reference is never dropped.
            unsafe {
                ndk_context::initialize_android_context(
                    vm.get_java_vm_pointer().cast(),
                    context.as_obj().as_raw().cast(),
                );
            }
            std::mem::forget(context);
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Reversed;

    impl PasswordSeal for Reversed {
        fn seal(&self, text: String) -> Option<String> {
            Some(text.chars().rev().collect())
        }

        fn open(&self, sealed: String) -> Option<String> {
            self.seal(sealed)
        }
    }

    #[test]
    fn passwords_are_kept_sealed_and_go_when_deleted() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("passwords.json");
        let store = || SealedStore {
            seal: Arc::new(Reversed),
            path: path.clone(),
            file: Mutex::new(()),
        };
        assert_eq!(store().get("a"), None);
        store().set("a", "abc").unwrap();
        store().set("b", "xyz").unwrap();
        assert!(!std::fs::read_to_string(&path).unwrap().contains("abc"));
        assert_eq!(store().get("a").as_deref(), Some("abc"));
        store().delete("a").unwrap();
        assert_eq!(store().get("a"), None);
        assert_eq!(store().get("b").as_deref(), Some("xyz"));
    }
}
