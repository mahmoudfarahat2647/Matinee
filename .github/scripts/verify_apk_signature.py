"""Verify that one or more APKs are signed with the expected SHA-256 certificate.

Usage:
    python3 .github/scripts/verify_apk_signature.py --expected <sha256> <apk>...

Exits non-zero if the expected fingerprint is missing or malformed, if any APK
is missing, if apksigner cannot be found, if apksigner verification fails, or if
any APK's signing certificate fingerprint does not match.
"""

import argparse
import glob
import os
import re
import shutil
import subprocess
import sys

_HEX_64_RE = re.compile(r"^[0-9a-f]{64}$")
_DIGEST_RE = re.compile(
    r"^\s*(?:V\d+(?:\.\d+)?\s+)?Signer\b.*?certificate SHA-256 digest:\s*([0-9a-fA-F:]+)\s*$",
    re.MULTILINE,
)


def normalize_fingerprint(value: str) -> str:
    """Normalize a SHA-256 fingerprint to 64 lowercase hex characters."""
    normalized = re.sub(r"[:\s]+", "", value).lower()
    if not _HEX_64_RE.match(normalized):
        raise ValueError(
            f"Expected a 64-character SHA-256 hex fingerprint, got {value!r}"
        )
    return normalized


def find_apksigner() -> str:
    """Locate apksigner on PATH or inside ANDROID_HOME/ANDROID_SDK_ROOT."""
    on_path = shutil.which("apksigner")
    if on_path:
        return on_path

    candidates: list[str] = []
    for env_var in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        sdk_root = os.environ.get(env_var)
        if not sdk_root:
            continue
        for pattern in ("apksigner", "apksigner.bat"):
            candidates.extend(
                glob.glob(os.path.join(sdk_root, "build-tools", "*", pattern))
            )

    if not candidates:
        raise FileNotFoundError(
            "apksigner not found on PATH or in ANDROID_HOME/ANDROID_SDK_ROOT build-tools"
        )

    def version_key(path: str) -> tuple[int, ...]:
        folder = os.path.basename(os.path.dirname(path))
        parts = re.findall(r"\d+", folder)
        return tuple(int(p) for p in parts)

    return max(candidates, key=version_key)


def extract_cert_sha256_digests(apksigner_output: str) -> list[str]:
    """Extract normalized SHA-256 certificate digests from apksigner output."""
    return [normalize_fingerprint(match) for match in _DIGEST_RE.findall(apksigner_output)]


def verify_apk(apk_path: str, expected: str, apksigner: str) -> str:
    """Verify a single APK signature and return its normalized SHA-256 digest."""
    if not os.path.isfile(apk_path):
        raise FileNotFoundError(f"APK file not found: {apk_path}")

    result = subprocess.run(
        [apksigner, "verify", "--print-certs", apk_path],
        capture_output=True,
        text=True,
        timeout=120,
    )
    details = (result.stdout + "\n" + result.stderr).strip()
    if result.returncode != 0:
        raise RuntimeError(f"apksigner verify failed for {apk_path}: {details}")

    digests = extract_cert_sha256_digests(result.stdout)
    if not digests:
        digests = extract_cert_sha256_digests(result.stderr)
    unique_digests = set(digests)
    if len(unique_digests) != 1:
        raise RuntimeError(
            f"Expected exactly 1 distinct signer certificate in {apk_path}, "
            f"found {len(unique_digests)} (raw digests: {len(digests)}). "
            f"apksigner output:\n{details}"
        )

    actual = digests[0]
    if actual != expected:
        raise RuntimeError(
            f"Signature mismatch for {apk_path}: expected {expected}, got {actual}"
        )

    return actual


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify APK signing certificate SHA-256 fingerprints."
    )
    parser.add_argument(
        "--expected",
        required=True,
        help="Expected SHA-256 certificate fingerprint (hex, colons allowed).",
    )
    parser.add_argument("apks", nargs="+", help="APK files to verify.")
    args = parser.parse_args(argv)

    try:
        expected = normalize_fingerprint(args.expected)
        apksigner = find_apksigner()
        for apk in args.apks:
            digest = verify_apk(apk, expected, apksigner)
            print(f"OK {apk} (SHA-256: {digest})")
    except (ValueError, FileNotFoundError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
