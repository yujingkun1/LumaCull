"""Copy licenses and notices from installed Windows distributions into the portable build."""
import importlib.metadata as metadata
from pathlib import Path
from shutil import copyfile

target = Path("licenses")
target.mkdir(exist_ok=True)
packages = ["PySide6", "PySide6-Essentials", "PySide6-Addons", "shiboken6", "numpy", "rawpy",
            "pillow-heif", "pillow", "opencv-python-headless", "pywin32", "pyinstaller", "qrcode", "colorama"]
for name in packages:
    dist = metadata.distribution(name)
    folder = target / name
    folder.mkdir(exist_ok=True)
    (folder / "metadata.txt").write_text(dist.read_text("METADATA") or f"{name} {dist.version}", encoding="utf8")
    for i, entry in enumerate(dist.files or []):
        if entry.name.lower().startswith(("license", "copying", "notice", "copyright")):
            source = Path(dist.locate_file(entry))
            if source.is_file():
                copyfile(source, folder / f"{i}-{source.name}")
web_licenses = target / "mobile-web"
web_licenses.mkdir(exist_ok=True)
for vendor in ("exifr", "fflate"):
    notice = Path("../mobile/web/vendor") / f"{vendor}.LICENSE.txt"
    copyfile(notice, web_licenses / notice.name)
