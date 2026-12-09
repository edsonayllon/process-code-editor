//! Reading and writing the files the editor shows, listing a folder's files, and watching it for
//! changes. Parts of the Mac app's `Document.swift`, `Workspace.swift` and `FileWatcher.swift`.

use serde::Serialize;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Loaded {
    /// The text with every line ending made "\n"; `crlf` says how to write it back.
    pub text: String,
    pub crlf: bool,
    /// Milliseconds since 1970 that the file was last changed.
    pub modified: Option<f64>,
}

pub fn modified(path: &Path) -> Option<f64> {
    std::fs::metadata(path)
        .ok()?
        .modified()
        .ok()?
        .duration_since(UNIX_EPOCH)
        .ok()
        .map(|d| d.as_secs_f64() * 1000.0)
}

/// Whether a file's line endings are Windows' ("\r\n"): most of its line breaks are.
pub fn uses_crlf(text: &str) -> bool {
    let crlf = text.matches("\r\n").count();
    let lf = text.matches('\n').count();
    crlf > 0 && crlf * 2 >= lf
}

/// Reads a text file. Files that aren't UTF-8 text (an image opened as code) are an error the
/// editor shows instead of mangling.
pub fn read_text(path: &Path) -> Result<Loaded, String> {
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes);
    if bytes.iter().take(8000).any(|&b| b == 0) {
        return Err("This file isn't text.".into());
    }
    let text = String::from_utf8(bytes.to_vec()).map_err(|_| "This file isn't UTF-8 text.".to_string())?;
    let crlf = uses_crlf(&text);
    Ok(Loaded { text: text.replace("\r\n", "\n"), crlf, modified: modified(path) })
}

/// Writes `text` (with "\n" line endings) back, with "\r\n" if the file used them. Written to a
/// side file and moved into place so a crash never leaves half a file.
pub fn write_text(path: &Path, text: &str, crlf: bool) -> Result<Option<f64>, String> {
    let body = if crlf { text.replace("\r\n", "\n").replace('\n', "\r\n") } else { text.to_string() };
    let name = path.file_name().ok_or("no file name")?.to_string_lossy().into_owned();
    let temp = path.with_file_name(format!(".{name}.pc-save"));
    std::fs::write(&temp, body).map_err(|e| e.to_string())?;
    if std::fs::rename(&temp, path).is_err() {
        // Windows refuses to replace a file another program has open (an editor, a sync client,
        // a virus scan); writing into it in place usually still works.
        let _ = std::fs::remove_file(&temp);
        std::fs::write(path, if crlf { text.replace("\r\n", "\n").replace('\n', "\r\n") } else { text.to_string() })
            .map_err(|e| e.to_string())?;
    }
    Ok(modified(path))
}

/// Names never shown in the tree.
pub const HIDDEN: [&str; 3] = [".git", ".DS_Store", "Thumbs.db"];
/// Folders skipped when listing a folder that isn't a git repository.
pub const SKIPPED: [&str; 10] = ["node_modules", ".build", "build", "dist", "target", "Pods", "__pycache__", ".venv", "venv", "bin"];

/// Every file under `root` relative to it with "/" separators: git's list in a repository, else a
/// bounded walk that skips the usual bulk.
pub fn list(root: &Path) -> Vec<String> {
    if let Some(mut files) = crate::git::files(root) {
        files.retain(|f| !f.split('/').any(|part| HIDDEN.contains(&part)));
        return files;
    }
    let mut out = Vec::new();
    let mut stack = vec![PathBuf::new()];
    while let Some(rel) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(root.join(&rel)) else { continue };
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') || HIDDEN.contains(&name.as_str()) {
                continue;
            }
            let child = rel.join(&name);
            match entry.file_type() {
                Ok(t) if t.is_dir() => {
                    if !SKIPPED.contains(&name.as_str()) {
                        stack.push(child);
                    }
                }
                Ok(_) => out.push(child.to_string_lossy().replace('\\', "/")),
                Err(_) => {}
            }
            if out.len() >= 20_000 {
                return out;
            }
        }
    }
    out.sort();
    out
}

/// Lists one folder's entries (name, is-directory) for the tree, so empty folders and folders git
/// ignores still show.
pub fn read_dir(dir: &Path) -> Vec<(String, bool)> {
    let Ok(entries) = std::fs::read_dir(dir) else { return vec![] };
    let mut out: Vec<(String, bool)> = entries
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            if HIDDEN.contains(&name.as_str()) {
                return None;
            }
            let is_dir = e.file_type().map(|t| t.is_dir()).unwrap_or(false);
            Some((name, is_dir))
        })
        .collect();
    out.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| natural_key(&a.0).cmp(&natural_key(&b.0))));
    out
}

/// Sorts "file2" before "file10" and ignores case, as Explorer does.
pub fn natural_key(name: &str) -> Vec<(u8, String, u64)> {
    let mut parts = Vec::new();
    let mut digits = String::new();
    let mut text = String::new();
    for c in name.chars() {
        if c.is_ascii_digit() {
            if !text.is_empty() {
                parts.push((1, std::mem::take(&mut text).to_lowercase(), 0));
            }
            digits.push(c);
        } else {
            if !digits.is_empty() {
                parts.push((0, String::new(), std::mem::take(&mut digits).parse().unwrap_or(u64::MAX)));
            }
            text.push(c);
        }
    }
    if !text.is_empty() {
        parts.push((1, text.to_lowercase(), 0));
    }
    if !digits.is_empty() {
        parts.push((0, String::new(), digits.parse().unwrap_or(u64::MAX)));
    }
    parts
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crlf_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("a.txt");
        std::fs::write(&file, "one\r\ntwo\r\n").unwrap();
        let loaded = read_text(&file).unwrap();
        assert_eq!((loaded.text.as_str(), loaded.crlf), ("one\ntwo\n", true));
        write_text(&file, "one\ntwo\nthree\n", loaded.crlf).unwrap();
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "one\r\ntwo\r\nthree\r\n");
        std::fs::write(&file, "\u{feff}plain\n").unwrap();
        let plain = read_text(&file).unwrap();
        assert_eq!((plain.text.as_str(), plain.crlf), ("plain\n", false));
        std::fs::write(&file, [0u8, 1, 2]).unwrap();
        assert!(read_text(&file).is_err());
    }

    #[test]
    fn lists_a_plain_folder_skipping_bulk() {
        let dir = tempfile::tempdir().unwrap();
        for f in ["a.txt", "src/b.rs", "node_modules/x.js", ".hidden/y", "Thumbs.db"] {
            let p = dir.path().join(f);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, "").unwrap();
        }
        assert_eq!(list(dir.path()), vec!["a.txt", "src/b.rs"]);
        let names: Vec<String> = read_dir(dir.path()).into_iter().map(|e| e.0).collect();
        assert_eq!(names, vec![".hidden", "node_modules", "src", "a.txt"]);
    }

    #[test]
    fn natural_order() {
        let mut names = vec!["file10", "File2", "file1", "a"];
        names.sort_by_key(|n| natural_key(n));
        assert_eq!(names, vec!["a", "file1", "File2", "file10"]);
    }
}
