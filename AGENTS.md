# Agent notes — shell-colorizer

Project facts for agents. Workstation/env facts live only in `$CODE_ROOT/MEMORIES.md`.

- DUB package name is `shell-colorizer`; GitHub repo is `dlang-supplemental/shell-colorizer`
- Say "colorizer" / "colorize" in code, CLI, and docs — never "highlighter" (it tints text; it does not paint a background marker)
- Clean-room feature parity with tailspin (`bensadeh/tailspin`) plus host extras; spec-for-spec only — do not copy or translate its implementation
- Pure Phobos, zero dependencies: OKLab/OKLCH, gamut mapping, WCAG 2.1, and APCA-W3 0.0.98G-4g live in `source/shellcolorizer/color.d`
- Contrast floors are a hard guarantee: every role meets WCAG 4.5:1 and APCA `|Lc|` 60 (primary) / 45 (secondary) on both surfaces; `dub test` enforces this
- Role names (`roleNames`) are a public contract: JSON `role`, CSS `--tok-<role>`, and `data-role`. Add roles at the end; never rename
- JSON span offsets: `start`/`end` are UTF-8 bytes, `start16`/`end16` are UTF-16 units for JavaScript hosts
- First consumer: DevCentr Rundock (hover-only reveal via `renderCss` / JSON spans)
- DUB configurations: `cli` (default, executable), `library`, `unittest`
- Categories: `library.tui`, `library.development.parsing`
- Publish via sibling `dub-publish` / `dubx`
