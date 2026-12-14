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

def save_vertical_compare(out_path, paths):
    imgs = [read_png_rgb(p) for p in paths]
    w, h = imgs[0][0], imgs[0][1]
    pad = 8
    out_h = h * len(imgs) + pad * (len(imgs) - 1)
    raw = bytearray()
    for idx, (iw, ih, bpp, rows) in enumerate(imgs):
        for y in range(h):
            raw.append(0)
            for x in range(w):
                i = x * bpp
                raw.extend((rows[y][i], rows[y][i+1], rows[y][i+2], 255))
        if idx < len(imgs) - 1:
            for _ in range(pad):
                raw.append(0)
                raw.extend(b"\x16\x18\x1c\xff" * w)
    def chunk(tag, data):
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", w, out_h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    with open(out_path, "wb") as f:
        f.write(png)

def mean_max_luma(rows, bpp, x0, x1, y0, y1):
    vals = []
    for y in range(y0, y1):
        for x in range(x0, x1):
            i = x * bpp
            vals.append(0.2126*rows[y][i] + 0.7152*rows[y][i+1] + 0.0722*rows[y][i+2])
    return sum(vals)/max(1, len(vals)), max(vals)

base = r"D:\LiquidTaskbar\artifacts\hover-tests\stage6.2"
scenarios = [
    "01-pure-black",
    "02-pure-white",
    "03-colourful-gradient",
    "04-checkerboard",
    "05-colour-blocks",
    "06-dark-text-app",
    "07-bright-text-app",
    "08-colourful-wallpaper",
    "09-video-background",
    "10-normal-desktop",
]

for sc in scenarios:
    save_vertical_compare(
        os.path.join(base, f"{sc}-compare-3way-idle.png"),
        [
            os.path.join(base, f"{sc}-canvas-idle.png"),
            os.path.join(base, f"{sc}-webgl-acrylic-idle.png"),
            os.path.join(base, f"{sc}-webgl-none-idle.png"),
        ],
    )
    save_vertical_compare(
        os.path.join(base, f"{sc}-compare-3way-hover.png"),
        [
            os.path.join(base, f"{sc}-canvas-hover.png"),
            os.path.join(base, f"{sc}-webgl-acrylic-hover.png"),
            os.path.join(base, f"{sc}-webgl-none-hover.png"),
        ],
    )

print("=== Stage 6.2 Foreground Glyph Contrast & Background Suppression ===")
for sc in ["01-pure-black", "02-pure-white", "06-dark-text-app", "07-bright-text-app", "08-colourful-wallpaper"]:
    for tag in ["canvas", "webgl-acrylic", "webgl-none"]:
        w, h, bpp, rows = read_png_rgb(os.path.join(base, f"{sc}-{tag}-idle.png"))
        # Clock / utility monochrome region is near right end (w-165..w-45, y=24..h-24)
        mean_l, peak_l = mean_max_luma(rows, bpp, max(20, w - 165), w - 45, 24, h - 24)
        # Clear gap behind center/media boundary
        gap_vals = []
        cx0, cx1 = max(20, w // 2 - 40), min(w - 20, w // 2 + 40)
        for y in range(28, h - 28):
            for x in range(cx0, cx1):
                i = x * bpp
                gap_vals.append(0.2126*rows[y][i] + 0.7152*rows[y][i+1] + 0.0722*rows[y][i+2])
        spread = max(gap_vals) - min(gap_vals)
        print(f"  {sc:24s} [{tag:13s}]: trayMeanLuma={mean_l:5.1f} peakLuma={peak_l:5.1f} centerSpread={spread:5.1f}")
