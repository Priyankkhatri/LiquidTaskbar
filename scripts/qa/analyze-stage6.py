import os
import struct
import zlib

def read_png_rgb(path):
    with open(path, "rb") as f:
        data = f.read()
    pos = 8
    w = h = color_type = 0
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack("!I", data[pos:pos+4])[0]
        tag = data[pos+4:pos+8]
        chunk = data[pos+8:pos+8+length]
        pos += 12 + length
        if tag == b"IHDR":
            w, h, _, color_type = struct.unpack("!IIBB", chunk[:10])
        elif tag == b"IDAT":
            idat.extend(chunk)
        elif tag == b"IEND":
            break
    raw = zlib.decompress(bytes(idat))
    bpp = 4 if color_type == 6 else 3
    stride = w * bpp + 1
    rows = []
    prev = bytearray(w * bpp)
    for y in range(h):
        ftype = raw[y * stride]
        row = bytearray(raw[y * stride + 1 : (y + 1) * stride])
        if ftype == 1:
            for i in range(bpp, len(row)): row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(len(row)): row[i] = (row[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(len(row)):
                a = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(len(row)):
                a = row[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + pr) & 0xFF
        rows.append(row)
        prev = row
    return w, h, bpp, rows

def save_diff_png(path, w, h, bpp_a, rows_a, bpp_b, rows_b):
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            ia, ib = x * bpp_a, x * bpp_b
            dr = min(255, abs(rows_a[y][ia] - rows_b[y][ib]) * 2)
            dg = min(255, abs(rows_a[y][ia+1] - rows_b[y][ib+1]) * 2)
            db = min(255, abs(rows_a[y][ia+2] - rows_b[y][ib+2]) * 2)
            raw.extend((dr, dg, db, 255))
    def chunk(tag, data):
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)

def save_side_by_side(path, path_a, path_b):
    w, h, ba, ra = read_png_rgb(path_a)
    _, _, bb, rb = read_png_rgb(path_b)
    gap = 12
    out_w, out_h = w * 2 + gap, h
    raw = bytearray()
    for y in range(out_h):
        raw.append(0)
        for x in range(w):
            i = x * ba
            raw.extend((ra[y][i], ra[y][i+1], ra[y][i+2], 255))
        for _ in range(gap):
            raw.extend((24, 24, 28, 255))
        for x in range(w):
            i = x * bb
            raw.extend((rb[y][i], rb[y][i+1], rb[y][i+2], 255))
    def chunk(tag, data):
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", out_w, out_h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)

def x_profile(rows, bpp, y0, y1, x0, x1):
    cnt = max(1, y1 - y0)
    return [sum(0.2126*rows[y][x*bpp] + 0.7152*rows[y][x*bpp+1] + 0.0722*rows[y][x*bpp+2] for y in range(y0, y1))/cnt for x in range(x0, x1)]

def y_profile(rows, bpp, y0, y1, x0, x1):
    cnt = max(1, x1 - x0)
    return [sum(0.2126*rows[y][x*bpp] + 0.7152*rows[y][x*bpp+1] + 0.0722*rows[y][x*bpp+2] for x in range(x0, x1))/cnt for y in range(y0, y1)]

def best_shift(ref, cur, max_shift=14):
    n = len(ref)
    if n <= 2 * max_shift + 2:
        return 0, 0.0
    best_d, best_c = 0, -1e18
    ma, mb = sum(ref)/n, sum(cur)/n
    for d in range(-max_shift, max_shift + 1):
        num = da = db = 0.0
        for i in range(max_shift, n - max_shift):
            a, b = ref[i] - ma, cur[i + d] - mb
            num += a * b; da += a * a; db += b * b
        c = num / ((da * db) ** 0.5 + 1e-9)
        if c > best_c:
            best_c, best_d = c, d
    return best_d, best_c

base = r"D:\LiquidTaskbar\artifacts\hover-tests\stage6"
for sc in ["04-vertical-lines", "05-horizontal-lines", "06-checkerboard", "07-colour-blocks"]:
    w, h, ba, ra = read_png_rgb(os.path.join(base, f"{sc}-no-dock.png"))
    for mode in ["canvas", "webgl"]:
        _, _, bm, rm = read_png_rgb(os.path.join(base, f"{sc}-{mode}-idle.png"))
        save_diff_png(os.path.join(base, f"{sc}-{mode}-diff.png"), w, h, ba, ra, bm, rm)

for sc in ["01-pure-black","02-pure-white","03-red-cyan-gradient","04-vertical-lines","05-horizontal-lines","06-checkerboard","07-colour-blocks","08-dark-text-app","09-bright-text-app","10-colourful-wallpaper"]:
    save_side_by_side(
        os.path.join(base, f"{sc}-compare.png"),
        os.path.join(base, f"{sc}-canvas-idle.png"),
        os.path.join(base, f"{sc}-webgl-idle.png"),
    )

print("=== Stage 6 Side-by-Side Optical Displacement (Canvas vs WebGL) ===")
vw, vh, va, v_ref = read_png_rgb(os.path.join(base, "04-vertical-lines-no-dock.png"))
hw, hh, ha, h_ref = read_png_rgb(os.path.join(base, "05-horizontal-lines-no-dock.png"))
print(f"Image dims: {vw}x{vh}")

# Compute dock interior bounds (capture pads 14px left, 16px top, 14px right, 10px bottom)
dock_l, dock_t, dock_r, dock_b = 14, 16, vw - 14, vh - 10
mid_x = (dock_l + dock_r) // 2
zones = [
    ("Central Surface", max(dock_l + 60, mid_x - 35), min(dock_r - 60, mid_x + 35), dock_t + 18, dock_b - 18),
    ("Top Meniscus",    max(dock_l + 60, mid_x - 75), min(dock_r - 60, mid_x + 75), dock_t + 2,  dock_t + 8),
    ("Bottom Meniscus", max(dock_l + 60, mid_x - 75), min(dock_r - 60, mid_x + 75), dock_b - 8,  dock_b - 2),
    ("Left Cap",        dock_l + 6,  dock_l + 62, dock_t + 16, dock_b - 16),
    ("Right Cap",       dock_r - 62, dock_r - 6,  dock_t + 16, dock_b - 16),
]
for mode in ["canvas", "webgl"]:
    print(f"\n[{mode.upper()}] Horizontal Feature Shift (04-vertical-lines):")
    _, _, vb, v_doc = read_png_rgb(os.path.join(base, f"04-vertical-lines-{mode}-idle.png"))
    for name, x0, x1, y0, y1 in zones:
        vr, vd = x_profile(v_ref, va, y0, y1, x0, x1), x_profile(v_doc, vb, y0, y1, x0, x1)
        dx, cx = best_shift(vr, vd, 14)
        cr, cd = max(vr)-min(vr), max(vd)-min(vd)
        print(f"  {name} (x={x0}..{x1},y={y0}..{y1}): dx={dx:+d}px (corr={cx:.3f}), contrast_ret={(cd/max(1.0,cr))*100:.1f}%")

    print(f"[{mode.upper()}] Vertical Meniscus Shift (05-horizontal-lines):")
    _, _, hb, h_doc = read_png_rgb(os.path.join(base, f"05-horizontal-lines-{mode}-idle.png"))
    cx0, cx1 = max(dock_l + 60, mid_x - 35), min(dock_r - 60, mid_x + 35)
    for name, x0, x1, y0, y1 in [
        ("Center Band",     cx0, cx1, dock_t + 10, dock_b - 10),
        ("Top Meniscus",    cx0, cx1, dock_t,      dock_t + 18),
        ("Bottom Meniscus", cx0, cx1, dock_b - 18, dock_b),
    ]:
        hr, hd = y_profile(h_ref, ha, y0, y1, x0, x1), y_profile(h_doc, hb, y0, y1, x0, x1)
        dy, cy = best_shift(hr, hd, 8)
        cr, cd = max(hr)-min(hr), max(hd)-min(hd)
        print(f"  {name} (y={y0}..{y1}): dy={dy:+d}px (corr={cy:.3f}), contrast_ret={(cd/max(1.0,cr))*100:.1f}%")
