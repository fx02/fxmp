//! SMB passwords on a server, which has no keychain: a file only the service reads.

use std::collections::BTreeMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use fxmp_app::credentials::CredentialStore;
use fxmp_app::lock;

pub struct FileStore {
    path: Mutex<PathBuf>,
}

/// Writes a file that only its owner may read, whole or not at all.
pub fn write_private(path: &Path, text: &str) -> std::io::Result<()> {
    let new = path.with_extension("new");
    let _ = std::fs::remove_file(&new);
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(&new)?;
    file.write_all(text.as_bytes())?;
    file.sync_all()?;
    std::fs::rename(&new, path)
}

impl FileStore {
    pub fn new(path: PathBuf) -> Self {
        Self {
            path: Mutex::new(path),
        }
    }

    /// An unreadable file is an error: written over, it would lose the others.
    fn read(path: &Path) -> Result<BTreeMap<String, String>, String> {
        match std::fs::read(path) {
            Ok(bytes) => serde_json::from_slice(&bytes).map_err(|e| e.to_string()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(BTreeMap::new()),
            Err(e) => Err(e.to_string()),
        }
    }

    fn change(&self, f: impl FnOnce(&mut BTreeMap<String, String>)) -> Result<(), String> {
        let path = lock(&self.path);
        let mut all = Self::read(&path)?;
        f(&mut all);
        let text = serde_json::to_string(&all).map_err(|e| e.to_string())?;
        write_private(&path, &text).map_err(|e| e.to_string())
    }
}

impl CredentialStore for FileStore {
    fn get(&self, account: &str) -> Option<String> {
        Self::read(&lock(&self.path))
            .map_err(|e| log::warn!("cannot read the passwords: {e}"))
            .ok()?
            .remove(account)
    }

    fn set(&self, account: &str, password: &str) -> Result<(), String> {
        self.change(|all| drop(all.insert(account.into(), password.into())))
    }

    fn delete(&self, account: &str) -> Result<(), String> {
        self.change(|all| drop(all.remove(account)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn passwords_are_kept_in_a_private_file() {
        let path = std::env::temp_dir().join(format!("fxmp-web-{}.json", std::process::id()));
        let store = FileStore::new(path.clone());
        assert_eq!(store.get("a"), None);
        store.set("a", "one").unwrap();
        store.set("b", "two").unwrap();
        store.delete("a").unwrap();
        assert_eq!((store.get("a"), store.get("b")), (None, Some("two".into())));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600);
        }
        std::fs::write(&path, "broken").unwrap();
        assert!(store.set("c", "three").is_err(), "not written over");
        std::fs::remove_file(&path).unwrap();
    }
}
