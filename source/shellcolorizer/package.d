/++
 + shell-colorizer: muted, contrast-safe colorizer for shell and log output.
 +
 + ---
 + import shellcolorizer;
 +
 + auto pair = buildPalettePair();               // light + dark palettes
 + auto colorizer = Colorizer(ColorizerConfig.init);
 + auto line = colorizer.colorizeLine("2026-11-30T00:15:42Z ERROR disk full");
 + string ansi = renderAnsi(line, pair.dark, ColorDepth.truecolor);
 + string json = renderJson(line, pair);
 + ---
 +/
module shellcolorizer;

public import shellcolorizer.color;
public import shellcolorizer.palette;
public import shellcolorizer.render;
public import shellcolorizer.roles;
public import shellcolorizer.tokenizer;

/// Library version (kept in sync with `VERSION` and `dub.sdl`).
enum string shellColorizerVersion = "0.1.0";
