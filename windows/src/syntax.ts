// Syntax colouring: a line-for-line port of the Mac app's Syntax.swift, so both apps colour code
// the same way. Offsets are UTF-16, which is what JavaScript strings index by.

export type Token =
  | "plain" | "comment" | "string" | "number" | "keyword" | "type" | "function"
  | "constant" | "tag" | "attribute" | "heading" | "emphasis" | "link";

export interface Span { from: number; to: number; token: Token }

interface StringRule { open: string; close: string; multiline?: boolean; escapes?: boolean }

export interface Language {
  name: string;
  kind: "code" | "markup" | "markdown" | "tex" | "plain";
  lineComments: string[];
  blockComments: [string, string][];
  strings: StringRule[];
  keywords: Set<string>;
  constants: Set<string>;
  types: Set<string>;
  capitalizedTypes: boolean;
  colonKeys: boolean;
  decorators: boolean;
  characterLiterals: boolean;
  wordExtras: string;
  indent: number;
  wraps: boolean;
}

const words = (list: string) => new Set(list.split(" ").filter(Boolean));

function lang(o: Partial<Language> & { name: string }): Language {
  return {
    kind: "code",
    lineComments: [],
    blockComments: [],
    strings: [{ open: '"', close: '"' }, { open: "'", close: "'" }],
    keywords: new Set(),
    constants: words("true false null"),
    types: new Set(),
    capitalizedTypes: true,
    colonKeys: false,
    decorators: false,
    characterLiterals: false,
    wordExtras: "",
    indent: 4,
    wraps: false,
    ...o,
  };
}

const cStrings: StringRule[] = [{ open: '"', close: '"' }];
const jsStrings: StringRule[] = [{ open: '"', close: '"' }, { open: "'", close: "'" }, { open: "`", close: "`", multiline: true }];

export const Languages = {
  plain: lang({ name: "Plain Text", kind: "plain", wraps: true }),
  swift: lang({
    name: "Swift", lineComments: ["//"], blockComments: [["/*", "*/"]],
    strings: [{ open: '"""', close: '"""', multiline: true }, { open: '"', close: '"' }],
    keywords: words("actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func get guard if import in indirect infix init inout internal is lazy let mutating nonisolated nonmutating open operator override postfix prefix private protocol public repeat required rethrows return set some static struct subscript super switch throw throws try typealias unowned var weak where while willSet didSet convenience dynamic optional consuming borrowing macro"),
    constants: words("true false nil self Self"), decorators: true,
  }),
  python: lang({
    name: "Python", lineComments: ["#"],
    strings: [{ open: '"""', close: '"""', multiline: true }, { open: "'''", close: "'''", multiline: true }, { open: '"', close: '"' }, { open: "'", close: "'" }],
    keywords: words("and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case"),
    constants: words("True False None self cls"),
    types: words("int float str bool list dict set tuple bytes object"), decorators: true,
  }),
  javascript: lang({
    name: "JavaScript", lineComments: ["//"], blockComments: [["/*", "*/"]], strings: jsStrings,
    keywords: words("async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch throw try typeof var void while with yield"),
    constants: words("true false null undefined NaN Infinity this"), decorators: true, wordExtras: "$", indent: 2,
  }),
  typescript: undefined as unknown as Language,
  json: lang({ name: "JSON", lineComments: ["//"], blockComments: [["/*", "*/"]], strings: cStrings, capitalizedTypes: false, colonKeys: true, indent: 2 }),
  rust: lang({
    name: "Rust", lineComments: ["//"], blockComments: [["/*", "*/"]],
    strings: [{ open: '"', close: '"', multiline: true }],
    keywords: words("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static struct super trait type unsafe use where while"),
    constants: words("true false self Self None Some Ok Err"),
    types: words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str"), characterLiterals: true,
  }),
  cFamily: lang({
    name: "C", lineComments: ["//"], blockComments: [["/*", "*/"]], strings: cStrings,
    keywords: words("auto break case catch class const constexpr continue default delete do else enum explicit extern for friend goto if inline namespace new noexcept operator private protected public register return sizeof static struct switch template this throw try typedef typename union using virtual volatile while #include #define #if #ifdef #ifndef #else #elif #endif #pragma #import @interface @implementation @end @property @protocol"),
    constants: words("true false NULL nullptr nil YES NO self"),
    types: words("void int char short long float double signed unsigned bool size_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t id"),
    characterLiterals: true, wordExtras: "#@",
  }),
  go: lang({
    name: "Go", lineComments: ["//"], blockComments: [["/*", "*/"]],
    strings: [{ open: '"', close: '"' }, { open: "`", close: "`", multiline: true, escapes: false }],
    keywords: words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var"),
    constants: words("true false nil iota"),
    types: words("string int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 float32 float64 bool byte rune error any"),
    characterLiterals: true,
  }),
  java: lang({
    name: "Java", lineComments: ["//"], blockComments: [["/*", "*/"]],
    strings: [{ open: '"""', close: '"""', multiline: true }, { open: '"', close: '"' }],
    keywords: words("abstract as break case catch class companion const continue data default do else enum extends final finally for fun if implements import in instanceof interface internal is lateinit new object open override package private protected public return sealed static super suspend switch synchronized throw throws try val var void volatile when while"),
    constants: words("true false null this"),
    types: words("int long short byte char float double boolean"), decorators: true, characterLiterals: true,
  }),
  gdscript: lang({
    name: "GDScript", lineComments: ["#"],
    strings: [{ open: '"""', close: '"""', multiline: true }, { open: '"', close: '"' }, { open: "'", close: "'" }],
    keywords: words("and as assert await break breakpoint class class_name const continue elif else enum extends for func if in is match not or pass return signal static super var while preload"),
    constants: words("true false null self PI TAU INF NAN"),
    types: words("int float bool void"), decorators: true,
  }),
  solidity: lang({
    name: "Solidity", lineComments: ["//"], blockComments: [["/*", "*/"]],
    keywords: words("abstract as assembly break calldata catch constant constructor continue contract delete do else emit enum error event external fallback for function if immutable import indexed interface internal is library mapping memory modifier new override payable pragma private public pure receive return returns revert storage struct try unchecked using view virtual while"),
    constants: words("true false this msg block tx"),
    types: words("address bool string bytes uint int uint8 uint256 int256 bytes32"),
  }),
  shell: lang({
    name: "Shell", lineComments: ["#"],
    strings: [{ open: '"', close: '"', multiline: true }, { open: "'", close: "'", multiline: true, escapes: false }],
    keywords: words("if then else elif fi for in do done while until case esac function return exit local export readonly set unset shift source alias echo cd eval exec trap"),
    constants: words("true false"), capitalizedTypes: false, indent: 2,
  }),
  powershell: lang({
    name: "PowerShell", lineComments: ["#"], blockComments: [["<#", "#>"]],
    strings: [{ open: '"', close: '"', multiline: true }, { open: "'", close: "'", multiline: true, escapes: false }],
    keywords: words("begin break catch class continue data do dynamicparam else elseif end enum exit filter finally for foreach function if in param process return switch throw trap try until using while"),
    constants: words("$true $false $null $_ $this"), capitalizedTypes: false, wordExtras: "$-", indent: 4,
  }),
  yaml: lang({ name: "YAML", lineComments: ["#"], constants: words("true false null yes no on off"), capitalizedTypes: false, colonKeys: true, wordExtras: "-.", indent: 2 }),
  toml: lang({
    name: "TOML", lineComments: ["#"],
    strings: [{ open: '"""', close: '"""', multiline: true }, { open: '"', close: '"' }, { open: "'", close: "'", escapes: false }],
    constants: words("true false"), capitalizedTypes: false, wordExtras: "-",
  }),
  css: lang({
    name: "CSS", lineComments: [], blockComments: [["/*", "*/"]],
    keywords: words("@media @import @font-face @keyframes @supports @use @mixin @include !important"),
    constants: words("inherit initial unset none auto"), capitalizedTypes: false, colonKeys: true, wordExtras: "-@!", indent: 2,
  }),
  sql: lang({
    name: "SQL", lineComments: ["--"], blockComments: [["/*", "*/"]],
    strings: [{ open: "'", close: "'", multiline: true }],
    keywords: words("select from where and or not insert into values update set delete create table index view drop alter add column primary key foreign references join left right inner outer on group by order having limit offset as distinct union all null is in like between case when then else end begin commit rollback SELECT FROM WHERE AND OR NOT INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX VIEW DROP ALTER ADD COLUMN PRIMARY KEY FOREIGN REFERENCES JOIN LEFT RIGHT INNER OUTER ON GROUP BY ORDER HAVING LIMIT OFFSET AS DISTINCT UNION ALL NULL IS IN LIKE BETWEEN CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK"),
    capitalizedTypes: false,
  }),
  ruby: lang({
    name: "Ruby", lineComments: ["#"],
    keywords: words("alias and begin break case class def defined do else elsif end ensure for if in module next not or redo rescue retry return super then undef unless until when while yield require include attr_accessor attr_reader"),
    constants: words("true false nil self"),
  }),
  fortran: lang({
    name: "Fortran", lineComments: ["!"],
    keywords: words("program end subroutine function module use implicit none integer real double precision complex logical character dimension allocatable intent in out inout parameter if then else elseif endif do enddo while call return contains type interface select case stop allocate deallocate print write read"),
    capitalizedTypes: false,
  }),
  lua: lang({
    name: "Lua", lineComments: ["--"], blockComments: [["--[[", "]]"]],
    keywords: words("and break do else elseif end for function goto if in local not or repeat return then until while"),
    constants: words("true false nil self"), capitalizedTypes: false, indent: 2,
  }),
  markup: lang({ name: "HTML", kind: "markup", indent: 2 }),
  markdown: lang({ name: "Markdown", kind: "markdown", indent: 2, wraps: true }),
  tex: lang({ name: "LaTeX", kind: "tex", indent: 2, wraps: true }),
};

Languages.typescript = {
  ...Languages.javascript,
  name: "TypeScript",
  keywords: new Set([...Languages.javascript.keywords, ...words("abstract as asserts declare enum implements interface is keyof namespace module private protected public readonly satisfies type unique override infer")]),
  types: words("string number boolean any unknown never void object symbol bigint"),
};

const byExtension = new Map<string, Language>();
function add(language: Language, exts: string) {
  for (const e of exts.split(" ")) byExtension.set(e, language);
}
const L = Languages;
add(L.swift, "swift");
add(L.python, "py pyi pyw");
add(L.javascript, "js jsx mjs cjs");
add(L.typescript, "ts tsx mts cts");
add(L.json, "json jsonc json5 resolved webmanifest ipynb");
add(L.rust, "rs");
add(L.cFamily, "c h cpp hpp cc cxx hh m mm cuh cu glsl metal gdshader hlsl cs");
add(L.go, "go");
add(L.java, "java kt kts");
add(L.gdscript, "gd");
add(L.solidity, "sol");
add(L.shell, "sh bash zsh fish command env");
add(L.powershell, "ps1 psm1 psd1");
add(L.yaml, "yaml yml");
add(L.toml, "toml lock cfg ini tscn tres godot import");
add(L.css, "css scss less");
add(L.sql, "sql");
add(L.ruby, "rb podspec");
add(L.fortran, "f90 f95 f");
add(L.lua, "lua");
add(L.markup, "html htm xml svg plist xib storyboard entitlements storekit xcscheme vue csproj props targets xaml");
add(L.markdown, "md markdown mdx");
add(L.tex, "tex cls sty bib ltx");
add(L.plain, "txt log csv tsv usfm");

const byName: Record<string, Language> = {
  makefile: L.shell, dockerfile: L.shell, gemfile: L.ruby, podfile: L.ruby, fastfile: L.ruby,
  ".gitignore": L.shell, ".gitattributes": L.shell, ".zshrc": L.shell, ".bashrc": L.shell, ".env": L.shell,
  ".firebaserc": L.json, ".prettierrc": L.json, ".eslintrc": L.json, license: L.plain,
};

export function languageForFile(path: string): Language {
  const name = (path.split(/[\\/]/).pop() ?? "").toLowerCase();
  const dot = name.lastIndexOf(".");
  const ext = dot > 0 ? name.slice(dot + 1) : "";
  return byName[name] ?? byExtension.get(ext) ?? L.plain;
}

/** The language of a fenced code block's info string ("swift", "js", "bash"). */
export function languageForFence(info: string): Language | undefined {
  const name = info.toLowerCase();
  const aliases: Record<string, Language> = {
    javascript: L.javascript, typescript: L.typescript, python: L.python, shell: L.shell, console: L.shell,
    rust: L.rust, golang: L.go, kotlin: L.java, objc: L.cFamily, "c++": L.cFamily, latex: L.tex,
    gdscript: L.gdscript, solidity: L.solidity, ruby: L.ruby, powershell: L.powershell, pwsh: L.powershell,
  };
  return aliases[name] ?? byExtension.get(name);
}

// MARK: Scanner

const NL = 10;
const isSpace = (c: number) => c === 32 || c === 9 || c === 10 || c === 13;
const isDigit = (c: number) => c >= 48 && c <= 57;
const isLetter = (c: number) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95 || c > 127;
const isUpper = (c: number) => c >= 65 && c <= 90;
const C = (s: string) => s.charCodeAt(0);

function matches(t: string, p: string, i: number): boolean {
  return t.startsWith(p, i);
}
function find(t: string, p: string, from: number): number | undefined {
  const i = t.indexOf(p, from);
  return i < 0 ? undefined : i;
}
function lineEnd(t: string, from: number): number {
  const i = t.indexOf("\n", from);
  return i < 0 ? t.length : i;
}
function stringEnd(t: string, start: number, close: string, multiline: boolean, escapes: boolean): number {
  let i = start;
  const c0 = close.charCodeAt(0);
  while (i < t.length) {
    const c = t.charCodeAt(i);
    if (escapes && c === 92) { i += 2; continue; }
    if (!multiline && c === NL) return i;
    if (c === c0 && matches(t, close, i)) return i + close.length;
    i++;
  }
  return t.length;
}

export function tokenize(text: string, language: Language): Span[] {
  switch (language.kind) {
    case "plain": return [];
    case "code": return code(text, language);
    case "markup": return markup(text);
    case "markdown": return markdown(text);
    case "tex": return tex(text);
  }
}

function code(t: string, language: Language): Span[] {
  const spans: Span[] = [];
  const n = t.length;
  const extras = new Set([...language.wordExtras].map(C));
  const quote = C("'"), colon = C(":"), paren = C("("), at = C("@"), dot = C(".");
  const isWordStart = (c: number) => isLetter(c) || extras.has(c);
  const isWord = (c: number) => isLetter(c) || isDigit(c) || extras.has(c);
  const push = (from: number, to: number, token: Token) => spans.push({ from, to, token });
  const nextNonSpace = (from: number) => {
    let j = from;
    while (j < n && (t.charCodeAt(j) === 32 || t.charCodeAt(j) === 9)) j++;
    return j < n ? t.charCodeAt(j) : undefined;
  };

  let i = 0;
  scan: while (i < n) {
    const c = t.charCodeAt(i);
    if (isSpace(c)) { i++; continue; }
    for (const [open, close] of language.blockComments) {
      if (c === C(open) && matches(t, open, i)) {
        const f = find(t, close, i + open.length);
        const end = f === undefined ? n : f + close.length;
        push(i, end, "comment");
        i = end;
        continue scan;
      }
    }
    for (const comment of language.lineComments) {
      if (c === C(comment) && matches(t, comment, i)) {
        const end = lineEnd(t, i);
        push(i, end, "comment");
        i = end;
        continue scan;
      }
    }
    for (const s of language.strings) {
      if (c === C(s.open) && matches(t, s.open, i)) {
        const end = stringEnd(t, i + s.open.length, s.close, s.multiline ?? false, s.escapes ?? true);
        const isKey = language.colonKeys && nextNonSpace(end) === colon;
        push(i, end, isKey ? "attribute" : "string");
        i = end;
        continue scan;
      }
    }
    if (language.characterLiterals && c === quote) {
      // 'a' or '\n'; anything else (a Rust lifetime) is left alone.
      if (i + 2 < n && t.charCodeAt(i + 1) !== 92 && t.charCodeAt(i + 2) === quote) {
        push(i, i + 3, "string"); i += 3;
      } else if (i + 3 < n && t.charCodeAt(i + 1) === 92) {
        const end = find(t, "'", i + 2);
        if (end !== undefined && end - i <= 8) { push(i, end + 1, "string"); i = end + 1; } else i++;
      } else {
        i++;
      }
      continue;
    }
    if (isDigit(c) || (c === dot && i + 1 < n && isDigit(t.charCodeAt(i + 1)))) {
      let j = i + 1;
      while (j < n && (isDigit(t.charCodeAt(j)) || isLetter(t.charCodeAt(j)) || (t.charCodeAt(j) === dot && j + 1 < n && isDigit(t.charCodeAt(j + 1))))) j++;
      push(i, j, "number");
      i = j;
      continue;
    }
    if (language.decorators && c === at && i + 1 < n && isLetter(t.charCodeAt(i + 1))) {
      let j = i + 1;
      while (j < n && (isLetter(t.charCodeAt(j)) || isDigit(t.charCodeAt(j)) || t.charCodeAt(j) === dot)) j++;
      push(i, j, "attribute");
      i = j;
      continue;
    }
    if (isWordStart(c)) {
      let j = i + 1;
      while (j < n && isWord(t.charCodeAt(j))) j++;
      const word = t.slice(i, j);
      let token: Token | undefined;
      if (language.keywords.has(word)) token = "keyword";
      else if (language.constants.has(word)) token = "constant";
      else if (language.types.has(word)) token = "type";
      else if (language.colonKeys && j < n && t.charCodeAt(j) === colon && (j + 1 >= n || isSpace(t.charCodeAt(j + 1)))) token = "attribute";
      else if (j < n && t.charCodeAt(j) === paren) token = "function";
      else if (language.capitalizedTypes && isUpper(c)) token = "type";
      if (token) push(i, j, token);
      i = j;
      continue;
    }
    i++;
  }
  return spans;
}

function markup(t: string): Span[] {
  const spans: Span[] = [];
  const n = t.length;
  const lt = C("<"), gt = C(">"), slash = C("/"), bang = C("!"), question = C("?"), dash = C("-");
  const isName = (c: number) => isLetter(c) || isDigit(c) || c === dash || c === 58 || c === 46;
  let i = 0;
  while (i < n) {
    if (t.charCodeAt(i) !== lt) { i++; continue; }
    if (matches(t, "<!--", i)) {
      const f = find(t, "-->", i + 4);
      const end = f === undefined ? n : f + 3;
      spans.push({ from: i, to: end, token: "comment" });
      i = end;
      continue;
    }
    let j = i + 1;
    if (j < n && (t.charCodeAt(j) === slash || t.charCodeAt(j) === bang || t.charCodeAt(j) === question)) j++;
    if (!(j < n && isLetter(t.charCodeAt(j)))) { i++; continue; }
    while (j < n && isName(t.charCodeAt(j))) j++;
    spans.push({ from: i, to: j, token: "tag" });
    while (j < n && t.charCodeAt(j) !== gt) {
      const c = t.charCodeAt(j);
      if (c === 34 || c === 39) {
        const end = stringEnd(t, j + 1, String.fromCharCode(c), true, false);
        spans.push({ from: j, to: end, token: "string" });
        j = end;
      } else if (isLetter(c)) {
        let k = j + 1;
        while (k < n && isName(t.charCodeAt(k))) k++;
        spans.push({ from: j, to: k, token: "attribute" });
        j = k;
      } else {
        j++;
      }
    }
    if (j < n) {
      const start = j > 0 && (t.charCodeAt(j - 1) === slash || t.charCodeAt(j - 1) === question) ? j - 1 : j;
      spans.push({ from: start, to: j + 1, token: "tag" });
      j++;
    }
    i = j;
  }
  return spans;
}

function markdown(t: string): Span[] {
  const spans: Span[] = [];
  const n = t.length;
  const hash = C("#"), tick = C("`"), tilde = C("~"), star = C("*"), under = C("_"), gt = C(">");
  const dash = C("-"), plus = C("+");
  let fence: number | undefined;
  let lineStart = 0;
  while (lineStart < n) {
    const end = lineEnd(t, lineStart);
    const start = lineStart;
    lineStart = end + 1;
    let i = start;
    while (i < end && (t.charCodeAt(i) === 32 || t.charCodeAt(i) === 9)) i++;
    if (i >= end) continue;
    const c = t.charCodeAt(i);
    const isFence = (c === tick || c === tilde) && i + 2 < end && t.charCodeAt(i + 1) === c && t.charCodeAt(i + 2) === c;
    if (fence !== undefined) {
      spans.push({ from: start, to: end, token: "string" });
      if (isFence && c === fence) fence = undefined;
      continue;
    }
    if (isFence) {
      fence = c;
      spans.push({ from: start, to: end, token: "string" });
      continue;
    }
    if (c === hash) {
      let j = i;
      while (j < end && t.charCodeAt(j) === hash) j++;
      if (j - i <= 6 && (j === end || t.charCodeAt(j) === 32)) {
        spans.push({ from: i, to: end, token: "heading" });
        continue;
      }
    }
    if (c === gt) {
      spans.push({ from: i, to: end, token: "comment" });
      continue;
    }
    if ((c === dash || c === star || c === plus) && i + 1 < end && t.charCodeAt(i + 1) === 32) {
      spans.push({ from: i, to: i + 1, token: "keyword" });
      i += 2;
    } else if (isDigit(c)) {
      let j = i;
      while (j < end && isDigit(t.charCodeAt(j))) j++;
      if (j + 1 < end && t.charCodeAt(j) === 46 && t.charCodeAt(j + 1) === 32) {
        spans.push({ from: i, to: j + 1, token: "keyword" });
        i = j + 2;
      }
    }
    while (i < end) {
      const c = t.charCodeAt(i);
      if (c === tick) {
        const j = find(t, "`", i + 1);
        if (j !== undefined && j < end) {
          spans.push({ from: i, to: j + 1, token: "constant" });
          i = j + 1;
          continue;
        }
      }
      if ((c === star || c === under) && i + 1 < end && t.charCodeAt(i + 1) === c) {
        const pair = String.fromCharCode(c, c);
        const j = find(t, pair, i + 2);
        if (j !== undefined && j < end && j > i + 2) {
          spans.push({ from: i, to: j + 2, token: "emphasis" });
          i = j + 2;
          continue;
        }
      }
      if (c === C("[")) {
        const j = find(t, "](", i + 1);
        if (j !== undefined && j < end) {
          const k = find(t, ")", j + 2);
          if (k !== undefined && k < end) {
            spans.push({ from: i, to: j + 1, token: "link" });
            spans.push({ from: j + 1, to: k + 1, token: "comment" });
            i = k + 1;
            continue;
          }
        }
      }
      i++;
    }
  }
  return spans;
}

function tex(t: string): Span[] {
  const spans: Span[] = [];
  const n = t.length;
  const percent = C("%"), backslash = 92, dollar = C("$"), brace = C("{");
  const isAlpha = (c: number) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 64;
  let i = 0;
  while (i < n) {
    const c = t.charCodeAt(i);
    if (c === percent) {
      const end = lineEnd(t, i);
      spans.push({ from: i, to: end, token: "comment" });
      i = end;
    } else if (c === backslash) {
      let j = i + 1;
      if (j < n && isAlpha(t.charCodeAt(j))) {
        while (j < n && isAlpha(t.charCodeAt(j))) j++;
      } else {
        j = Math.min(j + 1, n);
      }
      spans.push({ from: i, to: j, token: "keyword" });
      const name = t.slice(i + 1, j);
      if (["begin", "end", "documentclass", "usepackage"].includes(name)) {
        let k = j;
        if (k < n && t.charCodeAt(k) === 91) {
          const close = find(t, "]", k);
          if (close !== undefined && close < lineEnd(t, k)) k = close + 1;
        }
        if (k < n && t.charCodeAt(k) === brace) {
          const close = find(t, "}", k);
          if (close !== undefined && close < lineEnd(t, k)) {
            spans.push({ from: k + 1, to: close, token: "type" });
            j = close + 1;
          }
        }
      }
      i = j;
    } else if (c === dollar) {
      let j = i + 1;
      if (j < n && t.charCodeAt(j) === dollar) j++;
      let end: number | undefined;
      while (j < n) {
        const d = t.charCodeAt(j);
        if (d === backslash) { j += 2; continue; }
        if (d === NL && j + 1 < n && t.charCodeAt(j + 1) === NL) break;
        if (d === dollar) { end = j + 1 < n && t.charCodeAt(j + 1) === dollar ? j + 2 : j + 1; break; }
        j++;
      }
      if (end !== undefined) {
        spans.push({ from: i, to: end, token: "string" });
        i = end;
      } else {
        i++;
      }
    } else {
      i++;
    }
  }
  return spans;
}
