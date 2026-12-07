#!/usr/bin/env python3
"""Draws the Tiny Dictation icon: a microphone on a rounded gradient square.

Usage: python3 scripts/make-icon.py
Output: assets/AppIcon.icns (the intermediate .iconset stays in build/).
"""
import pathlib
import subprocess

from PIL import Image, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent

BASE = 1024        # all sizes below are given for a 1024 canvas
MASTER = BASE * 2  # draw twice as large and scale down to keep edges smooth

# Canvas margin and corner radius follow macOS icon proportions.
PADDING = 100
RADIUS = 232

TOP = (96, 116, 255)      # indigo at the top
BOTTOM = (58, 40, 168)    # violet blue at the bottom
MIC = (255, 255, 255)


def gradient(size: int) -> Image.Image:
    image = Image.new("RGB", (size, size))
    draw = ImageDraw.Draw(image)
    for y in range(size):
        k = y / (size - 1)
        draw.line(
            [(0, y), (size, y)],
            fill=tuple(round(a + (b - a) * k) for a, b in zip(TOP, BOTTOM)),
        )
    return image


def draw_body(size: int) -> Image.Image:
    """Icon plate: shadow, gradient, soft highlight on top."""
    from PIL import ImageChops

    k = size / BASE
    box = (PADDING * k, PADDING * k, size - PADDING * k, size - PADDING * k)
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (box[0], box[1] + 14 * k, box[2], box[3] + 14 * k),
        radius=RADIUS * k,
        fill=(20, 16, 60, 110),
    )
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(26 * k)))

    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius=RADIUS * k, fill=255)
    canvas.paste(gradient(size), (0, 0), mask=mask)

    gloss = Image.new("L", (size, size), 0)
    gloss_draw = ImageDraw.Draw(gloss)
    fade_to = size * 0.55
    for y in range(int(fade_to)):
        gloss_draw.line([(0, y), (size, y)], fill=round(46 * (1 - y / fade_to)))
    canvas.paste(
        Image.new("RGBA", (size, size), (255, 255, 255, 255)),
        (0, 0),
        mask=ImageChops.multiply(gloss, mask),
    )
    return canvas


def draw_mic(size: int) -> Image.Image:
    """Microphone: capsule, yoke, stand. No fine details — they vanish at 16 px."""
    k = size / BASE
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    cx = size / 2

    capsule_w = 168 * k
    capsule_h = 292 * k
    capsule_top = 0.282 * BASE * k
    draw.rounded_rectangle(
        (cx - capsule_w / 2, capsule_top, cx + capsule_w / 2, capsule_top + capsule_h),
        radius=capsule_w / 2,
        fill=MIC + (255,),
    )

    cradle_r = 196 * k
    cradle_y = capsule_top + capsule_h * 0.66
    draw.arc(
        (cx - cradle_r, cradle_y - cradle_r * 0.62, cx + cradle_r, cradle_y + cradle_r * 0.94),
        start=16, end=164, fill=MIC + (255,), width=int(42 * k),
    )

    stem_top = cradle_y + cradle_r * 0.62
    draw.rounded_rectangle(
        (cx - 21 * k, stem_top, cx + 21 * k, stem_top + 124 * k), radius=21 * k, fill=MIC + (255,)
    )
    draw.rounded_rectangle(
        (cx - 92 * k, stem_top + 124 * k, cx + 98 * k, stem_top + 172 * k),
        radius=22 * k, fill=MIC + (255,),
    )
    return layer


def render(px: int) -> Image.Image:
    icon = draw_body(MASTER)
    icon.alpha_composite(draw_mic(MASTER))
    return icon.resize((px, px), Image.LANCZOS)


def main() -> None:
    iconset = ROOT / "build" / "AppIcon.iconset"
    iconset.mkdir(parents=True, exist_ok=True)
    for name, px in [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]:
        render(px).save(iconset / name)

    assets = ROOT / "assets"
    assets.mkdir(exist_ok=True)
    subprocess.run(
        ["iconutil", "-c", "icns", str(iconset), "-o", str(assets / "AppIcon.icns")],
        check=True,
    )
    print(f"Done: {assets / 'AppIcon.icns'}")


if __name__ == "__main__":
    main()
