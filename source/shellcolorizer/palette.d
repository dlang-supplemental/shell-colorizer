/++
 + Mathematically muted, contrast-safe role palettes.
 +
 + Each role starts from a distinct OKLCH base `(L_r, C_r, H_r)` and is muted
 + toward the theme's body text:
 +
 + ---
 + L' = (1 - kL) * L_r + kL * L_text      (default kL = 0.55)
 + C' = kC * C_r                          (default kC = 0.42)
 + H' = H_r
 + ---
 +
 + The result is gamut-mapped to sRGB and then held to contrast floors on the
 + theme surface: WCAG 2.1 >= 4.5:1 for every role, plus APCA-W3 `|Lc| >= 60`
 + for primary roles and `|Lc| >= 45` for secondary roles. When the muted color
 + misses a floor, `L'` is walked away from the surface lightness until it
 + passes; if that still fails, the body text color is used.
 +/
module shellcolorizer.palette;

import std.math : fabs;
import shellcolorizer.color;
import shellcolorizer.roles;

@safe:

/// A surface: background plus body text color.
struct Theme
{
    string name;
    Rgb surfaceBg;
    Rgb bodyFg;
}

/// Default light surface (warm paper) and text.
enum Theme defaultLightTheme = Theme("light", Rgb(0xfb, 0xf9, 0xf5), Rgb(0x2b, 0x28, 0x24));

/// Default dark surface (warm charcoal) and text.
enum Theme defaultDarkTheme = Theme("dark", Rgb(0x17, 0x18, 0x1c), Rgb(0xd9, 0xd5, 0xcd));

/// Muting and contrast-floor parameters.
struct MuteParams
{
    /// Lightness pull toward body text, 0 (none) .. 1 (body text lightness).
    double kL = 0.55;
    /// Chroma multiplier, 0 (gray) .. 1 (full base chroma).
    double kC = 0.42;
    /// Minimum WCAG 2.1 contrast ratio for every role.
    double wcagFloor = 4.5;
    /// Minimum APCA `|Lc|` for primary roles (level-*, http-status-*, diff-*).
    double apcaPrimaryFloor = 60;
    /// Minimum APCA `|Lc|` for secondary roles.
    double apcaSecondaryFloor = 45;
    /// OKLCH lightness step used when walking away from the surface.
    double lightnessStep = 0.005;
}

/// How a role color was reached.
enum Resolution : ubyte
{
    /// Plain text / ANSI placeholder: the theme body color by definition.
    body,
    /// Muted color met every floor as-is.
    muted,
    /// Lightness was walked away from the surface to meet the floors.
    adjusted,
    /// Muted and adjusted colors failed; body text color used.
    bodyFallback,
    /// Even body text failed (degenerate theme); best of black/white used.
    extremeFallback,
}

/// A resolved role color with its measured contrast.
struct RoleColor
{
    Rgb rgb;
    Resolution resolution;
    /// WCAG 2.1 ratio against the surface.
    double wcag;
    /// APCA Lc against the surface (signed).
    double apca;
    /// The muted OKLCH target before gamut mapping and floor enforcement.
    Oklch target;
}

private immutable Oklch[roleCount] roleBases = [
    Oklch(0.00, 0.00, 0), // plain (body text)
    Oklch(0.70, 0.11, 250), // timestamp
    Oklch(0.72, 0.11, 200), // duration
    Oklch(0.72, 0.12, 165), // path
    Oklch(0.68, 0.14, 240), // url
    Oklch(0.70, 0.12, 305), // uuid
    Oklch(0.70, 0.12, 275), // ip
    Oklch(0.76, 0.13, 70), // number
    Oklch(0.70, 0.14, 330), // flag
    Oklch(0.74, 0.13, 135), // string
    Oklch(0.70, 0.15, 350), // keyword
    Oklch(0.72, 0.10, 215), // key
    Oklch(0.74, 0.08, 95), // value
    Oklch(0.68, 0.10, 285), // pointer
    Oklch(0.72, 0.10, 185), // process
    Oklch(0.68, 0.15, 295), // http-method
    Oklch(0.70, 0.17, 145), // http-status-2xx
    Oklch(0.70, 0.14, 235), // http-status-3xx
    Oklch(0.74, 0.16, 75), // http-status-4xx
    Oklch(0.64, 0.20, 27), // http-status-5xx
    Oklch(0.63, 0.22, 27), // level-error
    Oklch(0.76, 0.16, 75), // level-warn
    Oklch(0.70, 0.13, 240), // level-info
    Oklch(0.68, 0.12, 300), // level-debug
    Oklch(0.68, 0.06, 260), // level-trace
    Oklch(0.70, 0.17, 145), // level-success
    Oklch(0.70, 0.16, 145), // diff-add
    Oklch(0.64, 0.19, 25), // diff-del
    Oklch(0.68, 0.13, 285), // diff-hunk
    Oklch(0.00, 0.00, 0), // ansi (source color, muted per span)
];

/// The unmuted OKLCH base of `r`.
Oklch roleBase(Role r) pure nothrow @nogc
{
    return roleBases[r];
}

/// The APCA floor for a class under `p`.
double apcaFloorFor(FloorClass fc, in MuteParams p) pure nothrow @nogc
{
    return fc == FloorClass.primary ? p.apcaPrimaryFloor : p.apcaSecondaryFloor;
}

/// True when `fg` on `bg` meets both floors.
bool meetsFloors(Rgb fg, Rgb bg, double wcagFloor, double apcaFloor) pure nothrow @nogc
{
    return wcagContrast(fg, bg) >= wcagFloor && fabs(apcaContrast(fg, bg)) >= apcaFloor;
}

/// The muted OKLCH target of `base` on theme `t` (before gamut/floors).
Oklch muteTarget(Oklch base, in Theme t, in MuteParams p) pure nothrow @nogc
{
    immutable textL = toOklch(t.bodyFg).L;
    return Oklch((1 - p.kL) * base.L + p.kL * textL, p.kC * base.C, base.h);
}

/// Mutes `base` for theme `t` and enforces the contrast floors of `fc`.
RoleColor resolveColor(Oklch base, in Theme t, in MuteParams p, FloorClass fc) pure nothrow @nogc
{
    immutable target = muteTarget(base, t, p);
    immutable apcaFloor = apcaFloorFor(fc, p);
    immutable bg = t.surfaceBg;

    RoleColor make(Rgb c, Resolution r)
    {
        return RoleColor(c, r, wcagContrast(c, bg), apcaContrast(c, bg), target);
    }

    Rgb c = gamutMap(target);
    if (meetsFloors(c, bg, p.wcagFloor, apcaFloor))
        return make(c, Resolution.muted);

    immutable surfL = toOklch(bg).L;
    immutable textL = toOklch(t.bodyFg).L;
    immutable dir = textL >= surfL ? 1.0 : -1.0;
    immutable step = p.lightnessStep > 0 ? p.lightnessStep : 0.005;
    for (double L = target.L + dir * step; L >= 0 && L <= 1; L += dir * step)
    {
        c = gamutMap(Oklch(L, target.C, target.h));
        if (meetsFloors(c, bg, p.wcagFloor, apcaFloor))
            return make(c, Resolution.adjusted);
    }

    if (meetsFloors(t.bodyFg, bg, p.wcagFloor, apcaFloor))
        return make(t.bodyFg, Resolution.bodyFallback);

    immutable black = Rgb(0, 0, 0);
    immutable white = Rgb(255, 255, 255);
    return make(wcagContrast(black, bg) >= wcagContrast(white, bg) ? black : white,
        Resolution.extremeFallback);
}

/// A resolved palette for one theme.
struct Palette
{
    Theme theme;
    MuteParams params;
    RoleColor[roleCount] roles;

    /// The resolved color of `r`.
    Rgb color(Role r) const pure nothrow @nogc
    {
        return roles[r].rgb;
    }

    /// Mutes an upstream ANSI color into this theme (secondary floors).
    RoleColor muteSource(Rgb source) const pure nothrow @nogc
    {
        return resolveColor(toOklch(source), theme, params, FloorClass.secondary);
    }
}

/// Builds the palette of every role for theme `t`.
Palette buildPalette(in Theme t, in MuteParams p = MuteParams.init) pure nothrow
{
    Palette pal;
    pal.theme = t;
    pal.params = p;
    foreach (i; 0 .. roleCount)
    {
        immutable r = cast(Role) i;
        if (r == Role.plain || r == Role.ansi)
        {
            pal.roles[i] = RoleColor(t.bodyFg, Resolution.body, wcagContrast(t.bodyFg, t.surfaceBg),
                apcaContrast(t.bodyFg, t.surfaceBg), toOklch(t.bodyFg));
            continue;
        }
        pal.roles[i] = resolveColor(roleBase(r), t, p, floorClass(r));
    }
    return pal;
}

/// Light and dark palettes, precomputed together.
struct PalettePair
{
    Palette light;
    Palette dark;
}

/// Builds both palettes. Pass custom themes to match a host UI exactly.
PalettePair buildPalettePair(in MuteParams p = MuteParams.init, in Theme light = defaultLightTheme,
    in Theme dark = defaultDarkTheme) pure nothrow
{
    return PalettePair(buildPalette(light, p), buildPalette(dark, p));
}

version (unittest)
{
    private void assertFloors(in Palette pal)
    {
        foreach (i; 1 .. roleCount)
        {
            immutable r = cast(Role) i;
            if (r == Role.ansi)
                continue;
            auto rc = pal.roles[i];
            immutable apcaFloor = apcaFloorFor(floorClass(r), pal.params);
            assert(rc.wcag >= 4.5, pal.theme.name ~ " " ~ roleName(r) ~ " misses WCAG AA");
            assert(fabs(rc.apca) >= apcaFloor, pal.theme.name ~ " " ~ roleName(r) ~ " misses APCA floor");
            assert(rc.resolution == Resolution.muted || rc.resolution == Resolution.adjusted,
                pal.theme.name ~ " " ~ roleName(r) ~ " fell back");
            // Re-measure independently of the stored numbers.
            assert(wcagContrast(rc.rgb, pal.theme.surfaceBg) >= 4.5);
            assert(fabs(apcaContrast(rc.rgb, pal.theme.surfaceBg)) >= apcaFloor);
        }
    }
}

unittest // contrast floors: default light and dark surfaces
{
    auto pair = buildPalettePair();
    assertFloors(pair.light);
    assertFloors(pair.dark);
}

unittest // contrast floors: custom host surfaces (warm copper light/dark, cool, high contrast)
{
    immutable Theme[] themes = [
        Theme("copper-light", Rgb.parse("#faf6f1"), Rgb.parse("#2e2520")),
        Theme("copper-dark", Rgb.parse("#1c1714"), Rgb.parse("#e8ddd0")),
        Theme("slate-dark", Rgb.parse("#0f172a"), Rgb.parse("#e2e8f0")),
        Theme("white", Rgb.parse("#ffffff"), Rgb.parse("#000000")),
        Theme("black", Rgb.parse("#000000"), Rgb.parse("#ffffff")),
        Theme("sepia", Rgb.parse("#f4ecd8"), Rgb.parse("#3b3024")),
    ];
    foreach (t; themes)
        assertFloors(buildPalette(t));
}

unittest // contrast floors hold across the mute parameter space
{
    foreach (kL; [0.0, 0.3, 0.55, 0.8, 1.0])
        foreach (kC; [0.0, 0.42, 1.0])
        {
            MuteParams p;
            p.kL = kL;
            p.kC = kC;
            auto pair = buildPalettePair(p);
            assertFloors(pair.light);
            assertFloors(pair.dark);
        }
}

unittest // muted upstream ANSI colors meet secondary floors on both surfaces
{
    auto pair = buildPalettePair();
    foreach (idx; 0 .. 256)
    {
        foreach (pal; [pair.light, pair.dark])
        {
            auto rc = pal.muteSource(xtermColor(idx));
            assert(wcagContrast(rc.rgb, pal.theme.surfaceBg) >= 4.5);
            assert(fabs(apcaContrast(rc.rgb, pal.theme.surfaceBg)) >= 45);
        }
    }
}

unittest // muting math: L' = (1-kL)L_r + kL*L_text, C' = kC*C_r, H' = H_r
{
    MuteParams p;
    p.wcagFloor = 0;
    p.apcaPrimaryFloor = 0;
    p.apcaSecondaryFloor = 0;
    foreach (t; [defaultLightTheme, defaultDarkTheme])
    {
        immutable textL = toOklch(t.bodyFg).L;
        foreach (r; [Role.levelTrace, Role.key, Role.timestamp])
        {
            auto base = roleBase(r);
            auto rc = resolveColor(base, t, p, floorClass(r));
            assert(rc.resolution == Resolution.muted);
            assert(fabs(rc.target.L - ((1 - 0.55) * base.L + 0.55 * textL)) < 1e-12);
            assert(fabs(rc.target.C - 0.42 * base.C) < 1e-12);
            assert(rc.target.h == base.h);
            auto got = toOklch(rc.rgb);
            assert(fabs(got.L - rc.target.L) < 0.01);
            assert(fabs(got.C - rc.target.C) < 0.01);
        }
    }
}

unittest // muting reduces chroma relative to the base
{
    auto pal = buildPalette(defaultDarkTheme);
    foreach (r; [Role.levelError, Role.url, Role.string_, Role.number])
        assert(toOklch(pal.color(r)).C < roleBase(r).C);
}

unittest // degenerate theme falls back instead of looping forever
{
    auto t = Theme("mud", Rgb.parse("#777777"), Rgb.parse("#808080"));
    auto pal = buildPalette(t);
    assert(pal.roles[Role.levelError].resolution != Resolution.muted);
}
