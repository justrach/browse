#!/usr/bin/env python3
"""Render structured Markdown release notes for a browse GitHub Release."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

KNOWN_ROOT_FILES = frozenset({
    "bench",
    "fresh.sh",
    "graff-issue",
    "publish.sh",
    "release.sh",
    "shield-lists",
    "tap.sh",
    "webkit-floor",
})

ARCH_LABELS = {
    "universal": (
        "Universal (Apple Silicon & Intel)",
        "Universal (`arm64` + `x86_64`)",
    ),
    "arm64": (
        "Apple Silicon",
        "Apple Silicon (`arm64`)",
    ),
    "x86_64": (
        "Intel",
        "Intel (`x86_64`)",
    ),
}


def parse_version(text: str) -> tuple[int, int, int]:
    cleaned = text.strip()
    if cleaned.startswith("v"):
        cleaned = cleaned[1:]
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", cleaned)
    if not match:
        raise ValueError(f"Expected X.Y.Z version, got {text!r}")
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def normalize_sha256(value: str | None) -> str | None:
    if not value:
        return None
    cleaned = value.strip().lower()
    if cleaned.startswith("sha256:"):
        cleaned = cleaned[len("sha256:") :]
    cleaned = cleaned.strip()
    return cleaned or None


def file_sha256_and_size(path: Path) -> tuple[str, int]:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest(), path.stat().st_size


def format_size(num_bytes: int) -> str:
    if num_bytes >= 1024 * 1024:
        return f"{num_bytes / (1024 * 1024):.1f} MiB"
    if num_bytes >= 1024:
        return f"{num_bytes / 1024:.1f} KiB"
    return f"{num_bytes} B"


def detect_arch(app_path: Path) -> str | None:
    binary = app_path / "Contents" / "MacOS" / "Browse"
    if not binary.exists():
        return None
    result = subprocess.run(
        ["lipo", "-archs", str(binary)],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    archs = set(result.stdout.split())
    if {"arm64", "x86_64"}.issubset(archs):
        return "universal"
    if "arm64" in archs:
        return "arm64"
    if "x86_64" in archs:
        return "x86_64"
    return None


def read_app_plist(app_path: Path) -> tuple[str | None, str | None]:
    plist_path = app_path / "Contents" / "Info.plist"
    if not plist_path.is_file():
        return None, None
    with plist_path.open("rb") as handle:
        info = plistlib.load(handle)
    build_raw = info.get("CFBundleVersion")
    min_sys_raw = info.get("LSMinimumSystemVersion")
    build = str(build_raw).strip() if build_raw is not None else None
    min_sys = str(min_sys_raw).strip() if min_sys_raw is not None else None
    return (build or None), (min_sys or None)


def is_file_token(token: str) -> bool:
    stripped = token.strip()
    if len(stripped) < 3 or not (stripped.startswith("`") and stripped.endswith("`")):
        return False
    inner = stripped[1:-1].strip()
    if not inner or "`" in inner:
        return False
    if inner in KNOWN_ROOT_FILES:
        return True
    if "/" in inner:
        return True
    return bool(re.fullmatch(r"[A-Za-z0-9._*?+-]+\.[A-Za-z][A-Za-z0-9]*", inner))


def strip_trailing_file_parens(bold_title: str) -> str:
    match = re.match(r"^(.*?)\s+\(([^()]+)\)$", bold_title)
    if not match:
        return bold_title
    tokens = [part.strip() for part in match.group(2).split(",")]
    if tokens and all(is_file_token(token) for token in tokens):
        return match.group(1)
    return bold_title


def clean_changelog_line(line: str) -> str:
    match = re.match(r"^(\s*-\s+\*\*)(.+?)(\*\*)(.*)$", line)
    if not match:
        return line
    prefix, title, closing, suffix = match.groups()
    cleaned_title = strip_trailing_file_parens(title)
    return f"{prefix}{cleaned_title}{closing}{suffix}"


def extract_changelog_section(changelog_text: str, version: str) -> str | None:
    heading_re = re.compile(rf"^##\s+{re.escape(version)}(?:\b|\s|$).*$", re.M)
    heading_match = heading_re.search(changelog_text)
    if not heading_match:
        return None

    after_heading = changelog_text[heading_match.end() :]
    next_heading = re.search(r"^##\s+", after_heading, re.M)
    raw_section = after_heading[: next_heading.start()] if next_heading else after_heading

    lines = [clean_changelog_line(line) for line in raw_section.splitlines()]
    while lines and not lines[0].strip():
        lines.pop(0)
    while lines and not lines[-1].strip():
        lines.pop()

    if not lines:
        return None
    return "\n".join(lines)


def read_first_paragraph(notes_text: str) -> str | None:
    lines: list[str] = []
    started = False
    for line in notes_text.splitlines():
        stripped = line.strip()
        if stripped:
            lines.append(stripped)
            started = True
        elif started:
            break
    if not lines:
        return None
    return " ".join(lines)


def find_prev_tag(
    version_tuple: tuple[int, int, int],
    changelog_text: str | None,
    git_dir: Path | None = None,
) -> str | None:
    if changelog_text:
        candidates: list[tuple[int, int, int]] = []
        for raw_ver in re.findall(r"^##\s+(\d+\.\d+\.\d+)\b", changelog_text, re.M):
            parsed = parse_version(raw_ver)
            if parsed < version_tuple:
                candidates.append(parsed)
        if candidates:
            best = max(candidates)
            return f"v{best[0]}.{best[1]}.{best[2]}"

    cwd = str(git_dir) if git_dir and git_dir.exists() else None
    result = subprocess.run(
        ["git", "tag", "-l", "v*"],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode == 0:
        tag_candidates: list[tuple[int, int, int]] = []
        for tag in result.stdout.splitlines():
            match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", tag.strip())
            if not match:
                continue
            parsed = (int(match.group(1)), int(match.group(2)), int(match.group(3)))
            if parsed < version_tuple:
                tag_candidates.append(parsed)
        if tag_candidates:
            best = max(tag_candidates)
            return f"v{best[0]}.{best[1]}.{best[2]}"

    return None


def render_release_notes(
    *,
    repo: str,
    version: str,
    changelog_text: str | None = None,
    summary_text: str | None = None,
    build: str | None = None,
    min_macos: str | None = None,
    arch: str = "universal",
    dmg_sha256: str | None = None,
    dmg_size: int | None = None,
    zip_sha256: str | None = None,
    zip_size: int | None = None,
    prev_tag: str | None = None,
    git_dir: Path | None = None,
) -> str:
    version_tuple = parse_version(version)
    clean_version = f"{version_tuple[0]}.{version_tuple[1]}.{version_tuple[2]}"

    if arch not in ARCH_LABELS:
        raise ValueError(f"Unsupported arch {arch!r}")
    arch_banner, arch_table = ARCH_LABELS[arch]

    has_build_metadata = any([
        build,
        min_macos,
        dmg_sha256,
        zip_sha256,
    ])
    banner_min_macos = min_macos or "14.0"

    dmg_url = f"https://github.com/{repo}/releases/download/v{clean_version}/browse.dmg"
    size_suffix = f" ({format_size(dmg_size)})" if dmg_size is not None and dmg_size > 0 else ""

    sections: list[str] = []

    sections.append(
        "\n".join([
            f"> **Download:** [**browse.dmg**]({dmg_url}){size_suffix} · macOS {banner_min_macos}+ · {arch_banner} · Signed & Apple notarized",
            ">",
            "> Drag **browse** into Applications to install. Existing installs update automatically in the background (or via **Settings › About › Check now**).",
        ])
    )

    body_section = extract_changelog_section(changelog_text, clean_version) if changelog_text else None
    if body_section:
        sections.append(body_section)
    elif summary_text and summary_text.strip():
        sections.append(f"### What's New\n\n{summary_text.strip()}")

    norm_dmg_sha = normalize_sha256(dmg_sha256)
    norm_zip_sha = normalize_sha256(zip_sha256)
    checksum_lines: list[str] = []
    if norm_dmg_sha:
        checksum_lines.append(f"{norm_dmg_sha}  browse.dmg")
    if norm_zip_sha:
        checksum_lines.append(f"{norm_zip_sha}  browse.zip")

    if has_build_metadata:
        build_suffix = f" (build `{build}`)" if build else ""
        details_summary = (
            "Build details & SHA-256 verification"
            if checksum_lines
            else "Build details"
        )
        details_parts = [
            "<details>",
            f"<summary><strong>{details_summary}</strong></summary>",
            "",
            "| Field | Value |",
            "| --- | --- |",
            f"| **Version** | `{clean_version}`{build_suffix} |",
            f"| **Platform** | macOS {banner_min_macos}+ · {arch_table} |",
            "| **Signing** | Developer ID Application · Apple notarized & stapled |",
        ]
        if checksum_lines:
            verify_target = "browse.dmg" if norm_dmg_sha else "browse.zip"
            verify_label = (
                "Verify the disk image in Terminal:"
                if norm_dmg_sha
                else "Verify the archive in Terminal:"
            )
            details_parts.extend([
                "",
                "```text",
                *checksum_lines,
                "```",
                "",
                verify_label,
                "```sh",
                f"shasum -a 256 {verify_target}",
                "```",
            ])
        details_parts.extend(["", "</details>"])
        sections.append("\n".join(details_parts))

    resolved_prev_tag = prev_tag or find_prev_tag(version_tuple, changelog_text, git_dir=git_dir)
    footer_links: list[str] = []
    if resolved_prev_tag:
        compare_url = f"https://github.com/{repo}/compare/{resolved_prev_tag}...v{clean_version}"
        footer_links.append(f"**Full Changelog:** [`{resolved_prev_tag}...v{clean_version}`]({compare_url})")
    footer_links.append(f"**[CHANGELOG.md](https://github.com/{repo}/blob/main/CHANGELOG.md)**")
    footer_links.append(f"**[All releases](https://github.com/{repo}/releases)**")

    sections.append("---\n\n" + " · ".join(footer_links))

    return "\n\n".join(sections) + "\n"


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default="justrach/browse", help="GitHub owner/repo slug")
    parser.add_argument("--version", required=True, help="Release version (X.Y.Z)")
    parser.add_argument("--changelog", type=Path, help="Path to CHANGELOG.md")
    parser.add_argument("--notes", type=Path, help="Path to NOTES.md for fallback summary")
    parser.add_argument("--summary", help="Explicit fallback summary paragraph")
    parser.add_argument("--appcast", type=Path, help="Path to appcast.json")
    parser.add_argument("--dmg", type=Path, help="Path to local browse.dmg")
    parser.add_argument("--zip", type=Path, help="Path to local browse.zip")
    parser.add_argument("--app", type=Path, help="Path to local browse.app")
    parser.add_argument("--dmg-sha256", help="Override DMG SHA-256 hex digest")
    parser.add_argument("--dmg-size", type=int, help="Override DMG size in bytes")
    parser.add_argument("--zip-sha256", help="Override ZIP SHA-256 hex digest")
    parser.add_argument("--zip-size", type=int, help="Override ZIP size in bytes")
    parser.add_argument("--build", help="Override build number")
    parser.add_argument("--min-macos", help="Override minimum macOS version")
    parser.add_argument(
        "--arch",
        choices=sorted(ARCH_LABELS.keys()),
        help="Override architecture label",
    )
    parser.add_argument("--prev-tag", help="Override previous release tag for compare link")
    parser.add_argument("--output", type=Path, help="Output file path (defaults to stdout)")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)

    changelog_text = args.changelog.read_text(encoding="utf-8") if args.changelog else None

    summary_text = args.summary
    if not summary_text and args.notes and args.notes.is_file():
        summary_text = read_first_paragraph(args.notes.read_text(encoding="utf-8"))

    build = args.build
    min_macos = args.min_macos
    zip_sha256 = args.zip_sha256
    zip_size = args.zip_size
    dmg_sha256 = args.dmg_sha256
    dmg_size = args.dmg_size

    if args.appcast and args.appcast.is_file():
        appcast = json.loads(args.appcast.read_text(encoding="utf-8"))
        if not build and appcast.get("build") is not None:
            build = str(appcast["build"])
        if not min_macos and appcast.get("minimumSystemVersion"):
            min_macos = str(appcast["minimumSystemVersion"])
        if not zip_sha256 and appcast.get("sha256"):
            zip_sha256 = str(appcast["sha256"])

    arch = args.arch
    if args.app and args.app.exists():
        plist_build, plist_min_macos = read_app_plist(args.app)
        if not build and plist_build:
            build = plist_build
        if not min_macos and plist_min_macos:
            min_macos = plist_min_macos
        if not arch:
            arch = detect_arch(args.app)
    if not arch:
        arch = "universal"

    if args.dmg and args.dmg.is_file():
        calc_sha, calc_size = file_sha256_and_size(args.dmg)
        if not dmg_sha256:
            dmg_sha256 = calc_sha
        if dmg_size is None:
            dmg_size = calc_size

    if args.zip and args.zip.is_file():
        calc_sha, calc_size = file_sha256_and_size(args.zip)
        if not zip_sha256:
            zip_sha256 = calc_sha
        if zip_size is None:
            zip_size = calc_size

    git_dir = args.changelog.parent if args.changelog else Path.cwd()
    rendered = render_release_notes(
        repo=args.repo,
        version=args.version,
        changelog_text=changelog_text,
        summary_text=summary_text,
        build=build,
        min_macos=min_macos,
        arch=arch,
        dmg_sha256=dmg_sha256,
        dmg_size=dmg_size,
        zip_sha256=zip_sha256,
        zip_size=zip_size,
        prev_tag=args.prev_tag,
        git_dir=git_dir,
    )

    if args.output:
        args.output.write_text(rendered, encoding="utf-8")
    else:
        sys.stdout.write(rendered)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
