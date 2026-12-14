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

def local_edge_contrast(rows, bpp, x0, x1, y0, y1):
    """Mean horizontal+vertical gradient magnitude (Sobel-like |I(x+1)-I(x)|+|I(y+1)-I(y)|)/2."""
    grads = []
    lumas = []
    for y in range(y0, y1 - 1):
        for x in range(x0, x1 - 1):
            i = x * bpp
            ir = (x + 1) * bpp
            l00 = 0.2126*rows[y][i]   + 0.7152*rows[y][i+1]   + 0.0722*rows[y][i+2]
            l10 = 0.2126*rows[y][ir]  + 0.7152*rows[y][ir+1]  + 0.0722*rows[y][ir+2]
            l01 = 0.2126*rows[y+1][i] + 0.7152*rows[y+1][i+1] + 0.0722*rows[y+1][i+2]
            grads.append(0.5 * (abs(l10 - l00) + abs(l01 - l00)))
            lumas.append(l00)
    mean_g = sum(grads) / max(1, len(grads))
    max_g = max(grads) if grads else 0.0
    spread = (max(lumas) - min(lumas)) if lumas else 0.0
    return mean_g, max_g, spread

def mean_rgb_and_chroma(rows, bpp, x0, x1, y0, y1):
    rs = gs = bs = n = 0
    for y in range(y0, y1):
        for x in range(x0, x1):
            i = x * bpp
            rs += rows[y][i]
            gs += rows[y][i+1]
            bs += rows[y][i+2]
            n += 1
    if n == 0:
        return 0.0, 0.0, 0.0, 0.0
    mr, mg, mb = rs / n, gs / n, bs / n
    chroma = max(mr, mg, mb) - min(mr, mg, mb)
    return mr, mg, mb, chroma

base63 = r"D:\LiquidTaskbar\artifacts\hover-tests\stage6.3"
if os.path.exists(os.path.join(base63, "teal-text-bare.png")):
    print("\n=== Controlled Uniform Color + Known Text QA (stage6.3) ===")
    # Derive icon-free glass windows directly from uniform teal-solid capture
    sw, sh, sbpp, srows = read_png_rgb(os.path.join(base63, "teal-solid-webgl-acrylic.png"))
    yc = sh // 2
    # Center clear slot between running apps & media/divider; fallback if geometry changes
    gx0, gx1 = min(sw - 30, max(20, int(sw * 0.505))), min(sw - 18, max(28, int(sw * 0.532)))
    lx0, lx1 = 26, 44
    rx0, rx1 = sw - 54, sw - 36
    for sc in ["teal-text", "coral-text", "teal-solid"]:
        bare_p = os.path.join(base63, f"{sc}-bare.png")
        w, h, bpp, bare_rows = read_png_rgb(bare_p)
        g_bare, _, _ = local_edge_contrast(bare_rows, bpp, gx0, gx1, yc - 9, yc + 9)
        mr_b, mg_b, mb_b, chr_b = mean_rgb_and_chroma(bare_rows, bpp, gx0, gx1, yc - 9, yc + 9)
        print(f"\nScenario: {sc} | behindDock bare grad={g_bare:5.2f} RGB=({mr_b:.1f},{mg_b:.1f},{mb_b:.1f}) chroma={chr_b:.1f}")
        for tag in ["webgl-none", "webgl-acrylic", "canvas"]:
            p = os.path.join(base63, f"{sc}-{tag}.png")
            if not os.path.exists(p): continue
            w2, h2, bpp2, rows = read_png_rgb(p)
            g_before, _, _ = local_edge_contrast(rows, bpp2, gx0, gx1, 2, 13)
            g_ctr, _, _ = local_edge_contrast(rows, bpp2, gx0, gx1, yc - 9, yc + 9)
            g_top, _, _ = local_edge_contrast(rows, bpp2, gx0, gx1, 17, 25)
            g_bot, _, _ = local_edge_contrast(rows, bpp2, gx0, gx1, h2 - 23, h2 - 15)
            g_lcap, _, _ = local_edge_contrast(rows, bpp2, lx0, lx1, yc - 8, yc + 8)
            g_rcap, _, _ = local_edge_contrast(rows, bpp2, rx0, rx1, yc - 8, yc + 8)
            mr, mg, mb, chr_c = mean_rgb_and_chroma(rows, bpp2, gx0, gx1, yc - 9, yc + 9)
            sup_vs_behind = (1.0 - g_ctr / max(1e-6, g_bare)) * 100.0 if g_bare > 0.5 else 0.0
            chroma_pct = (chr_c / max(1e-6, chr_b)) * 100.0 if chr_b > 1.0 else 100.0
            print(f"  {tag:14s} | before={g_before:5.2f} center={g_ctr:5.2f} (sup={sup_vs_behind:5.1f}%) | topM={g_top:5.2f} botM={g_bot:5.2f} lCap={g_lcap:5.2f} rCap={g_rcap:5.2f} | RGB=({mr:.1f},{mg:.1f},{mb:.1f}) chromaRetained={chroma_pct:5.1f}%")

base = r"D:\LiquidTaskbar\artifacts\hover-tests\stage6.2"
print("\n=== App-Text QA (stage6.2) ===")
# Measure clean empty gaps: above dock (y=2..12), center clear slot between Apps divider and Media (x=mid-42..mid+18), curved meniscus (y=18..25)
for sc in ["06-dark-text-app", "07-bright-text-app"]:
    print(f"\nScenario: {sc}")
    for tag in ["webgl-none", "webgl-acrylic", "canvas"]:
        p = os.path.join(base, f"{sc}-{tag}-idle.png")
        w, h, bpp, rows = read_png_rgb(p)
        # Gap between AppDivider and MediaControls is roughly around 0.48..0.53 of width (x=370..405 on 789px capture)
        gx0, gx1 = int(w * 0.45), int(w * 0.51)
        g_raw, max_raw, sp_raw = local_edge_contrast(rows, bpp, gx0, gx1, 2, 13)
        g_ctr, max_ctr, sp_ctr = local_edge_contrast(rows, bpp, gx0, gx1, h // 2 - 10, h // 2 + 10)
        g_top, max_top, sp_top = local_edge_contrast(rows, bpp, gx0, gx1, 17, 25)
        sup_pct = (1.0 - g_ctr / max(1e-6, g_raw)) * 100.0
        print(f"  {tag:14s} | beforeDock grad={g_raw:5.2f} | centerGlass grad={g_ctr:5.2f} (suppression={sup_pct:5.1f}%, spread={sp_ctr:5.1f}) | topMeniscus grad={g_top:5.2f} (spread={sp_top:5.1f})")
