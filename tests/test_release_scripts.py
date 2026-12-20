"""Unit tests for MacTask release helpers and CLI scripts."""

from __future__ import annotations

from datetime import datetime, timezone
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import release_lib  # noqa: E402


def load_script_module(name: str, filename: str):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS_DIR / filename)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_fixture_repo(
    tmp: Path,
    *,
    version: str = "0.2.0",
    build: str = "1",
    bundle_id: str = "com.yuhuo.mactask",
    pbx_version: str | None = None,
    pbx_build: str | None = None,
    pbx_bundle_id: str | None = None,
    include_pbx: bool = True,
) -> Path:
    (tmp / "scripts").mkdir(parents=True, exist_ok=True)
    plist_data = {
        "CFBundleName": "MacTask",
        "CFBundleExecutable": "MacTask",
        "CFBundleIdentifier": bundle_id,
        "CFBundleIconFile": "AppIcon",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
    }
    (tmp / "scripts/Info.plist").write_bytes(plistlib.dumps(plist_data))
    if include_pbx:
        (tmp / "MacTask.xcodeproj").mkdir(parents=True, exist_ok=True)
        pv = pbx_version if pbx_version is not None else version
        pb = pbx_build if pbx_build is not None else build
        pbid = pbx_bundle_id if pbx_bundle_id is not None else bundle_id
        pbx = f"""
        D0001 = {{
            isa = XCBuildConfiguration;
            buildSettings = {{
                PRODUCT_BUNDLE_IDENTIFIER = {pbid};
                MARKETING_VERSION = {pv};
                CURRENT_PROJECT_VERSION = {pb};
            }};
            name = Debug;
        }};
        E0001 = {{
            isa = XCBuildConfiguration;
            buildSettings = {{
                PRODUCT_BUNDLE_IDENTIFIER = {pbid};
                MARKETING_VERSION = {pv};
                CURRENT_PROJECT_VERSION = {pb};
            }};
            name = Release;
        }};
        """
        (tmp / "MacTask.xcodeproj/project.pbxproj").write_text(pbx, encoding="utf-8")
    return tmp


class ReleaseMetadataTests(unittest.TestCase):
    def test_loads_real_repo_metadata(self) -> None:
        meta = release_lib.load_release_metadata(ROOT)
        self.assertEqual(meta.bundle_id, "com.yuhuo.mactask")
        self.assertRegex(meta.version, r"^\d+\.\d+\.\d+$")
        self.assertEqual(meta.release_name, f"MacTask-universal-{meta.version}")

    def test_validates_ci_tag_and_build_suffix(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = make_fixture_repo(Path(td), version="1.2.3", build="42")
            meta = release_lib.load_release_metadata(
                repo,
                env={"GITHUB_ACTIONS": "true", "GITHUB_REF_TYPE": "tag", "GITHUB_REF_NAME": "v1.2.3+rc.1"},
            )
            self.assertEqual(meta.version, "1.2.3")
            self.assertEqual(meta.build, "42")
            self.assertEqual(meta.release_name, "MacTask-universal-1.2.3")

    def test_rejects_mismatches_and_invalid_fields(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            with self.assertRaises(release_lib.ReleaseError):
                release_lib.load_release_metadata(base / "missing")

            bad_id = make_fixture_repo(base / "bad_id", bundle_id="com.example.other")
            with self.assertRaisesRegex(release_lib.ReleaseError, "CFBundleIdentifier"):
                release_lib.load_release_metadata(bad_id)

            bad_ver = make_fixture_repo(base / "bad_ver", version="0.2")
            with self.assertRaisesRegex(release_lib.ReleaseError, "MAJOR.MINOR.PATCH"):
                release_lib.load_release_metadata(bad_ver)

            bad_build = make_fixture_repo(base / "bad_build", build="0")
            with self.assertRaisesRegex(release_lib.ReleaseError, "CFBundleVersion"):
                release_lib.load_release_metadata(bad_build)

            ver_drift = make_fixture_repo(base / "ver_drift", version="0.2.0", pbx_version="0.3.0")
            with self.assertRaisesRegex(release_lib.ReleaseError, "MARKETING_VERSION"):
                release_lib.load_release_metadata(ver_drift)

            build_drift = make_fixture_repo(base / "build_drift", build="1", pbx_build="2")
            with self.assertRaisesRegex(release_lib.ReleaseError, "CURRENT_PROJECT_VERSION"):
                release_lib.load_release_metadata(build_drift)

            id_drift = make_fixture_repo(base / "id_drift", pbx_bundle_id="com.yuhuo.other")
            with self.assertRaisesRegex(release_lib.ReleaseError, "PRODUCT_BUNDLE_IDENTIFIER"):
                release_lib.load_release_metadata(id_drift)

            empty_pbx = make_fixture_repo(base / "empty_pbx", include_pbx=False)
            (empty_pbx / "MacTask.xcodeproj").mkdir()
            (empty_pbx / "MacTask.xcodeproj/project.pbxproj").write_text("// empty", encoding="utf-8")
            with self.assertRaisesRegex(release_lib.ReleaseError, "No app build configurations"):
                release_lib.load_release_metadata(empty_pbx)

            ok_repo = make_fixture_repo(base / "ok_tag", version="0.2.0")
            with self.assertRaisesRegex(release_lib.ReleaseError, "GITHUB_REF_TYPE=tag"):
                release_lib.load_release_metadata(ok_repo, env={"GITHUB_ACTIONS": "true", "GITHUB_REF_TYPE": "branch"})
            with self.assertRaisesRegex(release_lib.ReleaseError, "does not match"):
                release_lib.load_release_metadata(
                    ok_repo,
                    env={"GITHUB_REF_TYPE": "tag", "GITHUB_REF_NAME": "v0.9.9"},
                    require_tag=True,
                )


class SigningIdentityTests(unittest.TestCase):
    SAMPLE_OUTPUT = """
  1) 68E4FFD4D3ECB9C4720CE17C32DA02A61BB571E8 "Developer ID Application: Shanghai YuHuo Information Technology Co., Ltd. (3BH46GJY6D)"
  2) 333F7A3367F2DA17C027E3D579379E13AA6962C9 "Developer ID Application: Shanghai YuHuo Information Technology Co., Ltd. (3BH46GJY6D)"
  3) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Expired Co. (3BH46GJY6D)" (CSSMERR_TP_CERT_EXPIRED)
     2 valid identities found
"""

    def test_parses_identities_and_prefers_latest_valid_expiry(self) -> None:
        identities = release_lib.parse_find_identity_output(self.SAMPLE_OUTPUT)
        self.assertEqual(len(identities), 3)
        self.assertEqual(identities[2].status, "CSSMERR_TP_CERT_EXPIRED")

        validity = {
            "68E4FFD4D3ECB9C4720CE17C32DA02A61BB571E8": (
                datetime(2026, 10, 10, tzinfo=timezone.utc),
                datetime(2027, 2, 1, tzinfo=timezone.utc),
            ),
            "333F7A3367F2DA17C027E3D579379E13AA6962C9": (
                datetime(2026, 11, 5, tzinfo=timezone.utc),
                datetime(2027, 12, 5, tzinfo=timezone.utc),
            ),
        }
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        chosen = release_lib.choose_best_identity(identities, validity=validity, now=now)
        self.assertEqual(chosen.sha1, "333F7A3367F2DA17C027E3D579379E13AA6962C9")

        by_name = release_lib.choose_best_identity(
            identities,
            requested="Developer ID Application: Shanghai YuHuo Information Technology Co., Ltd. (3BH46GJY6D)",
            validity=validity,
            now=now,
        )
        self.assertEqual(by_name.sha1, "333F7A3367F2DA17C027E3D579379E13AA6962C9")

        by_sha = release_lib.choose_best_identity(
            identities,
            requested="68e4ffd4d3ecb9c4720ce17c32da02a61bb571e8",
            validity=validity,
            now=now,
        )
        self.assertEqual(by_sha.sha1, "68E4FFD4D3ECB9C4720CE17C32DA02A61BB571E8")

    def test_identity_error_branches(self) -> None:
        identities = release_lib.parse_find_identity_output(self.SAMPLE_OUTPUT)
        with self.assertRaisesRegex(release_lib.ReleaseError, "No valid codesigning identity"):
            release_lib.choose_best_identity(identities, requested="Missing Cert")
        with self.assertRaisesRegex(release_lib.ReleaseError, "No valid"):
            release_lib.choose_best_identity(identities, team_id="OTHERTEAM1")

        single = [identities[0]]
        self.assertEqual(release_lib.choose_best_identity(single).sha1, identities[0].sha1)

        expired_validity = {
            identities[0].sha1: (
                datetime(2020, 1, 1, tzinfo=timezone.utc),
                datetime(2021, 1, 1, tzinfo=timezone.utc),
            )
        }
        with self.assertRaisesRegex(release_lib.ReleaseError, "expired"):
            release_lib.choose_best_identity(
                single,
                validity=expired_validity,
                now=datetime(2026, 12, 14, tzinfo=timezone.utc),
            )

        # Partial validity map falls back cleanly for entries without parsed dates.
        chosen_mixed = release_lib.choose_best_identity(
            identities,
            validity={identities[0].sha1: (datetime(2026, 1, 1, tzinfo=timezone.utc), datetime(2027, 2, 1, tzinfo=timezone.utc))},
            now=datetime(2026, 12, 14, tzinfo=timezone.utc),
        )
        self.assertEqual(chosen_mixed.sha1, identities[0].sha1)

    def test_parses_openssl_dates_and_resolves_via_runner(self) -> None:
        sample_x509 = (
            "notBefore=Nov  5 02:39:05 2026 GMT\n"
            "notAfter=Dec  5 02:39:04 2027 GMT\n"
            "sha1 Fingerprint=33:3F:7A:33:67:F2:DA:17:C0:27:E3:D5:79:37:9E:13:AA:69:62:C9\n"
        )
        sha1, nb, na = release_lib.parse_openssl_cert_dates(sample_x509)
        self.assertEqual(sha1, "333F7A3367F2DA17C027E3D579379E13AA6962C9")
        self.assertEqual(nb.year, 2026)
        self.assertEqual(na.year, 2027)

        # macOS built-in LibreSSL outputs uppercase "SHA1 Fingerprint=".
        libressl_x509 = (
            "notBefore=Oct 10 03:00:17 2026 GMT\n"
            "notAfter=Feb  1 22:12:15 2027 GMT\n"
            "SHA1 Fingerprint=68:E4:FF:D4:D3:EC:B9:C4:72:0C:E1:7C:32:DA:02:A6:1B:B5:71:E8\n"
        )
        libre_sha1, _, _ = release_lib.parse_openssl_cert_dates(libressl_x509)
        self.assertEqual(libre_sha1, "68E4FFD4D3ECB9C4720CE17C32DA02A61BB571E8")

        with self.assertRaises(release_lib.ReleaseError):
            release_lib.parse_openssl_cert_dates("bad output")

        def fake_runner(cmd, **kwargs):
            if cmd[:3] == ["security", "find-identity", "-v"]:
                return subprocess.CompletedProcess(cmd, 0, stdout=self.SAMPLE_OUTPUT, stderr="")
            if cmd[:2] == ["security", "find-certificate"]:
                pem = "-----BEGIN CERTIFICATE-----\nCERT1\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nCERT2\n-----END CERTIFICATE-----\n"
                return subprocess.CompletedProcess(cmd, 0, stdout=pem, stderr="")
            if cmd[:2] == ["openssl", "x509"]:
                if "CERT1" in kwargs.get("input", ""):
                    out = (
                        "notBefore=Oct 10 03:00:17 2026 GMT\n"
                        "notAfter=Feb  1 22:12:15 2027 GMT\n"
                        "sha1 Fingerprint=68:E4:FF:D4:D3:EC:B9:C4:72:0C:E1:7C:32:DA:02:A6:1B:B5:71:E8\n"
                    )
                else:
                    out = sample_x509
                return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr="")
            raise AssertionError(f"Unexpected command: {cmd}")

        chosen = release_lib.resolve_local_identity(keychain="/tmp/ci.keychain-db", runner=fake_runner)
        self.assertEqual(chosen.sha1, "333F7A3367F2DA17C027E3D579379E13AA6962C9")


class BundleAndNotaryTests(unittest.TestCase):
    def test_codesign_detail_validation(self) -> None:
        release_stderr = "\n".join(
            [
                "Executable=/tmp/MacTask.app/Contents/MacOS/MacTask",
                "Identifier=com.yuhuo.mactask",
                "CodeDirectory v=20500 size=100 flags=0x10000(runtime) hashes=5+3",
                "Authority=Developer ID Application: Shanghai YuHuo Information Technology Co., Ltd. (3BH46GJY6D)",
                "Authority=Developer ID Certification Authority",
                "Timestamp=Dec 14, 2026 at 12:55:00",
            ]
        )
        details = release_lib.parse_codesign_details(release_stderr)
        release_lib.validate_codesign_details(details, mode="release")
        release_lib.validate_codesign_details(details, mode="local")

        with self.assertRaises(release_lib.ReleaseError):
            release_lib.validate_codesign_details(details, mode="unknown")

        no_runtime = dict(details, CodeDirectory=["flags=0x0(none)"])
        with self.assertRaisesRegex(release_lib.ReleaseError, "Hardened Runtime"):
            release_lib.validate_codesign_details(no_runtime, mode="local")

        adhoc = dict(details, CodeDirectory=["flags=0x10002(adhoc,runtime)"])
        release_lib.validate_codesign_details(adhoc, mode="local")
        with self.assertRaisesRegex(release_lib.ReleaseError, "ad-hoc"):
            release_lib.validate_codesign_details(adhoc, mode="release")

        wrong_auth = dict(details, Authority=["Apple Development: Dev"])
        with self.assertRaisesRegex(release_lib.ReleaseError, "Developer ID Application"):
            release_lib.validate_codesign_details(wrong_auth, mode="release")

        no_ts = {k: v for k, v in details.items() if k != "Timestamp"}
        with self.assertRaisesRegex(release_lib.ReleaseError, "Timestamp"):
            release_lib.validate_codesign_details(no_ts, mode="release")

        wrong_id = dict(details, Identifier=["com.other.app"])
        with self.assertRaisesRegex(release_lib.ReleaseError, "Signed identifier mismatch"):
            release_lib.validate_codesign_details(wrong_id, mode="release")

    def test_verify_bundle_and_create_dmg_with_fake_runner(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            app = Path(td) / "MacTask.app"
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/Resources").mkdir(parents=True)
            (app / "Contents/MacOS/MacTask").write_bytes(b"binary")
            (app / "Contents/Resources/AppIcon.icns").write_bytes(b"icns")
            (app / "Contents/Info.plist").write_bytes(
                plistlib.dumps(
                    {
                        "CFBundleIdentifier": "com.yuhuo.mactask",
                        "CFBundleExecutable": "MacTask",
                        "CFBundleIconFile": "AppIcon",
                        "CFBundleShortVersionString": "0.2.0",
                    }
                )
            )

            release_stderr = (
                "Identifier=com.yuhuo.mactask\n"
                "CodeDirectory v=20500 flags=0x10000(runtime)\n"
                "Authority=Developer ID Application: Test (3BH46GJY6D)\n"
                "Timestamp=Dec 14, 2026\n"
            )

            def ok_runner(cmd, **kwargs):
                if cmd[0] == "lipo":
                    return subprocess.CompletedProcess(cmd, 0, stdout="x86_64 arm64\n", stderr="")
                if cmd[:2] == ["codesign", "-dvv"]:
                    return subprocess.CompletedProcess(cmd, 0, stdout="", stderr=release_stderr)
                return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

            release_lib.verify_bundle(app, mode="release", runner=ok_runner)

            def arm_only_runner(cmd, **kwargs):
                if cmd[0] == "lipo":
                    return subprocess.CompletedProcess(cmd, 0, stdout="arm64\n", stderr="")
                return ok_runner(cmd, **kwargs)

            release_lib.verify_bundle(app, mode="local", runner=arm_only_runner)
            with self.assertRaisesRegex(release_lib.ReleaseError, "Universal"):
                release_lib.verify_bundle(app, mode="release", runner=arm_only_runner)

            def empty_arch_runner(cmd, **kwargs):
                if cmd[0] == "lipo":
                    return subprocess.CompletedProcess(cmd, 0, stdout="\n", stderr="")
                return ok_runner(cmd, **kwargs)

            with self.assertRaisesRegex(release_lib.ReleaseError, "no architectures"):
                release_lib.verify_bundle(app, mode="local", runner=empty_arch_runner)

            # Error branches for missing files / wrong metadata.
            with self.assertRaisesRegex(release_lib.ReleaseError, "Missing bundle Info.plist"):
                release_lib.verify_bundle(Path(td) / "NoSuch.app", mode="local", runner=ok_runner)

            (app / "Contents/Resources/AppIcon.icns").unlink()
            with self.assertRaisesRegex(release_lib.ReleaseError, "Missing app icon"):
                release_lib.verify_bundle(app, mode="local", runner=ok_runner)
            (app / "Contents/Resources/AppIcon.icns").write_bytes(b"icns")

            (app / "Contents/MacOS/MacTask").unlink()
            with self.assertRaisesRegex(release_lib.ReleaseError, "Missing executable"):
                release_lib.verify_bundle(app, mode="local", runner=ok_runner)
            (app / "Contents/MacOS/MacTask").write_bytes(b"binary")

            bad_plist = app / "Contents/Info.plist"
            orig_plist = bad_plist.read_bytes()
            bad_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.other.bad"}))
            with self.assertRaisesRegex(release_lib.ReleaseError, "Unexpected bundle identifier"):
                release_lib.verify_bundle(app, mode="local", runner=ok_runner)
            bad_plist.write_bytes(orig_plist)

            # Non key=value lines in codesign output are safely ignored.
            parsed = release_lib.parse_codesign_details("unstructured line\nIdentifier=com.yuhuo.mactask\n")
            self.assertEqual(parsed, {"Identifier": ["com.yuhuo.mactask"]})

            # Verify create_dmg stages app + /Applications symlink and invokes hdiutil.
            recorded: list[list[str]] = []

            def dmg_runner(cmd, **kwargs):
                recorded.append(list(cmd))
                return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

            out_dmg = release_lib.create_dmg(app, Path(td) / "out/MacTask.dmg", runner=dmg_runner)
            self.assertEqual(out_dmg.name, "MacTask.dmg")
            self.assertEqual(recorded[0][0], "ditto")
            self.assertEqual(recorded[1][:2], ["hdiutil", "create"])
            self.assertIn("MacTask 0.2.0", recorded[1])

    def test_parse_notary_result_and_retry(self) -> None:
        sid, status = release_lib.parse_notary_result(json.dumps({"id": "abc-123", "status": "Accepted"}))
        self.assertEqual((sid, status), ("abc-123", "Accepted"))
        with self.assertRaisesRegex(release_lib.ReleaseError, "Invalid notarytool JSON"):
            release_lib.parse_notary_result("{not json")
        with self.assertRaisesRegex(release_lib.ReleaseError, "Expected JSON object"):
            release_lib.parse_notary_result("[]")
        with self.assertRaisesRegex(release_lib.ReleaseError, "Invalid"):
            release_lib.parse_notary_result(json.dumps({"id": "abc-123", "status": "Invalid"}))

        sleeps: list[float] = []
        calls = {"n": 0}

        def flaky_runner(cmd):
            calls["n"] += 1
            return subprocess.CompletedProcess(cmd, 0 if calls["n"] == 2 else 1)

        res = release_lib.retry_command(["echo", "ok"], attempts=3, base_delay=2.0, runner=flaky_runner, sleeper=sleeps.append)
        self.assertEqual(res.returncode, 0)
        self.assertEqual(sleeps, [2.0])

        def always_fail(cmd):
            return subprocess.CompletedProcess(cmd, 1)

        with self.assertRaises(subprocess.CalledProcessError):
            release_lib.retry_command(["false"], attempts=2, base_delay=1.0, runner=always_fail, sleeper=lambda _: None)


class CliEntrypointTests(unittest.TestCase):
    def test_release_metadata_cli(self) -> None:
        mod = load_script_module("release_metadata_cli", "release-metadata.py")
        with tempfile.TemporaryDirectory() as td:
            repo = make_fixture_repo(Path(td), version="0.5.0", build="7")
            gh_out = Path(td) / "github_output.txt"
            buf = io.StringIO()
            with mock.patch.dict(mod.os.environ, {}, clear=True), mock.patch("sys.stdout", buf):
                code = mod.main(["--root", str(repo), "--github-output", str(gh_out)])
            self.assertEqual(code, 0)
            self.assertEqual(buf.getvalue().strip(), "MacTask-universal-0.5.0")
            output_text = gh_out.read_text(encoding="utf-8")
            self.assertIn("version=0.5.0\n", output_text)
            self.assertIn("build=7\n", output_text)
            self.assertIn("name=MacTask-universal-0.5.0\n", output_text)

            ci_buf = io.StringIO()
            ci_env = {"GITHUB_ACTIONS": "true", "GITHUB_REF_TYPE": "tag", "GITHUB_REF_NAME": "v0.5.0"}
            with mock.patch.dict(mod.os.environ, ci_env, clear=True), mock.patch("sys.stdout", ci_buf):
                self.assertEqual(mod.main(["--root", str(repo), "--require-tag"]), 0)
            self.assertEqual(ci_buf.getvalue().strip(), "MacTask-universal-0.5.0")

            err_buf = io.StringIO()
            with mock.patch.dict(mod.os.environ, {}, clear=True), mock.patch("sys.stderr", err_buf):
                bad_code = mod.main(["--root", str(Path(td) / "nope")])
            self.assertEqual(bad_code, 1)
            self.assertIn("Missing Info.plist", err_buf.getvalue())

    def test_select_identity_cli(self) -> None:
        mod = load_script_module("select_identity_cli", "select-identity.py")
        fake_id = release_lib.SigningIdentity(
            sha1="333F7A3367F2DA17C027E3D579379E13AA6962C9",
            name="Developer ID Application: Test (3BH46GJY6D)",
            not_after=datetime(2027, 12, 5, tzinfo=timezone.utc),
        )
        with mock.patch.object(mod, "resolve_local_identity", return_value=fake_id):
            for fmt, expected in (
                ("sha1", "333F7A3367F2DA17C027E3D579379E13AA6962C9"),
                ("name", "Developer ID Application: Test (3BH46GJY6D)"),
                ("summary", "expires 2027-12-05"),
            ):
                buf = io.StringIO()
                with mock.patch("sys.stdout", buf):
                    self.assertEqual(mod.main(["--format", fmt]), 0)
                self.assertIn(expected, buf.getvalue())

        with mock.patch.object(mod, "resolve_local_identity", side_effect=release_lib.ReleaseError("none")):
            err = io.StringIO()
            with mock.patch("sys.stderr", err):
                self.assertEqual(mod.main([]), 1)
            self.assertIn("none", err.getvalue())

    def test_create_dmg_and_verify_clis(self) -> None:
        dmg_mod = load_script_module("create_dmg_cli", "create-dmg.py")
        with mock.patch.object(dmg_mod, "create_dmg", return_value=Path("/tmp/out.dmg")):
            self.assertEqual(dmg_mod.main(["/tmp/MacTask.app", "/tmp/out.dmg"]), 0)
        with mock.patch.object(dmg_mod, "create_dmg", side_effect=release_lib.ReleaseError("boom")):
            err = io.StringIO()
            with mock.patch("sys.stderr", err):
                self.assertEqual(dmg_mod.main(["/tmp/MacTask.app", "/tmp/out.dmg"]), 1)
            self.assertIn("boom", err.getvalue())

        bundle_mod = load_script_module("verify_bundle_cli", "verify-bundle.py")
        with mock.patch.object(bundle_mod, "verify_bundle"):
            out = io.StringIO()
            with mock.patch("sys.stdout", out):
                self.assertEqual(bundle_mod.main(["--mode", "local", "/tmp/MacTask.app"]), 0)
            self.assertIn("PASS:", out.getvalue())
        with mock.patch.object(bundle_mod, "verify_bundle", side_effect=release_lib.ReleaseError("bad sig")):
            err = io.StringIO()
            with mock.patch("sys.stderr", err):
                self.assertEqual(bundle_mod.main(["/tmp/MacTask.app"]), 1)
            self.assertIn("bad sig", err.getvalue())

        release_mod = load_script_module("verify_release_cli", "verify-release.py")
        with mock.patch.object(release_mod, "verify_release_artifacts"):
            out = io.StringIO()
            with mock.patch("sys.stdout", out):
                self.assertEqual(release_mod.main(["--root", str(ROOT)]), 0)
            self.assertIn("PASS:", out.getvalue())
        with mock.patch.object(release_mod, "verify_release_artifacts", side_effect=release_lib.ReleaseError("mismatch")):
            err = io.StringIO()
            with mock.patch("sys.stderr", err):
                self.assertEqual(release_mod.main(["--root", str(ROOT)]), 1)
            self.assertIn("mismatch", err.getvalue())

    def test_verify_release_artifacts_end_to_end_logic(self) -> None:
        release_mod = load_script_module("verify_release_logic", "verify-release.py")
        manifest_cli = load_script_module("generate_manifest_cli", "generate-manifest.py")
        with tempfile.TemporaryDirectory() as td:
            repo = make_fixture_repo(Path(td), version="0.2.0", build="1")
            build_dir = repo / "build"
            build_dir.mkdir()
            zip_path = build_dir / "MacTask-universal-0.2.0.zip"
            zip_path.write_bytes(b"zip-archive-bytes")
            manifest_path = build_dir / "latest.json"

            # Verify missing manifest fails first.
            with mock.patch.object(release_mod.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)):
                with self.assertRaisesRegex(release_lib.ReleaseError, "Missing update manifest"):
                    release_mod.verify_release_artifacts(repo, build_dir=build_dir)

            # Generate manifest via CLI and validate its fields.
            out = io.StringIO()
            with mock.patch("sys.stdout", out):
                self.assertEqual(
                    manifest_cli.main(["--root", str(repo), "--tag", "v0.2.0", str(zip_path), str(manifest_path)]),
                    0,
                )
            manifest_data = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest_data["version"], "0.2.0")
            self.assertEqual(manifest_data["archive"]["name"], "MacTask-universal-0.2.0.zip")
            self.assertEqual(manifest_data["archive"]["size"], len(b"zip-archive-bytes"))

            # CLI error branch when archive is missing.
            err = io.StringIO()
            with mock.patch("sys.stderr", err):
                self.assertEqual(
                    manifest_cli.main(["--root", str(repo), str(build_dir / "missing.zip"), str(manifest_path)]),
                    1,
                )
            self.assertIn("Missing release archive", err.getvalue())

            # Validation error branches for manifest mismatch.
            meta = release_lib.load_release_metadata(repo)
            with self.assertRaisesRegex(release_lib.ReleaseError, "version mismatch"):
                release_lib.validate_latest_manifest(dict(manifest_data, version="9.9.9"), meta, zip_path)
            with self.assertRaisesRegex(release_lib.ReleaseError, "build mismatch"):
                release_lib.validate_latest_manifest(dict(manifest_data, build="99"), meta, zip_path)
            with self.assertRaisesRegex(release_lib.ReleaseError, "missing archive"):
                release_lib.validate_latest_manifest(dict(manifest_data, archive="bad"), meta, zip_path)
            with self.assertRaisesRegex(release_lib.ReleaseError, "archive name mismatch"):
                bad_arch = dict(manifest_data["archive"], name="wrong.zip")
                release_lib.validate_latest_manifest(dict(manifest_data, archive=bad_arch), meta, zip_path)
            with self.assertRaisesRegex(release_lib.ReleaseError, "sha256"):
                bad_arch = dict(manifest_data["archive"], sha256="0" * 64)
                release_lib.validate_latest_manifest(dict(manifest_data, archive=bad_arch), meta, zip_path)
            with self.assertRaisesRegex(release_lib.ReleaseError, "size"):
                bad_arch = dict(manifest_data["archive"], size=999999)
                release_lib.validate_latest_manifest(dict(manifest_data, archive=bad_arch), meta, zip_path)

            def fake_run(cmd, **kwargs):
                if cmd[:3] == ["ditto", "-x", "-k"]:
                    dest = Path(cmd[4]) / "MacTask.app"
                    (dest / "Contents/MacOS").mkdir(parents=True)
                    (dest / "Contents/Info.plist").write_bytes(b"plist-bytes")
                    (dest / "Contents/MacOS/MacTask").write_bytes(b"mach-o-bytes")
                elif cmd[:2] == ["hdiutil", "attach"]:
                    mount = Path(cmd[cmd.index("-mountpoint") + 1])
                    (mount / "Applications").symlink_to("/Applications")
                    app = mount / "MacTask.app"
                    (app / "Contents/MacOS").mkdir(parents=True)
                    (app / "Contents/Info.plist").write_bytes(b"plist-bytes")
                    (app / "Contents/MacOS/MacTask").write_bytes(b"mach-o-bytes")
                return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

            with (
                mock.patch.object(release_mod.subprocess, "run", side_effect=fake_run),
                mock.patch.object(release_mod, "verify_bundle"),
                mock.patch.object(release_mod, "retry_command"),
            ):
                release_mod.verify_release_artifacts(repo, build_dir=build_dir)

            # Reject DMG missing /Applications symlink.
            def missing_link_run(cmd, **kwargs):
                if cmd[:2] == ["hdiutil", "attach"]:
                    mount = Path(cmd[cmd.index("-mountpoint") + 1])
                    (mount / "MacTask.app/Contents/MacOS").mkdir(parents=True)
                    return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
                return fake_run(cmd, **kwargs)

            with (
                mock.patch.object(release_mod.subprocess, "run", side_effect=missing_link_run),
                mock.patch.object(release_mod, "verify_bundle"),
                mock.patch.object(release_mod, "retry_command"),
            ):
                with self.assertRaisesRegex(release_lib.ReleaseError, "/Applications symlink"):
                    release_mod.verify_release_artifacts(repo, build_dir=build_dir)

            # Reject binary mismatch between ZIP and DMG.
            def mismatch_run(cmd, **kwargs):
                res = fake_run(cmd, **kwargs)
                if cmd[:2] == ["hdiutil", "attach"]:
                    mount = Path(cmd[cmd.index("-mountpoint") + 1])
                    (mount / "MacTask.app/Contents/MacOS/MacTask").write_bytes(b"different-bytes")
                return res

            with (
                mock.patch.object(release_mod.subprocess, "run", side_effect=mismatch_run),
                mock.patch.object(release_mod, "verify_bundle"),
                mock.patch.object(release_mod, "retry_command"),
            ):
                with self.assertRaisesRegex(release_lib.ReleaseError, "Mismatch between ZIP and DMG"):
                    release_mod.verify_release_artifacts(repo, build_dir=build_dir)

    def test_manifest_branch_env_validation_and_dmg_detach_retry(self) -> None:
        manifest_cli = load_script_module("generate_manifest_branch", "generate-manifest.py")
        release_mod = load_script_module("verify_release_detach", "verify-release.py")
        with tempfile.TemporaryDirectory() as td:
            repo = make_fixture_repo(Path(td), version="0.2.0", build="1")
            build_dir = repo / "build"
            build_dir.mkdir()
            zip_path = build_dir / "MacTask-universal-0.2.0.zip"
            zip_path.write_bytes(b"zip-archive-bytes")
            manifest_path = build_dir / "latest.json"

            # 1. 分支触发（GITHUB_REF_TYPE=branch, GITHUB_REF_NAME=main）时不得把分支名 main 写入 tag/URL。
            branch_env = {"GITHUB_REF_TYPE": "branch", "GITHUB_REF_NAME": "main"}
            out = io.StringIO()
            with mock.patch.dict(manifest_cli.os.environ, branch_env, clear=True), mock.patch("sys.stdout", out):
                self.assertEqual(
                    manifest_cli.main(["--root", str(repo), str(zip_path), str(manifest_path)]),
                    0,
                )
            manifest_data = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest_data["tag"], "v0.2.0")
            self.assertEqual(
                manifest_data["archive"]["url"],
                "https://github.com/yuhuotech/mactask/releases/download/v0.2.0/MacTask-universal-0.2.0.zip",
            )

            # 2. validate_latest_manifest 必须校验 tag、minimumSystemVersion 与 archive.url（拒绝路径穿越/参数/异域）。
            meta = release_lib.load_release_metadata(repo)
            with self.assertRaisesRegex(release_lib.ReleaseError, "tag"):
                release_lib.validate_latest_manifest(dict(manifest_data, tag="main"), meta, zip_path)
            with self.assertRaisesRegex(release_lib.ReleaseError, "minimumSystemVersion"):
                release_lib.validate_latest_manifest(
                    dict(manifest_data, minimumSystemVersion="macOS14"), meta, zip_path
                )
            for bad_url in (
                "http://github.com/yuhuotech/mactask/releases/download/v0.2.0/MacTask-universal-0.2.0.zip",
                "https://evil.example/yuhuotech/mactask/releases/download/v0.2.0/MacTask-universal-0.2.0.zip",
                "https://github.com/yuhuotech/mactask/releases/download/v0.2.0/../v0.2.0/MacTask-universal-0.2.0.zip",
                "https://github.com/yuhuotech/mactask/releases/download/v0.2.0/MacTask-universal-0.2.0.zip?token=1",
                "https://github.com/yuhuotech/mactask/releases/download/main/MacTask-universal-0.2.0.zip",
            ):
                bad_arch = dict(manifest_data["archive"], url=bad_url)
                with self.assertRaisesRegex(release_lib.ReleaseError, "url"):
                    release_lib.validate_latest_manifest(dict(manifest_data, archive=bad_arch), meta, zip_path)

            # 3. DMG 卸载遇到临时 Resource busy（非零退出）时应重试，重试耗尽后使用 -force 兜底。
            detach_calls: list[list[str]] = []

            def flaky_detach(cmd, **kwargs):
                detach_calls.append(list(cmd))
                if cmd[:2] == ["hdiutil", "detach"]:
                    return subprocess.CompletedProcess(cmd, 0 if len(detach_calls) >= 2 else 16)
                return subprocess.CompletedProcess(cmd, 0)

            with (
                mock.patch.object(release_lib.time, "sleep", return_value=None),
                mock.patch.object(release_mod.subprocess, "run", side_effect=flaky_detach),
                mock.patch.object(release_lib.subprocess, "run", side_effect=flaky_detach),
            ):
                release_mod.detach_dmg(Path("/tmp/fake-mount"))
            self.assertEqual(len(detach_calls), 2)
            self.assertEqual(detach_calls[0], ["hdiutil", "detach", "/tmp/fake-mount"])

            force_calls: list[list[str]] = []

            def always_busy_unless_force(cmd, **kwargs):
                force_calls.append(list(cmd))
                if "-force" in cmd:
                    return subprocess.CompletedProcess(cmd, 0)
                return subprocess.CompletedProcess(cmd, 16)

            with (
                mock.patch.object(release_lib.time, "sleep", return_value=None),
                mock.patch.object(release_mod.subprocess, "run", side_effect=always_busy_unless_force),
                mock.patch.object(release_lib.subprocess, "run", side_effect=always_busy_unless_force),
            ):
                release_mod.detach_dmg(Path("/tmp/fake-mount"))
            self.assertEqual(force_calls[-1], ["hdiutil", "detach", "-force", "/tmp/fake-mount"])


if __name__ == "__main__":
    unittest.main()
