import struct
import sys
import zlib

CHANNELS = {0: 1, 2: 3, 4: 2, 6: 4}


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return a if pa <= pb and pa <= pc else b if pb <= pc else c


def rows(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path} is not a PNG file")
    at = 8
    packed = b""
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + size]
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            packed += body
        at += size + 12
    if depth not in (8, 16) or color not in CHANNELS or interlace:
        raise SystemExit(f"{path} has an unsupported pixel format")
    step = CHANNELS[color] * depth // 8
    stride = width * step
    raw = zlib.decompress(packed)
    above = bytearray(stride)
    for y in range(height):
        kind = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        if kind == 1:
            for i in range(step, stride):
                line[i] = (line[i] + line[i - step]) & 255
        elif kind == 2:
            line = bytearray((a + b) & 255 for a, b in zip(line, above))
        elif kind == 3:
            for i in range(stride):
                line[i] = (line[i] + (((line[i - step] if i >= step else 0) + above[i]) >> 1)) & 255
        elif kind == 4:
            for i in range(stride):
                left = line[i - step] if i >= step else 0
                corner = above[i - step] if i >= step else 0
                line[i] = (line[i] + paeth(left, above[i], corner)) & 255
        above = line
        yield width, height, line, step, depth // 8, CHANNELS[color]


def main():
    colors = set()
    lit = total = 0
    for width, height, line, step, wide, channels in rows(sys.argv[1]):
        shown = min(channels, 3) if channels > 2 else 1
        for i in range(0, len(line), step * 3):
            pixel = tuple(line[i + c * wide] for c in range(shown))
            colors.add(pixel)
            lit += max(pixel) > 24
            total += 1
    share = lit / total
    print(f"{sys.argv[1]}: {width}x{height}, {len(colors)} colours, {share:.2%} lit")
    sys.exit(0 if len(colors) >= 3 and 0.002 < share < 0.98 else 1)


main()
