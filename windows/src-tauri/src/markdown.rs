//! GitHub-flavoured Markdown to HTML for the preview. The Mac app uses cmark-gfm; comrak is the
//! same parser in Rust.

use comrak::{markdown_to_html, Options};

pub fn to_html(text: &str) -> String {
    let mut options = Options::default();
    options.extension.strikethrough = true;
    options.extension.table = true;
    options.extension.autolink = true;
    options.extension.tasklist = true;
    options.extension.footnotes = true;
    options.extension.tagfilter = true;
    options.extension.header_ids = Some(String::new());
    // Raw HTML in a README (badges, <details>) shows as GitHub shows it; tagfilter drops <script>.
    options.render.unsafe_ = true;
    markdown_to_html(text, &options)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_gfm() {
        let html = to_html("# Hi\n\n- [x] done\n\n| a |\n|---|\n| 1 |\n\n~~no~~ https://x.dev\n\n<script>bad()</script>");
        assert!(html.contains("<h1"));
        assert!(html.contains("checkbox"));
        assert!(html.contains("<table>"));
        assert!(html.contains("<del>no</del>"));
        assert!(html.contains("<a href=\"https://x.dev\">"));
        assert!(!html.contains("<script>"));
    }
}
