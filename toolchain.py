#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile

PROJECT = Path(__file__).resolve().parent
LOCK = json.loads((PROJECT / "toolchain.lock.json").read_text())


def fail(message):
    raise SystemExit(f"ERROR: {message}")


def digest(path):
    value = hashlib.sha256()
    with open(path, "rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def verify_file(path, expected):
    if not path.is_file():
        fail(f"Missing {path}")
    actual = digest(path)
    if actual != expected:
        fail(f"Checksum mismatch for {path}: expected {expected}, found {actual}")


def property_value(path, name):
    if not path.is_file():
        fail(f"Missing {path}")
    for row in path.read_text().splitlines():
        if row.startswith(name + "="):
            return row.split("=", 1)[1].strip()
    fail(f"{path} does not contain {name}")


def release_value(java_home, name):
    value = property_value(Path(java_home) / "release", name)
    return value.strip('"')


def verify_java_home(java_home, expected_arch, expected_os, run_java=False):
    java_home = Path(java_home).expanduser().resolve()
    expected_version = LOCK["java"]["version"]
    if release_value(java_home, "IMPLEMENTOR") != "Eclipse Adoptium":
        fail(f"{java_home} is not an Eclipse Temurin JDK")
    if release_value(java_home, "FULL_VERSION") != expected_version:
        fail(f"{java_home} does not match Java {expected_version}")
    if release_value(java_home, "OS_ARCH") != expected_arch:
        fail(f"{java_home} does not target {expected_arch}")
    if release_value(java_home, "OS_NAME") != expected_os:
        fail(f"{java_home} does not target {expected_os}")
    if run_java:
        output = run_output([str(java_home / "bin/java"), "-version"])
        expected_runtime = expected_version.split("+", 1)[0]
        if f'"{expected_runtime}"' not in output:
            fail(f"Java version does not match {expected_runtime}: {output.splitlines()[0]}")


def run_output(arguments):
    try:
        return subprocess.run(arguments, check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        fail(f"Could not run {' '.join(map(str, arguments))}: {error}")


def verify(tools, java_home, java_mac_x64=None, java_windows_x64=None):
    tools = Path(tools).expanduser().resolve()
    java_home = Path(java_home).expanduser().resolve()
    required = [
        tools / "android-35/android.jar",
        tools / "android-15/aapt2",
        tools / "android-15/zipalign",
        tools / "android-15/lib/d8.jar",
        tools / "android-15/lib/apksigner.jar",
    ]
    for path in required:
        if not path.is_file():
            fail(f"Missing {path}")
    if not os.access(tools / "platform-tools/adb", os.X_OK):
        fail(f"{tools / 'platform-tools/adb'} is not executable")
    verify_file(tools / "json.jar", LOCK["dependencies"]["json"]["sha256"])
    verify_file(tools / "zxing.jar", LOCK["dependencies"]["zxing"]["sha256"])
    verify_file(tools / "bcprov.jar", LOCK["dependencies"]["bcprov"]["sha256"])
    if property_value(tools / "android-35/source.properties", "AndroidVersion.ApiLevel") != str(LOCK["android"]["api"]):
        fail("Android platform API does not match toolchain.lock.json")
    if property_value(tools / "android-35/source.properties", "Pkg.Revision") != LOCK["android"]["platformRevision"]:
        fail("Android platform revision does not match toolchain.lock.json")
    if property_value(tools / "android-15/source.properties", "Pkg.Revision") != LOCK["android"]["buildTools"]:
        fail("Android build-tools version does not match toolchain.lock.json")
    if property_value(tools / "platform-tools/source.properties", "Pkg.Revision") != LOCK["android"]["platformTools"]:
        fail("Android platform-tools version does not match toolchain.lock.json")
    verify_java_home(java_home, "aarch64", "Darwin", run_java=True)
    if java_mac_x64:
        verify_java_home(java_mac_x64, "x86_64", "Darwin")
    if java_windows_x64:
        verify_java_home(java_windows_x64, "x86_64", "Windows")
        if property_value(tools / "platform-tools-windows/source.properties", "Pkg.Revision") != LOCK["android"]["platformTools"]:
            fail("Windows Android platform-tools version does not match toolchain.lock.json")
    xcode = run_output(["xcodebuild", "-version"])
    expected_xcode = f"Xcode {LOCK['xcode']['version']}"
    expected_build = f"Build version {LOCK['xcode']['build']}"
    if expected_xcode not in xcode or expected_build not in xcode:
        fail(f"Xcode does not match the lock: expected {expected_xcode}, {expected_build}")
    print(f"Verified locked toolchain: Android API {LOCK['android']['api']}, build-tools {LOCK['android']['buildTools']}, platform-tools {LOCK['android']['platformTools']}, Java {LOCK['java']['version']}, {expected_xcode}")


def artifact(name):
    if name in LOCK["android"]["artifacts"]:
        return LOCK["android"]["artifacts"][name]
    if name in LOCK["dependencies"]:
        return LOCK["dependencies"][name]
    if name.startswith("java-"):
        return LOCK["java"]["artifacts"][name.removeprefix("java-")]
    fail(f"Unknown locked artifact {name}")


def download(name, cache):
    metadata = artifact(name)
    suffix = ".zip" if metadata["url"].endswith(".zip") else ".tar.gz" if metadata["url"].endswith(".tar.gz") else ".jar"
    target = cache / f"{name}{suffix}"
    if not target.exists() or digest(target) != metadata["sha256"]:
        temporary = target.with_suffix(target.suffix + ".download")
        temporary.unlink(missing_ok=True)
        print(f"Downloading {name}")
        urllib.request.urlretrieve(metadata["url"], temporary)
        verify_file(temporary, metadata["sha256"])
        temporary.replace(target)
    verify_file(target, metadata["sha256"])
    return target


def unpack(archive, destination):
    temporary = Path(tempfile.mkdtemp(prefix="skiff-toolchain-"))
    try:
        if archive.name.endswith(".zip"):
            with zipfile.ZipFile(archive) as bundle:
                bundle.extractall(temporary)
        else:
            with tarfile.open(archive) as bundle:
                for member in bundle.getmembers():
                    target = (temporary / member.name).resolve()
                    if temporary.resolve() not in target.parents and target != temporary.resolve():
                        fail(f"Unsafe path in {archive}: {member.name}")
                bundle.extractall(temporary)
        children = list(temporary.iterdir())
        source = children[0] if len(children) == 1 and children[0].is_dir() else temporary
        shutil.rmtree(destination, ignore_errors=True)
        shutil.copytree(source, destination)
    finally:
        shutil.rmtree(temporary, ignore_errors=True)


def bootstrap(root, all_targets):
    root = Path(root).expanduser().resolve()
    cache = root / "archives"
    cache.mkdir(parents=True, exist_ok=True)
    platform = download("platform", cache)
    build_tools = download("buildTools", cache)
    platform_tools = download("platformTools", cache)
    json_jar = download("json", cache)
    zxing_jar = download("zxing", cache)
    bcprov_jar = download("bcprov", cache)
    java_arm = download("java-mac-arm64", cache)

    unpack(platform, root / "android-35")
    unpack(build_tools, root / "android-15")
    unpack(platform_tools, root / "platform-tools")
    (root / "platform-tools/adb").chmod(0o755)
    shutil.copy2(json_jar, root / "json.jar")
    shutil.copy2(zxing_jar, root / "zxing.jar")
    shutil.copy2(bcprov_jar, root / "bcprov.jar")
    unpack(java_arm, root / "jdk-mac-arm64")
    if all_targets:
        unpack(download("java-mac-x64", cache), root / "jdk-mac-x64")
        unpack(download("java-windows-x64", cache), root / "jdk-windows-x64")
        unpack(download("platformToolsWindows", cache), root / "platform-tools-windows")

    java_home = root / "jdk-mac-arm64/Contents/Home"
    java_mac_x64 = root / "jdk-mac-x64/Contents/Home" if all_targets else None
    java_windows_x64 = root / "jdk-windows-x64" if all_targets else None
    verify(root, java_home, java_mac_x64, java_windows_x64)
    print(f"export SKIFF_ANDROID_TOOLS={json.dumps(str(root))}")
    print(f"export JAVA_HOME={json.dumps(str(java_home))}")
    if all_targets:
        print(f"export SKIFF_JAVA_MAC_X64={json.dumps(str(root / 'jdk-mac-x64/Contents/Home'))}")
        print(f"export SKIFF_JAVA_WINDOWS_X64={json.dumps(str(root / 'jdk-windows-x64'))}")


def main():
    if len(sys.argv) < 2:
        fail("Usage: toolchain.py verify TOOLS JAVA_HOME [JAVA_MAC_X64 JAVA_WINDOWS_X64] | bootstrap ROOT [--all-targets]")
    if sys.argv[1] == "verify" and len(sys.argv) in (4, 6):
        verify(sys.argv[2], sys.argv[3], *sys.argv[4:])
    elif sys.argv[1] == "bootstrap" and len(sys.argv) in (3, 4):
        bootstrap(sys.argv[2], len(sys.argv) == 4 and sys.argv[3] == "--all-targets")
    else:
        fail("Usage: toolchain.py verify TOOLS JAVA_HOME [JAVA_MAC_X64 JAVA_WINDOWS_X64] | bootstrap ROOT [--all-targets]")


if __name__ == "__main__":
    main()
