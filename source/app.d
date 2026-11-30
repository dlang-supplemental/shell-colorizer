/++
 + shell-colorizer CLI: a stdin / file filter that writes muted ANSI color,
 + JSON spans, HTML spans, or the CSS token sheet.
 +/
module app;

import std.exception : ErrnoException;
import std.stdio;
import shellcolorizer;

private immutable helpText = `shell-colorizer - muted, contrast-safe colors for shell and log output

Usage:
  command | shell-colorizer [options]
  shell-colorizer [options] FILE...
  shell-colorizer --format css > tokens.css

Output:
  --format ansi|json|html|css   ansi (default): colored text for a terminal
                                json: one {"text","spans"} object per line
                                html: escaped lines with <span data-role>
                                css: --tok-<role> properties + hover reveal
  --theme dark|light            surface the ANSI colors are tuned for (default dark)
  --color-depth auto|truecolor|256
                                ANSI color depth (default auto)
  --no-color                    plain text, escape codes stripped (also NO_COLOR)

Palette:
  --mute-chroma K               chroma multiplier kC, 0..1 (default 0.42)
  --mute-lightness K            pull toward body text kL, 0..1 (default 0.55)
  --surface-bg HEX              background for --theme (e.g. #1c1714)
  --body-fg HEX                 body text for --theme (e.g. #e8ddd0)
  --light-bg HEX, --light-fg HEX, --dark-bg HEX, --dark-fg HEX
                                set both surfaces (json, html, css)

Tokenizer:
  --disable LIST                comma list of roles or groups to leave plain
                                (e.g. number,level or http-status)
  --diff auto|always|never      treat +/- lines as diff (default auto: after a header)
  --ansi mute|strip             mute upstream colors into the palette, or drop them
  --list-roles                  print role and group names

  -h, --help                    show this help
  --version                     print the version

Examples:
  dub build 2>&1 | shell-colorizer
  tail -f app.log | shell-colorizer --theme light
  shell-colorizer --format json build.log > build.spans.jsonl
`;

private int usageError(string msg)
{
    stderr.writeln("shell-colorizer: ", msg);
    stderr.writeln("Try 'shell-colorizer --help' for usage.");
    return 2;
}

version (Windows) private void enableWindowsConsole()
{
    import core.sys.windows.windows : GetStdHandle, GetConsoleMode, SetConsoleMode, SetConsoleOutputCP,
        STD_OUTPUT_HANDLE, DWORD;

    auto h = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD mode;
    if (GetConsoleMode(h, &mode))
        SetConsoleMode(h, mode | 0x0004); // ENABLE_VIRTUAL_TERMINAL_PROCESSING
    SetConsoleOutputCP(65001);
}

int main(string[] args)
{
    import std.getopt : getopt, GetOptException, config;
    import std.conv : ConvException;
    import std.algorithm.iteration : splitter;

    string theme = "dark";
    string format = "ansi";
    string depthName = "auto";
    bool noColor = false;
    double muteChroma = 0.42;
    double muteLightness = 0.55;
    string surfaceBg, bodyFg, lightBg, lightFg, darkBg, darkFg;
    string[] disable;
    string diffName = "auto";
    string ansiName = "mute";
    bool listRoles = false;
    bool showVersion = false;
    bool help = false;

    try
    {
        getopt(args, config.caseSensitive, config.bundling,
            "format", &format,
            "theme", &theme,
            "color-depth", &depthName,
            "no-color", &noColor,
            "mute-chroma", &muteChroma,
            "mute-lightness", &muteLightness,
            "surface-bg", &surfaceBg,
            "body-fg", &bodyFg,
            "light-bg", &lightBg,
            "light-fg", &lightFg,
            "dark-bg", &darkBg,
            "dark-fg", &darkFg,
            "disable", &disable,
            "diff", &diffName,
            "ansi", &ansiName,
            "list-roles", &listRoles,
            "version", &showVersion,
            "h|help", &help);
    }
    catch (GetOptException e)
        return usageError(e.msg);
    catch (ConvException e)
        return usageError(e.msg);

    if (help)
    {
        write(helpText);
        return 0;
    }
    if (showVersion)
    {
        writeln("shell-colorizer ", shellColorizerVersion);
        return 0;
    }
    if (listRoles)
    {
        writeln("Roles:");
        foreach (n; roleNames[1 .. $])
            writeln("  ", n);
        writeln("Groups:");
        foreach (i, n; roleGroupNames)
        {
            write("  ", n, ":");
            foreach (r; rolesInGroup(cast(RoleGroup) i))
                write(" ", roleName(r));
            writeln();
        }
        return 0;
    }

    if (format != "ansi" && format != "json" && format != "html" && format != "css")
        return usageError("--format must be ansi, json, html, or css (got '" ~ format ~ "')");
    if (theme != "dark" && theme != "light")
        return usageError("--theme must be dark or light (got '" ~ theme ~ "')");
    if (muteChroma < 0 || muteChroma > 1 || muteLightness < 0 || muteLightness > 1)
        return usageError("--mute-chroma and --mute-lightness must be between 0 and 1");

    ColorizerConfig cfg;
    cfg.mute.kC = muteChroma;
    cfg.mute.kL = muteLightness;
    switch (diffName)
    {
    case "auto":
        cfg.diff = DiffMode.auto_;
        break;
    case "always":
        cfg.diff = DiffMode.always;
        break;
    case "never":
        cfg.diff = DiffMode.never;
        break;
    default:
        return usageError("--diff must be auto, always, or never (got '" ~ diffName ~ "')");
    }
    switch (ansiName)
    {
    case "mute":
        cfg.ansi = AnsiHandling.mute;
        break;
    case "strip":
        cfg.ansi = AnsiHandling.strip;
        break;
    default:
        return usageError("--ansi must be mute or strip (got '" ~ ansiName ~ "')");
    }
    foreach (item; disable)
        foreach (sel; item.splitter(','))
        {
            if (sel.length == 0)
                continue;
            auto roles = parseRoleSelector(sel);
            if (roles.length == 0)
                return usageError("unknown role or group '" ~ sel ~ "' (see --list-roles)");
            cfg.setEnabled(roles, false);
        }

    Theme light = defaultLightTheme;
    Theme dark = defaultDarkTheme;
    try
    {
        if (lightBg.length)
            light.surfaceBg = Rgb.parse(lightBg);
        if (lightFg.length)
            light.bodyFg = Rgb.parse(lightFg);
        if (darkBg.length)
            dark.surfaceBg = Rgb.parse(darkBg);
        if (darkFg.length)
            dark.bodyFg = Rgb.parse(darkFg);
        Theme* active = theme == "light" ? &light : &dark;
        if (surfaceBg.length)
            active.surfaceBg = Rgb.parse(surfaceBg);
        if (bodyFg.length)
            active.bodyFg = Rgb.parse(bodyFg);
    }
    catch (Exception e)
        return usageError(e.msg);

    auto pair = buildPalettePair(cfg.mute, light, dark);

    if (format == "css")
    {
        write(renderCss(pair));
        return 0;
    }

    ColorDepth depth;
    switch (depthName)
    {
    case "auto":
        depth = detectColorDepthFromEnv();
        break;
    case "truecolor":
        depth = ColorDepth.truecolor;
        break;
    case "256":
        depth = ColorDepth.color256;
        break;
    default:
        return usageError("--color-depth must be auto, truecolor, or 256 (got '" ~ depthName ~ "')");
    }
    if (noColor)
        depth = ColorDepth.none;

    version (Windows)
        if (format == "ansi" && depth != ColorDepth.none)
            enableWindowsConsole();

    const Palette activePalette = theme == "light" ? pair.light : pair.dark;
    auto colorizer = Colorizer(cfg);
    int status = 0;

    void process(File f, bool flushEachLine)
    {
        foreach (line; f.byLine())
        {
            auto cl = colorizer.colorizeLine(line);
            if (format == "ansi")
                stdout.write(renderAnsi(cl, activePalette, depth), "\n");
            else if (format == "json")
                stdout.write(renderJson(cl, pair), "\n");
            else
                stdout.write(renderHtml(cl, pair), "\n");
            if (flushEachLine)
                stdout.flush();
        }
    }

    auto files = args[1 .. $];
    try
    {
        if (files.length == 0)
            process(stdin, true);
        foreach (path; files)
        {
            if (path == "-")
            {
                process(stdin, true);
                continue;
            }
            try
                process(File(path, "rb"), false);
            catch (ErrnoException e)
            {
                stderr.writeln("shell-colorizer: ", path, ": ", e.msg);
                status = 1;
            }
        }
    }
    catch (StdioException e)
    {
        // Downstream closed the pipe (for example `| head`): stop quietly.
        return status;
    }
    return status;
}
