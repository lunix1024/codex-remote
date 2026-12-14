"""Build a per-user Windows x64 MSI with Python 3.12 x64 and Windows Installer."""
import argparse
import ctypes
import os
from pathlib import Path
import re
import subprocess
import tempfile
import uuid

import msilib as m
from msilib import schema, sequence, add_data

APP = Path(__file__).resolve().parents[1]
NAME = "Codex Remote Client"
EXE = "codex_remote_client.exe"
UPGRADE = "{1158CC36-770B-47C3-91DB-394B0571E83E}"
INSTALL_KEY = r"Software\lunix1024\Codex Remote Client\Install"
ICON = APP / "windows/runner/resources/app_icon.ico"
CRT = ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")


def payload(folder):
    required = [EXE, "flutter_windows.dll", "flutter_secure_storage_windows_plugin.dll",
                "url_launcher_windows_plugin.dll", "data/app.so", "data/icudtl.dat",
                "data/flutter_assets/AssetManifest.bin"]
    for name in required:
        if not (folder / name).is_file():
            raise FileNotFoundError(folder / name)
    files = {f.relative_to(folder): f for f in folder.rglob("*")
             if f.is_file() and f.suffix.lower() not in (".lib", ".exp", ".pdb")
             and (f.suffix.lower() != ".exe" or f.name == EXE)}
    if not all(Path(name) in files for name in CRT):
        vswhere = Path(os.environ["SystemDrive"] + "/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe")
        vs = subprocess.check_output([str(vswhere), "-latest", "-products", "*",
                                      "-property", "installationPath"], text=True).strip()
        redistributables = Path(vs) / "VC/Redist/MSVC"
        runtime = max(redistributables.glob("*/x64/Microsoft.VC*.CRT"),
                      key=lambda p: tuple(map(int, p.parts[-3].split("."))))
        for name in CRT:
            files.setdefault(Path(name), runtime / name)
    files[Path("LICENSE")] = APP.parent / "LICENSE"
    files[Path("THIRD_PARTY_NOTICES.md")] = APP / "THIRD_PARTY_NOTICES.md"
    return files


def database(path, version):
    # Set the MSI string table to simplified Chinese before inserting UI text.
    db = m.init_database(str(path), schema, NAME, m.gen_uuid(), version, "lunix1024")
    db.Close()
    idt = path.with_suffix(".idt")
    idt.write_bytes(b"\r\n\r\n936\t_ForceCodepage\r\n")
    api = ctypes.windll.msi
    handle = ctypes.c_uint()
    code = api.MsiOpenDatabaseW(str(path), 1, ctypes.byref(handle))
    if code:
        raise OSError(code, "MsiOpenDatabase")
    try:
        code = api.MsiDatabaseImportW(handle, str(path.parent), idt.name)
        if code or api.MsiDatabaseCommit(handle):
            raise RuntimeError(f"MSI code page setup failed ({code})")
    finally:
        api.MsiCloseHandle(handle)
    db = m.OpenDatabase(str(path), m.MSIDBOPEN_TRANSACT)
    summary = db.GetSummaryInformation(8)
    for key, value in [(m.PID_TEMPLATE, "x64;2052"), (m.PID_PAGECOUNT, 500),
                       (m.PID_WORDCOUNT, 10), (m.PID_CODEPAGE, 936)]:
        summary.SetProperty(key, value)
    summary.Persist()
    edit = db.OpenView("UPDATE Property SET Value = '2052' WHERE Property = 'ProductLanguage'")
    edit.Execute(None)
    edit.Close()
    add_data(db, "Property", [
        ("UpgradeCode", UPGRADE), ("ARPPRODUCTICON", "Client.ico"),
        ("ARPNOMODIFY", "1"), ("DefaultUIFont", "Normal"),
        ("SecureCustomProperties", "OLDCLIENT;NEWCLIENT;INSTALLDIR"),
    ])
    add_data(db, "Upgrade", [
        (UPGRADE, None, version, None, 512, None, "OLDCLIENT"),
        (UPGRADE, version, None, None, 2, None, "NEWCLIENT"),
    ])
    add_data(db, "LaunchCondition", [
        ("Installed OR VersionNT64", "请使用 64 位 Windows。"),
        ("Installed OR NOT ALLUSERS", "客户端仅支持为当前用户安装。"),
        ("Installed OR NOT NEWCLIENT", "已安装更新版本的 Codex Remote Client。"),
    ])
    # Reuse the current user's last destination on upgrades and removal.
    add_data(db, "RegLocator", [("ExistingFolder", 1, INSTALL_KEY, "INSTALLDIR", 18)])
    add_data(db, "AppSearch", [("INSTALLDIR", "ExistingFolder")])
    return db


def add_files(db, files):
    add_data(db, "Feature", [("Client", None, NAME, None, 1, 1, "INSTALLDIR", 0)])
    add_data(db, "Directory", [
        ("TARGETDIR", None, "SourceDir"), ("LocalAppDataFolder", "TARGETDIR", "."),
        ("ProgramsDir", "LocalAppDataFolder", "Programs"),
        ("INSTALLDIR", "ProgramsDir", "CODEXR~1|Codex Remote Client"),
        ("ProgramMenuFolder", "TARGETDIR", "."),
    ])
    # One component per directory. Use HKCU keys for per-user registration.
    dirs = {Path("."): "INSTALLDIR"}
    cabinet = m.CAB("Client.cab")
    for i, (rel, file) in enumerate(sorted(files.items()), 1):
        if rel.parent not in dirs:
            for part in reversed(rel.parents):
                if part not in dirs:
                    key = f"D{len(dirs)}"
                    dirs[part] = key
                    add_data(db, "Directory", [(key, dirs[part.parent], f"{key}|{part.name}")])
        directory = dirs[rel.parent]
        fid = "ClientExe" if rel == Path(EXE) else f"F{i}"
        ext = rel.suffix[1:4]
        short_name = f"CR{i}" + (f".{ext}" if ext else "")
        cabinet.append(str(file), rel.name, fid)
        add_data(db, "File", [(fid, directory, f"{short_name}|{rel.name}",
                               file.stat().st_size, None, None, 512, i)])
    for rel, directory in dirs.items():
        guid = "{" + str(uuid.uuid5(uuid.UUID(UPGRADE), rel.as_posix())).upper() + "}"
        add_data(db, "Component", [(directory, guid, directory, 260, None, directory)])
        add_data(db, "FeatureComponents", [("Client", directory)])
        add_data(db, "Registry", [(directory, 1, INSTALL_KEY,
                                   directory, f"[{directory}]", directory)])
        add_data(db, "RemoveFile", [(directory, directory, None, directory, 2)])
    add_data(db, "Icon", [("Client.ico", m.Binary(str(ICON)))])
    add_data(db, "Shortcut", [("StartClient", "ProgramMenuFolder", "CODEXR~1|" + NAME,
                                "INSTALLDIR", "[#ClientExe]", None, NAME, None,
                                "Client.ico", 0, 1, "INSTALLDIR")])
    cabinet.commit(db)


def destination_dialogs(db):
    welcome = m.Dialog(db, "Welcome", 50, 50, 398, 192, 3, NAME, "Path", "OK", "Cancel")
    welcome.control("Logo", "Icon", 14, 12, 32, 32, 1, None, "Mark", None, None)
    welcome.text("Title", 55, 18, 330, 23, 3, "{\\Heading}安装 Codex Remote Client")
    welcome.text("Scope", 18, 52, 362, 20, 3, "仅为当前用户安装，并在开始菜单中添加快捷方式。")
    welcome.text("Label", 18, 78, 360, 15, 3, "安装目录")
    welcome.control("Path", "PathEdit", 18, 95, 293, 20, 7, "INSTALLDIR", None, "Browse", None)
    browse = welcome.pushbutton("Browse", 318, 95, 62, 20, 3, "浏览…", "OK")
    # Use a separate property so Cancel discards all navigation in the picker.
    browse.event("[BrowsePath]", "[INSTALLDIR]", ordering=1)
    browse.event("SpawnDialog", "ChooseFolder", ordering=2)
    welcome.text("Hint", 18, 122, 362, 20, 3, "请选择有写入权限的专用文件夹。安装前请关闭客户端。")
    welcome.line("Divider", 0, 151, 398, 1)
    install = welcome.pushbutton("OK", 240, 161, 66, 20, 3, "安装", "Cancel")
    install.event("SetTargetPath", "INSTALLDIR", ordering=1)
    install.event("EndDialog", "Return", ordering=2)
    welcome.pushbutton("Cancel", 314, 161, 66, 20, 3, "取消", "Path").event("EndDialog", "Exit")

    picker = m.Dialog(db, "ChooseFolder", 50, 50, 370, 266, 3, "选择安装目录",
                      "Drives", "Select", "Back")
    picker.control("Drives", "DirectoryCombo", 14, 12, 208, 96, 0x30003,
                   "BrowsePath", None, "Up", None)
    picker.pushbutton("Up", 228, 12, 54, 19, 3, "上一级", "New").event("DirectoryListUp", "0")
    picker.pushbutton("New", 288, 12, 68, 19, 3, "新建文件夹", "Folders").event("DirectoryListNew", "0")
    picker.control("Folders", "DirectoryList", 14, 38, 342, 136, 7,
                   "BrowsePath", None, "Folder", None)
    picker.text("Label", 14, 181, 342, 15, 3, "所选目录")
    picker.control("Folder", "PathEdit", 14, 197, 342, 20, 7,
                   "BrowsePath", None, "Select", None)
    picker.line("Divider", 0, 226, 370, 1)
    select = picker.pushbutton("Select", 216, 236, 66, 20, 3, "确定", "Back")
    select.event("[INSTALLDIR]", "[BrowsePath]", ordering=1)
    select.event("EndDialog", "Return", ordering=2)
    picker.pushbutton("Back", 290, 236, 66, 20, 3, "取消", "Drives").event("EndDialog", "Return")
    add_data(db, "UIText", [("NewFolder", "CODEXR~1|Codex Remote Client")])


def wizard(db):
    add_data(db, "TextStyle", [("Normal", "Microsoft YaHei UI", 9, 0, 0),
                               ("Heading", "Microsoft YaHei UI", 13, 0x53301B, 1)])
    add_data(db, "Binary", [("Mark", m.Binary(str(ICON)))])
    destination_dialogs(db)
    for key, heading, body, action in [
        ("Maintenance", "卸载 Codex Remote Client",
         "将移除客户端及开始菜单快捷方式。主机程序和个人设置会保留。", "卸载"),
        ("Finished", "安装完成", "从开始菜单打开 Codex Remote Client，粘贴主机连接链接即可开始使用。", None),
        ("Cancelled", "操作已取消", "安装向导已停止。", None),
        ("Failed", "操作未完成", "请关闭正在运行的客户端，确认安装目录可写后重试。", None),
        ("Progress", "Codex Remote Client", "正在更新客户端文件，请稍候。", None),
    ]:
        progress = key == "Progress"
        dlg = m.Dialog(db, key, 50, 50, 340, 160, 1 if progress else 3, NAME,
                       "Title" if progress else "OK", None if progress else "OK",
                       None if progress else ("Cancel" if action else "OK"))
        dlg.control("Logo", "Icon", 14, 12, 32, 32, 1, None, "Mark", None, None)
        title = dlg.text("Title", 55, 18, 274, 23, 3, "{\\Heading}" + heading)
        message = dlg.text("Body", 18, 54, 305, 34, 3, body)
        if key == "Finished":
            title.condition("Hide", "REMOVE")
            message.condition("Hide", "REMOVE")
            dlg.text("RemovedTitle", 55, 18, 274, 23, 2, "{\\Heading}卸载完成").condition("Show", "REMOVE")
            dlg.text("RemovedText", 18, 54, 305, 34, 2, "已移除 Codex Remote Client。").condition("Show", "REMOVE")
        if progress:
            bar = dlg.control("Bar", "ProgressBar", 18, 93, 304, 12, 3, None, None, None, None)
            bar.mapping("SetProgress", "Progress")
            continue
        dlg.line("Divider", 0, 119, 340, 1)
        ok = dlg.pushbutton("OK", 182 if action else 256, 130, 66, 20, 3,
                            action or "完成", "Cancel" if action else "OK")
        if key == "Maintenance":
            ok.event("[REMOVE]", "ALL", ordering=1)
        ok.event("EndDialog", "Return", ordering=2)
        if action:
            dlg.pushbutton("Cancel", 256, 130, 66, 20, 3, "取消", "OK").event("EndDialog", "Exit")
    search = ("AppSearch", "NOT INSTALLDIR AND (Installed OR OLDCLIENT)", 400)
    add_data(db, "InstallUISequence", [
        ("FindRelatedProducts", None, 100), ("LaunchConditions", None, 200),
        search,
        ("CostInitialize", None, 800), ("FileCost", None, 900), ("CostFinalize", None, 1000),
        ("Welcome", "NOT Installed", 1100), ("Maintenance", "Installed AND NOT REMOVE", 1110),
        ("Progress", None, 1200), ("ExecuteAction", None, 1300),
        ("Finished", None, -1),
        ("Cancelled", None, -2), ("Failed", None, -3),
    ])
    actions = {"CostInitialize", "FileCost", "CostFinalize", "InstallValidate",
               "InstallInitialize", "ProcessComponents", "UnpublishComponents",
               "UnpublishFeatures", "RemoveRegistryValues", "RemoveShortcuts",
               "RemoveFiles", "RemoveFolders", "InstallFiles", "CreateShortcuts",
               "WriteRegistryValues", "RegisterUser", "RegisterProduct",
               "PublishFeatures", "PublishProduct", "InstallFinalize"}
    add_data(db, "InstallExecuteSequence",
             [row for row in sequence.InstallExecuteSequence if row[0] in actions] +
             [("FindRelatedProducts", None, 100), ("LaunchConditions", None, 200),
              search, ("RemoveExistingProducts", "OLDCLIENT", 1520)])
    add_data(db, "AdminExecuteSequence", sequence.AdminExecuteSequence)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?",
                        default=APP / "build/windows/x64/runner/Release")
    args = parser.parse_args()
    if not m.AMD64:
        raise SystemExit("Use x64 Python 3.12")
    version = re.search(r"^version:\s*(\d+\.\d+\.\d+)", (APP / "pubspec.yaml").read_text(
        encoding="utf8"), re.M).group(1)
    files = payload(args.folder.resolve())
    output = APP.parent / "dist" / f"codex_remote_client-{version}-windows-x64.msi"
    output.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        path = Path(temp) / output.name
        db = database(path, version)
        add_files(db, files)
        wizard(db)
        db.Commit()
        db.Close()
        path.replace(output)
    print(f"{output} ({len(files)} files, {output.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
