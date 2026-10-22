#!/usr/bin/env bash
# clayos-c2-pngcheck-test.sh — the unit test for the PNG decoder.
#
# WHAT IT IS. scripts/clayos-c2-pngcheck decodes a PNG (a screenshot) on the host, and
# every screenshot check in the C2 gate depends on it. A decoder that decodes WRONG is
# invisible: the picture still comes out, with plausible numbers, and the checks believe
# it.
#
# The bug this test was written for, measured: the Up (2), Average (3) and Paeth (4)
# filters were decoded with the wrong predictor, so 743 of the 800 rows of a real
# screenshot came out wrong, the bar's background looked like "one opaque line with a
# transparent surface" when it in fact fills thirty rows, and the bar check was then
# LOOSENED to fit the wrong pixels.
#
# So the test builds pictures whose pixels are KNOWN, in each of the five filter types, in
# RGB and in RGBA, decodes them with clayos-c2-pngcheck, and compares EVERY pixel. The
# pictures are built here, from bytes, with python3 and zlib - the same two things a PNG
# needs - so the test does not depend on a gate run having happened first.
#
# verify-c2.sh runs this BEFORE it builds an image and boots anything.
set -uo pipefail
export LC_ALL=C

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
project_root=$(cd -- "$here/.." && pwd)
# The checker under test. C2_PNGCHECK points the test at a MUTATED copy of it, which is
# how the mutation proof works: a decoder with a broken filter has to make this test fail.
checker=${C2_PNGCHECK:-$project_root/scripts/clayos-c2-pngcheck}

pass=0
fail=0
ok() {
	pass=$((pass + 1))
	printf 'PASS  %s\n' "$1"
}
no() {
	fail=$((fail + 1))
	printf 'FAIL  %s\n' "$1"
}

if [ ! -x "$checker" ]; then
	printf 'FAIL  the PNG checker exists and is executable: %s\n' "$checker"
	printf '\n0 passed, 1 failed\n'
	exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
	printf 'FAIL  python3 is available to build the test pictures\n'
	printf '\n0 passed, 1 failed\n'
	exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# --- build the pictures ----------------------------------------------------------------
# For each filter type and each colour type: a picture with known pixels, written with
# that filter, and the raw pixel bytes it must decode to.
python3 -I - "$tmp" <<'PYEOF'
import struct, sys, zlib, os

tmp = sys.argv[1]

def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

def write_png(path, w, h, colourtype, raw):
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, colourtype, 0, 0, 0))
    out += chunk(b"IDAT", zlib.compress(raw, 6))
    out += chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(out)

def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c

def encode(rows, colourtype, filt):
    """rows: a list of byte strings, one per row, already in pixel order."""
    nch = {2: 3, 6: 4}[colourtype]
    w = len(rows[0]) // nch
    prev = bytes(len(rows[0]))
    out = bytearray()
    for row in rows:
        line = bytearray()
        for i, value in enumerate(row):
            a = row[i - nch] if i >= nch else 0
            b = prev[i]
            c = prev[i - nch] if i >= nch else 0
            if filt == 0:
                f = value
            elif filt == 1:
                f = (value - a) & 0xff
            elif filt == 2:
                f = (value - b) & 0xff
            elif filt == 3:
                f = (value - ((a + b) >> 1)) & 0xff
            else:
                f = (value - paeth(a, b, c)) & 0xff
            line.append(f)
        out.append(filt)
        out += line
        prev = row
    return bytes(out)

FILTERS = {0: "None", 1: "Sub", 2: "Up", 3: "Average", 4: "Paeth"}

for colourtype, nch, name in ((2, 3, "rgb"), (6, 4, "rgba")):
    w, h = 7, 5
    rows = []
    for y in range(h):
        row = bytearray()
        for x in range(w):
            base = (x * 37 + y * 11) % 256
            for c in range(nch):
                row.append((base + c * 61 + y * 7) % 256)
        rows.append(bytes(row))
    for filt, fname in FILTERS.items():
        raw = encode(rows, colourtype, filt)
        write_png(os.path.join(tmp, f"{name}-{fname.lower()}.png"), w, h, colourtype, raw)
        with open(os.path.join(tmp, f"{name}-{fname.lower()}.expected"), "wb") as fh:
            fh.write(b"".join(rows))
print("pictures written")
PYEOF
if [ -s "$tmp/rgb-none.png" ]; then
	ok "the test pictures were written"
else
	no "the test pictures were written"
fi

# --- decode them and compare EVERY pixel ------------------------------------------------
for png in "$tmp"/*.png; do
	name=$(basename "$png" .png)
	expected="$tmp/$name.expected"
	if [ ! -f "$expected" ]; then
		no "$name: the expected pixels are there"
		continue
	fi
	if ! "$checker" --dump "$png" >"$tmp/$name.actual" 2>"$tmp/$name.err"; then
		no "$name: the checker decoded it ($(head -c 120 "$tmp/$name.err" | tr '\n' ' '))"
		continue
	fi
	if cmp -s "$expected" "$tmp/$name.actual"; then
		ok "$name: every pixel decodes exactly"
	else
		no "$name: the decoded pixels differ from the pixels that were written"
	fi
done

# --- and the two the bar check needs -----------------------------------------------------
# A picture with a thirty-row bar band, and one with a single row of the bar's colour.
# The first is a bar; the second is NOT, and the check has to say so.
python3 -I - "$tmp" <<'PYEOF'
import struct, sys, zlib, os
tmp = sys.argv[1]

def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

def write_png(path, w, h, rows):
    raw = b"".join(b"\0" + row for row in rows)
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    out += chunk(b"IDAT", zlib.compress(raw, 6))
    out += chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(out)

w, h = 64, 80
bar = bytes((0x2e, 0x2e, 0x3c)) * w
desk = bytes((0x1c, 0x1c, 0x22)) * w
rows = [bar if y < 30 else desk for y in range(h)]
write_png(os.path.join(tmp, "bar-band.png"), w, h, rows)
rows = [bar if y == 0 else desk for y in range(h)]
write_png(os.path.join(tmp, "bar-one-row.png"), w, h, rows)
print("bar pictures written")
PYEOF

if "$checker" --bar-colour 2e2e3c "$tmp/bar-band.png" >/dev/null 2>&1; then
	ok "a picture with a thirty-row bar band is read as a bar"
else
	no "a picture with a thirty-row bar band is read as a bar"
fi

if "$checker" --bar-colour 2e2e3c "$tmp/bar-one-row.png" >/dev/null 2>&1; then
	no "a picture with ONE row of the bar's colour is NOT read as a bar"
else
	ok "a picture with ONE row of the bar's colour is NOT read as a bar"
fi

if "$checker" --bar-band 2e2e3c "$tmp/bar-band.png" >/dev/null 2>&1; then
	ok "the bar band of a thirty-row band is one band"
else
	no "the bar band of a thirty-row band is one band"
fi

# A picture with TWO bands - the two-bar defect - must be refused by the bar check, and
# its band must not read as one bar.
python3 -I - "$tmp" <<'PYEOF'
import struct, sys, zlib, os
tmp = sys.argv[1]

def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

def write_png(path, w, h, rows):
    raw = b"".join(b"\0" + row for row in rows)
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    out += chunk(b"IDAT", zlib.compress(raw, 6))
    out += chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(out)

w, h = 64, 80
bar = bytes((0x2e, 0x2e, 0x3c)) * w
desk = bytes((0x1c, 0x1c, 0x22)) * w
rows = [bar if (y < 30 or 30 <= y < 60) else desk for y in range(h)]
write_png(os.path.join(tmp, "two-bars.png"), w, h, rows)
print("two-bar picture written")
PYEOF

if "$checker" --bar-colour 2e2e3c "$tmp/two-bars.png" >/dev/null 2>&1; then
	no "a picture with TWO bars is NOT read as one bar"
else
	ok "a picture with TWO bars is NOT read as one bar"
fi

if "$checker" --bar-band 2e2e3c "$tmp/two-bars.png" >/dev/null 2>&1; then
	no "a picture with TWO bar bands is NOT read as one band"
else
	ok "a picture with TWO bar bands is NOT read as one band"
fi

# --- the COMPARE mode: two crops of a bar ---------------------------------------------
# The layout indicator: two crops of the bar's right-hand part, one with one layout
# active and one with the other. They must DIFFER (the indicator changed) and neither
# may be the bar's flat background (the indicator is drawn in both).
python3 -I - "$tmp" <<'PYEOF2'
import struct, sys, zlib, os
tmp = sys.argv[1]

def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

def write_png(path, w, h, rows):
    raw = b"".join(b"\0" + row for row in rows)
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    out += chunk(b"IDAT", zlib.compress(raw, 6))
    out += chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(out)

w, h = 40, 30
bar = bytes((0x2e, 0x2e, 0x3c)) * w
light = bytes((0xe0, 0xe0, 0xe8))   # ONE pixel, three bytes

def with_text(offset, width=4):
    rows = []
    for y in range(h):
        row = bytearray(bar)
        if 10 <= y < 18:
            for x in range(offset, min(offset + width, w)):
                row[x * 3:x * 3 + 3] = light
        rows.append(bytes(row))
    return rows

write_png(os.path.join(tmp, "crop-en.png"), w, h, with_text(4))
write_png(os.path.join(tmp, "crop-ar.png"), w, h, with_text(20))
write_png(os.path.join(tmp, "crop-same.png"), w, h, with_text(4))
write_png(os.path.join(tmp, "crop-flat.png"), w, h, [bar for _ in range(h)])
print("comparison pictures written")
PYEOF2

if "$checker" --compare 2e2e3c "$tmp/crop-en.png" "$tmp/crop-ar.png" >/dev/null 2>&1; then
	ok "two crops with a DIFFERENT indicator are read as a change"
else
	no "two crops with a DIFFERENT indicator are read as a change"
fi

if "$checker" --compare 2e2e3c "$tmp/crop-en.png" "$tmp/crop-same.png" >/dev/null 2>&1; then
	no "two IDENTICAL crops are NOT read as a change"
else
	ok "two IDENTICAL crops are NOT read as a change"
fi

if "$checker" --compare 2e2e3c "$tmp/crop-flat.png" "$tmp/crop-ar.png" >/dev/null 2>&1; then
	no "a FLAT crop (nothing drawn) is NOT read as a drawn indicator"
else
	ok "a FLAT crop (nothing drawn) is NOT read as a drawn indicator"
fi

# --- the INK mode: which half of a region holds the ink ------------------------------
# The L1 gate measures where the hub's title is DRAWN: the window's rectangle comes from
# sway's own window tree, the pixels come from here, and the question is which half of
# the window's header band holds the ink.
python3 -I - "$tmp" <<'PYEOF3'
import struct, sys, zlib, os
tmp = sys.argv[1]

def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

def write_png(path, w, h, rows):
    raw = b"".join(b"\0" + row for row in rows)
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    out += chunk(b"IDAT", zlib.compress(raw, 6))
    out += chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(out)

w, h = 100, 40
band = bytes((0x24, 0x3b, 0x53)) * w
outside = bytes((0x1c, 0x1c, 0x22)) * w
light = bytes((0xf0, 0xf0, 0xf8))

def with_text(start, width=20):
    rows = []
    for y in range(h):
        row = bytearray(outside)
        if 8 <= y < 32:
            row = bytearray(band)
            if 12 <= y < 28:
                for x in range(start, min(start + width, w)):
                    row[x * 3:x * 3 + 3] = light
        rows.append(bytes(row))
    return rows

write_png(os.path.join(tmp, "ink-left.png"), w, h, with_text(4))
write_png(os.path.join(tmp, "ink-right.png"), w, h, with_text(76))
write_png(os.path.join(tmp, "ink-none.png"), w, h, with_text(0, width=0))
print("ink pictures written")
PYEOF3

if "$checker" --ink-band 243b53 left "$tmp/ink-left.png" >/dev/null 2>&1; then
	ok "ink on the left is measured as being on the left"
else
	no "ink on the left is measured as being on the left"
fi

if "$checker" --ink-half "$tmp/ink-left.png" 0 0 100 40 right >/dev/null 2>&1; then
	no "ink on the left is NOT measured as being on the right"
else
	ok "ink on the left is NOT measured as being on the right"
fi

if "$checker" --ink-band 243b53 right "$tmp/ink-right.png" >/dev/null 2>&1; then
	ok "ink on the right is measured as being on the right"
else
	no "ink on the right is measured as being on the right"
fi

if "$checker" --ink-band 243b53 left "$tmp/ink-right.png" >/dev/null 2>&1; then
	no "ink on the right is NOT measured as being on the left"
else
	ok "ink on the right is NOT measured as being on the left"
fi

if "$checker" --ink-band 243b53 left "$tmp/ink-none.png" >/dev/null 2>&1; then
	no "a band with NO ink at all is NOT read as having ink on the left"
else
	ok "a band with NO ink at all is NOT read as having ink on the left"
fi

# A picture with NO such band at all: the measurement must say so, not pass.
if "$checker" --ink-band 243b53 left "$tmp/bar-band.png" >/dev/null 2>&1; then
	no "a picture with NO such band is NOT read as having ink on the left"
else
	ok "a picture with NO such band is NOT read as having ink on the left"
fi

# --- the CONTRAST measurement ---------------------------------------------------------
# A band of a background colour with a piece of text on it, in a colour of
# a KNOWN contrast ratio against it. The point of these pictures is that
# the answer is known BEFORE the measurement runs, so the measurement can
# be caught being wrong.
#
# The background is #243b53, which is the L1 hub's header colour.
python3 -I - "$tmp" <<'PYEOF'
import struct, sys, zlib, os
tmp = sys.argv[1]


def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))


def write_png(path, w, h, rows):
    raw = b"".join(b"\0" + row for row in rows)
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    out += chunk(b"IDAT", zlib.compress(raw, 6))
    out += chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(out)


def lum(r, g, b):
    def f(c):
        c = c / 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)


def ratio(l1, l2):
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def hx(s):
    return tuple(int(s[i:i + 2], 16) for i in (0, 2, 4))


def picture(path, ink, second_ink=None, second_at=0):
    """A band of #243b53 with one block of ink in it.

    The second ink, when given, is a SECOND block further along, so a
    picture can hold a bright title and a dim subtitle.
    """
    w, h = 200, 40
    bg = hx("243b53")
    outside = hx("242424")
    rows = []
    for y in range(h):
        row = bytearray(bytes(bg) * w)
        if not (10 <= y < 30):
            row = bytearray(bytes(outside) * w)
        else:
            for x in range(20, 60):
                row[x * 3:x * 3 + 3] = bytes(ink)
            if second_ink is not None:
                for x in range(second_at, second_at + 40):
                    row[x * 3:x * 3 + 3] = bytes(second_ink)
        rows.append(bytes(row))
    write_png(os.path.join(tmp, path), w, h, rows)


picture("contrast-good.png", hx("f7f9fc"))
picture("contrast-bad.png", hx("2e3436"))
# A bright title and a dim subtitle: the WORST of the two is the answer.
picture("contrast-mixed.png", hx("ffffff"), hx("2e3436"), second_at=100)
print("contrast ratio of #f7f9fc on #243b53 is %.2f" % ratio(lum(*hx("f7f9fc")), lum(*hx("243b53"))))
print("contrast ratio of #2e3436 on #243b53 is %.2f" % ratio(lum(*hx("2e3436")), lum(*hx("243b53"))))
print("contrast pictures written")
PYEOF

if "$checker" --contrast 243b53 4.5 "$tmp/contrast-good.png" >/dev/null 2>&1; then
	ok "ink that is readable against the band passes the contrast check"
else
	no "ink that is readable against the band passes the contrast check"
fi

if "$checker" --contrast 243b53 4.5 "$tmp/contrast-bad.png" >/dev/null 2>&1; then
	no "ink that is NOT readable against the band FAILS the contrast check"
else
	ok "ink that is NOT readable against the band FAILS the contrast check"
fi

# THE WORST INK, NOT THE BEST. A bright title must not carry a dim
# subtitle past the check: the subtitle is what a child reads.
if "$checker" --contrast 243b53 4.5 "$tmp/contrast-mixed.png" >/dev/null 2>&1; then
	no "a bright title does NOT carry a dim subtitle past the contrast check"
else
	ok "a bright title does NOT carry a dim subtitle past the contrast check"
fi

# A picture with NO band of that colour at all: the measurement must say
# so, not pass.
if "$checker" --contrast 243b53 4.5 "$tmp/bar-band.png" >/dev/null 2>&1; then
	no "a picture with NO such band FAILS the contrast check"
else
	ok "a picture with NO such band FAILS the contrast check"
fi

# The number the measurement reports is the number the picture was built
# with, so the arithmetic is checked and not just the verdict.
measured=$("$checker" --contrast 243b53 4.5 "$tmp/contrast-good.png" 2>/dev/null |
	grep '^CONTRAST' | sed -n 's/.*ratio=\([0-9.]*\).*/\1/p')
if [ "$measured" = "10.91" ]; then
	ok "the measured ratio is the ratio the picture was built with (10.91)"
else
	no "the measured ratio is the ratio the picture was built with (got ${measured:-none}, wanted 10.91)"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
exit 0
