"""Generate Windows ICO from Rondo's canonical macOS art (Pillow required)."""
from pathlib import Path
import struct
from io import BytesIO
from PIL import Image

root = Path(__file__).resolve().parent
src = Image.open(root.parent / "docs/icon.png").convert("RGBA")
sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
images = []
for size in sizes:
    im = src.resize((size, size), Image.Resampling.LANCZOS)
    if size == 256:
        stream = BytesIO()
        im.save(stream, format="PNG")
        data = stream.getvalue()
    else:
        # Legacy-compatible 32-bit DIB: bottom-up BGRA followed by 1-bit AND mask.
        xor = im.transpose(Image.Transpose.FLIP_TOP_BOTTOM).tobytes("raw", "BGRA")
        stride = ((size + 31) // 32) * 4
        mask = bytearray(stride * size)
        for y in range(size):
            for x in range(size):
                if im.getpixel((x, size - 1 - y))[3] == 0:
                    mask[y * stride + x // 8] |= 0x80 >> (x % 8)
        data = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0,
                           len(xor), 0, 0, 0, 0) + xor + mask
    images.append(data)
offset = 6 + 16 * len(sizes)
header = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
for size, data in zip(sizes, images):
    header.extend(struct.pack("<BBBBHHII", size % 256, size % 256,
                              0, 0, 1, 32, len(data), offset))
    offset += len(data)
(root / "Rondo.ico").write_bytes(header + b"".join(images))
