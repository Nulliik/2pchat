"""Build the recognizer from pinned source. Other speech models are downloaded by the user.

Usage: build_tinyasr.py <clang of the Android NDK> <output>
       build_tinyasr.py windows <output>
"""
import gzip
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request

REVISION = "ded454fb883c967cbb970a866170ada4b7f85fc9"
BASE = f"https://raw.githubusercontent.com/dkaraush/tinyasr/{REVISION}/"
TARGETS = {
    "arm64-v8a": ("aarch64-linux-android", "aarch64-linux-android24"),
    "armeabi-v7a": ("thumbv7neon-linux-androideabi", "armv7a-linux-androideabi24"),
    "x86_64": ("x86_64-linux-android", "x86_64-linux-android24"),
}
ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "android/.gradle/tinyasr"


def prepare(source, assets):
    # What an earlier version put here must not get into the package.
    shutil.rmtree(assets, ignore_errors=True)
    assets.mkdir(parents=True)
    shutil.copyfile(ROOT.parents[1] / "2pchatGO/android/core-go/pkg/engine/speech_models.json", assets / "languages.json")
    for line in Path(__file__).with_name("tinyasr.sha256").read_text().splitlines():
        digest, name = line.split()
        cached = CACHE / name
        if not cached.exists() or hashlib.sha256(cached.read_bytes()).hexdigest() != digest:
            with urllib.request.urlopen(BASE + name, timeout=120) as response:
                data = response.read()
            if hashlib.sha256(data).hexdigest() != digest:
                raise RuntimeError(f"TinyASR checksum mismatch for {name}")
            cached.parent.mkdir(parents=True, exist_ok=True)
            cached.write_bytes(data)
        if name.endswith(".gz"):
            with gzip.open(cached) as raw, (assets / cached.stem).open("wb") as target:
                shutil.copyfileobj(raw, target)
        elif name.startswith("LICENSE"):
            shutil.copyfile(cached, assets / name)
        else:
            (source / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(cached, source / name)


def build_windows(output):
    # The linker's helper processes may still hold the folder at the end.
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as work:
        source = Path(work)
        assets = output / "asr"
        prepare(source, assets)
        # The runner has no JSON parser: name, sizes, hash and languages of a pack on each line.
        catalog = assets / "languages.json"
        (assets / "packs.txt").write_text("".join(
            f"{name} {pack['bytes']} {pack['raw']} {pack['sha256']} {','.join(pack['languages'])}\n"
            for name, pack in json.loads(catalog.read_text()).items()
        ), newline="\n")
        catalog.unlink()
        target = "x86_64-pc-windows-msvc"
        # A library of its own, so that a debug build of the runner may use another C runtime.
        subprocess.run([
            os.environ.get("CARGO", "cargo"), "rustc", "--release", "--offline", "--lib",
            "--features", "c-api", "--target", target, "--crate-type", "cdylib",
        ], cwd=source, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env={
            **os.environ,
            "CARGO_TARGET_DIR": str(source / "target"),
            "RUSTFLAGS": "-C target-feature=+crt-static",
        })
        built = source / "target" / target / "release"
        shutil.copytree(source / "include", output / "include", dirs_exist_ok=True)
        shutil.copyfile(built / "tinyasr.dll.lib", output / "tinyasr.lib")
        shutil.copyfile(built / "tinyasr.dll", output / "tinyasr.dll")


def build(clang, output):
    with tempfile.TemporaryDirectory() as work:
        source = Path(work)
        prepare(source, output / "assets/asr")
        for abi, (target, android) in TARGETS.items():
            dest = output / "jniLibs" / abi
            dest.mkdir(parents=True, exist_ok=True)
            subprocess.run([
                "cargo", "build", "--release", "--offline", "--lib",
                "--features", "c-api", "--target", target,
            ], cwd=source, check=True, env={**os.environ, "CARGO_TARGET_DIR": str(source / "target")})
            subprocess.run([
                clang, "--target=" + android, "-O2", "-shared", "-fPIC",
                "-Wl,-z,max-page-size=16384", "-Wl,--no-undefined", "-Wl,--exclude-libs,ALL",
                "-Wl,-soname,libvoice_asr.so", "-s", "-I", source / "include",
                ROOT / "android/app/src/main/cpp/transcribe.c",
                source / "target" / target / "release/libtinyasr.a",
                "-landroid", "-ldl", "-lm", "-llog", "-o", dest / "libvoice_asr.so",
            ], check=True)


if __name__ == "__main__":
    target, output = sys.argv[1], Path(sys.argv[2]).resolve()
    if target == "windows":
        try:
            build_windows(output)
        except Exception as failure:
            # Flutter shows only the lines of a build that look like this.
            details = (getattr(failure, "stdout", None) or b"").decode(errors="replace")
            for line in [*details.splitlines(), repr(failure)]:
                print(f"build_tinyasr.py: error TINYASR: {line}")
            sys.exit(1)
    else:
        build(target, output)
