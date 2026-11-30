/++
 + Clean-room, line-oriented tokenizer for shell and log output.
 +
 + `Colorizer.colorizeLine` strips terminal escape sequences (CSI/SGR, OSC,
 + DCS, charset selects), applies carriage-return overwrite, repairs invalid
 + UTF-8, and returns the sanitized text plus non-overlapping spans sorted by
 + byte offset. Spans start and end on ASCII boundaries, so they never split a
 + UTF-8 sequence.
 +
 + The colorizer is stateful across lines only for two things: the upstream
 + SGR foreground color (terminals keep it across newlines) and whether the
 + stream is currently inside a unified diff.
 +/
module shellcolorizer.tokenizer;

import std.ascii : isAlpha, isDigit, isHexDigit, isAlphaNum;
import shellcolorizer.color : Rgb, xtermColor;
import shellcolorizer.palette : MuteParams;
import shellcolorizer.roles;

/// A colored range of a sanitized line: `[start, end)` in UTF-8 bytes.
struct Span
{
    size_t start;
    size_t end;
    Role role;
    /// True for `Role.ansi` spans that carry the upstream SGR color.
    bool hasSource;
    /// The upstream SGR foreground color (unmuted) when `hasSource`.
    Rgb source;
}

/// A custom word rule, checked before the built-in word rules.
struct KeywordRule
{
    string word;
    Role role = Role.keyword;
    bool caseSensitive = false;
}

/// When `+`/`-` lines are treated as diff lines.
enum DiffMode : ubyte
{
    /// Only after a diff header (`diff --git`, `--- a/`, `+++ b/`, `@@ ... @@`).
    auto_,
    /// Every line starting with `+` or `-`.
    always,
    /// Never emit diff roles.
    never,
}

/// What to do with upstream SGR foreground colors.
enum AnsiHandling : ubyte
{
    /// Keep them as `ansi` spans whose color is muted into the theme.
    mute,
    /// Drop them; only the colorizer's own roles remain.
    strip,
}

/// Colorizer configuration.
struct ColorizerConfig
{
    /// Per-role switch. Disabled roles render as plain text.
    bool[roleCount] enabled = true;
    /// Extra word rules (checked before built-in levels and keywords).
    KeywordRule[] keywords;
    DiffMode diff = DiffMode.auto_;
    AnsiHandling ansi = AnsiHandling.mute;
    /// Muting and contrast floors used by palettes built from this config.
    MuteParams mute;

    /// Switches roles on or off.
    void setEnabled(const(Role)[] roles, bool on) pure nothrow @nogc @safe
    {
        foreach (r; roles)
            enabled[r] = on;
    }

    /// Disables roles.
    void disable(const(Role)[] roles...) pure nothrow @nogc @safe
    {
        setEnabled(roles, false);
    }

    /// Enables roles.
    void enable(const(Role)[] roles...) pure nothrow @nogc @safe
    {
        setEnabled(roles, true);
    }

    /// Switches a whole group.
    void setGroup(RoleGroup g, bool on) pure nothrow @safe
    {
        setEnabled(rolesInGroup(g), on);
    }
}

/// A sanitized line and its spans.
struct ColorizedLine
{
    /// Visible text: no escape sequences, no control characters except tab, valid UTF-8.
    string text;
    /// Non-overlapping, sorted by `start`.
    Span[] spans;
}

/// Streaming colorizer. Feed it one line at a time.
struct Colorizer
{
    ColorizerConfig config;
    private bool fgActive;
    private Rgb fg;
    private bool inDiff;

    this(ColorizerConfig config)
    {
        this.config = config;
    }

    /// Forgets carried SGR color and diff state.
    void reset() pure nothrow @nogc @safe
    {
        fgActive = false;
        inDiff = false;
    }

    /// Colorizes one line (a trailing `\n` or `\r\n` is ignored).
    ColorizedLine colorizeLine(const(char)[] raw)
    {
        Span[] ansiSpans;
        string text = sanitize(raw, ansiSpans);
        Span[] tokens;
        tokenize(text, tokens);
        Span[] kept;
        kept.reserve(tokens.length);
        foreach (sp; tokens)
            if (sp.role != Role.plain && config.enabled[sp.role])
                kept ~= sp;
        if (config.ansi == AnsiHandling.mute && config.enabled[Role.ansi] && ansiSpans.length)
            kept = overlay(kept, ansiSpans);
        return ColorizedLine(text, kept);
    }

    private string sanitize(const(char)[] raw, ref Span[] ansiSpans)
    {
        import std.typecons : Yes;
        import std.utf : decode, encode;

        char[] buf;
        buf.reserve(raw.length);
        size_t lineEnd = raw.length;
        while (lineEnd > 0 && (raw[lineEnd - 1] == '\n' || raw[lineEnd - 1] == '\r'))
            lineEnd--;

        size_t runStart = 0;
        void closeRun()
        {
            if (fgActive && buf.length > runStart)
                ansiSpans ~= Span(runStart, buf.length, Role.ansi, true, fg);
            runStart = buf.length;
        }

        size_t i = 0;
        while (i < lineEnd)
        {
            immutable char c = raw[i];
            if (c == 0x1b)
            {
                if (i + 1 >= lineEnd)
                {
                    i++;
                    continue;
                }
                immutable char n = raw[i + 1];
                if (n == '[')
                {
                    size_t j = i + 2;
                    immutable pStart = j;
                    while (j < lineEnd && raw[j] >= 0x30 && raw[j] <= 0x3f)
                        j++;
                    immutable pEnd = j;
                    while (j < lineEnd && raw[j] >= 0x20 && raw[j] <= 0x2f)
                        j++;
                    if (j >= lineEnd)
                    {
                        i = lineEnd;
                        break;
                    }
                    if (raw[j] == 'm' && pEnd == j)
                    {
                        closeRun();
                        applySgr(raw[pStart .. pEnd]);
                        runStart = buf.length;
                    }
                    i = j + 1;
                    continue;
                }
                if (n == ']' || n == 'P' || n == 'X' || n == '^' || n == '_')
                {
                    size_t j = i + 2;
                    while (j < lineEnd)
                    {
                        if (raw[j] == 0x07)
                        {
                            j++;
                            break;
                        }
                        if (raw[j] == 0x1b && j + 1 < lineEnd && raw[j + 1] == '\\')
                        {
                            j += 2;
                            break;
                        }
                        j++;
                    }
                    i = j;
                    continue;
                }
                if (n == '(' || n == ')' || n == '*' || n == '+' || n == '#' || n == '%')
                {
                    i += 3;
                    continue;
                }
                i += 2;
                continue;
            }
            if (c == '\r')
            {
                // Carriage return: later text overwrites the line (progress bars).
                closeRun();
                buf.length = 0;
                ansiSpans.length = 0;
                runStart = 0;
                i++;
                continue;
            }
            if (c == '\t')
            {
                buf ~= c;
                i++;
                continue;
            }
            if (c < 0x20 || c == 0x7f)
            {
                i++;
                continue;
            }
            if (c < 0x80)
            {
                buf ~= c;
                i++;
                continue;
            }
            size_t k = i;
            immutable dchar d = decode!(Yes.useReplacementDchar)(raw[0 .. lineEnd], k);
            if (k <= i)
                k = i + 1;
            char[4] enc;
            immutable len = encode(enc, d);
            buf ~= enc[0 .. len];
            i = k;
        }
        closeRun();
        return buf.idup;
    }

    private void setFg(Rgb c) pure nothrow @nogc @safe
    {
        fgActive = true;
        fg = c;
    }

    private void applySgr(const(char)[] params)
    {
        import std.algorithm.iteration : splitter;
        import std.array : array;

        if (params.length == 0)
        {
            fgActive = false;
            return;
        }
        auto groups = params.splitter(';').array;
        size_t gi = 0;
        while (gi < groups.length)
        {
            auto g = groups[gi];
            bool colon = false;
            foreach (ch; g)
                if (ch == ':')
                    colon = true;
            if (colon)
            {
                int[] sub;
                foreach (part; g.splitter(':'))
                    sub ~= toInt(part);
                if (sub.length >= 3 && sub[0] == 38 && sub[1] == 5)
                    setFg(xtermColor(sub[2]));
                else if (sub.length >= 5 && sub[0] == 38 && sub[1] == 2)
                    setFg(Rgb(clampByte(sub[$ - 3]), clampByte(sub[$ - 2]), clampByte(sub[$ - 1])));
                gi++;
                continue;
            }
            immutable code = toInt(g);
            if (code == 0 || code == 39)
                fgActive = false;
            else if (code >= 30 && code <= 37)
                setFg(xtermColor(code - 30));
            else if (code >= 90 && code <= 97)
                setFg(xtermColor(code - 90 + 8));
            else if (code == 38 || code == 48 || code == 58)
            {
                if (gi + 1 < groups.length)
                {
                    immutable mode = toInt(groups[gi + 1]);
                    if (mode == 5 && gi + 2 < groups.length)
                    {
                        if (code == 38)
                            setFg(xtermColor(toInt(groups[gi + 2])));
                        gi += 2;
                    }
                    else if (mode == 2 && gi + 4 < groups.length)
                    {
                        if (code == 38)
                            setFg(Rgb(clampByte(toInt(groups[gi + 2])), clampByte(toInt(groups[gi + 3])),
                                clampByte(toInt(groups[gi + 4]))));
                        gi += 4;
                    }
                    else
                        gi += 1;
                }
            }
            gi++;
        }
    }

    private enum LineKind : ubyte
    {
        normal,
        diffAdd,
        diffDel,
        diffMeta,
        diffHunk,
        diffNote,
    }

    private LineKind classifyDiff(const(char)[] t)
    {
        import std.algorithm.searching : startsWith;
        import std.string : indexOf;

        if (config.diff == DiffMode.never)
            return LineKind.normal;
        if (t.startsWith("diff --git ") || t.startsWith("diff -u ") || t.startsWith("diff -r "))
        {
            inDiff = true;
            return LineKind.diffMeta;
        }
        if (t.startsWith("+++ "))
        {
            inDiff = true;
            return LineKind.diffMeta;
        }
        if (t.startsWith("--- "))
        {
            auto rest = t[4 .. $];
            if (inDiff || rest.startsWith("a/") || rest.startsWith("b/") || rest.startsWith("/"))
            {
                inDiff = true;
                return LineKind.diffMeta;
            }
        }
        if (t.startsWith("@@ ") && t.indexOf(" @@", 2) > 0)
        {
            inDiff = true;
            return LineKind.diffHunk;
        }
        if (inDiff)
        {
            foreach (prefix; ["index ", "new file mode", "deleted file mode", "similarity index",
                    "rename from", "rename to", "old mode", "new mode", "Binary files"])
                if (t.startsWith(prefix))
                    return LineKind.diffMeta;
        }
        if (inDiff || config.diff == DiffMode.always)
        {
            if (t.length && t[0] == '+')
                return LineKind.diffAdd;
            if (t.length && t[0] == '-')
                return LineKind.diffDel;
        }
        if (inDiff)
        {
            if (t.length == 0 || t[0] == ' ')
                return LineKind.normal;
            if (t[0] == '\\')
                return LineKind.diffNote;
            inDiff = false;
        }
        return LineKind.normal;
    }

    private void tokenize(string text, ref Span[] spans)
    {
        import std.string : indexOf;

        auto sc = LineScanner(text, config.keywords);
        final switch (classifyDiff(text))
        {
        case LineKind.normal:
            sc.run(0);
            break;
        case LineKind.diffAdd:
            sc.emit(0, text.length, Role.diffAdd);
            break;
        case LineKind.diffDel:
            sc.emit(0, text.length, Role.diffDel);
            break;
        case LineKind.diffMeta:
            sc.emit(0, text.length, Role.diffHunk);
            break;
        case LineKind.diffHunk:
            immutable close = text.indexOf(" @@", 2);
            immutable end = close < 0 ? text.length : cast(size_t) close + 3;
            sc.emit(0, end, Role.diffHunk);
            sc.run(end);
            break;
        case LineKind.diffNote:
            break;
        }
        spans = sc.spans;
    }
}

/// Colorizes a whole block of text (split on `\n`) with a fresh colorizer.
ColorizedLine[] colorizeText(const(char)[] text, ColorizerConfig config = ColorizerConfig.init)
{
    import std.algorithm.iteration : splitter;

    auto c = Colorizer(config);
    ColorizedLine[] lines;
    foreach (line; text.splitter('\n'))
        lines ~= c.colorizeLine(line);
    if (text.length && text[$ - 1] == '\n' && lines.length)
        lines = lines[0 .. $ - 1];
    return lines;
}

private int toInt(const(char)[] s) pure nothrow @nogc @safe
{
    int v = 0;
    foreach (ch; s)
    {
        if (ch < '0' || ch > '9')
            return v;
        if (v < 100_000)
            v = v * 10 + (ch - '0');
    }
    return v;
}

private ubyte clampByte(int v) pure nothrow @nogc @safe
{
    return cast(ubyte)(v < 0 ? 0 : v > 255 ? 255 : v);
}

/// Fills the gaps between token spans with the ANSI spans underneath them.
private Span[] overlay(Span[] tokens, const(Span)[] ansi)
{
    import std.algorithm.sorting : sort;

    Span[] result = tokens.dup;
    foreach (a; ansi)
    {
        size_t pos = a.start;
        foreach (t; tokens)
        {
            if (t.end <= pos)
                continue;
            if (t.start >= a.end)
                break;
            if (t.start > pos)
                result ~= Span(pos, t.start, Role.ansi, true, a.source);
            if (t.end > pos)
                pos = t.end;
            if (pos >= a.end)
                break;
        }
        if (pos < a.end)
            result ~= Span(pos, a.end, Role.ansi, true, a.source);
    }
    result.sort!((x, y) => x.start < y.start);
    return result;
}

private bool isWord(char c) pure nothrow @nogc @safe
{
    return isAlphaNum(c) || c == '_' || c >= 0x80;
}

private bool isPathChar(char c) pure nothrow @nogc @safe
{
    if (c <= ' ' || c == 0x7f)
        return false;
    switch (c)
    {
    case '"', '\'', '<', '>', '|', '*', '?', '`', ':', '(', ')', '[', ']', '{', '}', ',', ';', '=':
        return false;
    default:
        return true;
    }
}

private bool asciiIEquals(const(char)[] a, const(char)[] b) pure nothrow @nogc @safe
{
    import std.ascii : toLower;

    if (a.length != b.length)
        return false;
    foreach (i; 0 .. a.length)
        if (toLower(a[i]) != toLower(b[i]))
            return false;
    return true;
}

private bool inList(const(char)[] w, const(string)[] list) pure nothrow @nogc @safe
{
    foreach (x; list)
        if (x == w)
            return true;
    return false;
}

private bool inListI(const(char)[] w, const(string)[] list) pure nothrow @nogc @safe
{
    foreach (x; list)
        if (asciiIEquals(x, w))
            return true;
    return false;
}

private immutable string[] httpMethods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "CONNECT", "OPTIONS"];
private immutable string[] months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
private immutable string[] statusKeys = ["status", "status_code", "statuscode", "code", "http_status",
    "httpstatus", "response_code", "statusCode"];

private immutable string[] levelErrorWords = ["error", "errors", "fatal", "panic", "critical", "emerg",
    "emergency", "alert", "failed", "failure", "fail"];
private immutable string[] levelErrorShort = ["ERR", "FTL", "CRT", "CRIT", "EMERG"];
private immutable string[] levelWarnWords = ["warn", "warning", "warnings"];
private immutable string[] levelWarnShort = ["WRN"];
private immutable string[] levelInfoWords = ["info", "notice", "information"];
private immutable string[] levelInfoShort = ["INF"];
private immutable string[] levelDebugWords = ["debug"];
private immutable string[] levelDebugShort = ["DBG"];
private immutable string[] levelTraceWords = ["trace", "verbose"];
private immutable string[] levelTraceShort = ["TRC"];
private immutable string[] levelSuccessWords = ["success", "succeeded", "successful", "successfully", "passed"];
private immutable string[] levelSuccessShort = ["OK"];
private immutable string[] keywordWordsI = ["true", "false", "null"];
private immutable string[] keywordWordsExact = ["nil", "None", "undefined", "NaN", "Infinity"];

private immutable string[] durationUnits = ["mins", "min", "ms", "\u00b5s", "\u03bcs", "us", "ns", "secs",
    "sec", "hrs", "hr", "h", "m", "s", "d"];
private immutable string[] sizeUnitsI = ["kib", "mib", "gib", "tib", "pib", "kb", "mb", "gb", "tb", "pb", "b"];
private immutable string[] sizeUnitsExact = ["K", "M", "G", "T"];

private struct LineScanner
{
    const(char)[] s;
    const(KeywordRule)[] keywords;
    Span[] spans;
    bool httpContext;
    bool statusSeen;

    void emit(size_t a, size_t b, Role r)
    {
        if (b > a)
            spans ~= Span(a, b, r);
    }

    char at(size_t j) const pure nothrow @nogc @safe
    {
        return j < s.length ? s[j] : '\0';
    }

    bool boundaryBefore(size_t i) const pure nothrow @nogc @safe
    {
        return i == 0 || !isWord(s[i - 1]);
    }

    bool boundaryAfter(size_t j) const pure nothrow @nogc @safe
    {
        return j >= s.length || !isWord(s[j]);
    }

    bool digitsN(size_t j, size_t count) const pure nothrow @nogc @safe
    {
        if (j + count > s.length)
            return false;
        foreach (k; j .. j + count)
            if (!isDigit(s[k]))
                return false;
        return true;
    }

    int numAt(size_t j, size_t count) const pure nothrow @nogc @safe
    {
        int v = 0;
        foreach (k; j .. j + count)
            v = v * 10 + (s[k] - '0');
        return v;
    }

    bool startsWithAt(size_t j, string lit) const pure nothrow @nogc @safe
    {
        return j + lit.length <= s.length && s[j .. j + lit.length] == lit;
    }

    void run(size_t from)
    {
        size_t i = from;
        bool pendingValue = false;
        bool statusValue = false;
        while (i < s.length)
        {
            immutable char c = s[i];
            if (c == ' ' || c == '\t')
            {
                pendingValue = false;
                statusValue = false;
                i++;
                continue;
            }
            Role role;
            size_t n;
            if (matchAny(i, pendingValue, statusValue, role, n))
            {
                emit(i, i + n, role);
                immutable keyStart = i;
                i += n;
                if (role == Role.key && at(i) == '=')
                {
                    statusValue = inList(s[keyStart .. keyStart + n], statusKeys);
                    i++;
                    pendingValue = true;
                }
                else if (role == Role.flag && at(i) == '=')
                {
                    i++;
                    pendingValue = true;
                    statusValue = false;
                }
                else
                {
                    pendingValue = false;
                    statusValue = false;
                }
                continue;
            }
            if (pendingValue)
            {
                size_t j = i;
                while (j < s.length && s[j] != ' ' && s[j] != '\t')
                    j++;
                while (j > i + 1 && (s[j - 1] == ',' || s[j - 1] == ';' || s[j - 1] == ')'))
                    j--;
                emit(i, j, Role.value);
                i = j;
                pendingValue = false;
                statusValue = false;
                continue;
            }
            if (isWord(c))
            {
                while (i < s.length && isWord(s[i]))
                    i++;
            }
            else
                i++;
        }
    }

    bool matchAny(size_t i, bool pendingValue, bool statusValue, out Role role, out size_t n)
    {
        if ((n = matchString(i)) != 0)
        {
            role = (s[i] == '"' && at(i + n) == ':') ? Role.key : Role.string_;
            return true;
        }
        if ((n = matchUrl(i)) != 0)
        {
            role = Role.url;
            return true;
        }
        if ((n = matchTimestamp(i)) != 0)
        {
            role = Role.timestamp;
            return true;
        }
        if ((n = matchUuid(i)) != 0)
        {
            role = Role.uuid;
            return true;
        }
        if ((n = matchPointer(i)) != 0)
        {
            role = Role.pointer;
            return true;
        }
        if ((n = matchIpv4(i)) != 0)
        {
            role = Role.ip;
            return true;
        }
        if ((n = matchIpv6(i)) != 0)
        {
            role = Role.ip;
            return true;
        }
        if ((n = matchHttpProtocol(i)) != 0)
        {
            role = Role.httpMethod;
            httpContext = true;
            return true;
        }
        if ((n = matchWindowsPath(i)) != 0)
        {
            role = Role.path;
            return true;
        }
        if ((n = matchUnixPath(i)) != 0)
        {
            role = Role.path;
            return true;
        }
        if ((n = matchDuration(i)) != 0)
        {
            role = Role.duration;
            return true;
        }
        if ((n = matchNumber(i)) != 0)
        {
            role = Role.number;
            if (n == 3 && digitsN(i, 3))
            {
                immutable v = numAt(i, 3);
                if (v >= 100 && v <= 599 && (statusValue || (httpContext && !statusSeen)))
                {
                    role = v < 300 ? Role.httpStatus2xx : v < 400 ? Role.httpStatus3xx
                        : v < 500 ? Role.httpStatus4xx : Role.httpStatus5xx;
                    statusSeen = true;
                }
            }
            return true;
        }
        if ((n = matchFlag(i)) != 0)
        {
            role = Role.flag;
            return true;
        }
        if ((n = matchProcess(i)) != 0)
        {
            role = Role.process;
            return true;
        }
        if (!pendingValue && (n = matchKey(i)) != 0)
        {
            role = Role.key;
            return true;
        }
        if ((n = matchCustomKeyword(i, role)) != 0)
            return true;
        if ((n = matchWord(i, role)) != 0)
            return true;
        return false;
    }

    size_t matchString(size_t i)
    {
        immutable char q = s[i];
        if (q != '"' && q != '\'')
            return 0;
        if (q == '\'' && !boundaryBefore(i))
            return 0;
        // A quoted HTTP request line ("GET /path HTTP/1.1") is tokenized inside.
        foreach (m; httpMethods)
            if (startsWithAt(i + 1, m) && at(i + 1 + m.length) == ' ')
                return 0;
        size_t j = i + 1;
        while (j < s.length)
        {
            if (s[j] == '\\')
            {
                j += 2;
                continue;
            }
            if (s[j] == q)
                return j + 1 - i;
            j++;
        }
        return 0;
    }

    size_t matchUrl(size_t i)
    {
        if (!boundaryBefore(i) || !isAlpha(s[i]))
            return 0;
        static immutable schemes = ["https://", "http://", "wss://", "ws://", "ftp://", "file://"];
        size_t j = 0;
        foreach (sch; schemes)
        {
            if (i + sch.length <= s.length && asciiIEquals(s[i .. i + sch.length], sch))
            {
                j = i + sch.length;
                break;
            }
        }
        if (j == 0)
            return 0;
        immutable bodyStart = j;
        while (j < s.length && s[j] > ' ' && s[j] != '"' && s[j] != '\'' && s[j] != '<' && s[j] != '>'
                && s[j] != '`' && s[j] != 0x7f)
            j++;
        // Trim trailing punctuation; keep balanced closing brackets.
        while (j > bodyStart)
        {
            immutable char last = s[j - 1];
            if (last == '.' || last == ',' || last == ';' || last == ':' || last == '!' || last == '?')
            {
                j--;
                continue;
            }
            if (last == ')' || last == ']' || last == '}')
            {
                immutable char open = last == ')' ? '(' : last == ']' ? '[' : '{';
                int depth = 0;
                foreach (k; i .. j)
                {
                    if (s[k] == open)
                        depth++;
                    else if (s[k] == last)
                        depth--;
                }
                if (depth < 0)
                {
                    j--;
                    continue;
                }
            }
            break;
        }
        return j > bodyStart ? j - i : 0;
    }

    size_t matchZone(size_t j)
    {
        if (at(j) == 'Z')
            return 1;
        if (at(j) == '+' || at(j) == '-')
        {
            if (digitsN(j + 1, 2))
            {
                if (at(j + 3) == ':' && digitsN(j + 4, 2))
                    return 6;
                if (digitsN(j + 3, 2))
                    return 5;
                return 3;
            }
        }
        return 0;
    }

    size_t matchClockBody(size_t i, bool requireSeconds)
    {
        size_t j = i;
        int h;
        if (digitsN(j, 2))
        {
            h = numAt(j, 2);
            j += 2;
        }
        else if (isDigit(at(j)))
        {
            h = s[j] - '0';
            j++;
        }
        else
            return 0;
        if (h > 23 || at(j) != ':' || !digitsN(j + 1, 2))
            return 0;
        if (numAt(j + 1, 2) > 59)
            return 0;
        j += 3;
        if (at(j) == ':' && digitsN(j + 1, 2))
        {
            if (numAt(j + 1, 2) > 60)
                return 0;
            j += 3;
            if ((at(j) == '.' || at(j) == ',') && isDigit(at(j + 1)))
            {
                j++;
                while (j < s.length && isDigit(s[j]))
                    j++;
            }
        }
        else if (requireSeconds)
            return 0;
        if (isDigit(at(j)))
            return 0;
        return j - i;
    }

    size_t matchTimestamp(size_t i)
    {
        if (!boundaryBefore(i))
            return 0;
        size_t n;
        if ((n = matchIsoDate(i)) != 0)
            return n;
        if ((n = matchApacheDate(i)) != 0)
            return n;
        if ((n = matchSyslogDate(i)) != 0)
            return n;
        if ((n = matchClockBody(i, true)) != 0)
        {
            size_t j = i + n;
            j += matchZone(j);
            return boundaryAfter(j) ? j - i : 0;
        }
        return 0;
    }

    size_t matchIsoDate(size_t i)
    {
        if (!digitsN(i, 4))
            return 0;
        immutable char sep = at(i + 4);
        if (sep != '-' && sep != '/')
            return 0;
        if (!digitsN(i + 5, 2) || at(i + 7) != sep || !digitsN(i + 8, 2) || isDigit(at(i + 10)))
            return 0;
        immutable month = numAt(i + 5, 2);
        immutable day = numAt(i + 8, 2);
        if (month < 1 || month > 12 || day < 1 || day > 31)
            return 0;
        size_t j = i + 10;
        if (at(j) == 'T' || at(j) == ' ' || at(j) == '_')
        {
            immutable t = matchClockBody(j + 1, false);
            if (t)
            {
                j = j + 1 + t;
                j += matchZone(j);
            }
        }
        return boundaryAfter(j) ? j - i : 0;
    }

    size_t matchApacheDate(size_t i)
    {
        // 30/Nov/2026:00:15:42 -0600
        if (!digitsN(i, 2) || at(i + 2) != '/')
            return 0;
        bool mon = false;
        foreach (m; months)
            if (startsWithAt(i + 3, m))
                mon = true;
        if (!mon || at(i + 6) != '/' || !digitsN(i + 7, 4) || at(i + 11) != ':')
            return 0;
        immutable t = matchClockBody(i + 12, true);
        if (!t)
            return 0;
        size_t j = i + 12 + t;
        if (at(j) == ' ' && (at(j + 1) == '+' || at(j + 1) == '-') && digitsN(j + 2, 4))
            j += 6;
        return j - i;
    }

    size_t matchSyslogDate(size_t i)
    {
        // Nov 30 00:15:42 / Jan  5 12:34:56
        bool mon = false;
        foreach (m; months)
            if (startsWithAt(i, m))
                mon = true;
        if (!mon || at(i + 3) != ' ')
            return 0;
        size_t j = i + 4;
        if (at(j) == ' ')
            j++;
        if (!isDigit(at(j)))
            return 0;
        j++;
        if (isDigit(at(j)))
            j++;
        if (at(j) != ' ')
            return 0;
        immutable t = matchClockBody(j + 1, true);
        if (!t)
            return 0;
        return j + 1 + t - i;
    }

    size_t matchUuid(size_t i)
    {
        if (!boundaryBefore(i))
            return 0;
        static immutable int[5] groups = [8, 4, 4, 4, 12];
        size_t j = i;
        foreach (gi, len; groups)
        {
            if (gi > 0)
            {
                if (at(j) != '-')
                    return 0;
                j++;
            }
            foreach (k; 0 .. len)
            {
                if (!isHexDigit(at(j)))
                    return 0;
                j++;
            }
        }
        return boundaryAfter(j) ? j - i : 0;
    }

    size_t matchPointer(size_t i)
    {
        if (!boundaryBefore(i) || s[i] != '0' || (at(i + 1) != 'x' && at(i + 1) != 'X'))
            return 0;
        size_t j = i + 2;
        while (j < s.length && isHexDigit(s[j]))
            j++;
        if (j - (i + 2) < 8)
            return 0;
        return boundaryAfter(j) ? j - i : 0;
    }

    size_t matchIpv4(size_t i)
    {
        if (!boundaryBefore(i) || (i > 0 && s[i - 1] == '.') || !isDigit(s[i]))
            return 0;
        size_t j = i;
        foreach (oct; 0 .. 4)
        {
            if (oct > 0)
            {
                if (at(j) != '.')
                    return 0;
                j++;
            }
            size_t k = j;
            while (k < s.length && isDigit(s[k]))
                k++;
            if (k == j || k - j > 3 || numAt(j, k - j) > 255)
                return 0;
            j = k;
        }
        if (at(j) == '.' && isDigit(at(j + 1)))
            return 0;
        if ((at(j) == '/' || at(j) == ':') && isDigit(at(j + 1)))
        {
            immutable maxDigits = at(j) == '/' ? 2 : 5;
            size_t k = j + 1;
            while (k < s.length && isDigit(s[k]))
                k++;
            if (k - j - 1 <= maxDigits)
                j = k;
        }
        return boundaryAfter(j) ? j - i : 0;
    }

    static bool validIpv6(const(char)[] t) pure nothrow @safe
    {
        import std.string : indexOf;

        if (t.length < 2 || t.indexOf(":::") >= 0)
            return false;
        bool anyHex = false;
        int colons = 0;
        foreach (ch; t)
        {
            if (ch == ':')
                colons++;
            else
                anyHex = true;
        }
        if (!anyHex || colons < 2)
            return false;
        immutable first = t.indexOf("::");
        immutable hasDouble = first >= 0;
        if (hasDouble && t[first + 2 .. $].indexOf("::") >= 0)
            return false;
        if (t[0] == ':' && t[1] != ':')
            return false;
        if (t[$ - 1] == ':' && t[$ - 2] != ':')
            return false;
        int groups = 0;
        size_t run = 0;
        foreach (k; 0 .. t.length + 1)
        {
            if (k == t.length || t[k] == ':')
            {
                if (run > 4)
                    return false;
                if (run > 0)
                    groups++;
                run = 0;
            }
            else
                run++;
        }
        return hasDouble ? groups <= 7 : groups == 8;
    }

    size_t matchIpv6(size_t i)
    {
        if (!boundaryBefore(i) || (i > 0 && s[i - 1] == ':'))
            return 0;
        if (!isHexDigit(s[i]) && s[i] != ':')
            return 0;
        size_t j = i;
        while (j < s.length && (isHexDigit(s[j]) || s[j] == ':'))
            j++;
        while (j > i)
        {
            if (validIpv6(s[i .. j]) && boundaryAfter(j))
                return j - i;
            if (s[j - 1] == ':' && !(j >= i + 2 && s[j - 2] == ':'))
            {
                j--;
                continue;
            }
            break;
        }
        return 0;
    }

    size_t matchHttpProtocol(size_t i)
    {
        if (!boundaryBefore(i) || !startsWithAt(i, "HTTP/") || !isDigit(at(i + 5)))
            return 0;
        size_t j = i + 6;
        if (at(j) == '.' && isDigit(at(j + 1)))
            j += 2;
        return boundaryAfter(j) ? j - i : 0;
    }

    size_t trimPathEnd(size_t start, size_t j)
    {
        while (j > start + 1 && (s[j - 1] == '.' || s[j - 1] == ','))
            j--;
        return j;
    }

    size_t matchWindowsPath(size_t i)
    {
        if (!boundaryBefore(i))
            return 0;
        size_t j;
        if (isAlpha(s[i]) && at(i + 1) == ':' && (at(i + 2) == '\\' || at(i + 2) == '/'))
            j = i + 3;
        else if (s[i] == '\\' && at(i + 1) == '\\' && isWord(at(i + 2)))
            j = i + 2;
        else
            return 0;
        while (j < s.length && isPathChar(s[j]))
            j++;
        return trimPathEnd(i, j) - i;
    }

    size_t matchUnixPath(size_t i)
    {
        import std.string : indexOf, lastIndexOf;

        immutable char c = s[i];
        if (i > 0)
        {
            immutable char p = s[i - 1];
            if (isWord(p) || p == '/' || p == '.' || p == '\\')
                return 0;
        }
        bool relative = false;
        if (c == '/')
        {
            if (at(i + 1) == '/' || !isPathChar(at(i + 1)))
                return 0;
        }
        else if (c == '~' && at(i + 1) == '/')
        {
        }
        else if (c == '.' && (at(i + 1) == '/' || (at(i + 1) == '.' && at(i + 2) == '/')))
        {
        }
        else if (isAlpha(c) || c == '_' || c == '@')
            relative = true;
        else
            return 0;
        size_t j = i;
        while (j < s.length && isPathChar(s[j]))
            j++;
        j = trimPathEnd(i, j);
        auto t = s[i .. j];
        if (t.length < 2)
            return 0;
        if (relative)
        {
            int slashes = 0;
            foreach (ch; t)
                if (ch == '/')
                    slashes++;
            if (slashes == 0 || t.indexOf("//") >= 0)
                return 0;
            immutable firstSlash = t.indexOf('/');
            auto firstSeg = t[0 .. firstSlash];
            if (asciiIEquals(firstSeg, "http") || asciiIEquals(firstSeg, "https"))
                return 0;
            auto lastSeg = t[t.lastIndexOf('/') + 1 .. $];
            if (slashes < 2 && lastSeg.indexOf('.') < 0)
                return 0;
        }
        return j - i;
    }

    size_t matchDurationUnit(size_t k)
    {
        foreach (u; durationUnits)
        {
            if (startsWithAt(k, u))
            {
                immutable e = k + u.length;
                if (e >= s.length || !(isAlpha(s[e]) || s[e] >= 0x80 || s[e] == '_'))
                    return u.length;
            }
        }
        return 0;
    }

    size_t matchDuration(size_t i)
    {
        if (!boundaryBefore(i) || (i > 0 && s[i - 1] == '.') || !isDigit(s[i]))
            return 0;
        size_t j = i;
        bool any = false;
        while (j < s.length && isDigit(s[j]))
        {
            size_t k = j;
            while (k < s.length && isDigit(s[k]))
                k++;
            if (at(k) == '.' && isDigit(at(k + 1)))
            {
                k++;
                while (k < s.length && isDigit(s[k]))
                    k++;
            }
            immutable u = matchDurationUnit(k);
            if (u == 0)
                break;
            j = k + u;
            any = true;
        }
        if (!any || !boundaryAfter(j))
            return 0;
        return j - i;
    }

    size_t matchSizeUnit(size_t j)
    {
        foreach (u; sizeUnitsI)
        {
            if (j + u.length <= s.length && asciiIEquals(s[j .. j + u.length], u)
                    && boundaryAfter(j + u.length))
                return u.length;
        }
        foreach (u; sizeUnitsExact)
            if (startsWithAt(j, u) && boundaryAfter(j + u.length))
                return u.length;
        return 0;
    }

    size_t matchNumber(size_t i)
    {
        if (!boundaryBefore(i) || (i > 0 && s[i - 1] == '.'))
            return 0;
        size_t j = i;
        if (s[j] == '-' || s[j] == '+')
        {
            if (!isDigit(at(j + 1)))
                return 0;
            if (i > 0)
            {
                immutable char p = s[i - 1];
                if (!(p == ' ' || p == '\t' || p == '=' || p == '(' || p == '[' || p == ',' || p == ':'))
                    return 0;
            }
            j++;
        }
        if (!isDigit(at(j)))
            return 0;
        if (s[j] == '0' && (at(j + 1) == 'x' || at(j + 1) == 'X') && isHexDigit(at(j + 2)))
        {
            j += 2;
            while (j < s.length && isHexDigit(s[j]))
                j++;
            return boundaryAfter(j) ? j - i : 0;
        }
        while (j < s.length && isDigit(s[j]))
            j++;
        while (at(j) == '.' && isDigit(at(j + 1)))
        {
            j++;
            while (j < s.length && isDigit(s[j]))
                j++;
        }
        if (at(j) == 'e' || at(j) == 'E')
        {
            size_t k = j + 1;
            if (at(k) == '+' || at(k) == '-')
                k++;
            if (isDigit(at(k)))
            {
                while (k < s.length && isDigit(s[k]))
                    k++;
                j = k;
            }
        }
        j += matchSizeUnit(j);
        if (at(j) == '%')
            j++;
        return boundaryAfter(j) ? j - i : 0;
    }

    size_t matchFlag(size_t i)
    {
        if (s[i] != '-')
            return 0;
        if (i > 0)
        {
            immutable char p = s[i - 1];
            if (!(p == ' ' || p == '\t' || p == '(' || p == '[' || p == '"' || p == '\''))
                return 0;
        }
        size_t j = i + 1;
        if (at(j) == '-')
            j++;
        if (!isAlpha(at(j)))
            return 0;
        while (j < s.length && (isAlphaNum(s[j]) || s[j] == '-' || s[j] == '_'))
            j++;
        if (at(j) >= 0x80)
            return 0;
        return j - i;
    }

    size_t matchProcess(size_t i)
    {
        if (!boundaryBefore(i) || !(isAlpha(s[i]) || s[i] == '_'))
            return 0;
        size_t j = i;
        while (j < s.length && (isAlphaNum(s[j]) || s[j] == '_' || s[j] == '-' || s[j] == '.' || s[j] == '/'))
            j++;
        if (at(j) != '[')
            return 0;
        size_t k = j + 1;
        while (k < s.length && isDigit(s[k]))
            k++;
        if (k == j + 1 || at(k) != ']')
            return 0;
        return k + 1 - i;
    }

    size_t matchKey(size_t i)
    {
        if (!boundaryBefore(i) || !(isAlpha(s[i]) || s[i] == '_'))
            return 0;
        size_t j = i;
        while (j < s.length && (isAlphaNum(s[j]) || s[j] == '_' || s[j] == '.' || s[j] == '-'))
            j++;
        if (at(j) != '=' || at(j + 1) == '=')
            return 0;
        return j - i;
    }

    size_t matchCustomKeyword(size_t i, ref Role role)
    {
        if (!boundaryBefore(i))
            return 0;
        foreach (rule; keywords)
        {
            immutable len = rule.word.length;
            if (len == 0 || i + len > s.length)
                continue;
            auto w = s[i .. i + len];
            immutable eq = rule.caseSensitive ? w == rule.word : asciiIEquals(w, rule.word);
            if (eq && boundaryAfter(i + len))
            {
                role = rule.role;
                return len;
            }
        }
        return 0;
    }

    size_t matchWord(size_t i, ref Role role)
    {
        if (!boundaryBefore(i) || !isAlpha(s[i]))
            return 0;
        size_t j = i;
        while (j < s.length && (isAlphaNum(s[j]) || s[j] == '_'))
            j++;
        if (at(j) >= 0x80)
            return 0;
        auto w = s[i .. j];
        if (inList(w, httpMethods))
        {
            httpContext = true;
            role = Role.httpMethod;
            return w.length;
        }
        if (inListI(w, levelErrorWords) || inList(w, levelErrorShort))
            role = Role.levelError;
        else if (inListI(w, levelWarnWords) || inList(w, levelWarnShort))
            role = Role.levelWarn;
        else if (inListI(w, levelInfoWords) || inList(w, levelInfoShort))
            role = Role.levelInfo;
        else if (inListI(w, levelDebugWords) || inList(w, levelDebugShort))
            role = Role.levelDebug;
        else if (inListI(w, levelTraceWords) || inList(w, levelTraceShort))
            role = Role.levelTrace;
        else if (inListI(w, levelSuccessWords) || inList(w, levelSuccessShort))
            role = Role.levelSuccess;
        else if (inListI(w, keywordWordsI) || inList(w, keywordWordsExact))
            role = Role.keyword;
        else
            return 0;
        return w.length;
    }
}

version (unittest)
{
    private string[] describe(const ColorizedLine cl)
    {
        string[] result;
        foreach (sp; cl.spans)
            result ~= roleName(sp.role) ~ "=" ~ cl.text[sp.start .. sp.end];
        return result;
    }

    private string[] tok(string line, ColorizerConfig cfg = ColorizerConfig.init)
    {
        auto c = Colorizer(cfg);
        auto cl = c.colorizeLine(line);
        assertWellFormed(cl);
        return describe(cl);
    }

    private void assertWellFormed(const ColorizedLine cl)
    {
        import std.utf : validate;

        validate(cl.text);
        size_t prevEnd = 0;
        foreach (sp; cl.spans)
        {
            assert(sp.start < sp.end, "empty span");
            assert(sp.end <= cl.text.length, "span past end");
            assert(sp.start >= prevEnd, "overlapping or unsorted spans");
            // ASCII boundaries keep UTF-8 sequences whole.
            assert(sp.start == 0 || cl.text[sp.start] < 0x80 || (cl.text[sp.start] & 0xC0) == 0xC0);
            assert(sp.end == cl.text.length || (cl.text[sp.end] & 0xC0) != 0x80);
            prevEnd = sp.end;
        }
        foreach (ch; cl.text)
            assert(ch == '\t' || ch >= 0x20, "control character leaked");
    }

    private void expectAll(string[] got, string[] want...)
    {
        import std.algorithm.searching : canFind;
        import std.format : format;

        foreach (w; want)
            assert(got.canFind(w), format("missing %s in %s", w, got));
    }

    private void expectNone(string[] got, string prefix)
    {
        import std.algorithm.searching : startsWith;
        import std.format : format;

        foreach (g; got)
            assert(!g.startsWith(prefix), format("unexpected %s in %s", g, got));
    }
}

unittest // timestamps, levels, durations
{
    expectAll(tok("2026-11-30T00:15:42.123Z INFO server started in 12ms"),
        "timestamp=2026-11-30T00:15:42.123Z", "level-info=INFO", "duration=12ms");
    expectAll(tok("2026-11-30 00:15:42,123 - root - ERROR - boom"),
        "timestamp=2026-11-30 00:15:42,123", "level-error=ERROR");
    expectAll(tok("2026-11-30T06:15:42+00:00 ok"), "timestamp=2026-11-30T06:15:42+00:00");
    expectAll(tok("Nov 30 00:15:42 host sshd[1234]: Accepted publickey"),
        "timestamp=Nov 30 00:15:42", "process=sshd[1234]");
    expectAll(tok("Jan  5 12:34:56 box cron[7]: run"), "timestamp=Jan  5 12:34:56", "process=cron[7]");
    expectAll(tok("[12:34:56.789] tick"), "timestamp=12:34:56.789");
    expectAll(tok("took 3.4s then 2m30s then 1h2m3s then 500\u00b5s then 5mins"),
        "duration=3.4s", "duration=2m30s", "duration=1h2m3s", "duration=500\u00b5s", "duration=5mins");
    expectAll(tok("[WARN] slow; DEBUG x; trace y; SUCCESS; FATAL z; WRN short"),
        "level-warn=WARN", "level-debug=DEBUG", "level-trace=trace", "level-success=SUCCESS",
        "level-error=FATAL", "level-warn=WRN");
    expectNone(tok("error_count=3"), "level-");
}

unittest // apache access log: ip, timestamp, quoted request line, status
{
    auto got = tok(`127.0.0.1 - - [30/Nov/2026:00:15:42 -0600] "GET /api/users?id=7 HTTP/1.1" 404 512`);
    expectAll(got, "ip=127.0.0.1", "timestamp=30/Nov/2026:00:15:42 -0600", "http-method=GET",
        "path=/api/users", "key=id", "number=7", "http-method=HTTP/1.1", "http-status-4xx=404", "number=512");
}

unittest // http method + status + duration
{
    expectAll(tok("POST /v1/items 201 34ms"), "http-method=POST", "path=/v1/items",
        "http-status-2xx=201", "duration=34ms");
    expectAll(tok("PATCH /x 302"), "http-status-3xx=302");
    expectAll(tok("DELETE /x 503 in 2s"), "http-status-5xx=503");
    // Without HTTP context a 3-digit number is just a number.
    expectAll(tok("copied 404 files"), "number=404");
}

unittest // key=value (logfmt)
{
    auto got = tok(`level=error msg="disk full" path=/var/log/app.log status=503 took=2m30s user=alice ok=true`);
    expectAll(got, "key=level", "level-error=error", "key=msg", `string="disk full"`, "key=path",
        "path=/var/log/app.log", "key=status", "http-status-5xx=503", "key=took", "duration=2m30s",
        "key=user", "value=alice", "keyword=true");
    expectAll(tok(`{"level":"info","n":3}`), `key="level"`, `string="info"`, "number=3");
}

unittest // paths
{
    expectAll(tok(`error: Z:\code\github.com\dlang-supplemental\shell-colorizer\source\app.d(12): undefined`),
        `path=Z:\code\github.com\dlang-supplemental\shell-colorizer\source\app.d`, "level-error=error");
    expectAll(tok("open C:/Users/me/file.txt failed"), "path=C:/Users/me/file.txt");
    expectAll(tok(`share \\server\share\dir ok`), `path=\\server\share\dir`);
    expectAll(tok("see /etc/hosts."), "path=/etc/hosts");
    expectAll(tok("cd ~/code && ./build.sh ../x/y"), "path=~/code", "path=./build.sh", "path=../x/y");
    expectAll(tok("source/app.d:12:5: warning"), "path=source/app.d", "number=12", "number=5",
        "level-warn=warning");
    expectNone(tok("and/or text/html"), "path=");
}

unittest // urls, uuids, ips, pointers, numbers
{
    expectAll(tok("see https://example.com/a/b?q=1."), "url=https://example.com/a/b?q=1");
    expectAll(tok("(docs: http://x.dev/p_(a))"), "url=http://x.dev/p_(a)");
    expectAll(tok("id 123e4567-e89b-12d3-a456-426614174000 ok"), "uuid=123e4567-e89b-12d3-a456-426614174000");
    expectAll(tok("from 10.0.0.12:8080 via 192.168.1.0/24"), "ip=10.0.0.12:8080", "ip=192.168.1.0/24");
    expectAll(tok("connect [2001:db8::ff00:42:8329]:443 and ::1 and fe80::1"),
        "ip=2001:db8::ff00:42:8329", "ip=::1", "ip=fe80::1");
    expectNone(tok("mac aa:bb:cc:dd:ee:ff"), "ip=");
    expectNone(tok("version 1.2.3.4.5"), "ip=");
    expectAll(tok("at 0x7ffd5e8c9a10 flags 0x1f"), "pointer=0x7ffd5e8c9a10", "number=0x1f");
    expectAll(tok("size 1.5GiB count 42 ratio 3.14 pct 99% delta -7 big 1e9"),
        "number=1.5GiB", "number=42", "number=3.14", "number=99%", "number=-7", "number=1e9");
    expectNone(tok("v1.2.3 x86_64 64bit"), "number=");
}

unittest // flags, strings, keywords
{
    expectAll(tok("dub build --compiler=ldc2 -v --force"), "flag=--compiler", "value=ldc2", "flag=-v",
        "flag=--force");
    expectNone(tok("- bullet item"), "flag=");
    expectAll(tok(`say 'hi there' and "quoted \"x\""`), "string='hi there'", `string="quoted \"x\""`);
    expectNone(tok("don't stop"), "string=");
    expectAll(tok("enabled: true, cache=null, x=None, y=nil"), "keyword=true", "keyword=null",
        "keyword=None", "keyword=nil");
}

unittest // diffs (auto mode follows headers)
{
    auto c = Colorizer(ColorizerConfig.init);
    string[] all;
    foreach (line; ["diff --git a/x.d b/x.d", "index 123..456 100644", "--- a/x.d", "+++ b/x.d",
            "@@ -1,3 +1,4 @@ void main()", " context 42", "+added line", "-removed line",
            `\ No newline at end of file`, "plain after", "- bullet now"])
    {
        auto cl = c.colorizeLine(line);
        assertWellFormed(cl);
        all ~= describe(cl);
    }
    expectAll(all, "diff-hunk=diff --git a/x.d b/x.d", "diff-hunk=index 123..456 100644",
        "diff-hunk=--- a/x.d", "diff-hunk=+++ b/x.d", "diff-hunk=@@ -1,3 +1,4 @@", "number=42",
        "diff-add=+added line", "diff-del=-removed line");
    expectNone(all, "diff-del=- bullet");
    // Outside a diff, auto mode leaves +/- lines alone.
    expectNone(tok("-rw-r--r-- 1 file"), "diff-");
    ColorizerConfig always;
    always.diff = DiffMode.always;
    expectAll(tok("+x", always), "diff-add=+x");
    ColorizerConfig never;
    never.diff = DiffMode.never;
    expectNone(tok("@@ -1 +1 @@", never), "diff-");
}

unittest // ANSI SGR/OSC stripping, muted pass-through, CR overwrite
{
    auto c = Colorizer(ColorizerConfig.init);
    auto cl = c.colorizeLine("\x1b[31mERROR\x1b[0m: \x1b[38;2;10;200;30mgreen text\x1b[0m \x1b[1;38;5;196mhot\x1b[m");
    assertWellFormed(cl);
    assert(cl.text == "ERROR: green text hot");
    expectAll(describe(cl), "level-error=ERROR", "ansi=green text", "ansi=hot");
    foreach (sp; cl.spans)
    {
        if (sp.role == Role.ansi && cl.text[sp.start .. sp.end] == "green text")
            assert(sp.hasSource && sp.source == Rgb(10, 200, 30));
        if (sp.role == Role.ansi && cl.text[sp.start .. sp.end] == "hot")
            assert(sp.source == Rgb(255, 0, 0));
    }
    // Colon-form truecolor and colors carried across lines.
    auto c2 = Colorizer(ColorizerConfig.init);
    c2.colorizeLine("\x1b[38:2::1:2:3mstart");
    auto next = c2.colorizeLine("continued\x1b[39m done");
    expectAll(describe(next), "ansi=continued");
    assert(next.spans[0].source == Rgb(1, 2, 3));
    // OSC title, cursor moves, charset select, bell are dropped.
    expectAll([Colorizer(ColorizerConfig.init).colorizeLine("\x1b]0;title\x07\x1b[2K\x1b(Bhello\x07").text],
        "hello");
    // Carriage-return overwrite keeps what a terminal would show.
    assert(Colorizer(ColorizerConfig.init).colorizeLine("progress 10%\rprogress 100%\r\n").text == "progress 100%");
    // Strip mode keeps the text but drops ansi spans.
    ColorizerConfig strip;
    strip.ansi = AnsiHandling.strip;
    expectNone(tok("\x1b[32mgreen\x1b[0m", strip), "ansi=");
}

unittest // UTF-8 safety and invalid input repair
{
    auto got = tok("日本 error 名前=値 ok=true");
    expectAll(got, "level-error=error", "keyword=true");
    auto cl = Colorizer(ColorizerConfig.init).colorizeLine("\xff\xfe abc 12");
    assertWellFormed(cl);
    assert(cl.text[0 .. 3] == "\uFFFD");
}

unittest // configuration: disable roles, groups, custom keywords
{
    ColorizerConfig cfg;
    cfg.disable(Role.number);
    expectNone(tok("count 42", cfg), "number=");
    cfg.setGroup(RoleGroup.level, false);
    expectNone(tok("ERROR boom", cfg), "level-");
    ColorizerConfig kw;
    kw.keywords = [KeywordRule("deployed", Role.levelSuccess), KeywordRule("Rundock", Role.process, true)];
    expectAll(tok("service DEPLOYED by Rundock", kw), "level-success=DEPLOYED", "process=Rundock");
    expectNone(tok("rundock", kw), "process=");
}

unittest // colorizeText splits lines and keeps diff state
{
    auto lines = colorizeText("--- a/f\n+++ b/f\n+new\n");
    assert(lines.length == 3);
    assert(lines[2].spans.length == 1 && lines[2].spans[0].role == Role.diffAdd);
}
