import os
import struct
import zlib

# Pure-Python minimal PNG reader/writer for quantitative Stage 5.2 analysis
def read_png_rgb(path):
    with open(path, "rb") as f:
        data = f.read()
    pos = 8
    w = h = 0
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack("!I", data[pos:pos+4])[0]
        tag = data[pos+4:pos+8]
        chunk = data[pos+8:pos+8+length]
        pos += 12 + length
        if tag == b"IHDR":
            w, h, bit_depth, color_type = struct.unpack("!IIBB", chunk[:10])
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
            for i in range(bpp, len(row)):
                row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(len(row)):
                row[i] = (row[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(len(row)):
                a = row[i - bpp] if i >= bpp else 0
                b = prev[i]
                row[i] = (row[i] + ((a + b) >> 1)) & 0xFF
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

def luma_profile(rows, bpp, y_start, y_end, x_start, x_end):
    prof = []
    cnt = max(1, y_end - y_start)
    for x in range(x_start, x_end):
        s = 0.0
        for y in range(y_start, y_end):
            idx = x * bpp
            r, g, b = rows[y][idx], rows[y][idx+1], rows[y][idx+2]
            s += 0.2126 * r + 0.7152 * g + 0.0722 * b
        prof.append(s / cnt)
    return prof

def find_best_shift(ref, cur, max_shift=28):
    best_dx = 0
    best_score = -1e18
    n = len(ref)
    for dx in range(-max_shift, max_shift + 1):
        num = 0.0
        den_a = 0.0
        den_b = 0.0
        mean_a = sum(ref) / n
        mean_b = sum(cur) / n
        for i in range(max_shift, n - max_shift):
            a = ref[i] - mean_a
            b = cur[i + dx] - mean_b
            num += a * b
            den_a += a * a
            den_b += b * b
        corr = num / ((den_a * den_b) ** 0.5 + 1e-9)
        if corr > best_score:
            best_score = corr
            best_dx = dx
    return best_dx, best_score

def save_diff_png(path, w, h, bpp_a, rows_a, bpp_b, rows_b):
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            ia = x * bpp_a
            ib = x * bpp_b
            dr = min(255, abs(rows_a[y][ia] - rows_b[y][ib]) * 2)
            dg = min(255, abs(rows_a[y][ia+1] - rows_b[y][ib+1]) * 2)
            db = min(255, abs(rows_a[y][ia+2] - rows_b[y][ib+2]) * 2)
            raw.extend((dr, dg, db, 255))
    def chunk(tag, data):
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)

base = r"D:\LiquidTaskbar\artifacts\hover-tests\stage5.2"
w, h, bpp0, ref_rows = read_png_rgb(os.path.join(base, "03-vertical-lines-no-dock.png"))
_, _, bpp1, doc_rows = read_png_rgb(os.path.join(base, "03-vertical-lines-with-dock-idle.png"))

save_diff_png(os.path.join(base, "03-vertical-lines-diff.png"), w, h, bpp0, ref_rows, bpp1, doc_rows)

_, _, bpp2, ref_chk = read_png_rgb(os.path.join(base, "04-checker-blocks-no-dock.png"))
_, _, bpp3, doc_chk = read_png_rgb(os.path.join(base, "04-checker-blocks-with-dock-idle.png"))
save_diff_png(os.path.join(base, "04-checker-blocks-diff.png"), w, h, bpp2, ref_chk, bpp3, doc_chk)

# Dock sits around x=14..w-14, y=16..76 inside the capture crop (capX=dockLeft-14, capY=dockTop-16)
# Use regions clear of app icons/tray text where vertical stripes show through glass (e.g. x=420..520)
regions = [
    ("Center-Clear (x=420..530, y=36..54)", 420, 530, 36, 54),
    ("Top-Meniscus (x=420..530, y=18..24)", 420, 530, 18, 24),
    ("Bottom-Meniscus (x=420..530, y=68..74)", 420, 530, 68, 74),
    ("Left-Cap (x=22..72, y=36..54)", 22, 72, 36, 54),
    ("Right-Area (x=510..560, y=36..54)", 510, 560, 36, 54),
]

print(f"Image size: {w}x{h}")
for name, x0, x1, y0, y1 in regions:
    p_ref = luma_profile(ref_rows, bpp0, y0, y1, x0, x1)
    p_doc = luma_profile(doc_rows, bpp1, y0, y1, x0, x1)
    dx, corr = find_best_shift(p_ref, p_doc, max_shift=16)
    contrast_ref = max(p_ref) - min(p_ref)
    contrast_doc = max(p_doc) - min(p_doc)
    print(f"{name}: dx={dx:+d}px (corr={corr:.3f}), contrast_ref={contrast_ref:.1f}, contrast_dock={contrast_doc:.1f} (suppression={(1 - contrast_doc/max(1.0,contrast_ref))*100:.1f}%)")
