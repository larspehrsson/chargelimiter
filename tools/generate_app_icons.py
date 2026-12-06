#!/usr/bin/env python3
"""Generate ChargeLimiter app icon PNGs at the required resolutions.

The script renders a 1024x1024 base icon featuring a lightning bolt and
"pause" overlay, then downsamples it with bilinear filtering for the sizes
expected by the macOS AppIcon catalog. Output files are written to
``build/icons``.
"""

from __future__ import annotations

import math
import os
import struct
import zlib
from dataclasses import dataclass
from typing import Iterable, List, Sequence, Tuple

SRC_SIZE = 1024
OUTPUT_SIZES = (1024, 512, 256, 128, 64, 32, 16)

# Colors are expressed as 0..1 floats for clarity.
TOP_COLOR = (18 / 255, 46 / 255, 92 / 255)
BOTTOM_COLOR = (5 / 255, 18 / 255, 38 / 255)
LIGHTNING_COLOR = (1.0, 0.86, 0.25)
LIGHTNING_HIGHLIGHT = (1.0, 0.96, 0.70)
PAUSE_FILL = (0.0, 0.78, 0.51, 0.92)
PAUSE_BORDER = (1.0, 1.0, 1.0, 0.35)

ROUND_RADIUS = SRC_SIZE * 0.28
PAUSE_WIDTH = SRC_SIZE * 0.10
PAUSE_HEIGHT = SRC_SIZE * 0.38
PAUSE_SPACING = SRC_SIZE * 0.07
PAUSE_Y_CENTER = SRC_SIZE * 0.56
PAUSE_X_CENTER = SRC_SIZE * 0.5
PAUSE_CORNER_RADIUS = PAUSE_WIDTH * 0.2
PAUSE_BORDER_STROKE = SRC_SIZE * 0.01

LIGHTNING_POINTS = [
    (0.58, 0.18),
    (0.35, 0.54),
    (0.48, 0.54),
    (0.32, 0.82),
    (0.65, 0.46),
    (0.52, 0.46),
]
HIGHLIGHT_OFFSET = (-SRC_SIZE * 0.01, SRC_SIZE * 0.01)


def _lerp(a: Sequence[float], b: Sequence[float], t: float) -> Tuple[float, ...]:
    return tuple(a[i] + (b[i] - a[i]) * t for i in range(len(a)))


def _clamp01(v: float) -> float:
    return max(0.0, min(1.0, v))


@dataclass(frozen=True)
class RoundedRect:
    x: float
    y: float
    width: float
    height: float
    radius: float

    def contains(self, px: float, py: float) -> bool:
        # Shortcut the bulk of the rectangle.
        if (self.x + self.radius) <= px < (self.x + self.width - self.radius) and (
            self.y <= py <= self.y + self.height
        ):
            return True
        if (self.y + self.radius) <= py < (self.y + self.height - self.radius) and (
            self.x <= px <= self.x + self.width
        ):
            return True
        # Otherwise test against the quarter-circle corners.
        for cx, cy in (
            (self.x + self.radius, self.y + self.radius),
            (self.x + self.width - self.radius, self.y + self.radius),
            (self.x + self.radius, self.y + self.height - self.radius),
            (self.x + self.width - self.radius, self.y + self.height - self.radius),
        ):
            if (px - cx) ** 2 + (py - cy) ** 2 <= self.radius**2:
                return True
        return False


@dataclass(frozen=True)
class Polygon:
    points: Sequence[Tuple[float, float]]

    def contains(self, px: float, py: float) -> bool:
        inside = False
        count = len(self.points)
        for i in range(count):
            x1, y1 = self.points[i]
            x2, y2 = self.points[(i + 1) % count]
            cond = (y1 <= py < y2) or (y2 <= py < y1)
            if cond and y2 != y1:
                xinters = (py - y1) * (x2 - x1) / (y2 - y1) + x1
                if px < xinters:
                    inside = not inside
        return inside


ROUNDED_CANVAS = RoundedRect(0.0, 0.0, SRC_SIZE, SRC_SIZE, ROUND_RADIUS)
LEFT_PAUSE = RoundedRect(
    PAUSE_X_CENTER - PAUSE_SPACING / 2 - PAUSE_WIDTH,
    PAUSE_Y_CENTER - PAUSE_HEIGHT / 2,
    PAUSE_WIDTH,
    PAUSE_HEIGHT,
    PAUSE_CORNER_RADIUS,
)
RIGHT_PAUSE = RoundedRect(
    PAUSE_X_CENTER + PAUSE_SPACING / 2,
    PAUSE_Y_CENTER - PAUSE_HEIGHT / 2,
    PAUSE_WIDTH,
    PAUSE_HEIGHT,
    PAUSE_CORNER_RADIUS,
)
LIGHTNING = Polygon([(x * SRC_SIZE, y * SRC_SIZE) for x, y in LIGHTNING_POINTS])
HIGHLIGHT = Polygon(
    [
        (x * SRC_SIZE + HIGHLIGHT_OFFSET[0], y * SRC_SIZE + HIGHLIGHT_OFFSET[1])
        for x, y in LIGHTNING_POINTS
    ]
)


def _generate_master() -> bytearray:
    pixels = bytearray(SRC_SIZE * SRC_SIZE * 4)

    # Background gradient with rounded mask.
    for y in range(SRC_SIZE):
        t = y / (SRC_SIZE - 1)
        base = _lerp(TOP_COLOR, BOTTOM_COLOR, t)
        for x in range(SRC_SIZE):
            idx = (y * SRC_SIZE + x) * 4
            if ROUNDED_CANVAS.contains(x + 0.5, y + 0.5):
                r, g, b = base
                pixels[idx : idx + 4] = bytes(
                    (
                        int(round(r * 255)),
                        int(round(g * 255)),
                        int(round(b * 255)),
                        255,
                    )
                )
            else:
                pixels[idx : idx + 4] = b"\x00\x00\x00\x00"

    # Lightning fill + highlight pass.
    for y in range(SRC_SIZE):
        for x in range(SRC_SIZE):
            idx = (y * SRC_SIZE + x) * 4
            if pixels[idx + 3] == 0:
                continue
            px = x + 0.5
            py = y + 0.5
            if LIGHTNING.contains(px, py):
                r, g, b = LIGHTNING_COLOR
                pixels[idx : idx + 3] = bytes(
                    (
                        int(round(r * 255)),
                        int(round(g * 255)),
                        int(round(b * 255)),
                    )
                )
            elif HIGHLIGHT.contains(px, py):
                er, eg, eb = (pixels[idx] / 255, pixels[idx + 1] / 255, pixels[idx + 2] / 255)
                hr, hg, hb = LIGHTNING_HIGHLIGHT
                pixels[idx] = int(round(_clamp01(hr * 0.7 + er * 0.3) * 255))
                pixels[idx + 1] = int(round(_clamp01(hg * 0.7 + eg * 0.3) * 255))
                pixels[idx + 2] = int(round(_clamp01(hb * 0.7 + eb * 0.3) * 255))

    for pause in (LEFT_PAUSE, RIGHT_PAUSE):
        for y in range(int(math.floor(pause.y)), int(math.ceil(pause.y + pause.height))):
            if not (0 <= y < SRC_SIZE):
                continue
            for x in range(int(math.floor(pause.x)), int(math.ceil(pause.x + pause.width))):
                if not (0 <= x < SRC_SIZE):
                    continue
                idx = (y * SRC_SIZE + x) * 4
                if pixels[idx + 3] == 0:
                    continue
                px = x + 0.5
                py = y + 0.5
                if not pause.contains(px, py):
                    continue
                er, eg, eb = (pixels[idx] / 255, pixels[idx + 1] / 255, pixels[idx + 2] / 255)
                pr, pg, pb, pa = PAUSE_FILL
                blend = pa
                pixels[idx] = int(round((er * (1 - blend) + pr * blend) * 255))
                pixels[idx + 1] = int(round((eg * (1 - blend) + pg * blend) * 255))
                pixels[idx + 2] = int(round((eb * (1 - blend) + pb * blend) * 255))
                pixels[idx + 3] = 255

                dist = min(
                    px - pause.x,
                    pause.x + pause.width - px,
                    py - pause.y,
                    pause.y + pause.height - py,
                )
                if 0 <= dist <= PAUSE_BORDER_STROKE:
                    br, bg, bb, ba = PAUSE_BORDER
                    pixels[idx] = int(round((pixels[idx] / 255 * (1 - ba) + br * ba) * 255))
                    pixels[idx + 1] = int(round((pixels[idx + 1] / 255 * (1 - ba) + bg * ba) * 255))
                    pixels[idx + 2] = int(round((pixels[idx + 2] / 255 * (1 - ba) + bb * ba) * 255))

    return pixels


def _resize_bilinear(src: bytearray, src_w: int, src_h: int, dst_w: int, dst_h: int) -> bytearray:
    dst = bytearray(dst_w * dst_h * 4)
    for y in range(dst_h):
        sy = (y + 0.5) * src_h / dst_h - 0.5
        y0 = int(math.floor(sy))
        y1 = min(max(y0 + 1, 0), src_h - 1)
        y0 = min(max(y0, 0), src_h - 1)
        wy = sy - y0
        for x in range(dst_w):
            sx = (x + 0.5) * src_w / dst_w - 0.5
            x0 = int(math.floor(sx))
            x1 = min(max(x0 + 1, 0), src_w - 1)
            x0 = min(max(x0, 0), src_w - 1)
            wx = sx - x0

            def sample(ix: int, iy: int) -> Sequence[int]:
                idx = (iy * src_w + ix) * 4
                return src[idx : idx + 4]

            c00 = sample(x0, y0)
            c10 = sample(x1, y0)
            c01 = sample(x0, y1)
            c11 = sample(x1, y1)

            out = [0, 0, 0, 0]
            for i in range(4):
                v = (
                    c00[i] * (1 - wx) * (1 - wy)
                    + c10[i] * wx * (1 - wy)
                    + c01[i] * (1 - wx) * wy
                    + c11[i] * wx * wy
                )
                out[i] = int(round(v))
            idx = (y * dst_w + x) * 4
            dst[idx : idx + 4] = bytes(out)
    return dst


def _write_png(path: str, width: int, height: int, data: bytearray) -> None:
    def chunk(chunk_type: bytes, chunk_data: bytes) -> bytes:
        crc = zlib.crc32(chunk_type + chunk_data) & 0xFFFFFFFF
        return struct.pack("!I", len(chunk_data)) + chunk_type + chunk_data + struct.pack("!I", crc)

    stride = width * 4
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter type 0
        start = y * stride
        raw.extend(data[start : start + stride])

    png = bytearray()
    png.extend(b"\x89PNG\r\n\x1a\n")
    png.extend(chunk(b"IHDR", struct.pack("!IIBBBBB", width, height, 8, 6, 0, 0, 0)))
    png.extend(chunk(b"IDAT", zlib.compress(bytes(raw), 9)))
    png.extend(chunk(b"IEND", b""))

    with open(path, "wb") as fh:
        fh.write(png)


def main() -> None:
    os.makedirs("build/icons", exist_ok=True)
    master = _generate_master()
    for size in OUTPUT_SIZES:
        if size == SRC_SIZE:
            data = master
        else:
            data = _resize_bilinear(master, SRC_SIZE, SRC_SIZE, size, size)
        output_path = os.path.join("build/icons", f"AppIcon{size}.png")
        _write_png(output_path, size, size, data)
        print(f"wrote {output_path}")


if __name__ == "__main__":
    main()
