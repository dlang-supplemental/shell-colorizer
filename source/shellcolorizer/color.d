/++
 + Color science used by the colorizer: sRGB, OKLab / OKLCH, sRGB gamut mapping,
 + WCAG 2.1 contrast ratio, APCA-W3 0.0.98G-4g lightness contrast, and the
 + xterm 16/256 color tables.
 +
 + Everything here is self-contained (Phobos only) and pure.
 +/
module shellcolorizer.color;

import std.math : pow, cbrt, sqrt, atan2, cos, sin, PI, fabs, floor;

@safe:

/// An 8-bit-per-channel sRGB color.
struct Rgb
{
    ubyte r;
    ubyte g;
    ubyte b;

    /// Lowercase `#rrggbb`.
    string toHex() const pure nothrow
    {
        static immutable digits = "0123456789abcdef";
        char[7] buf;
        buf[0] = '#';
        buf[1] = digits[r >> 4];
        buf[2] = digits[r & 15];
        buf[3] = digits[g >> 4];
        buf[4] = digits[g & 15];
        buf[5] = digits[b >> 4];
        buf[6] = digits[b & 15];
        return buf.idup;
    }

    /// Parses `#rgb`, `#rrggbb`, `rgb`, or `rrggbb`. Returns false on bad input.
    static bool tryParse(const(char)[] s, out Rgb result) pure nothrow @nogc
    {
        if (s.length && s[0] == '#')
            s = s[1 .. $];
        if (s.length == 3)
        {
            int[3] v;
            foreach (i; 0 .. 3)
            {
                v[i] = hexValue(s[i]);
                if (v[i] < 0)
                    return false;
            }
            result = Rgb(cast(ubyte)(v[0] * 17), cast(ubyte)(v[1] * 17), cast(ubyte)(v[2] * 17));
            return true;
        }
        if (s.length == 6)
        {
            int[6] v;
            foreach (i; 0 .. 6)
            {
                v[i] = hexValue(s[i]);
                if (v[i] < 0)
                    return false;
            }
            result = Rgb(cast(ubyte)(v[0] * 16 + v[1]), cast(ubyte)(v[2] * 16 + v[3]),
                cast(ubyte)(v[4] * 16 + v[5]));
            return true;
        }
        return false;
    }

    /// Like `tryParse` but throws on bad input.
    static Rgb parse(const(char)[] s) pure
    {
        Rgb c;
        if (!tryParse(s, c))
            throw new Exception("invalid color '" ~ s.idup ~ "' (expected #rrggbb)");
        return c;
    }
}

private int hexValue(char c) pure nothrow @nogc
{
    if (c >= '0' && c <= '9')
        return c - '0';
    if (c >= 'a' && c <= 'f')
        return c - 'a' + 10;
    if (c >= 'A' && c <= 'F')
        return c - 'A' + 10;
    return -1;
}

/// Linear-light sRGB, nominal range 0..1 (may fall outside when out of gamut).
struct LinearRgb
{
    double r;
    double g;
    double b;
}

/// OKLab (Ottosson 2020).
struct Oklab
{
    double L;
    double a;
    double b;
}

/// OKLCH: lightness 0..1, chroma >= 0, hue in degrees 0..360.
struct Oklch
{
    double L;
    double C;
    double h;
}

/// sRGB transfer function, encoded 0..1 to linear 0..1.
double srgbToLinear(double c) pure nothrow @nogc
{
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

/// Inverse sRGB transfer function, linear 0..1 to encoded 0..1.
double linearToSrgb(double c) pure nothrow @nogc
{
    return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055;
}

LinearRgb toLinear(Rgb c) pure nothrow @nogc
{
    return LinearRgb(srgbToLinear(c.r / 255.0), srgbToLinear(c.g / 255.0), srgbToLinear(c.b / 255.0));
}

Oklab toOklab(LinearRgb c) pure nothrow @nogc
{
    immutable l = cbrt(0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b);
    immutable m = cbrt(0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b);
    immutable s = cbrt(0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b);
    return Oklab(
        0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
        1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
        0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
}

Oklab toOklab(Rgb c) pure nothrow @nogc
{
    return toOklab(toLinear(c));
}

LinearRgb toLinear(Oklab c) pure nothrow @nogc
{
    immutable l_ = c.L + 0.3963377774 * c.a + 0.2158037573 * c.b;
    immutable m_ = c.L - 0.1055613458 * c.a - 0.0638541728 * c.b;
    immutable s_ = c.L - 0.0894841775 * c.a - 1.2914855480 * c.b;
    immutable l = l_ * l_ * l_;
    immutable m = m_ * m_ * m_;
    immutable s = s_ * s_ * s_;
    return LinearRgb(
        4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

Oklch toOklch(Oklab c) pure nothrow @nogc
{
    immutable C = sqrt(c.a * c.a + c.b * c.b);
    double h = C < 1e-9 ? 0.0 : atan2(c.b, c.a) * 180.0 / PI;
    if (h < 0)
        h += 360.0;
    return Oklch(c.L, C, h);
}

Oklch toOklch(Rgb c) pure nothrow @nogc
{
    return toOklch(toOklab(c));
}

Oklab toOklab(Oklch c) pure nothrow @nogc
{
    immutable hr = c.h * PI / 180.0;
    return Oklab(c.L, c.C * cos(hr), c.C * sin(hr));
}

/// True when every linear channel is inside 0..1 (with a tiny tolerance).
bool inGamut(LinearRgb c, double eps = 1e-7) pure nothrow @nogc
{
    return c.r >= -eps && c.r <= 1 + eps && c.g >= -eps && c.g <= 1 + eps && c.b >= -eps && c.b <= 1 + eps;
}

/// Clamps a linear color to 0..1, encodes it, and rounds to 8 bits.
Rgb quantize(LinearRgb c) pure nothrow @nogc
{
    static ubyte channel(double v) pure nothrow @nogc
    {
        if (v <= 0)
            return 0;
        if (v >= 1)
            return 255;
        return cast(ubyte) floor(linearToSrgb(v) * 255.0 + 0.5);
    }

    return Rgb(channel(c.r), channel(c.g), channel(c.b));
}

/++
 + Maps an OKLCH color into sRGB by holding lightness and hue fixed and
 + reducing chroma (bisection) until the color is inside the gamut.
 +/
Rgb gamutMap(Oklch c) pure nothrow @nogc
{
    if (c.L >= 1)
        return Rgb(255, 255, 255);
    if (c.L <= 0)
        return Rgb(0, 0, 0);
    auto lin = toLinear(toOklab(c));
    if (inGamut(lin))
        return quantize(lin);
    double lo = 0;
    double hi = c.C;
    foreach (_; 0 .. 32)
    {
        immutable mid = (lo + hi) / 2;
        if (inGamut(toLinear(toOklab(Oklch(c.L, mid, c.h)))))
            lo = mid;
        else
            hi = mid;
    }
    return quantize(toLinear(toOklab(Oklch(c.L, lo, c.h))));
}

/// WCAG 2.1 relative luminance.
double relativeLuminance(Rgb c) pure nothrow @nogc
{
    auto l = toLinear(c);
    return 0.2126 * l.r + 0.7152 * l.g + 0.0722 * l.b;
}

/// WCAG 2.1 contrast ratio, 1..21, symmetric.
double wcagContrast(Rgb a, Rgb b) pure nothrow @nogc
{
    double la = relativeLuminance(a);
    double lb = relativeLuminance(b);
    if (la < lb)
    {
        immutable t = la;
        la = lb;
        lb = t;
    }
    return (la + 0.05) / (lb + 0.05);
}

/// APCA screen luminance estimate (simple 2.4 exponent, APCA-W3 coefficients).
double apcaLuminance(Rgb c) pure nothrow @nogc
{
    return 0.2126729 * pow(c.r / 255.0, 2.4) + 0.7151522 * pow(c.g / 255.0, 2.4)
        + 0.0721750 * pow(c.b / 255.0, 2.4);
}

/++
 + APCA-W3 0.0.98G-4g lightness contrast (Lc) of `text` on `bg`.
 + Positive for dark text on a light background, negative for light text on
 + a dark background. Magnitude roughly 0..108.
 +/
double apcaContrast(Rgb text, Rgb bg) pure nothrow @nogc
{
    enum blkThrs = 0.022;
    enum blkClmp = 1.414;
    enum deltaYmin = 0.0005;
    enum scale = 1.14;
    enum loOffset = 0.027;
    enum loClip = 0.1;

    double yt = apcaLuminance(text);
    double yb = apcaLuminance(bg);
    if (yt < blkThrs)
        yt += pow(blkThrs - yt, blkClmp);
    if (yb < blkThrs)
        yb += pow(blkThrs - yb, blkClmp);
    if (fabs(yb - yt) < deltaYmin)
        return 0;

    double lc;
    if (yb > yt)
    {
        immutable sapc = (pow(yb, 0.56) - pow(yt, 0.57)) * scale;
        lc = sapc < loClip ? 0 : sapc - loOffset;
    }
    else
    {
        immutable sapc = (pow(yb, 0.65) - pow(yt, 0.62)) * scale;
        lc = sapc > -loClip ? 0 : sapc + loOffset;
    }
    return lc * 100.0;
}

/// Squared OKLab distance (perceptual).
double oklabDistanceSq(Rgb a, Rgb b) pure nothrow @nogc
{
    auto x = toOklab(a);
    auto y = toOklab(b);
    return (x.L - y.L) * (x.L - y.L) + (x.a - y.a) * (x.a - y.a) + (x.b - y.b) * (x.b - y.b);
}

private immutable Rgb[16] xterm16 = [
    Rgb(0x00, 0x00, 0x00), Rgb(0xcd, 0x00, 0x00), Rgb(0x00, 0xcd, 0x00), Rgb(0xcd, 0xcd, 0x00),
    Rgb(0x00, 0x00, 0xee), Rgb(0xcd, 0x00, 0xcd), Rgb(0x00, 0xcd, 0xcd), Rgb(0xe5, 0xe5, 0xe5),
    Rgb(0x7f, 0x7f, 0x7f), Rgb(0xff, 0x00, 0x00), Rgb(0x00, 0xff, 0x00), Rgb(0xff, 0xff, 0x00),
    Rgb(0x5c, 0x5c, 0xff), Rgb(0xff, 0x00, 0xff), Rgb(0x00, 0xff, 0xff), Rgb(0xff, 0xff, 0xff),
];

private immutable ubyte[6] cubeLevels = [0, 95, 135, 175, 215, 255];

/// The xterm 256-color palette entry for `index` (0..255; out of range clamps).
Rgb xtermColor(int index) pure nothrow @nogc
{
    if (index < 0)
        index = 0;
    if (index > 255)
        index = 255;
    if (index < 16)
        return xterm16[index];
    if (index < 232)
    {
        immutable i = index - 16;
        return Rgb(cubeLevels[i / 36], cubeLevels[(i / 6) % 6], cubeLevels[i % 6]);
    }
    immutable v = cast(ubyte)(8 + 10 * (index - 232));
    return Rgb(v, v, v);
}

/// Nearest xterm 256-color index (16..255) by OKLab distance.
int nearestXterm256(Rgb c) pure nothrow @nogc
{
    static int nearestLevel(ubyte v) pure nothrow @nogc
    {
        int best = 0;
        int bestD = int.max;
        foreach (i, lv; cubeLevels)
        {
            immutable d = (v - lv) * (v - lv);
            if (d < bestD)
            {
                bestD = d;
                best = cast(int) i;
            }
        }
        return best;
    }

    immutable ri = nearestLevel(c.r);
    immutable gi = nearestLevel(c.g);
    immutable bi = nearestLevel(c.b);
    immutable cubeIndex = 16 + 36 * ri + 6 * gi + bi;

    immutable avg = (c.r + c.g + c.b) / 3.0;
    immutable g = (avg - 8.0) / 10.0;
    long gray = g <= 0 ? 0 : cast(long) floor(g + 0.5);
    if (gray > 23)
        gray = 23;
    immutable grayIndex = cast(int)(232 + gray);

    return oklabDistanceSq(c, xtermColor(cubeIndex)) <= oklabDistanceSq(c, xtermColor(grayIndex))
        ? cubeIndex : grayIndex;
}

unittest // hex parse / format
{
    assert(Rgb.parse("#ff8800") == Rgb(255, 136, 0));
    assert(Rgb.parse("0a0B0c") == Rgb(10, 11, 12));
    assert(Rgb.parse("#fff") == Rgb(255, 255, 255));
    assert(Rgb(1, 171, 255).toHex() == "#01abff");
    Rgb dummy;
    assert(!Rgb.tryParse("#12345", dummy));
    assert(!Rgb.tryParse("zzzzzz", dummy));
}

unittest // OKLab reference values (Ottosson)
{
    auto white = toOklab(Rgb(255, 255, 255));
    assert(fabs(white.L - 1.0) < 1e-4 && fabs(white.a) < 1e-4 && fabs(white.b) < 1e-4);
    auto black = toOklab(Rgb(0, 0, 0));
    assert(fabs(black.L) < 1e-9);
    auto red = toOklch(Rgb(255, 0, 0));
    assert(fabs(red.L - 0.62796) < 1e-3);
    assert(fabs(red.C - 0.25768) < 1e-3);
    assert(fabs(red.h - 29.23) < 0.1);
    auto blue = toOklch(Rgb(0, 0, 255));
    assert(fabs(blue.L - 0.45201) < 1e-3);
    assert(fabs(blue.h - 264.05) < 0.1);
}

unittest // round trip through OKLCH is lossless at 8 bits
{
    foreach (c; [Rgb(0, 0, 0), Rgb(255, 255, 255), Rgb(18, 52, 86), Rgb(200, 30, 140), Rgb(1, 254, 128)])
        assert(gamutMap(toOklch(c)) == c);
}

unittest // gamut mapping keeps lightness and lands in gamut
{
    auto mapped = gamutMap(Oklch(0.7, 0.4, 145));
    assert(fabs(toOklch(mapped).L - 0.7) < 0.01);
    assert(gamutMap(Oklch(1.2, 0.1, 0)) == Rgb(255, 255, 255));
    assert(gamutMap(Oklch(-0.1, 0.1, 0)) == Rgb(0, 0, 0));
}

unittest // WCAG 2.1 reference values
{
    assert(fabs(wcagContrast(Rgb(0, 0, 0), Rgb(255, 255, 255)) - 21.0) < 1e-9);
    assert(fabs(wcagContrast(Rgb(255, 255, 255), Rgb(255, 255, 255)) - 1.0) < 1e-9);
    assert(fabs(wcagContrast(Rgb(0x77, 0x77, 0x77), Rgb(255, 255, 255)) - 4.478) < 0.01);
    assert(fabs(wcagContrast(Rgb(0x76, 0x76, 0x76), Rgb(255, 255, 255)) - 4.54) < 0.01);
}

unittest // APCA-W3 0.0.98G-4g reference values
{
    assert(fabs(apcaContrast(Rgb(0x88, 0x88, 0x88), Rgb(255, 255, 255)) - 63.06) < 0.1);
    assert(fabs(apcaContrast(Rgb(255, 255, 255), Rgb(0x88, 0x88, 0x88)) + 68.54) < 0.1);
    assert(fabs(apcaContrast(Rgb(0, 0, 0), Rgb(255, 255, 255)) - 106.04) < 0.1);
    assert(fabs(apcaContrast(Rgb(255, 255, 255), Rgb(0, 0, 0)) + 107.88) < 0.1);
    assert(apcaContrast(Rgb(100, 100, 100), Rgb(100, 100, 100)) == 0);
}

unittest // xterm tables
{
    assert(xtermColor(1) == Rgb(0xcd, 0, 0));
    assert(xtermColor(196) == Rgb(255, 0, 0));
    assert(xtermColor(232) == Rgb(8, 8, 8));
    assert(xtermColor(255) == Rgb(238, 238, 238));
    assert(nearestXterm256(Rgb(255, 0, 0)) == 196);
    assert(nearestXterm256(Rgb(128, 128, 128)) == 244);
}
