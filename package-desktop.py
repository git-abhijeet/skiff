#!/usr/bin/env python3
from pathlib import Path
import os
import stat
import sys
import zipfile

project = Path(__file__).resolve().parent
build = project / "Desktop/build"
runtime = build / "runtime-windows-x64"
tools_root = Path(os.environ.get("PHONEBRIDGE_ANDROID_TOOLS", ""))
platform_tools = tools_root / "platform-tools-windows"
output = project / "dist/PhoneBridge-Windows-x64.zip"

required = [
    build / "PhoneBridge-Peer.jar",
    build / "ZXing-LICENSE.txt",
    build / "ZXing-NOTICE.txt",
    runtime / "bin/java.exe",
    platform_tools / "adb.exe",
    platform_tools / "AdbWinApi.dll",
    platform_tools / "AdbWinUsbApi.dll",
    platform_tools / "NOTICE.txt",
    platform_tools / "source.properties",
]
for path in required:
    if not path.exists():
        raise SystemExit(f"ERROR: Missing {path}. Build the target runtimes first.")

files = {
    "PhoneBridge/PhoneBridge-Peer.jar": build / "PhoneBridge-Peer.jar",
    "PhoneBridge/ZXing-LICENSE.txt": build / "ZXing-LICENSE.txt",
    "PhoneBridge/ZXing-NOTICE.txt": build / "ZXing-NOTICE.txt",
    "PhoneBridge/platform-tools/adb.exe": platform_tools / "adb.exe",
    "PhoneBridge/platform-tools/AdbWinApi.dll": platform_tools / "AdbWinApi.dll",
    "PhoneBridge/platform-tools/AdbWinUsbApi.dll": platform_tools / "AdbWinUsbApi.dll",
    "PhoneBridge/platform-tools/NOTICE.txt": platform_tools / "NOTICE.txt",
    "PhoneBridge/platform-tools/source.properties": platform_tools / "source.properties",
}
for path in runtime.rglob("*"):
    if path.is_file():
        files["PhoneBridge/runtime/" + path.relative_to(runtime).as_posix()] = path

output.parent.mkdir(parents=True, exist_ok=True)
temporary = output.with_suffix(".zip.tmp")
temporary.unlink(missing_ok=True)
with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as bundle:
    launcher = b'@echo off\r\n"%~dp0runtime\\bin\\java.exe" -jar "%~dp0PhoneBridge-Peer.jar"\r\n'
    info = zipfile.ZipInfo("PhoneBridge/PhoneBridge.cmd", (2026, 1, 1, 0, 0, 0))
    info.external_attr = (stat.S_IFREG | 0o644) << 16
    bundle.writestr(info, launcher)
    for name, path in sorted(files.items()):
        info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
        mode = 0o755 if "/bin/" in name or name.endswith(".exe") or name.endswith(".dll") else 0o644
        info.external_attr = (stat.S_IFREG | mode) << 16
        bundle.writestr(info, path.read_bytes())
temporary.replace(output)
print(f"Built {output}")
