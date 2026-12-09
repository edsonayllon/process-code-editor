// The Mac app's LexerTests, against the port.
import { describe, expect, it } from "vitest";
import { Languages as L, languageForFile, tokenize, type Language, type Token } from "./syntax";

const tokens = (text: string, language: Language): [string, Token][] =>
  tokenize(text, language).map((s) => [text.slice(s.from, s.to), s.token]);
const token = (word: string, text: string, language: Language) => tokens(text, language).find((t) => t[0] === word)?.[1];

describe("syntax", () => {
  it("colours Swift", () => {
    const text = 'let name: String = "hi // not a comment" // real\nfunc greet() { return 42 }';
    expect(token("let", text, L.swift)).toBe("keyword");
    expect(token("String", text, L.swift)).toBe("type");
    expect(token('"hi // not a comment"', text, L.swift)).toBe("string");
    expect(token("// real", text, L.swift)).toBe("comment");
    expect(token("greet", text, L.swift)).toBe("function");
    expect(token("42", text, L.swift)).toBe("number");
  });

  it("spans Python triple quotes over lines", () => {
    const text = 'x = """one\ntwo"""\n# note\ndef f(): pass';
    expect(token('"""one\ntwo"""', text, L.python)).toBe("string");
    expect(token("# note", text, L.python)).toBe("comment");
    expect(token("def", text, L.python)).toBe("keyword");
  });

  it("tells JSON keys from values", () => {
    const text = '{ "name": "lean", "count": 3, "ok": true }';
    expect(token('"name"', text, L.json)).toBe("attribute");
    expect(token('"lean"', text, L.json)).toBe("string");
    expect(token("3", text, L.json)).toBe("number");
    expect(token("true", text, L.json)).toBe("constant");
  });

  it("leaves a Rust lifetime alone", () => {
    const text = "fn f<'a>(x: &'a str) -> char { 'x' }";
    expect(tokens(text, L.rust).filter((t) => t[1] === "string").map((t) => t[0])).toEqual(["'x'"]);
  });

  it("colours Markdown", () => {
    const text = "# Title\n\nSome `code` and **bold** and [a link](http://x.y).\n\n```sh\nls # not a heading\n```\n- item";
    expect(token("# Title", text, L.markdown)).toBe("heading");
    expect(token("`code`", text, L.markdown)).toBe("constant");
    expect(token("**bold**", text, L.markdown)).toBe("emphasis");
    expect(token("[a link]", text, L.markdown)).toBe("link");
    expect(token("ls # not a heading", text, L.markdown)).toBe("string");
    expect(token("-", text, L.markdown)).toBe("keyword");
  });

  it("colours TeX", () => {
    const text = "\\begin{document} % comment\n\\textbf{Hi} $x^2$ 50\\% off";
    expect(token("\\begin", text, L.tex)).toBe("keyword");
    expect(token("document", text, L.tex)).toBe("type");
    expect(token("% comment", text, L.tex)).toBe("comment");
    expect(token("$x^2$", text, L.tex)).toBe("string");
    expect(tokens(text, L.tex).filter((t) => t[1] === "comment").length).toBe(1);
  });

  it("colours HTML", () => {
    const text = '<!-- c --><a href="x">t</a>';
    expect(token("<!-- c -->", text, L.markup)).toBe("comment");
    expect(token("<a", text, L.markup)).toBe("tag");
    expect(token("href", text, L.markup)).toBe("attribute");
    expect(token('"x"', text, L.markup)).toBe("string");
  });

  it("colours PowerShell", () => {
    const text = "<# block #>\nfunction Get-X { param($Path) if ($true) { 'a' } } # end";
    expect(token("<# block #>", text, L.powershell)).toBe("comment");
    expect(token("function", text, L.powershell)).toBe("keyword");
    expect(token("$true", text, L.powershell)).toBe("constant");
    expect(token("# end", text, L.powershell)).toBe("comment");
  });

  it("keeps spans ordered and inside the text", () => {
    const samples: [string, Language][] = [
      ['let s = "unterminated', L.swift], ["/* never closed", L.javascript], ["```\nopen fence", L.markdown],
      ["$ math without end\n\n\\", L.tex], ["<a href='x", L.markup], ["'", L.rust], ["x = '''", L.python], ["", L.swift],
    ];
    for (const [text, language] of samples) {
      let position = 0;
      for (const span of tokenize(text, language)) {
        expect(span.from).toBeGreaterThanOrEqual(position);
        expect(span.to).toBeGreaterThan(span.from);
        position = span.to;
      }
      expect(position).toBeLessThanOrEqual(text.length);
    }
  });

  it("picks the language by file", () => {
    expect(languageForFile("/a/App.swift").name).toBe("Swift");
    expect(languageForFile("C:\\a\\resume.tex").name).toBe("LaTeX");
    expect(languageForFile("/a/README.md").name).toBe("Markdown");
    expect(languageForFile("/a/Makefile").name).toBe("Shell");
    expect(languageForFile("C:\\a\\setup.ps1").name).toBe("PowerShell");
    expect(languageForFile("/a/unknown.xyz").name).toBe("Plain Text");
  });
});
