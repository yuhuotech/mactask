"""Shared helpers for building, signing, notarizing, and verifying MacTask releases."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time
from typing import Callable, Mapping, Sequence
from urllib.parse import unquote, urlsplit

EXPECTED_BUNDLE_ID = "com.yuhuo.mactask"
DEFAULT_TEAM_ID = "3BH46GJY6D"
APP_NAME = "MacTask"
DEFAULT_REPO = "yuhuotech/mactask"
SEMVER_RE = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)")
MIN_OS_RE = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)(?:\.(0|[1-9]\d*))?")
BUILD_NUMBER_RE = re.compile(r"[1-9]\d*")
SHA1_RE = re.compile(r"^[0-9A-Fa-f]{40}$")
IDENTITY_LINE_RE = re.compile(r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"([^"]+)"(?:\s+\(([^)]+)\))?\s*$')
PBX_SETTING_RE = re.compile(r"\b(MARKETING_VERSION|CURRENT_PROJECT_VERSION|PRODUCT_BUNDLE_IDENTIFIER)\s*=\s*([^;]+);")
NOT_AFTER_RE = re.compile(r"^notAfter=(.+)$", re.MULTILINE)
NOT_BEFORE_RE = re.compile(r"^notBefore=(.+)$", re.MULTILINE)
SHA1_FINGERPRINT_RE = re.compile(r"^sha-?1 Fingerprint=([0-9A-Fa-f:]+)$", re.MULTILINE | re.IGNORECASE)


class ReleaseError(RuntimeError):
    """Raised when release metadata, signing, notarization, or packaging checks fail."""


@dataclass(frozen=True)
class ReleaseMetadata:
    version: str
    build: str
    bundle_id: str
    release_name: str


@dataclass(frozen=True)
class SigningIdentity:
    sha1: str
    name: str
    status: str | None = None
    not_before: datetime | None = None
    not_after: datetime | None = None


def parse_pbxproj_app_settings(pbxproj_text: str) -> list[dict[str, str]]:
    """Extract MacTask app target build settings that carry MARKETING_VERSION."""
    blocks = re.findall(r"buildSettings\s*=\s*\{([^}]*)\};", pbxproj_text, flags=re.DOTALL)
    app_configs: list[dict[str, str]] = []
    for block in blocks:
        settings: dict[str, str] = {}
        for key, raw_value in PBX_SETTING_RE.findall(block):
            settings[key] = raw_value.strip().strip('"')
        if "MARKETING_VERSION" in settings or "CURRENT_PROJECT_VERSION" in settings:
            app_configs.append(settings)
    return app_configs


def release_tag_pattern(version: str) -> str:
    """Return regex matching v<version> with optional SemVer +build metadata."""
    return re.escape(f"v{version}") + r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"


def load_release_metadata(
    root: Path,
    env: Mapping[str, str] | None = None,
    require_tag: bool = False,
) -> ReleaseMetadata:
    """Validate Info.plist, project.pbxproj, and optional GitHub tag consistency."""
    env = env or {}
    info_path = root / "scripts/Info.plist"
    if not info_path.is_file():
        raise ReleaseError(f"Missing Info.plist: {info_path}")
    info = plistlib.loads(info_path.read_bytes())

    bundle_id = str(info.get("CFBundleIdentifier", ""))
    if bundle_id != EXPECTED_BUNDLE_ID:
        raise ReleaseError(f"Expected CFBundleIdentifier {EXPECTED_BUNDLE_ID}, got {bundle_id!r}")

    version = str(info.get("CFBundleShortVersionString", ""))
    if not SEMVER_RE.fullmatch(version):
        raise ReleaseError(f"CFBundleShortVersionString must be MAJOR.MINOR.PATCH, got {version!r}")

    build = str(info.get("CFBundleVersion", ""))
    if not BUILD_NUMBER_RE.fullmatch(build):
        raise ReleaseError(f"CFBundleVersion must be a positive integer, got {build!r}")

    pbxproj_path = root / "MacTask.xcodeproj/project.pbxproj"
    if pbxproj_path.is_file():
        configs = parse_pbxproj_app_settings(pbxproj_path.read_text(encoding="utf-8"))
        if not configs:
            raise ReleaseError("No app build configurations found in MacTask.xcodeproj/project.pbxproj")
        for cfg in configs:
            if cfg.get("MARKETING_VERSION") != version:
                raise ReleaseError(
                    f"project.pbxproj MARKETING_VERSION ({cfg.get('MARKETING_VERSION')}) != Info.plist ({version})"
                )
            if cfg.get("CURRENT_PROJECT_VERSION") != build:
                raise ReleaseError(
                    f"project.pbxproj CURRENT_PROJECT_VERSION ({cfg.get('CURRENT_PROJECT_VERSION')}) != Info.plist ({build})"
                )
            if cfg.get("PRODUCT_BUNDLE_IDENTIFIER") != bundle_id:
                raise ReleaseError(
                    f"project.pbxproj PRODUCT_BUNDLE_IDENTIFIER ({cfg.get('PRODUCT_BUNDLE_IDENTIFIER')}) != Info.plist ({bundle_id})"
                )

    if require_tag or env.get("GITHUB_ACTIONS") == "true":
        if env.get("GITHUB_REF_TYPE") != "tag":
            raise ReleaseError("Release packaging in CI requires a Git tag (GITHUB_REF_TYPE=tag)")
        ref_name = env.get("GITHUB_REF_NAME", "")
        if not re.fullmatch(release_tag_pattern(version), ref_name):
            raise ReleaseError(
                f"Tag {ref_name!r} does not match Info.plist version v{version} (optional +build metadata allowed)"
            )

    return ReleaseMetadata(
        version=version,
        build=build,
        bundle_id=bundle_id,
        release_name=f"{APP_NAME}-universal-{version}",
    )


def parse_find_identity_output(output: str) -> list[SigningIdentity]:
    """Parse `security find-identity -v -p codesigning` output."""
    identities: list[SigningIdentity] = []
    for line in output.splitlines():
        match = IDENTITY_LINE_RE.match(line)
        if not match:
            continue
        sha1, name, status = match.groups()
        identities.append(SigningIdentity(sha1=sha1.upper(), name=name, status=status))
    return identities


def parse_openssl_cert_dates(output: str) -> tuple[str, datetime, datetime]:
    """Parse SHA-1 fingerprint and validity window from `openssl x509` output."""
    fp_match = SHA1_FINGERPRINT_RE.search(output)
    before_match = NOT_BEFORE_RE.search(output)
    after_match = NOT_AFTER_RE.search(output)
    if not (fp_match and before_match and after_match):
        raise ReleaseError("Unable to parse certificate fingerprint or validity dates from openssl output")
    sha1 = fp_match.group(1).replace(":", "").upper()
    not_before = datetime.strptime(before_match.group(1).strip(), "%b %d %H:%M:%S %Y %Z").replace(tzinfo=timezone.utc)
    not_after = datetime.strptime(after_match.group(1).strip(), "%b %d %H:%M:%S %Y %Z").replace(tzinfo=timezone.utc)
    return sha1, not_before, not_after


def choose_best_identity(
    identities: Sequence[SigningIdentity],
    *,
    requested: str = "",
    team_id: str = DEFAULT_TEAM_ID,
    prefix: str = "Developer ID Application:",
    validity: Mapping[str, tuple[datetime, datetime]] | None = None,
    now: datetime | None = None,
) -> SigningIdentity:
    """Resolve an unambiguous, non-expired signing identity, preferring the latest expiry."""
    valid = [item for item in identities if item.status is None]
    requested = requested.strip()
    if requested:
        if SHA1_RE.fullmatch(requested):
            target = requested.upper()
            matches = [item for item in valid if item.sha1 == target]
        else:
            matches = [item for item in valid if item.name == requested]
        if not matches:
            raise ReleaseError(f"No valid codesigning identity matched {requested!r}")
    else:
        matches = [item for item in valid if item.name.startswith(prefix) and f"({team_id})" in item.name]
        if not matches:
            raise ReleaseError(f"No valid {prefix!r} identity found for team {team_id}")

    if len(matches) == 1 and not validity:
        return matches[0]

    current_time = now or datetime.now(timezone.utc)
    validity = validity or {}
    enriched: list[SigningIdentity] = []
    for item in matches:
        window = validity.get(item.sha1)
        if window:
            nb, na = window
            if nb <= current_time < na:
                enriched.append(
                    SigningIdentity(sha1=item.sha1, name=item.name, status=item.status, not_before=nb, not_after=na)
                )
        else:
            enriched.append(item)

    if not enriched:
        raise ReleaseError("All matching codesigning identities are expired or not yet valid")

    # Prefer identities with known validity and the furthest expiration date.
    enriched.sort(
        key=lambda item: (item.not_after is not None, item.not_after or datetime.min.replace(tzinfo=timezone.utc), item.sha1),
        reverse=True,
    )
    return enriched[0]


def load_keychain_cert_validity(
    identities: Sequence[SigningIdentity],
    keychain: str | None = None,
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> dict[str, tuple[datetime, datetime]]:
    """Query certificate validity dates from macOS keychain without touching private keys."""
    names = sorted({item.name for item in identities})
    result: dict[str, tuple[datetime, datetime]] = {}
    for name in names:
        cmd = ["security", "find-certificate", "-a", "-c", name, "-p"]
        if keychain:
            cmd.append(keychain)
        proc = runner(cmd, check=True, capture_output=True, text=True)
        pem_blocks = re.findall(
            r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----",
            proc.stdout,
            flags=re.DOTALL,
        )
        for pem in pem_blocks:
            x509 = runner(
                ["openssl", "x509", "-noout", "-dates", "-fingerprint", "-sha1"],
                input=pem,
                check=True,
                capture_output=True,
                text=True,
            )
            sha1, nb, na = parse_openssl_cert_dates(x509.stdout)
            result[sha1] = (nb, na)
    return result


def resolve_local_identity(
    *,
    requested: str = "",
    team_id: str = DEFAULT_TEAM_ID,
    keychain: str | None = None,
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> SigningIdentity:
    """Resolve the best valid Developer ID Application identity from the macOS keychain."""
    cmd = ["security", "find-identity", "-v", "-p", "codesigning"]
    if keychain:
        cmd.append(keychain)
    proc = runner(cmd, check=True, capture_output=True, text=True)
    identities = parse_find_identity_output(proc.stdout)
    validity = load_keychain_cert_validity(identities, keychain=keychain, runner=runner) if identities else {}
    return choose_best_identity(identities, requested=requested, team_id=team_id, validity=validity)


def parse_codesign_details(stderr: str) -> dict[str, list[str]]:
    """Parse `codesign -dvv` lines into a dictionary."""
    details: dict[str, list[str]] = {}
    for line in stderr.splitlines():
        if line.startswith("CodeDirectory "):
            details.setdefault("CodeDirectory", []).append(line[len("CodeDirectory ") :].strip())
            continue
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        details.setdefault(key.strip(), []).append(value.strip())
    return details


def validate_codesign_details(details: Mapping[str, Sequence[str]], mode: str) -> None:
    """Verify codesign metadata matches local or release distribution rules."""
    if mode not in ("local", "release"):
        raise ReleaseError(f"Unsupported verification mode: {mode}")

    identifiers = details.get("Identifier", [])
    if EXPECTED_BUNDLE_ID not in identifiers:
        raise ReleaseError(f"Signed identifier mismatch: expected {EXPECTED_BUNDLE_ID}, got {identifiers}")

    flags = " ".join(details.get("CodeDirectory", []))
    if "runtime" not in flags:
        raise ReleaseError(f"Hardened Runtime flag is missing in CodeDirectory: {flags!r}")

    if mode == "release":
        if "adhoc" in flags:
            raise ReleaseError("Release build cannot use ad-hoc signature")
        authorities = list(details.get("Authority", []))
        if not any(auth.startswith("Developer ID Application:") for auth in authorities):
            raise ReleaseError(f"Release build must be signed with Developer ID Application, got {authorities}")
        if not details.get("Timestamp"):
            raise ReleaseError("Release build signature is missing a secure Apple Timestamp")


def verify_bundle(
    app: Path,
    mode: str = "release",
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> None:
    """Verify app bundle structure, icon, architectures, Info.plist, and code signature."""
    info_path = app / "Contents/Info.plist"
    if not info_path.is_file():
        raise ReleaseError(f"Missing bundle Info.plist: {info_path}")
    info = plistlib.loads(info_path.read_bytes())

    if info.get("CFBundleIdentifier") != EXPECTED_BUNDLE_ID:
        raise ReleaseError(f"Unexpected bundle identifier: {info.get('CFBundleIdentifier')!r}")
    executable = str(info.get("CFBundleExecutable", ""))
    binary = app / "Contents/MacOS" / executable
    if not binary.is_file():
        raise ReleaseError(f"Missing executable binary: {binary}")

    icon_name = str(info.get("CFBundleIconFile", ""))
    icon_file = icon_name if icon_name.endswith(".icns") else f"{icon_name}.icns"
    if not (app / "Contents/Resources" / icon_file).is_file():
        raise ReleaseError(f"Missing app icon resource: {icon_file}")

    lipo_proc = runner(["lipo", "-archs", str(binary)], check=True, capture_output=True, text=True)
    arches = set(lipo_proc.stdout.split())
    if mode == "release":
        required = {"arm64", "x86_64"}
        if not required.issubset(arches):
            raise ReleaseError(f"Release binary must be Universal (arm64 + x86_64), got {sorted(arches)}")
    elif not arches:
        raise ReleaseError("Executable reports no architectures")

    runner(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True, text=True)
    detail_proc = runner(["codesign", "-dvv", str(app)], check=True, capture_output=True, text=True)
    # codesign prints signature details to stderr.
    details = parse_codesign_details(detail_proc.stderr or detail_proc.stdout)
    validate_codesign_details(details, mode=mode)


def parse_notary_result(payload: str) -> tuple[str, str]:
    """Return (submission_id, status) from `xcrun notarytool submit --output-format json`."""
    try:
        data = json.loads(payload)
    except json.JSONDecodeError as exc:
        raise ReleaseError(f"Invalid notarytool JSON output: {exc}") from exc
    if not isinstance(data, dict):
        raise ReleaseError("Expected JSON object from notarytool")
    submission_id = str(data.get("id", ""))
    status = str(data.get("status", ""))
    if status != "Accepted":
        raise ReleaseError(f"Notarization was not accepted (id={submission_id or 'unknown'}, status={status or 'unknown'})")
    return submission_id, status


def create_dmg(
    app: Path,
    image: Path,
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> Path:
    """Create a compressed UDZO DMG containing MacTask.app and an /Applications symlink."""
    app = app.resolve()
    image = image.resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = str(info["CFBundleShortVersionString"])
    image.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="mactask-dmg-", dir=image.parent) as temp:
        staging = Path(temp)
        runner(["ditto", str(app), str(staging / f"{APP_NAME}.app")], check=True)
        (staging / "Applications").symlink_to("/Applications")
        runner(
            [
                "hdiutil",
                "create",
                "-ov",
                "-format",
                "UDZO",
                "-fs",
                "HFS+",
                "-volname",
                f"{APP_NAME} {version}",
                "-srcfolder",
                str(staging),
                str(image),
            ],
            check=True,
        )
    return image


def retry_command(
    command: Sequence[str],
    *,
    attempts: int = 4,
    base_delay: float = 5.0,
    runner: Callable[..., subprocess.CompletedProcess[str]] | None = None,
    sleeper: Callable[[float], None] | None = None,
) -> subprocess.CompletedProcess[str]:
    """Retry flaky Apple verification commands with linear backoff."""
    run = runner or subprocess.run
    sleep = sleeper or time.sleep
    for attempt in range(1, attempts + 1):
        result = run(command)
        if result.returncode == 0:
            return result
        if attempt == attempts:
            result.check_returncode()
        sleep(attempt * base_delay)
    raise ReleaseError(f"Command failed after {attempts} attempts: {command}")


def sha256_file(path: Path) -> str:
    """Compute lowercase hex SHA-256 digest of a file."""
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(65536):
            digest.update(chunk)
    return digest.hexdigest()


def build_latest_manifest(
    root: Path,
    archive_path: Path,
    *,
    repo: str = DEFAULT_REPO,
    tag: str | None = None,
    published_at: datetime | None = None,
) -> dict[str, object]:
    """Build the latest.json manifest consumed by MacTask's in-app auto-updater."""
    meta = load_release_metadata(root)
    info = plistlib.loads((root / "scripts/Info.plist").read_bytes())
    min_os = str(info.get("LSMinimumSystemVersion", "14.0"))
    if not MIN_OS_RE.fullmatch(min_os):
        raise ReleaseError(f"Invalid LSMinimumSystemVersion in Info.plist: {min_os!r}")
    archive = archive_path.resolve()
    if not archive.is_file():
        raise ReleaseError(f"Missing release archive for manifest: {archive}")
    release_tag = tag or f"v{meta.version}"
    if not re.fullmatch(release_tag_pattern(meta.version), release_tag):
        raise ReleaseError(f"Manifest tag {release_tag!r} does not match version v{meta.version}")
    timestamp = (published_at or datetime.now(timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return {
        "version": meta.version,
        "build": meta.build,
        "tag": release_tag,
        "minimumSystemVersion": min_os,
        "archive": {
            "name": archive.name,
            "url": f"https://github.com/{repo}/releases/download/{release_tag}/{archive.name}",
            "sha256": sha256_file(archive),
            "size": archive.stat().st_size,
        },
        "releaseURL": f"https://github.com/{repo}/releases/tag/{release_tag}",
        "publishedAt": timestamp,
    }


def validate_latest_manifest(
    manifest: Mapping[str, object],
    meta: ReleaseMetadata,
    archive_path: Path,
    *,
    repo: str = DEFAULT_REPO,
) -> None:
    """Verify latest.json matches release metadata and the built ZIP archive."""
    if manifest.get("version") != meta.version:
        raise ReleaseError(f"latest.json version mismatch: {manifest.get('version')!r} != {meta.version!r}")
    if manifest.get("build") != meta.build:
        raise ReleaseError(f"latest.json build mismatch: {manifest.get('build')!r} != {meta.build!r}")
    tag = manifest.get("tag")
    if not isinstance(tag, str) or not re.fullmatch(release_tag_pattern(meta.version), tag):
        raise ReleaseError(f"latest.json invalid tag: {tag!r}")
    min_os = manifest.get("minimumSystemVersion")
    if not isinstance(min_os, str) or not MIN_OS_RE.fullmatch(min_os):
        raise ReleaseError(f"latest.json invalid minimumSystemVersion: {min_os!r}")
    archive = manifest.get("archive")
    if not isinstance(archive, Mapping):
        raise ReleaseError("latest.json missing archive object")
    expected_name = f"{meta.release_name}.zip"
    if archive.get("name") != expected_name:
        raise ReleaseError(f"latest.json archive name mismatch: {archive.get('name')!r} != {expected_name!r}")
    url = archive.get("url")
    if not isinstance(url, str) or not url:
        raise ReleaseError("latest.json missing archive url")
    parsed = urlsplit(url)
    raw_segments = parsed.path.split("/")
    decoded_segments = unquote(parsed.path).split("/")
    expected_path = f"/{repo}/releases/download/{tag}/{expected_name}"
    if (
        parsed.scheme != "https"
        or parsed.hostname != "github.com"
        or parsed.username is not None
        or parsed.password is not None
        or parsed.port is not None
        or parsed.query != ""
        or parsed.fragment != ""
        or any(seg in (".", "..") for seg in raw_segments)
        or any(seg in (".", "..") for seg in decoded_segments)
        or parsed.path != expected_path
    ):
        raise ReleaseError(f"latest.json invalid archive url: {url!r}")
    expected_sha = sha256_file(archive_path)
    if archive.get("sha256") != expected_sha:
        raise ReleaseError("latest.json sha256 does not match release ZIP")
    if archive.get("size") != archive_path.stat().st_size:
        raise ReleaseError("latest.json size does not match release ZIP")

