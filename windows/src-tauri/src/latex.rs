//! Builds a LaTeX file to PDF on save. A project that has LaTeX Workshop settings in
//! `.vscode/settings.json` builds the way they say; anything else builds with latexmk.
//! The Mac app's `Latex.swift`.

use crate::shell;
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

#[derive(Debug, Clone, PartialEq)]
pub struct Command {
    pub executable: String,
    pub arguments: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BuildResult {
    pub succeeded: bool,
    pub log: String,
    pub pdf: Option<String>,
}

/// How long one step of a build may take.
pub const STEP_TIMEOUT: Duration = Duration::from_secs(600);

/// The commands that build `tex`, in order.
pub fn commands(tex: &Path, root: &Path) -> Vec<Command> {
    if let Ok(text) = std::fs::read_to_string(root.join(".vscode").join("settings.json")) {
        if let Some(commands) = recipe(&text, tex, root) {
            return commands;
        }
    }
    let source = std::fs::read_to_string(tex).unwrap_or_default();
    let name = tex.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    vec![Command {
        executable: "latexmk".into(),
        arguments: vec![engine_flag(&source).into(), "-interaction=nonstopmode".into(), "-file-line-error".into(), "-halt-on-error".into(), name],
    }]
}

/// XeLaTeX or LuaLaTeX when the source asks for it, pdfLaTeX otherwise.
pub fn engine_flag(source: &str) -> &'static str {
    let head: String = source.chars().take(6000).collect::<String>().to_lowercase();
    if head.contains("lualatex") || head.contains("luacode") || head.contains("luatex") {
        "-lualatex"
    } else if head.contains("xelatex") || head.contains("fontspec") || head.contains("xecjk") || head.contains("polyglossia") {
        "-xelatex"
    } else {
        "-pdf"
    }
}

/// VS Code's settings are JSON with comments and trailing commas: both are dropped, outside strings.
pub fn strip_jsonc(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len());
    let (mut i, mut in_string) = (0, false);
    while i < chars.len() {
        let c = chars[i];
        if in_string {
            out.push(c);
            if c == '\\' && i + 1 < chars.len() {
                out.push(chars[i + 1]);
                i += 1;
            } else if c == '"' {
                in_string = false;
            }
        } else if c == '"' {
            in_string = true;
            out.push(c);
        } else if c == '/' && chars.get(i + 1) == Some(&'/') {
            while i < chars.len() && chars[i] != '\n' {
                i += 1;
            }
            continue;
        } else if c == '/' && chars.get(i + 1) == Some(&'*') {
            i += 2;
            while i + 1 < chars.len() && !(chars[i] == '*' && chars[i + 1] == '/') {
                i += 1;
            }
            i += 2;
            continue;
        } else if c == ',' {
            // A comma followed only by space before } or ] is a trailing one.
            let next = chars[i + 1..].iter().find(|c| !c.is_whitespace());
            if !matches!(next, Some('}') | Some(']')) {
                out.push(c);
            }
        } else {
            out.push(c);
        }
        i += 1;
    }
    out
}

/// The default LaTeX Workshop recipe from a VS Code settings file, with its placeholders filled.
pub fn recipe(settings: &str, tex: &Path, root: &Path) -> Option<Vec<Command>> {
    let json: serde_json::Value = serde_json::from_str(&strip_jsonc(settings)).ok()?;
    let recipes = json.get("latex-workshop.latex.recipes")?.as_array()?;
    let tools = json.get("latex-workshop.latex.tools")?.as_array()?;
    if recipes.is_empty() {
        return None;
    }
    let wanted = json.get("latex-workshop.latex.recipe.default").and_then(|v| v.as_str());
    let recipe = recipes.iter().find(|r| r.get("name").and_then(|n| n.as_str()) == wanted).unwrap_or(&recipes[0]);
    let names = recipe.get("tools")?.as_array()?;

    let s = |p: &Path| p.to_string_lossy().into_owned();
    let dir = tex.parent().map(s).unwrap_or_default();
    let stem = tex.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let without_ext = tex.with_extension("");
    let placeholders = [
        ("%DOC_EXT%", s(tex)),
        ("%DOCFILE_EXT%", tex.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()),
        ("%DOC%", s(&without_ext)),
        ("%DOCFILE%", stem),
        ("%DIR%", dir.clone()),
        ("%OUTDIR%", dir),
        ("%WORKSPACE_FOLDER%", s(root)),
        ("%TMPDIR%", s(&std::env::temp_dir())),
    ];
    let fill = |text: &str| placeholders.iter().fold(text.to_string(), |acc, (k, v)| acc.replace(k, v));
    let mut commands = Vec::new();
    for name in names {
        let name = name.as_str()?;
        let tool = tools.iter().find(|t| t.get("name").and_then(|n| n.as_str()) == Some(name))?;
        let command = tool.get("command")?.as_str()?;
        let arguments = tool
            .get("args")
            .and_then(|a| a.as_array())
            .map(|a| a.iter().filter_map(|x| x.as_str()).map(fill).collect())
            .unwrap_or_default();
        commands.push(Command { executable: fill(command), arguments });
    }
    (!commands.is_empty()).then_some(commands)
}

/// Runs the build and finds the PDF it wrote.
pub fn build(tex: &Path, root: &Path) -> BuildResult {
    let started = SystemTime::now() - Duration::from_secs(1);
    let dir = tex.parent().unwrap_or(root);
    let mut log = String::new();
    for command in commands(tex, root) {
        let args: Vec<&str> = command.arguments.iter().map(String::as_str).collect();
        let result = shell::run(&command.executable, &args, Some(dir), true, Some(STEP_TIMEOUT));
        log.push_str(&result.output);
        if result.status == -1 {
            return BuildResult {
                succeeded: false,
                log: format!("{} isn't installed. Install a TeX distribution with latexmk (MiKTeX or TeX Live), then save again.", command.executable),
                pdf: None,
            };
        }
        if result.status != 0 {
            return BuildResult { succeeded: false, log: summary(&log), pdf: None };
        }
    }
    let pdf = existing_pdf(tex, Some(started)).or_else(|| existing_pdf(tex, None));
    BuildResult {
        succeeded: pdf.is_some(),
        log: if pdf.is_none() { format!("The build finished without writing a PDF.\n\n{}", summary(&log)) } else { String::new() },
        pdf: pdf.map(|p| p.to_string_lossy().into_owned()),
    }
}

/// The PDF that belongs to a LaTeX file: `name.pdf` beside it, else one whose name contains the
/// file's (resume.tex → jane-resume.pdf), else the newest PDF in the folder.
pub fn existing_pdf(tex: &Path, modified_after: Option<SystemTime>) -> Option<PathBuf> {
    let dir = tex.parent()?;
    let name = tex.file_stem()?.to_string_lossy().to_lowercase();
    let mut candidates: Vec<(PathBuf, SystemTime)> = std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("pdf")))
        .filter_map(|p| {
            let modified = std::fs::metadata(&p).and_then(|m| m.modified()).unwrap_or(SystemTime::UNIX_EPOCH);
            (modified_after.is_none_or(|after| modified >= after)).then_some((p, modified))
        })
        .collect();
    let stem = |p: &Path| p.file_stem().map(|s| s.to_string_lossy().to_lowercase()).unwrap_or_default();
    if let Some((exact, _)) = candidates.iter().find(|(p, _)| stem(p) == name) {
        return Some(exact.clone());
    }
    candidates.sort_by_key(|c| std::cmp::Reverse(c.1));
    candidates.iter().find(|(p, _)| stem(p).contains(&name)).or(candidates.first()).map(|(p, _)| p.clone())
}

/// The error lines of a log if it has any, otherwise its last lines.
pub fn summary(log: &str) -> String {
    let lines: Vec<&str> = log.split('\n').map(|l| l.trim_end_matches('\r')).collect();
    let is_error = |line: &str| {
        if line.starts_with('!') {
            return true;
        }
        // "file.tex:12: message", and on Windows "C:/dir/file.tex:12: message".
        let body = if line.len() > 2 && line.as_bytes()[1] == b':' { &line[2..] } else { line };
        match body.split_once(':') {
            Some((file, rest)) => {
                !file.is_empty()
                    && !file.contains(char::is_whitespace)
                    && rest.split_once(": ").is_some_and(|(n, _)| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()))
            }
            None => false,
        }
    };
    let mut errors = Vec::new();
    for (i, line) in lines.iter().enumerate() {
        if is_error(line) {
            errors.extend(lines[i..(i + 3).min(lines.len())].iter().map(|s| s.to_string()));
        }
    }
    let chosen: Vec<String> = if errors.is_empty() {
        lines[lines.len().saturating_sub(40)..].iter().map(|s| s.to_string()).collect()
    } else {
        errors.into_iter().take(60).collect()
    };
    chosen.join("\n").trim().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_the_engine() {
        assert_eq!(engine_flag("\\usepackage{fontspec}"), "-xelatex");
        assert_eq!(engine_flag("% !TEX program = lualatex"), "-lualatex");
        assert_eq!(engine_flag("\\documentclass{article}"), "-pdf");
    }

    #[test]
    fn reads_a_latex_workshop_recipe() {
        let settings = r#"{
          // the project's own build
          "latex-workshop.latex.recipe.default": "build",
          "latex-workshop.latex.recipes": [{ "name": "other", "tools": ["x"] }, { "name": "build", "tools": ["make"], },],
          /* tools */
          "latex-workshop.latex.tools": [{ "name": "make", "command": "%WORKSPACE_FOLDER%/build.sh", "args": ["%DOCFILE%", "url: http://a//b"] }]
        }"#;
        let commands = recipe(settings, Path::new("/p/doc/cv.tex"), Path::new("/p")).unwrap();
        assert_eq!(commands, vec![Command { executable: "/p/build.sh".into(), arguments: vec!["cv".into(), "url: http://a//b".into()] }]);
        assert!(recipe("{}", Path::new("/p/cv.tex"), Path::new("/p")).is_none());
    }

    #[test]
    fn falls_back_to_latexmk() {
        let dir = tempfile::tempdir().unwrap();
        let tex = dir.path().join("cv.tex");
        std::fs::write(&tex, "\\usepackage{fontspec}").unwrap();
        let commands = commands(&tex, dir.path());
        assert_eq!(commands[0].executable, "latexmk");
        assert_eq!(commands[0].arguments[0], "-xelatex");
        assert_eq!(commands[0].arguments.last().unwrap(), "cv.tex");
    }

    #[test]
    fn finds_the_pdf() {
        let dir = tempfile::tempdir().unwrap();
        let tex = dir.path().join("resume.tex");
        std::fs::write(&tex, "").unwrap();
        assert!(existing_pdf(&tex, None).is_none());
        std::fs::write(dir.path().join("jane-resume.pdf"), "").unwrap();
        assert_eq!(existing_pdf(&tex, None).unwrap().file_name().unwrap(), "jane-resume.pdf");
        std::fs::write(dir.path().join("Resume.PDF"), "").unwrap();
        assert_eq!(existing_pdf(&tex, None).unwrap().file_name().unwrap(), "Resume.PDF");
    }

    /// A real build, where a TeX distribution is installed.
    #[test]
    fn builds_a_document_when_latexmk_is_there() {
        if shell::resolve("latexmk") == "latexmk" {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let tex = dir.path().join("note.tex");
        std::fs::write(&tex, "\\documentclass{article}\\begin{document}Hi\\end{document}\n").unwrap();
        let built = build(&tex, dir.path());
        assert!(built.succeeded, "{}", built.log);
        assert!(built.pdf.unwrap().ends_with("note.pdf"));
        std::fs::write(&tex, "\\documentclass{article}\\begin{document}\\nosuchcommand\\end{document}\n").unwrap();
        let failed = build(&tex, dir.path());
        assert!(!failed.succeeded);
        assert!(failed.log.contains("Undefined control sequence"), "{}", failed.log);
    }

    #[test]
    fn summarises_errors() {
        let log = "This is pdfTeX\nnoise\n./cv.tex:12: Undefined control sequence.\nl.12 \\foo\n\nmore\nC:/p/cv.tex:3: Missing $ inserted.\n";
        let s = summary(log);
        assert!(s.starts_with("./cv.tex:12: Undefined control sequence."));
        assert!(s.contains("C:/p/cv.tex:3: Missing $ inserted."));
        assert!(!s.contains("noise"));
        assert_eq!(summary("a\nb"), "a\nb");
    }
}
