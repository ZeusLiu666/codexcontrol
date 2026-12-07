"""Reject common private data in the files selected for publication.

Default: inspect Git's tracked and unignored source files. --artifact-root adds
recursive checks of an unpacked app or ZIP (repeatable). --source-export checks
a recursively exported source directory without requiring Git. Extract
DMG/PKG and other opaque containers before checking their payloads. On macOS,
Mach-O files on disk also undergo code-signature checks. Compressed Mach-O
signatures cannot be verified: extract the archive and check its directory too.

Source exceptions are deliberately narrow: reserved example/test email domains,
synthetic user-directory fixtures, required LICENSE/NOTICE attribution, and
public GitHub repository URLs for deny-list matching. Artifact checks do not
allow synthetic user paths or the public-URL deny-list exception. Required
upstream license attribution remains allowed. Images require a separate visual
or OCR review; this gate cannot prove that every possible identifier is absent.
An optional private JSON deny-list may be supplied locally; never commit it.
Findings report categories and relative paths, never the matching secret value.
"""
from __future__ import annotations

import argparse
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
RULES = {
    "private-key": re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    "github-token": re.compile(r"(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{50,})"),
    "api-secret": re.compile(r"sk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{32,}"),
    "jwt-token": re.compile(r"eyJ[A-Za-z0-9_-]{20,}\.eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}"),
    "credential-url": re.compile(r"https?://[^\s/:]+:[^\s/@]+@"),
    "opaque-credential-assignment": re.compile(r'''(?i)["\']?(?:access[_-]?token|refresh[_-]?token|api[_-]?key|client[_-]?secret|password)["\']?\s*[:=]\s*["\'][A-Za-z0-9_.+/=-]{24,}["\']'''),
}
PRIVATE_NAMES = {
    "auth.json", "accounts.json", "snapshots.json", "remote-hosts.json",
    "token-usage.json", "remote-token-usage-state.json", "widget-snapshot.json",
    ".env", ".netrc", ".ds_store", "id_rsa", "id_ed25519", "cookies",
    "cookies.sqlite", "login data", "history", "keychain-db",
}
PRIVATE_PARTS = {
    ".git", ".ssh", ".codex", "__pycache__", ".pytest_cache", "managed-homes",
    "auth-backups", "desktop-session", "remote-token-usage", "__macosx",
}
PRIVATE_SUFFIXES = {".p12", ".pfx", ".key", ".pem", ".mobileprovision", ".log", ".jsonl", ".pyc", ".dSYM".lower()}
OPAQUE_SUFFIXES = {".dmg", ".pkg", ".7z", ".rar", ".gz", ".xz", ".bz2", ".tar"}
EMAIL = re.compile(r"(?<![\w.+%-])([A-Za-z0-9_.+%-]+)@([A-Za-z0-9.-]+\.[A-Za-z]{2,})(?![\w.-])")
PERSONAL_PATH = re.compile(r"(?:/(?:Users|home)/|[A-Za-z]:[/\\]Users[/\\])([^/\\\s\x00\"'<>:;]+)", re.I)
SYNTHETIC_USERS = {"test", "tester", "dev", "user", "username", "example", "runner", "public", "default", "测试"}
PUBLIC_REPO_URL = re.compile(r"https?://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:[/#?][^\s\"'<>)]*)?", re.I)
MACHO_MAGIC = {b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}
MAX_ZIP_MEMBERS = 20000
MAX_ZIP_BYTES = 512 * 1024 * 1024


def selected_files(root: Path) -> list[Path]:
    result = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        cwd=root, capture_output=True, check=True,
    )
    return list(dict.fromkeys(root / os.fsdecode(name) for name in result.stdout.split(b"\0") if name))


def text_views(data: bytes) -> list[str]:
    # Search both byte alignments: UTF-16 strings may be embedded in a binary.
    views = [data.decode("utf-8", errors="replace")]
    if b"\0" in data:
        for encoding, width in (("utf-16-le", 2), ("utf-16-be", 2), ("utf-32-le", 4), ("utf-32-be", 4)):
            for offset in range(width):
                views.append(data[offset:].decode(encoding, errors="replace"))
    # JSON's escaped slashes can hide paths from a plain byte search.
    return [view.replace("\\/", "/") for view in views]


def example_domain(domain: str) -> bool:
    domain = domain.lower().rstrip(".")
    return domain in {"example.com", "example.org", "example.net"} or any(
        domain.endswith(suffix) for suffix in (".example", ".test", ".invalid", ".example.com", ".example.org", ".example.net")
    )


def license_attribution(relative: str) -> bool:
    name = PurePosixPath(relative).name.lower()
    return name.startswith(("license", "notice")) or "/tools/licenses/" in "/" + relative.lower()


def private_file(relative: str) -> bool:
    path = PurePosixPath(relative)
    name = path.name.lower()
    return (
        name in PRIVATE_NAMES
        or (name.startswith(".env.") and name != ".env.example")
        or name.startswith("._")
        or path.suffix.lower() in PRIVATE_SUFFIXES
        or any(part.lower() in PRIVATE_PARTS or part.lower().endswith(".dsym") for part in path.parts)
    )


def content_categories(data: bytes, relative: str, denied: list[str], artifact: bool) -> set[str]:
    categories: set[str] = set()
    views = text_views(data)
    attribution = license_attribution(relative)
    for view in views:
        for category, pattern in RULES.items():
            if pattern.search(view):
                categories.add(category)
        for match in PERSONAL_PATH.finditer(view):
            if artifact or match.group(1).lower() not in SYNTHETIC_USERS:
                categories.add("personal-absolute-path")
        if not attribution:
            for match in EMAIL.finditer(view):
                # Retina icon filenames contain @2x.png but are not addresses.
                if re.fullmatch(r"[123]x\.(?:png|jpg|jpeg|gif|webp)", match.group(2), re.I):
                    continue
                if not example_domain(match.group(2)):
                    categories.add("non-example-email")
        if artifact and re.search(r"(?:Apple Development|Developer ID Application|Developer ID Installer):", view):
            categories.add("identity-bearing-code-signature")
        denied_view = view if artifact else PUBLIC_REPO_URL.sub("[public repository URL]", view)
        folded = denied_view.casefold()
        if any(value and value.casefold() in folded for value in denied):
            categories.add("private-deny-list-match")
    if any(value and value.casefold() in relative.casefold() for value in denied):
        categories.add("private-deny-list-match")
    return categories


def signature_categories(path: Path, data: bytes) -> set[str]:
    if data[:4] not in MACHO_MAGIC:
        return set()
    if sys.platform != "darwin":
        return {"macho-signature-not-verified-on-this-platform"}
    try:
        verified = subprocess.run(["codesign", "--verify", "--strict", str(path)], capture_output=True)
        details = subprocess.run(["codesign", "--display", "--verbose=4", str(path)], capture_output=True)
    except OSError:
        return {"macho-signature-verification-unavailable"}
    if verified.returncode or details.returncode:
        return {"invalid-or-missing-code-signature"}
    description = (details.stdout + details.stderr).decode("utf-8", errors="ignore")
    if "Signature=adhoc" not in description or re.search(r"^TeamIdentifier=(?!not set$).+", description, re.M):
        return {"identity-bearing-code-signature"}
    return set()


def inspect_files(files: list[Path], root: Path, denied: list[str], artifact: bool) -> tuple[int, list[dict[str, str]]]:
    findings: list[dict[str, str]] = []
    count = 0

    def report(relative: str, categories: set[str]) -> None:
        findings.extend({"file": relative, "category": category} for category in sorted(categories))

    def inspect_data(data: bytes, relative: str, depth: int = 0) -> None:
        nonlocal count
        count += 1
        if private_file(relative):
            report(relative, {"private-or-generated-file"})
        is_archive = artifact and (data.startswith(b"PK\x03\x04") or relative.lower().endswith(".zip"))
        if not is_archive:
            report(relative, content_categories(data, relative, denied, artifact))
        if not artifact:
            return
        if PurePosixPath(relative).suffix.lower() in OPAQUE_SUFFIXES:
            report(relative, {"container-requires-extraction"})
        if data.startswith(b"PK\x03\x04") or relative.lower().endswith(".zip"):
            if depth >= 3:
                report(relative, {"archive-nesting-limit"})
                return
            try:
                with zipfile.ZipFile(io.BytesIO(data)) as archive:
                    members = archive.infolist()
                    if len(members) > MAX_ZIP_MEMBERS or sum(member.file_size for member in members) > MAX_ZIP_BYTES:
                        report(relative, {"archive-size-limit"})
                        return
                    for member in members:
                        name = relative + "!/" + member.filename
                        parts = PurePosixPath(member.filename).parts
                        if member.filename.startswith(("/", "\\")) or ".." in parts or "\\" in member.filename:
                            report(name, {"unsafe-archive-path"})
                        if stat.S_ISLNK(member.external_attr >> 16):
                            report(name, {"unreviewed-symlink"})
                        if not member.is_dir():
                            inspect_data(archive.read(member), name, depth + 1)
            except (zipfile.BadZipFile, RuntimeError, OSError, NotImplementedError):
                report(relative, {"unreadable-archive"})

    for path in files:
        relative = path.relative_to(root).as_posix()
        if path.is_symlink():
            count += 1
            report(relative, {"unreviewed-symlink"})
            continue
        if not path.is_file():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            count += 1
            report(relative, {"unreadable-file"})
            continue
        inspect_data(data, relative)
        if artifact:
            report(relative, signature_categories(path, data))
    unique = {(finding["file"], finding["category"]) for finding in findings}
    return count, [{"file": file, "category": category} for file, category in sorted(unique)]



def check(root: Path, denied: list[str]) -> tuple[int, list[dict[str, str]]]:
    return inspect_files(selected_files(root), root, denied, artifact=False)


def check_export(root: Path, denied: list[str]) -> tuple[int, list[dict[str, str]]]:
    """Scan an unpacked source export with the same documented source policy."""
    if root.is_symlink():
        return 1, [{"file": root.name, "category": "unreviewed-symlink"}]
    if not root.is_dir():
        return 0, [{"file": root.name, "category": "missing-source-export-root"}]
    return inspect_files(sorted(root.rglob("*")), root, denied, artifact=False)


def check_artifact(root: Path, denied: list[str]) -> tuple[int, list[dict[str, str]]]:
    if root.is_symlink():
        return 1, [{"file": root.name, "category": "unreviewed-symlink"}]
    if root.is_file():
        return inspect_files([root], root.parent, denied, artifact=True)
    if not root.is_dir():
        return 0, [{"file": root.name, "category": "missing-artifact-root"}]
    return inspect_files(sorted(root.rglob("*")), root, denied, artifact=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="Git source tree (checked unless --artifacts-only)")
    parser.add_argument("--artifact-root", action="append", type=Path, default=[], help="Exported directory, unpacked app, or ZIP; repeat as needed")
    parser.add_argument("--source-export", action="append", type=Path, default=[], help="Unpacked source directory with source-policy exceptions; repeat as needed")
    parser.add_argument("--artifacts-only", action="store_true", help="Skip the Git source check")
    parser.add_argument("--deny-file", type=Path)
    args = parser.parse_args()
    denied = json.loads(args.deny_file.read_text(encoding="utf-8-sig")) if args.deny_file else []
    if not isinstance(denied, list) or not all(isinstance(value, str) for value in denied):
        parser.error("deny file must contain a JSON list of strings")
    if args.artifacts_only and not (args.artifact_root or args.source_export):
        parser.error("--artifacts-only requires --artifact-root or --source-export")
    checks = []
    if not args.artifacts_only:
        count, findings = check(args.root.resolve(), denied)
        checks.append({"scope": "source", "files_checked": count, "findings": findings})
    for index, artifact_root in enumerate(args.artifact_root, 1):
        count, findings = check_artifact(artifact_root.absolute(), denied)
        checks.append({"scope": f"artifact-{index}", "files_checked": count, "findings": findings})
    for index, source_export in enumerate(args.source_export, 1):
        count, findings = check_export(source_export.absolute(), denied)
        checks.append({"scope": f"source-export-{index}", "files_checked": count, "findings": findings})
    # Keep the original top-level fields for CI consumers; do not expose absolute roots.
    findings = [dict(finding, scope=scope["scope"]) for scope in checks for finding in scope["findings"]]
    print(json.dumps({"files_checked": sum(scope["files_checked"] for scope in checks), "findings": findings, "passed": not findings, "checks": checks, "signature_policy": "Mach-O signatures on disk are verified on macOS. Compressed Mach-O signatures are not verified; extract each archive and check the extracted directory too."}, ensure_ascii=False, indent=2))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
