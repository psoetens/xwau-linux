#!/usr/bin/env python3
"""Decode a single-image XWA DAT in Format 25 (32bpp BGRA, LZMA-compressed as shipped by XWAU HD assets)
and write a downscaled PNG for inspection; also report the used (non-transparent) bounding box.
usage: datimage2png.py FILE.dat out.png [downscale=6]      (needs ImageMagick `convert`)
Header layout used: width/height int16 at offset 60/62, image data length int32 at 72; the LZMA stream
starts 44 bytes into the image data (5-byte LZMA1 props, then raw stream). Verified on Frontres/MAPICONS/*_HD.dat.
"""
import sys, lzma, struct, subprocess, os
f, out = sys.argv[1], sys.argv[2]; SC = int(sys.argv[3]) if len(sys.argv) > 3 else 6
d = open(f, "rb").read(); W, H = struct.unpack_from("<HH", d, 60); fmt = struct.unpack_from("<H", d, 58)[0]
dlen = struct.unpack_from("<I", d, 72)[0]; start = len(d) - dlen + 44
x = d[start]; flt = dict(id=lzma.FILTER_LZMA1, dict_size=struct.unpack_from("<I", d, start + 1)[0], lc=x % 9, lp=(x // 9) % 5, pb=x // 45)
px = lzma.LZMADecompressor(format=lzma.FORMAT_RAW, filters=[flt]).decompress(d[start + 5:], max_length=W * H * 4)
print(f"{os.path.basename(f)}: format {fmt}, {W}x{H}, decoded {len(px)} bytes ({len(px)/2**20:.0f} MB)")
a = px[3::4]; lastrow = max(y for y in range(H) if any(a[y*W:(y+1)*W])); lastcol = max(xx for xx in range(W) if any(a[xx::W]))
print(f"used area {lastcol+1}x{lastrow+1} -> {100*(1-(lastcol+1)*(lastrow+1)/(W*H)):.0f}% of the pixels are empty")
w, h = W // SC, H // SC; rgb = bytearray(w * h * 3)
for yy in range(h):
    for xx in range(w):
        i = ((yy * SC) * W + xx * SC) * 4; b, g, r, al = px[i], px[i+1], px[i+2], px[i+3]; o = (yy * w + xx) * 3
        rgb[o] = (r*al + 40*(255-al)) // 255; rgb[o+1] = (g*al + 40*(255-al)) // 255; rgb[o+2] = (b*al + 40*(255-al)) // 255
ppm = out + ".ppm"; open(ppm, "wb").write(b"P6 %d %d 255\n" % (w, h) + bytes(rgb))
subprocess.run(["convert", ppm, out], check=False); os.remove(ppm); print("wrote", out)
