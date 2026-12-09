//! The few things that can be customised, kept as JSON in %APPDATA%\Process Code\settings.json.
//! The Mac app's `Settings.swift`.

use crate::agent::Agent;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// "system", "light" or "dark".
    pub appearance: String,
    /// The code font family; empty is Cascadia Mono, which ships with Windows 11.
    pub font_name: String,
    pub font_size: f64,
    /// The terminal's text is kept to a centred column instead of the width of a wide window.
    pub margins: bool,
    /// Focus mode: with the sidebar hidden and the terminal alone, the bars fade away until the
    /// pointer goes to them.
    pub spotlight: bool,
    pub agent_id: String,
    pub custom_agent_command: String,
    pub start_agent_on_open: bool,
    /// The agent that starts with a folder carries on the folder's last conversation.
    pub continue_conversation: bool,
    /// The shell for terminals; empty picks PowerShell 7, else Windows PowerShell.
    pub shell: String,
    /// The folder the projects window lists; empty is Documents\GitHub.
    pub projects_folder: String,
    /// Folders opened from outside the projects folder, most recent first.
    pub other_folders: Vec<String>,
    /// The GitHub line at the foot of the projects window was closed.
    pub github_line_closed: bool,
    /// When each folder was last opened here (ms since 1970), by its path.
    pub last_opened: std::collections::HashMap<String, f64>,
}

/// The Documents folder as Windows knows it (OneDrive's when it backs Documents up).
pub fn documents() -> PathBuf {
    dirs::document_dir().unwrap_or_else(|| crate::pty::home().join("Documents"))
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            appearance: "system".into(),
            font_name: String::new(),
            font_size: 13.0,
            margins: true,
            spotlight: true,
            agent_id: "claude".into(),
            custom_agent_command: String::new(),
            start_agent_on_open: true,
            continue_conversation: true,
            shell: String::new(),
            projects_folder: String::new(),
            other_folders: Vec::new(),
            github_line_closed: false,
            last_opened: std::collections::HashMap::new(),
        }
    }
}

impl Settings {
    pub fn load(file: &Path) -> Settings {
        let mut s: Settings = std::fs::read(file).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        if !(10.0..=20.0).contains(&s.font_size) {
            s.font_size = 13.0;
        }
        s
    }

    pub fn save(&self, file: &Path) -> std::io::Result<()> {
        if let Some(dir) = file.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let temp = file.with_extension("json.tmp");
        std::fs::write(&temp, serde_json::to_vec_pretty(self)?)?;
        std::fs::rename(temp, file)
    }

    /// The agent the launch button starts, or None when a custom one has no command yet.
    pub fn agent(&self) -> Option<Agent> {
        if self.agent_id == "custom" {
            let command = self.custom_agent_command.trim();
            if command.is_empty() {
                return None;
            }
            let mut agent = Agent::custom(command);
            agent.name = crate::agent::stem(agent.program());
            return Some(agent);
        }
        let presets = Agent::presets();
        Some(presets.iter().find(|a| a.id == self.agent_id).cloned().unwrap_or_else(|| presets[0].clone()))
    }

    /// The projects folder: the one chosen, else GitHub in Documents (`documents`, which
    /// OneDrive may have moved).
    pub fn projects_folder(&self, documents: &Path) -> PathBuf {
        if self.projects_folder.trim().is_empty() {
            documents.join("GitHub")
        } else {
            PathBuf::from(self.projects_folder.trim())
        }
    }

    /// Remembers a folder opened from outside the projects folder.
    pub fn remember_folder(&mut self, folder: &str, documents: &Path) {
        let projects = self.projects_folder(documents);
        let parent_is_projects = Path::new(folder)
            .parent()
            .is_some_and(|p| crate::drafts::path_key(&p.to_string_lossy()) == crate::drafts::path_key(&projects.to_string_lossy()));
        if parent_is_projects {
            return;
        }
        let key = crate::drafts::path_key(folder);
        self.other_folders.retain(|f| crate::drafts::path_key(f) != key);
        self.other_folders.insert(0, folder.to_string());
        self.other_folders.truncate(50);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_and_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("settings.json");
        assert_eq!(Settings::load(&file), Settings::default());
        let mut s = Settings { font_size: 15.0, agent_id: "codex".into(), ..Default::default() };
        s.save(&file).unwrap();
        assert_eq!(Settings::load(&file), s);
        s.font_size = 99.0;
        s.save(&file).unwrap();
        assert_eq!(Settings::load(&file).font_size, 13.0);
        // Unknown and missing keys don't lose the rest.
        std::fs::write(&file, r#"{"fontSize": 12, "somethingNew": 1}"#).unwrap();
        assert_eq!(Settings::load(&file).font_size, 12.0);
        assert_eq!(Settings::load(&file).agent_id, "claude");
    }

    #[test]
    fn agent_choice() {
        let mut s = Settings::default();
        assert_eq!(s.agent().unwrap().id, "claude");
        s.agent_id = "custom".into();
        assert!(s.agent().is_none());
        s.custom_agent_command = r"C:\tools\aider.exe --yes".into();
        let a = s.agent().unwrap();
        assert_eq!((a.name.as_str(), a.command.as_str()), ("aider", r"C:\tools\aider.exe --yes"));
    }

    #[test]
    fn remembers_only_outside_folders() {
        let documents = PathBuf::from("/home/me/Documents");
        let mut s = Settings::default();
        s.remember_folder("/home/me/Documents/GitHub/app", &documents);
        assert!(s.other_folders.is_empty());
        s.remember_folder("/tmp/a", &documents);
        s.remember_folder("/tmp/b", &documents);
        s.remember_folder("/tmp/a", &documents);
        assert_eq!(s.other_folders, vec!["/tmp/a", "/tmp/b"]);
    }
}
