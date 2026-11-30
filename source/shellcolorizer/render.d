/++
 + Renderers: ANSI (truecolor / 256-color / none), JSON spans for UI hosts,
 + HTML spans, and CSS custom properties with a hover-only reveal.
 +/
module shellcolorizer.render;

import std.array : Appender, appender;
import std.format : formattedWrite;
import shellcolorizer.color;
import shellcolorizer.palette;
import shellcolorizer.roles;
import shellcolorizer.tokenizer;

/// Terminal color depth for the ANSI renderer.
enum ColorDepth : ubyte
{
    /// Plain text (NO_COLOR, --no-color).
    none,
    /// `ESC[38;5;Nm` (nearest xterm 256 color by OKLab distance).
    color256,
    /// `ESC[38;2;R;G;Bm`.
    truecolor,
}

/++
 + Picks a color depth from environment values (pass `null` for unset).
 + A non-empty `NO_COLOR` wins (https://no-color.org). `COLORTERM=truecolor`
 + or `24bit` selects truecolor; a `TERM` containing `256color` selects 256
 + colors; anything else defaults to truecolor.
 +/
ColorDepth detectColorDepth(string noColor, string colorTerm, string term) pure nothrow @safe
{
    import std.algorithm.searching : canFind;

    if (noColor.length)
        return ColorDepth.none;
    if (colorTerm == "truecolor" || colorTerm == "24bit")
        return ColorDepth.truecolor;
    if (term.canFind("256color"))
        return ColorDepth.color256;
    if (term == "dumb")
        return ColorDepth.none;
    return ColorDepth.truecolor;
}

/// `detectColorDepth` over the process environment.
ColorDepth detectColorDepthFromEnv()
{
    import std.process : environment;

    return detectColorDepth(environment.get("NO_COLOR"), environment.get("COLORTERM"),
        environment.get("TERM"));
}

/// The resolved color of `sp` in `pal` (ANSI spans are muted per span).
Rgb spanColor(in Span sp, const ref Palette pal) pure nothrow @safe
{
    if (sp.role == Role.ansi && sp.hasSource)
        return pal.muteSource(sp.source).rgb;
    return pal.color(sp.role);
}

/++
 + Renders one line with SGR foreground colors. Every colored span is closed
 + with `ESC[39m` and a line that used color ends with `ESC[0m`, so no style
 + ever leaks past the newline. The newline itself is not appended.
 +/
string renderAnsi(const ColorizedLine line, const ref Palette pal, ColorDepth depth)
{
    if (depth == ColorDepth.none || line.spans.length == 0)
        return line.text;
    auto a = appender!string();
    a.reserve(line.text.length + line.spans.length * 24);
    size_t pos = 0;
    foreach (sp; line.spans)
    {
        if (sp.role == Role.plain)
            continue;
        a.put(line.text[pos .. sp.start]);
        immutable c = spanColor(sp, pal);
        if (depth == ColorDepth.truecolor)
            a.formattedWrite("\x1b[38;2;%d;%d;%dm", c.r, c.g, c.b);
        else
            a.formattedWrite("\x1b[38;5;%dm", nearestXterm256(c));
        a.put(line.text[sp.start .. sp.end]);
        a.put("\x1b[39m");
        pos = sp.end;
    }
    a.put(line.text[pos .. $]);
    a.put("\x1b[0m");
    return a.data;
}

/// Writes `s` as a JSON string literal.
void putJsonString(ref Appender!string a, const(char)[] s)
{
    a.put('"');
    foreach (char c; s)
    {
        switch (c)
        {
        case '"':
            a.put(`\"`);
            break;
        case '\\':
            a.put(`\\`);
            break;
        case '\n':
            a.put(`\n`);
            break;
        case '\r':
            a.put(`\r`);
            break;
        case '\t':
            a.put(`\t`);
            break;
        case '\b':
            a.put(`\b`);
            break;
        case '\f':
            a.put(`\f`);
            break;
        default:
            if (c < 0x20 || c == 0x7f)
                a.formattedWrite("\\u%04x", cast(uint) c);
            else
                a.put(c);
        }
    }
    a.put('"');
}

/// Incremental UTF-8 byte offset to UTF-16 code unit offset (monotonic targets).
private struct Utf16Cursor
{
    const(char)[] text;
    size_t pos;
    size_t units;

    size_t at(size_t target)
    {
        while (pos < target && pos < text.length)
        {
            immutable ubyte b = text[pos];
            if (b < 0x80 || b >= 0xC0)
                units += b >= 0xF0 ? 2 : 1;
            pos++;
        }
        return units;
    }
}

/++
 + Renders one line as a JSON object:
 +
 + ---
 + {"text":"…","spans":[{"start":0,"end":5,"role":"level-error",
 +   "rgbLight":"#9c3b2f","rgbDark":"#e09a8c","start16":0,"end16":5}]}
 + ---
 +
 + `start`/`end` are UTF-8 byte offsets into `text`; `start16`/`end16` are
 + UTF-16 code unit offsets (use these with JavaScript `String.slice`).
 +/
string renderJson(const ColorizedLine line, const ref PalettePair pair)
{
    auto a = appender!string();
    a.reserve(line.text.length + 32 + line.spans.length * 110);
    a.put(`{"text":`);
    putJsonString(a, line.text);
    a.put(`,"spans":[`);
    auto cur = Utf16Cursor(line.text);
    bool first = true;
    foreach (sp; line.spans)
    {
        if (sp.role == Role.plain)
            continue;
        if (!first)
            a.put(',');
        first = false;
        immutable s16 = cur.at(sp.start);
        immutable e16 = cur.at(sp.end);
        a.formattedWrite(`{"start":%d,"end":%d,"role":"%s","rgbLight":"%s","rgbDark":"%s","start16":%d,"end16":%d}`,
            sp.start, sp.end, roleName(sp.role), spanColor(sp, pair.light).toHex(),
            spanColor(sp, pair.dark).toHex(), s16, e16);
    }
    a.put("]}");
    return a.data;
}

/// Class names and theme selectors used by the HTML and CSS renderers.
struct CssOptions
{
    /// Class of the element whose hover / focus-within reveals token colors.
    string containerClass = "sc-output";
    /// Class of each token `<span>`.
    string tokenClass = "sc-tok";
    /// Attribute or class selector on `:root` that forces the light theme.
    string lightSelector = `[data-theme="light"]`;
    /// Attribute or class selector on `:root` that forces the dark theme.
    string darkSelector = `[data-theme="dark"]`;
    /// Also follow `prefers-color-scheme: dark` when neither selector is set.
    bool followSystem = true;
    /// Transition for the reveal (color only, so no layout shift).
    string transition = "color 120ms ease-out";
}

private void putHtmlEscaped(ref Appender!string a, const(char)[] s)
{
    foreach (char c; s)
    {
        switch (c)
        {
        case '&':
            a.put("&amp;");
            break;
        case '<':
            a.put("&lt;");
            break;
        case '>':
            a.put("&gt;");
            break;
        case '"':
            a.put("&quot;");
            break;
        case '\'':
            a.put("&#39;");
            break;
        default:
            a.put(c);
        }
    }
}

/++
 + Renders one line as escaped HTML with `<span class="sc-tok" data-role="…">`
 + per token. ANSI spans carry their muted colors inline as
 + `--sc-ansi-light` / `--sc-ansi-dark`. Wrap lines in an element with the
 + container class (for example `<pre class="sc-output" tabindex="0">`).
 +/
string renderHtml(const ColorizedLine line, const ref PalettePair pair, const CssOptions opts = CssOptions.init)
{
    auto a = appender!string();
    size_t pos = 0;
    foreach (sp; line.spans)
    {
        if (sp.role == Role.plain)
            continue;
        putHtmlEscaped(a, line.text[pos .. sp.start]);
        a.put(`<span class="`);
        a.put(opts.tokenClass);
        a.put(`" data-role="`);
        a.put(roleName(sp.role));
        a.put('"');
        if (sp.role == Role.ansi && sp.hasSource)
            a.formattedWrite(` style="--sc-ansi-light:%s;--sc-ansi-dark:%s"`,
                spanColor(sp, pair.light).toHex(), spanColor(sp, pair.dark).toHex());
        a.put('>');
        putHtmlEscaped(a, line.text[sp.start .. sp.end]);
        a.put("</span>");
        pos = sp.end;
    }
    putHtmlEscaped(a, line.text[pos .. $]);
    return a.data;
}

private void putTokenBlock(ref Appender!string a, string selector, const ref Palette pal, string indent)
{
    a.put(indent);
    a.put(selector);
    a.put(" {\n");
    foreach (i; 1 .. roleCount)
    {
        immutable r = cast(Role) i;
        if (r == Role.ansi)
            continue;
        a.formattedWrite("%s  --tok-%s: %s;\n", indent, roleName(r), pal.color(r).toHex());
    }
    a.put(indent);
    a.put("}\n");
}

/++
 + Emits CSS custom properties (`--tok-<role>`) for the light palette on
 + `:root`, the dark palette under `prefers-color-scheme: dark` and the dark
 + selector, plus reveal rules: token spans inherit the surrounding text color
 + at rest and switch to their role color only while the container is hovered
 + or has focus within. Only `color` changes, so there is no layout shift.
 +/
string renderCss(const ref PalettePair pair, const CssOptions opts = CssOptions.init)
{
    auto a = appender!string();
    immutable c = "." ~ opts.containerClass;
    immutable t = "." ~ opts.tokenClass;
    immutable systemDarkRoot = ":root:not(" ~ opts.lightSelector ~ ")";
    immutable forcedDarkRoot = ":root" ~ opts.darkSelector;

    a.formattedWrite("/* shell-colorizer tokens: muted OKLCH (kL=%.2f, kC=%.2f), WCAG >= %.1f:1, APCA |Lc| >= %.0f/%.0f */\n",
        pair.light.params.kL, pair.light.params.kC, pair.light.params.wcagFloor,
        pair.light.params.apcaPrimaryFloor, pair.light.params.apcaSecondaryFloor);
    putTokenBlock(a, ":root", pair.light, "");
    if (opts.followSystem)
    {
        a.put("@media (prefers-color-scheme: dark) {\n");
        putTokenBlock(a, systemDarkRoot, pair.dark, "  ");
        a.put("}\n");
    }
    putTokenBlock(a, forcedDarkRoot, pair.dark, "");

    a.put("\n/* Reveal: plain at rest, role colors on hover / focus-within. */\n");
    a.formattedWrite("%s %s {\n  color: inherit;\n  transition: %s;\n}\n", c, t, opts.transition);
    foreach (i; 1 .. roleCount)
    {
        immutable r = cast(Role) i;
        if (r == Role.ansi)
            continue;
        a.formattedWrite("%s %s[data-role=\"%s\"] { --sc-reveal: var(--tok-%s); }\n", c, t, roleName(r), roleName(r));
    }
    a.formattedWrite("%s %s[data-role=\"ansi\"] { --sc-reveal: var(--sc-ansi-light); }\n", c, t);
    if (opts.followSystem)
        a.formattedWrite("@media (prefers-color-scheme: dark) {\n  %s %s %s[data-role=\"ansi\"] { --sc-reveal: var(--sc-ansi-dark); }\n}\n",
            systemDarkRoot, c, t);
    a.formattedWrite("%s %s %s[data-role=\"ansi\"] { --sc-reveal: var(--sc-ansi-dark); }\n", forcedDarkRoot, c, t);
    a.formattedWrite("%s:hover %s,\n%s:focus-within %s {\n  color: var(--sc-reveal);\n}\n", c, t, c, t);
    a.formattedWrite("@media (prefers-reduced-motion: reduce) {\n  %s %s { transition: none; }\n}\n", c, t);
    return a.data;
}

unittest // ANSI truecolor / 256 / none, and reset at end of line
{
    import std.algorithm.searching : canFind, endsWith;

    auto pair = buildPalettePair();
    auto cl = Colorizer(ColorizerConfig.init).colorizeLine("ERROR at /tmp/x 12ms");
    auto tc = renderAnsi(cl, pair.dark, ColorDepth.truecolor);
    immutable err = pair.dark.color(Role.levelError);
    import std.format : format;

    assert(tc.canFind(format("\x1b[38;2;%d;%d;%dmERROR\x1b[39m", err.r, err.g, err.b)));
    assert(tc.endsWith("\x1b[0m"));
    auto c256 = renderAnsi(cl, pair.dark, ColorDepth.color256);
    assert(c256.canFind("\x1b[38;5;") && !c256.canFind("38;2;"));
    assert(renderAnsi(cl, pair.dark, ColorDepth.none) == "ERROR at /tmp/x 12ms");
    // A line with no spans is passed through untouched.
    auto plain = Colorizer(ColorizerConfig.init).colorizeLine("nothing here");
    assert(renderAnsi(plain, pair.dark, ColorDepth.truecolor) == "nothing here");
}

unittest // NO_COLOR and environment detection
{
    assert(detectColorDepth("1", "truecolor", "xterm-256color") == ColorDepth.none);
    assert(detectColorDepth("", "truecolor", null) == ColorDepth.truecolor);
    assert(detectColorDepth(null, null, "xterm-256color") == ColorDepth.color256);
    assert(detectColorDepth(null, null, "dumb") == ColorDepth.none);
    assert(detectColorDepth(null, null, null) == ColorDepth.truecolor);
}

unittest // JSON spans: shape, colors, UTF-16 offsets, escaping
{
    import std.json : parseJSON;
    import std.algorithm.searching : canFind;

    auto pair = buildPalettePair();
    auto cl = Colorizer(ColorizerConfig.init).colorizeLine("é \"q\" error\t\x1b[32mgo\x1b[0m");
    auto j = parseJSON(renderJson(cl, pair));
    assert(j["text"].str == "é \"q\" error\tgo");
    auto spans = j["spans"].array;
    assert(spans.length == 3);
    assert(spans[0]["role"].str == "string");
    assert(spans[0]["start"].integer == 3 && spans[0]["start16"].integer == 2);
    assert(spans[1]["role"].str == "level-error");
    assert(spans[1]["rgbLight"].str == pair.light.color(Role.levelError).toHex());
    assert(spans[1]["rgbDark"].str == pair.dark.color(Role.levelError).toHex());
    assert(spans[2]["role"].str == "ansi");
    assert(spans[2]["rgbDark"].str.length == 7 && spans[2]["rgbDark"].str[0] == '#');
    // Raw ESC never reaches the JSON text.
    assert(!renderJson(cl, pair).canFind("\x1b"));
    // 4-byte UTF-8 counts as two UTF-16 units.
    auto emoji = Colorizer(ColorizerConfig.init).colorizeLine("\U0001F680 error");
    auto e = parseJSON(renderJson(emoji, pair))["spans"].array[0];
    assert(e["start"].integer == 5 && e["start16"].integer == 3);
}

unittest // HTML escaping and ansi inline colors
{
    import std.algorithm.searching : canFind;

    auto pair = buildPalettePair();
    auto cl = Colorizer(ColorizerConfig.init).colorizeLine("<b> error & \x1b[31mred\x1b[0m");
    auto html = renderHtml(cl, pair);
    assert(html.canFind("&lt;b&gt;"));
    assert(html.canFind(`<span class="sc-tok" data-role="level-error">error</span>`));
    assert(html.canFind(`data-role="ansi" style="--sc-ansi-light:#`));
    assert(html.canFind("&amp;"));
}

unittest // CSS: tokens for both themes and hover-only reveal
{
    import std.algorithm.searching : canFind;

    auto pair = buildPalettePair();
    auto css = renderCss(pair);
    assert(css.canFind("--tok-level-error: " ~ pair.light.color(Role.levelError).toHex() ~ ";"));
    assert(css.canFind("--tok-level-error: " ~ pair.dark.color(Role.levelError).toHex() ~ ";"));
    assert(css.canFind("@media (prefers-color-scheme: dark)"));
    assert(css.canFind(`:root[data-theme="dark"]`));
    assert(css.canFind(".sc-output:hover .sc-tok,\n.sc-output:focus-within .sc-tok"));
    assert(css.canFind("color: inherit;"));
    assert(!css.canFind("font-weight"));
    CssOptions o;
    o.darkSelector = ".dark";
    o.lightSelector = ".light";
    assert(renderCss(pair, o).canFind(":root.dark {"));
}
