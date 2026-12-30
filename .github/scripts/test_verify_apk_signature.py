"""Unit tests for verify_apk_signature.py."""

import importlib.util
import os
import subprocess
import tempfile
import unittest
from unittest import mock

_SCRIPT_PATH = os.path.join(os.path.dirname(__file__), "verify_apk_signature.py")
_SPEC = importlib.util.spec_from_file_location("verify_apk_signature", _SCRIPT_PATH)
assert _SPEC and _SPEC.loader
verifier = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(verifier)

_DIGEST_A = "0145b05a4c7c35494eb47dd5224a3dbc59ea7d96f64a4538de5a8f85e014181f"
_DIGEST_A_COLON = ":".join(
    _DIGEST_A[i : i + 2].upper() for i in range(0, len(_DIGEST_A), 2)
)
_DIGEST_B = "f" * 64


def _fake_output(digest: str) -> str:
    return (
        "Signer #1 certificate DN: CN=Matinee, O=Matinee, C=EG\n"
        f"Signer #1 certificate SHA-256 digest: {digest}\n"
        "Signer #1 certificate SHA-1 digest: 0000\n"
    )


class VerifyApkSignatureTest(unittest.TestCase):
    def test_normalize_fingerprint_accepts_colons_spaces_and_uppercase(self) -> None:
        self.assertEqual(verifier.normalize_fingerprint(f"  {_DIGEST_A_COLON} "), _DIGEST_A)

    def test_normalize_fingerprint_rejects_invalid_values(self) -> None:
        for bad in ("", "abcd", "z" * 64, _DIGEST_A[:-1]):
            with self.assertRaises(ValueError):
                verifier.normalize_fingerprint(bad)

    def test_main_passes_when_all_apks_match(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk1 = os.path.join(tmp, "a.apk")
            apk2 = os.path.join(tmp, "b.apk")
            for p in (apk1, apk2):
                open(p, "wb").close()

            fake_proc = subprocess.CompletedProcess(
                args=[], returncode=0, stdout=_fake_output(_DIGEST_A), stderr=""
            )
            with (
                mock.patch.object(verifier, "find_apksigner", return_value="/bin/apksigner"),
                mock.patch.object(verifier.subprocess, "run", return_value=fake_proc),
            ):
                code = verifier.main(["--expected", _DIGEST_A_COLON, apk1, apk2])
            self.assertEqual(code, 0)

    def test_main_fails_on_fingerprint_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk = os.path.join(tmp, "a.apk")
            open(apk, "wb").close()

            fake_proc = subprocess.CompletedProcess(
                args=[], returncode=0, stdout=_fake_output(_DIGEST_B), stderr=""
            )
            with (
                mock.patch.object(verifier, "find_apksigner", return_value="/bin/apksigner"),
                mock.patch.object(verifier.subprocess, "run", return_value=fake_proc),
            ):
                code = verifier.main(["--expected", _DIGEST_A, apk])
            self.assertEqual(code, 1)

    def test_main_fails_when_second_apk_differs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk1 = os.path.join(tmp, "a.apk")
            apk2 = os.path.join(tmp, "b.apk")
            for p in (apk1, apk2):
                open(p, "wb").close()

            procs = [
                subprocess.CompletedProcess([], 0, _fake_output(_DIGEST_A), ""),
                subprocess.CompletedProcess([], 0, _fake_output(_DIGEST_B), ""),
            ]
            with (
                mock.patch.object(verifier, "find_apksigner", return_value="/bin/apksigner"),
                mock.patch.object(verifier.subprocess, "run", side_effect=procs),
            ):
                code = verifier.main(["--expected", _DIGEST_A, apk1, apk2])
            self.assertEqual(code, 1)

    def test_main_fails_when_multiple_signers_present(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apk = os.path.join(tmp, "a.apk")
            open(apk, "wb").close()

            output = (
                f"Signer #1 certificate SHA-256 digest: {_DIGEST_A}\n"
                f"Signer #2 certificate SHA-256 digest: {_DIGEST_B}\n"
            )
            fake_proc = subprocess.CompletedProcess([], 0, output, "")
            with (
                mock.patch.object(verifier, "find_apksigner", return_value="/bin/apksigner"),
                mock.patch.object(verifier.subprocess, "run", return_value=fake_proc),
            ):
                code = verifier.main(["--expected", _DIGEST_A, apk])
            self.assertEqual(code, 1)

    def test_extract_handles_modern_apksigner_formats_and_ignores_source_stamp(self) -> None:
        output = (
            f"V3 Signer #1 certificate SHA-256 digest: {_DIGEST_A}\n"
            f"Signer (minSdkVersion=24, maxSdkVersion=2147483647) certificate SHA-256 digest: {_DIGEST_A}\n"
            f"Source Stamp Signer certificate SHA-256 digest: {_DIGEST_B}\n"
        )
        digests = verifier.extract_cert_sha256_digests(output)
        self.assertEqual(digests, [_DIGEST_A, _DIGEST_A])

    def test_main_fails_when_apk_missing(self) -> None:
        with mock.patch.object(verifier, "find_apksigner", return_value="/bin/apksigner"):
            code = verifier.main(["--expected", _DIGEST_A, "/nonexistent/app.apk"])
        self.assertEqual(code, 1)

    def test_find_apksigner_picks_newest_build_tools(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            old_tool = os.path.join(tmp, "build-tools", "34.0.0", "apksigner")
            new_tool = os.path.join(tmp, "build-tools", "36.1.0", "apksigner")
            for p in (old_tool, new_tool):
                os.makedirs(os.path.dirname(p), exist_ok=True)
                open(p, "w").close()

            with (
                mock.patch.object(verifier.shutil, "which", return_value=None),
                mock.patch.dict(os.environ, {"ANDROID_HOME": tmp}, clear=False),
            ):
                self.assertEqual(verifier.find_apksigner(), new_tool)


if __name__ == "__main__":
    unittest.main()
