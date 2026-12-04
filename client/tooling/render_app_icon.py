"""从 app_icon_master.jpg/.png 等比缩放导出各平台图标（不经过 SVG）。"""

from __future__ import annotations

from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets"
MASTER_SIZE = 1024


def _master_path() -> Path:
    for name in ("app_icon_master.png", "app_icon_master.jpg", "app_icon_master.jpeg"):
        path = ASSETS / name
        if path.is_file():
            return path
    raise FileNotFoundError(
        f"请在 {ASSETS} 放置 app_icon_master.jpg 或 app_icon_master.png"
    )


def _load_master() -> Image.Image:
    with Image.open(_master_path()) as image:
        src = image.convert("RGBA")
    w, h = src.size
    if w == h == MASTER_SIZE:
        return src.copy()
    if w != h:
        side = max(w, h)
        scale = side / min(w, h)
        if w < h:
            nw, nh = int(round(w * scale)), side
        else:
            nw, nh = side, int(round(h * scale))
        scaled = src.resize((nw, nh), Image.Resampling.LANCZOS)
        left, top = (nw - side) // 2, (nh - side) // 2
        src = scaled.crop((left, top, left + side, top + side))
    if src.size[0] != MASTER_SIZE:
        src = src.resize((MASTER_SIZE, MASTER_SIZE), Image.Resampling.LANCZOS)
    return src


def render(size: int, master: Image.Image | None = None) -> Image.Image:
    base = master or _load_master()
    if size == MASTER_SIZE:
        return base.copy()
    return base.resize((size, size), Image.Resampling.LANCZOS)


def _write_ico(path: Path, master: Image.Image) -> None:
    px = 256
    render(px, master).save(path, format="ICO")


def _save(path: Path, dim: int, master: Image.Image) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    render(dim, master).save(tmp, format="PNG")
    tmp.replace(path)


def export_all() -> None:
    ASSETS.mkdir(parents=True, exist_ok=True)
    master = _load_master()
    master.save(ASSETS / "app_icon_master.png")

    _save(ASSETS / "app_icon_1024.png", MASTER_SIZE, master)

    for name, dim in (
        ("mipmap-mdpi", 48),
        ("mipmap-hdpi", 72),
        ("mipmap-xhdpi", 96),
        ("mipmap-xxhdpi", 144),
        ("mipmap-xxxhdpi", 192),
    ):
        _save(
            ROOT / "android" / "app" / "src" / "main" / "res" / name / "ic_launcher.png",
            dim,
            master,
        )

    mac = ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    for fn, dim in (
        ("app_icon_16.png", 16),
        ("app_icon_32.png", 32),
        ("app_icon_64.png", 64),
        ("app_icon_128.png", 128),
        ("app_icon_256.png", 256),
        ("app_icon_512.png", 512),
        ("app_icon_1024.png", 1024),
    ):
        _save(mac / fn, dim, master)

    _save(ASSETS / "tray_icon.png", 32, master)
    _write_ico(ROOT / "windows" / "runner" / "resources" / "app_icon.ico", master)
    _write_ico(ASSETS / "tray_icon.ico", master)


if __name__ == "__main__":
    export_all()
    print("exported")