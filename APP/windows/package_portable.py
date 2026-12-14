"""Package the Windows x64 Flutter client and its runtime dependencies."""
import os
from pathlib import Path
import shutil
import subprocess
from zipfile import ZIP_DEFLATED, ZipFile

APP = Path(__file__).resolve().parents[1]
EXE = "codex_remote_client.exe"
BUNDLE = "codex-remote-client-windows-x64"
CRT = ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")


def payload(folder):
    required = [EXE, "flutter_windows.dll", "flutter_secure_storage_windows_plugin.dll",
                "url_launcher_windows_plugin.dll", "data/app.so", "data/icudtl.dat",
                "data/flutter_assets/AssetManifest.bin"]
    for name in required:
        if not (folder / name).is_file():
            raise FileNotFoundError(folder / name)
    files = {f.relative_to(folder): f for f in (folder / "data").rglob("*") if f.is_file()}
    for f in folder.iterdir():
        if f.is_file() and (f.name in (EXE, "native_assets.json") or f.suffix.lower() == ".dll"):
            files[Path(f.name)] = f
    if not all(Path(name) in files for name in CRT):
        vswhere = Path(os.environ["SystemDrive"] + "/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe")
        vs = subprocess.check_output([str(vswhere), "-latest", "-products", "*",
                                      "-property", "installationPath"], text=True).strip()
        redistributables = Path(vs) / "VC/Redist/MSVC"
        runtimes = [p for p in redistributables.glob("*/x64/Microsoft.VC*.CRT")
                    if all((p / name).is_file() for name in CRT)]
        if not runtimes:
            raise FileNotFoundError(f"Missing x64 Visual C++ runtime under {redistributables}")
        runtime = max(runtimes, key=lambda p: tuple(map(int, p.parts[-3].split("."))))
        for name in CRT:
            files.setdefault(Path(name), runtime / name)
    files[Path("LICENSE")] = APP.parent / "LICENSE"
    files[Path("THIRD_PARTY_NOTICES.md")] = APP / "THIRD_PARTY_NOTICES.md"
    flutter = os.environ.get("FLUTTER_ROOT") or Path(shutil.which("flutter") or "").resolve().parent.parent
    engine = Path(flutter) / "bin/cache/artifacts/engine"
    for arch, license_name in (("windows-x64-release", "license.windows_flutter.md"),
                               ("windows-x64", "license.client_wrapper_archive.md")):
        license_file = engine / arch / license_name
        if license_file.is_file():
            files[Path(license_name)] = license_file
    return files


def package(folder, destination):
    files = payload(folder)
    files[Path("README.txt")] = APP / "windows/portable-readme.txt"
    destination.mkdir(parents=True, exist_ok=True)
    archive = destination / f"{BUNDLE}.zip"
    with ZipFile(archive, "w", ZIP_DEFLATED) as out:
        for rel, source in sorted(files.items()):
            out.write(source, f"{BUNDLE}/{rel.as_posix()}")
    with ZipFile(archive) as check:
        damaged = check.testzip()
        if damaged:
            raise ValueError(f"Corrupt ZIP entry: {damaged}")
    return archive


if __name__ == "__main__":
    print(package(APP / "build/windows/x64/runner/Release", APP.parent / "dist"))
