# -*- coding: utf-8 -*-
"""把一张正方形母版图（建议 1024×1024 PNG）转成安卓各密度的 ic_launcher.png。

用法：
    python ci/apply_icon.py ci/icon_candidates/1_蓝渐变白字.png

产物写入 ci/icon/：
    ic_launcher_48.png    → mipmap-mdpi
    ic_launcher_72.png    → mipmap-hdpi
    ic_launcher_96.png    → mipmap-xhdpi
    ic_launcher_144.png   → mipmap-xxhdpi
    ic_launcher_192.png   → mipmap-xxxhdpi

工作流 build-apk.yml 会在 flutter create 之后把这几张图覆盖到 android 工程里。
"""
import os
import sys

from PIL import Image

SIZES = [48, 72, 96, 144, 192]
OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "icon")


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    src = sys.argv[1]
    if not os.path.isfile(src):
        print(f"找不到源图：{src}")
        return 1

    os.makedirs(OUT_DIR, exist_ok=True)
    im = Image.open(src).convert("RGBA")
    if im.width != im.height:
        side = min(im.width, im.height)
        left = (im.width - side) // 2
        top = (im.height - side) // 2
        im = im.crop((left, top, left + side, top + side))

    for px in SIZES:
        out = os.path.join(OUT_DIR, f"ic_launcher_{px}.png")
        im.resize((px, px), Image.LANCZOS).save(out)
        print(f"{out}  ({px}×{px})")

    # 顺便留一份 1024 母版，方便以后改
    im.resize((1024, 1024), Image.LANCZOS).save(
        os.path.join(OUT_DIR, "icon_1024.png")
    )
    print("完成。提交 ci/icon/ 后重新跑云编译即可生效。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
