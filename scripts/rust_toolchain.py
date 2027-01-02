"""The Rust toolchain the build scripts need, checked before a long build.

`tinyasr_native`, the speech engine, is Rust that its Dart build hook compiles.
The hook looks for cargo on the PATH and then in ~/.cargo/bin; so does this.
"""

import os
import re
import shutil
import subprocess
from pathlib import Path

MINIMUM = (1, 89)

ANDROID_TARGETS = ["aarch64-linux-android", "armv7-linux-androideabi",
                   "x86_64-linux-android"]
MACOS_TARGETS = ["aarch64-apple-darwin", "x86_64-apple-darwin"]


def check_rust(targets: list[str] | None = None) -> bool:
    """Whether Rust is here, new enough, and can build for [targets].

    Prints what to do when it is not.
    """
    rustc = shutil.which("rustc")
    if rustc is None:
        exe = "rustc.exe" if os.name == "nt" else "rustc"
        candidate = Path.home() / ".cargo" / "bin" / exe
        rustc = str(candidate) if candidate.exists() else None
    if rustc is None:
        print("Error: Rust not found; the speech engine is compiled with it.")
        print("Install it from https://rustup.rs")
        return False

    version = subprocess.run([rustc, "--version"], capture_output=True, text=True)
    found = re.search(r"rustc (\d+)\.(\d+)", version.stdout)
    if found is None:
        print(f"Error: {rustc} does not work: {version.stderr.strip()}")
        return False
    if (int(found[1]), int(found[2])) < MINIMUM:
        print(f"Error: {version.stdout.strip()} is too old; "
              f"{MINIMUM[0]}.{MINIMUM[1]} or newer is needed: rustup update")
        return False

    missing = []
    for target in targets or []:
        libdir = subprocess.run(
            [rustc, "--print", "target-libdir", "--target", target],
            capture_output=True, text=True)
        if libdir.returncode != 0 or not Path(libdir.stdout.strip()).is_dir():
            missing.append(target)
    if missing:
        print("Error: Rust cannot build for every platform needed. Run:")
        print(f"  rustup target add {' '.join(missing)}")
        return False
    return True
