//! Unsaved text, kept on disk while it's being typed, so quitting, closing a window or a crash
//! loses none of it. The Mac app's `Drafts.swift`, with the same fields.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Draft {
    /// The folder whose window the file was open in.
    pub root: String,
    /// The file.
    pub path: String,
    pub text: String,
    /// When the file on disk was last changed as the text was loaded or saved, in milliseconds
    /// since 1970. If the file has changed since, the restored tab says so.
    pub disk_date: Option<f64>,
}

/// Paths compared as Windows compares them: case-insensitively, either slash, no trailing slash.
pub fn path_key(path: &str) -> String {
    let p = path.replace('\\', "/");
    let p = p.trim_end_matches('/');
    if cfg!(windows) { p.to_lowercase() } else { p.to_string() }
}

/// Whether `path` lies inside `folder` (not the folder itself).
pub fn is_inside(path: &str, folder: &str) -> bool {
    let (p, f) = (path_key(path), path_key(folder));
    p.len() > f.len() + 1 && p.starts_with(&f) && p.as_bytes()[f.len()] == b'/'
}

pub struct Drafts {
    pub folder: PathBuf,
}

impl Drafts {
    pub fn new(folder: PathBuf) -> Drafts {
        Drafts { folder }
    }

    /// One file per open file, named after its path, so a newer draft replaces the older.
    pub fn file_for(&self, path: &str) -> PathBuf {
        let digest = Sha256::digest(path_key(path).as_bytes());
        let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
        self.folder.join(format!("{hex}.json"))
    }

    /// Keeps a draft, and says whether it was kept. Written to a side file and moved into place, so
    /// a crash mid-write leaves the older draft.
    pub fn write(&self, draft: &Draft) -> bool {
        let target = self.file_for(&draft.path);
        let attempt = || -> std::io::Result<()> {
            std::fs::create_dir_all(&self.folder)?;
            let temp = target.with_extension("json.tmp");
            std::fs::write(&temp, serde_json::to_vec(draft)?)?;
            std::fs::rename(&temp, &target)
        };
        attempt().is_ok()
    }

    pub fn remove(&self, path: &str) {
        let _ = std::fs::remove_file(self.file_for(path));
    }

    fn stored(&self) -> Vec<Draft> {
        let Ok(entries) = std::fs::read_dir(&self.folder) else { return vec![] };
        let mut drafts: Vec<Draft> = entries
            .flatten()
            .filter(|e| e.path().extension().is_some_and(|x| x == "json"))
            .filter_map(|e| std::fs::read(e.path()).ok())
            .filter_map(|data| serde_json::from_slice(&data).ok())
            .collect();
        drafts.sort_by(|a, b| a.path.cmp(&b.path));
        drafts
    }

    /// The drafts of files that were open in the window for `root`.
    pub fn for_root(&self, root: &str) -> Vec<Draft> {
        let key = path_key(root);
        self.stored().into_iter().filter(|d| path_key(&d.root) == key).collect()
    }

    /// The drafts of files inside `folder`, whichever window they were open in, except a window on
    /// one of `open_roots`: that window still holds the text, and writes its draft again.
    pub fn under(&self, folder: &str, open_roots: &[String]) -> Vec<Draft> {
        let open: Vec<String> = open_roots.iter().map(|r| path_key(r)).collect();
        self.stored()
            .into_iter()
            .filter(|d| is_inside(&d.path, folder) && !open.contains(&path_key(&d.root)))
            .collect()
    }

    /// Forgets the drafts of files inside `folder` once it has gone to the Recycle Bin.
    pub fn remove_under(&self, folder: &str, open_roots: &[String]) {
        for draft in self.under(folder, open_roots) {
            self.remove(&draft.path);
        }
    }
}

pub fn default_folder(data_dir: &Path) -> PathBuf {
    data_dir.join("Drafts")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn draft(root: &str, path: &str) -> Draft {
        Draft { root: root.into(), path: path.into(), text: "x".into(), disk_date: Some(1.0) }
    }

    #[test]
    fn one_file_per_path_newer_replaces_older() {
        let dir = tempfile::tempdir().unwrap();
        let drafts = Drafts::new(dir.path().join("Drafts"));
        assert!(drafts.write(&draft("/r", "/r/a.txt")));
        let mut newer = draft("/r", "/r/a.txt");
        newer.text = "newer".into();
        assert!(drafts.write(&newer));
        assert_eq!(drafts.for_root("/r"), vec![newer]);
        drafts.remove("/r/a.txt");
        assert!(drafts.for_root("/r").is_empty());
    }

    #[test]
    fn filters_by_folder_except_open_windows() {
        let dir = tempfile::tempdir().unwrap();
        let drafts = Drafts::new(dir.path().to_path_buf());
        drafts.write(&draft("/p", "/p/app/a.txt"));
        drafts.write(&draft("/p/app", "/p/app/b.txt"));
        drafts.write(&draft("/p", "/p/apple/c.txt"));
        let under: Vec<String> = drafts.under("/p/app", &[]).into_iter().map(|d| d.path).collect();
        assert_eq!(under, vec!["/p/app/a.txt", "/p/app/b.txt"]);
        let except: Vec<String> = drafts.under("/p/app", &["/p/app".into()]).into_iter().map(|d| d.path).collect();
        assert_eq!(except, vec!["/p/app/a.txt"]);
        drafts.remove_under("/p/app", &["/p/app".into()]);
        assert_eq!(drafts.for_root("/p/app").len(), 1);
        assert_eq!(drafts.for_root("/p").len(), 1);
    }

    #[test]
    fn inside_compares_whole_components() {
        assert!(is_inside(r"C:\p\app\a.txt", r"C:\p\app"));
        assert!(is_inside("C:/p/app/a.txt", r"C:\p\app\"));
        assert!(!is_inside(r"C:\p\apple\a.txt", r"C:\p\app"));
        assert!(!is_inside(r"C:\p\app", r"C:\p\app"));
    }
}
