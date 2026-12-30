#!/usr/bin/env python3
"""Build and install StoGram on Arch Linux.

The script checks the build/runtime dependencies, compiles StoGram with the Odin
compiler, and installs the binary together with the vendored TDLib shared
library into the system prefix (default: /usr/local).

Examples:
    ./build.py                     # check, build and install to /usr/local
    ./build.py --check-only        # only verify dependencies
    ./build.py --build-only        # check and compile, don't install
    ./build.py --prefix ~/.local   # install into ~/.local/bin
    ./build.py --install-deps      # install missing Arch packages via pacman
"""

from __future__ import annotations

import argparse
import os
import platform
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Final, Sequence

PROJECT_ROOT: Final[Path] = Path(__file__).resolve().parent
SRC_DIR: Final[Path] = PROJECT_ROOT / "src"
VENDOR_TDLIB_LIB_DIR: Final[Path] = PROJECT_ROOT / "vendor" / "tdlib" / "lib"
VENDOR_TDLIB_FILE: Final[Path] = VENDOR_TDLIB_LIB_DIR / "libtdjson.so.1.8.65"
BUILD_DIR: Final[Path] = PROJECT_ROOT / "build"
BUILD_BINARY: Final[Path] = BUILD_DIR / "stogram"

ARCH_REQUIRED_PACKAGES: Final[tuple[str, ...]] = (
    "odin",
    "notcurses",
    "pkgconf",
    "clang",
)

ARCH_OPTIONAL_PACKAGES: Final[tuple[str, ...]] = (
    "wl-clipboard",
    "xclip",
    "mpv",
    "nsxiv",
    "xdg-utils",
    "yazi",
)


class BuildError(RuntimeError):
    """A user-facing build/install failure."""


@dataclass(frozen=True)
class Options:
    check_only: bool
    build_only: bool
    install_deps: bool
    prefix: Path
    verbose: bool


@dataclass(frozen=True)
class DependencyStatus:
    name: str
    ok: bool
    detail: str
    arch_package: str | None = None


@dataclass(frozen=True)
class RunResult:
    returncode: int
    stdout: str
    stderr: str


def run_command(
    command: Sequence[str],
    *,
    cwd: Path | None = None,
    check: bool = False,
    stream: bool = False,
) -> RunResult:
    try:
        completed = subprocess.run(
            list(command),
            cwd=cwd,
            text=True,
            capture_output=not stream,
            check=False,
        )
    except FileNotFoundError as exc:
        raise BuildError(f"Required command not found: {command[0]}") from exc
    except OSError as exc:
        raise BuildError(f"Failed to run {command[0]}: {exc}") from exc

    stdout = completed.stdout or ""
    stderr = completed.stderr or ""
    if check and completed.returncode != 0:
        details = (stderr or stdout).strip()
        message = f"Command failed ({completed.returncode}): {' '.join(command)}"
        if details:
            message = f"{message}\n{details}"
        raise BuildError(message)

    return RunResult(
        returncode=completed.returncode,
        stdout=stdout,
        stderr=stderr,
    )


def read_os_release() -> dict[str, str]:
    result: dict[str, str] = {}
    path = Path("/etc/os-release")
    if not path.is_file():
        return result
    try:
        content = path.read_text(encoding="utf-8")
    except OSError:
        return result

    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        result[key.strip()] = value.strip().strip('"').strip("'")
    return result


def is_arch_linux() -> bool:
    os_release = read_os_release()
    os_id = os_release.get("ID", "").lower()
    like = os_release.get("ID_LIKE", "").lower().split()
    return os_id == "arch" or "arch" in like


def command_version(path: str, args: Sequence[str]) -> str:
    try:
        result = run_command([path, *args])
    except BuildError:
        return "unknown version"
    if result.returncode != 0:
        return "unknown version"
    lines = (result.stdout or result.stderr).strip().splitlines()
    return lines[0].strip() if lines else "unknown version"


def check_odin() -> DependencyStatus:
    odin = shutil.which("odin")
    if odin is None:
        return DependencyStatus(
            "Odin compiler",
            False,
            "odin not found in PATH",
            "odin",
        )
    version = command_version(odin, ["version"])
    return DependencyStatus("Odin compiler", True, f"{version} ({odin})")


def check_pkg_config() -> DependencyStatus:
    pkg_config = shutil.which("pkg-config") or shutil.which("pkgconf")
    if pkg_config is None:
        return DependencyStatus(
            "pkg-config",
            False,
            "pkg-config/pkgconf not found in PATH",
            "pkgconf",
        )
    version = command_version(pkg_config, ["--version"])
    return DependencyStatus("pkg-config", True, f"{version} ({pkg_config})")


def pkg_config_libs() -> str:
    pkg_config = shutil.which("pkg-config") or shutil.which("pkgconf")
    if pkg_config is None:
        raise BuildError("pkg-config/pkgconf is required to locate notcurses")
    result = run_command([pkg_config, "--libs", "notcurses", "notcurses-ffi"])
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise BuildError(
            "Could not find notcurses development files via pkg-config.\n"
            "Install the Arch package: sudo pacman -S --needed notcurses"
            + (f"\n{detail}" if detail else "")
        )
    libs = result.stdout.strip()
    if not libs:
        raise BuildError("pkg-config returned no library flags for notcurses")
    return libs


def check_notcurses() -> DependencyStatus:
    pkg_config = shutil.which("pkg-config") or shutil.which("pkgconf")
    if pkg_config is None:
        return DependencyStatus(
            "notcurses",
            False,
            "cannot query pkg-config",
            "notcurses",
        )
    result = run_command([pkg_config, "--exists", "notcurses", "notcurses-ffi"])
    if result.returncode != 0:
        return DependencyStatus(
            "notcurses",
            False,
            "pkg-config modules notcurses / notcurses-ffi not found",
            "notcurses",
        )
    libs = run_command([pkg_config, "--modversion", "notcurses"])
    version = libs.stdout.strip() or "unknown version"
    return DependencyStatus("notcurses", True, f"version {version}")


def check_linker() -> DependencyStatus:
    for tool in ("clang", "gcc", "cc"):
        path = shutil.which(tool)
        if path is not None:
            version = command_version(path, ["--version"])
            return DependencyStatus("C linker", True, f"{tool} ({version})")
    return DependencyStatus(
        "C linker",
        False,
        "no C linker found in PATH (need clang/gcc/cc)",
        "clang",
    )


def check_vendored_tdlib() -> DependencyStatus:
    if not VENDOR_TDLIB_FILE.is_file():
        return DependencyStatus(
            "vendored TDLib",
            False,
            f"missing {VENDOR_TDLIB_FILE.relative_to(PROJECT_ROOT)}",
        )
    size_mb = VENDOR_TDLIB_FILE.stat().st_size / (1024 * 1024)
    return DependencyStatus(
        "vendored TDLib",
        True,
        f"{VENDOR_TDLIB_FILE.name} ({size_mb:.1f} MiB)",
    )


def check_sources() -> DependencyStatus:
    if not (SRC_DIR / "main.odin").is_file():
        return DependencyStatus("source tree", False, f"missing {SRC_DIR / 'main.odin'}")
    return DependencyStatus("source tree", True, str(SRC_DIR))


def collect_dependency_status() -> list[DependencyStatus]:
    return [
        check_odin(),
        check_pkg_config(),
        check_notcurses(),
        check_linker(),
        check_vendored_tdlib(),
        check_sources(),
    ]


def print_dependency_report(statuses: Sequence[DependencyStatus]) -> None:
    print("Dependency check:")
    for status in statuses:
        marker = "ok" if status.ok else "FAIL"
        print(f"  [{marker:>4}] {status.name}: {status.detail}")


def print_optional_tools() -> None:
    def found_any(names: Sequence[str]) -> str | None:
        for name in names:
            path = shutil.which(name)
            if path is not None:
                return f"{name} ({path})"
        return None

    checks: list[tuple[str, str | None, str]] = [
        (
            "clipboard image paste",
            found_any(("wl-paste", "xclip")),
            "wl-clipboard or xclip",
        ),
        ("media player", found_any(("mpv", "xdg-open")), "mpv / xdg-utils"),
        ("image viewer", found_any(("nsxiv",)), "nsxiv"),
        ("file picker", found_any(("yazi", "lf", "ranger")), "yazi / lf / ranger"),
    ]

    print("Optional tools:")
    for name, found, packages in checks:
        if found is not None:
            print(f"  [ ok ] {name}: {found}")
        else:
            print(f"  [ -- ] {name}: not found (Arch: {packages})")


def missing_arch_packages(statuses: Sequence[DependencyStatus]) -> list[str]:
    packages: list[str] = []
    for status in statuses:
        if not status.ok and status.arch_package is not None:
            if status.arch_package not in packages:
                packages.append(status.arch_package)
    return packages


def run_privileged(command: Sequence[str]) -> None:
    if os.geteuid() == 0:
        run_command(command, check=True, stream=True)
        return
    sudo = shutil.which("sudo")
    if sudo is None:
        raise BuildError(
            "Root privileges are required for this step, but sudo was not found.\n"
            "Run the script as root or choose a writable --prefix."
        )
    run_command([sudo, *command], check=True, stream=True)


def install_missing_arch_packages(packages: Sequence[str]) -> None:
    if not packages:
        return
    if not is_arch_linux():
        raise BuildError("--install-deps is only supported on Arch Linux")
    pacman = shutil.which("pacman")
    if pacman is None:
        raise BuildError("pacman not found; cannot install dependencies")
    print(f"Installing Arch packages: {' '.join(packages)}")
    run_privileged([pacman, "-S", "--needed", *packages])


def build_project(options: Options) -> Path:
    libs = pkg_config_libs()
    BUILD_DIR.mkdir(parents=True, exist_ok=True)

    # Odin's vendor:lua/5.4 binds its static archive via `-l:<abs path>`; the
    # leading `-L/` lets GNU ld resolve that absolute archive path.
    linker_flags = (
        f"-L/ -L{VENDOR_TDLIB_LIB_DIR} -ltdjson -Wl,-rpath,$ORIGIN {libs}"
    )
    command: list[str] = [
        "odin",
        "build",
        str(SRC_DIR),
        f"-out:{BUILD_BINARY}",
        "-debug",
        "-ignore-unknown-attributes",
        f"-extra-linker-flags:{linker_flags}",
    ]

    if options.verbose:
        print(f"Build command: {' '.join(command)}")
    print(f"Building {BUILD_BINARY.relative_to(PROJECT_ROOT)} ...")
    run_command(command, cwd=PROJECT_ROOT, check=True, stream=options.verbose)

    if not BUILD_BINARY.is_file():
        raise BuildError(f"Odin finished but did not produce {BUILD_BINARY}")
    return BUILD_BINARY


def path_is_writable(path: Path) -> bool:
    probe = path
    while not probe.exists() and probe != probe.parent:
        probe = probe.parent
    return os.access(probe, os.W_OK)


def install_file(source: Path, destination: Path, mode: str) -> None:
    if not path_is_writable(destination.parent):
        run_privileged(["install", f"-Dm{mode}", str(source), str(destination)])
        return
    run_command(
        ["install", f"-Dm{mode}", str(source), str(destination)],
        check=True,
        stream=True,
    )


def install_project(options: Options, binary: Path) -> None:
    bin_dir = options.prefix / "bin"
    target_binary = bin_dir / "stogram"
    target_tdlib = bin_dir / VENDOR_TDLIB_FILE.name

    print(f"Installing to {bin_dir} ...")
    install_file(binary, target_binary, "755")
    install_file(VENDOR_TDLIB_FILE, target_tdlib, "644")

    print(f"Installed {target_binary}")
    print(f"Installed {target_tdlib}")
    if str(bin_dir) not in os.environ.get("PATH", "").split(os.pathsep):
        print(f"Note: {bin_dir} is not currently in PATH.")


def parse_args(argv: Sequence[str]) -> Options:
    parser = argparse.ArgumentParser(
        description="Check, build and install StoGram on Arch Linux.",
    )
    parser.add_argument(
        "--check-only",
        action="store_true",
        help="only check dependencies and exit",
    )
    parser.add_argument(
        "--build-only",
        action="store_true",
        help="check and compile, but do not install",
    )
    parser.add_argument(
        "--install-deps",
        action="store_true",
        help="install missing required Arch packages with pacman",
    )
    parser.add_argument(
        "--prefix",
        type=Path,
        default=Path("/usr/local"),
        help="installation prefix (default: /usr/local)",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="show detailed subprocess output",
    )
    parsed = parser.parse_args(argv)

    prefix = parsed.prefix.expanduser().resolve()
    return Options(
        check_only=bool(parsed.check_only),
        build_only=bool(parsed.build_only),
        install_deps=bool(parsed.install_deps),
        prefix=prefix,
        verbose=bool(parsed.verbose),
    )


def main(argv: Sequence[str] | None = None) -> int:
    options = parse_args(sys.argv[1:] if argv is None else argv)

    print(
        f"StoGram build helper — Python {platform.python_version()} on "
        f"{read_os_release().get('PRETTY_NAME', platform.platform())}"
    )
    if not is_arch_linux():
        print("Note: this helper targets Arch Linux; continuing with generic checks.")

    statuses = collect_dependency_status()
    if options.install_deps:
        missing = missing_arch_packages(statuses)
        if missing:
            install_missing_arch_packages(missing)
            statuses = collect_dependency_status()

    print_dependency_report(statuses)
    print_optional_tools()

    failed = [status for status in statuses if not status.ok]
    if failed:
        missing = missing_arch_packages(statuses)
        sys.stdout.flush()
        print("Missing required dependencies.", file=sys.stderr)
        if is_arch_linux() and missing:
            print(
                f"Arch Linux: sudo pacman -S --needed {' '.join(missing)}",
                file=sys.stderr,
            )
        return 1

    if options.check_only:
        return 0

    binary = build_project(options)
    if options.build_only:
        print(f"Built {binary}")
        return 0

    install_project(options, binary)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BuildError as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
