import struct
import sys
import zlib

BACKGROUND = (1, 1, 1)
MARK = (223, 241, 64)


def inside(x, y):
    if not 0.24 <= x <= 0.76:
        return False
    if 0.24 <= y <= 0.36 or 0.64 <= y <= 0.76:
        return True
    return 0.36 < y < 0.64 and abs((x - 0.5) + (y - 0.5) * 1.1) < 0.09


def pixel(px, py, size):
    hits = sum(inside((px + (i + 0.5) / 4) / size, (py + (j + 0.5) / 4) / size) for i in range(4) for j in range(4))
    return bytes(round(b + (m - b) * hits / 16) for b, m in zip(BACKGROUND, MARK))


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def icon(size):
    rows = b"".join(b"\0" + b"".join(pixel(x, y, size) for x in range(size)) for y in range(size))
    header = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")


FILES = {"AppIcon60x60@2x.png": 120, "AppIcon60x60@3x.png": 180, "AppIcon76x76@2x~ipad.png": 152}

for name, size in FILES.items():
    with open(f"{sys.argv[1]}/{name}", "wb") as out:
        out.write(icon(size))
