# shell-colorizer

Muted, contrast-safe colorizer for shell and log output, for D.

**DUB:** [shell-colorizer](https://code.dlang.org/packages/shell-colorizer) · **Repo:** [dlang-supplemental/shell-colorizer](https://github.com/dlang-supplemental/shell-colorizer)

A line-oriented tokenizer (timestamps, levels, paths, URLs, IPs, UUIDs, HTTP, key=value, diffs, upstream ANSI) plus mathematically muted OKLCH palettes that always meet WCAG AA and APCA floors on light and dark surfaces. Renders ANSI, JSON spans, HTML, or CSS tokens.

```sh
dub build 2>&1 | shell-colorizer
```

```d
import shellcolorizer;

auto pair = buildPalettePair();
auto line = Colorizer(ColorizerConfig.init).colorizeLine("2026-11-30T00:15:42Z ERROR disk full");
string json = renderJson(line, pair);
```

Full docs: see [README.adoc](README.adoc). MIT licensed.
