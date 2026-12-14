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
            raw.extend((22, 24, 28, 255))
        for x in range(w):
            i = x * bb
            raw.extend((rb[y][i], rb[y][i+1], rb[y][i+2], 255))
    def chunk(tag, data):
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", out_w, out_h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)

def mean_rgb_region(rows, bpp, x0, x1, y0, y1):
    rs = gs = bs = 0.0
    cnt = max(1, (x1 - x0) * (y1 - y0))
    for y in range(y0, y1):
        for x in range(x0, x1):
            i = x * bpp
            rs += rows[y][i]; gs += rows[y][i+1]; bs += rows[y][i+2]
    return rs / cnt, gs / cnt, bs / cnt

base = r"D:\LiquidTaskbar\artifacts\hover-tests\stage6.1\matrix"
scenarios = [
    "01-pure-black",
    "02-pure-white",
    "03-red-cyan-gradient",
    "04-checkerboard",
    "05-colour-blocks",
    "06-dark-text-app",
    "07-bright-text-app",
    "08-colourful-wallpaper",
    "09-video-media-bg",
    "10-normal-desktop",
]

for sc in scenarios:
    save_side_by_side(
        os.path.join(base, f"{sc}-compare-idle.png"),
        os.path.join(base, f"{sc}-canvas-idle.png"),
        os.path.join(base, f"{sc}-webgl-idle.png"),
    )
    save_side_by_side(
        os.path.join(base, f"{sc}-compare-hover.png"),
        os.path.join(base, f"{sc}-canvas-hover.png"),
        os.path.join(base, f"{sc}-webgl-hover.png"),
    )

print("=== Stage 6.1 Runtime Color Transmission & Luma Summary (Canvas vs WebGL) ===")
for sc in ["01-pure-black", "02-pure-white", "05-colour-blocks", "08-colourful-wallpaper", "10-normal-desktop"]:
    for mode in ["canvas", "webgl"]:
        w, h, bpp, rows = read_png_rgb(os.path.join(base, f"{sc}-{mode}-idle.png"))
        cx0, cx1 = max(20, w // 2 - 40), min(w - 20, w // 2 + 40)
        cy0, cy1 = max(20, h // 2 - 12), min(h - 20, h // 2 + 12)
        mr, mg, mb = mean_rgb_region(rows, bpp, cx0, cx1, cy0, cy1)
        luma = 0.2126 * mr + 0.7152 * mg + 0.0722 * mb
        print(f"  {sc:24s} [{mode:6s}]: centerRGB=({mr:5.1f},{mg:5.1f},{mb:5.1f}) luma={luma:5.1f}")
