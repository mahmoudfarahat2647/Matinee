"""Make Matinee's fixed signing key on GitHub Actions and store it.

Used by .github/workflows/create-signing-key.yml:

    check              refuse to go on when a key is already stored
    generate <file>    make a new key, print its certificate fingerprint
    store <file>       put the key, its passwords and the fingerprint in GitHub

The password comes from SIGNING_KEY_PASSWORD. It is never printed or passed on
a command line, and neither is the key.
"""

import argparse
import base64
import json
import os
import re
import subprocess
import sys

_ALIAS = "matinee"
_KEYSTORE_SECRET = "ANDROID_KEYSTORE_BASE64"
_VARIABLE = "ANDROID_CERT_SHA256"
# The backup of the key is downloaded from a public repository, so the file
# itself has to make guessing its password expensive.
_ITERATIONS = 600000
_PASSWORD_RE = re.compile(r"[\x21-\x7e]{20,}")


class SetupError(Exception):
    """A problem whose message tells the owner what to do."""


def _password() -> str:
    password = os.environ.get("SIGNING_KEY_PASSWORD", "")
    if not _PASSWORD_RE.fullmatch(password):
        raise SetupError(
            "The SIGNING_KEY_PASSWORD secret must be at least 20 English letters, "
            "digits or symbols, without spaces or line breaks."
        )
    return password


def _keytool(*args: str) -> str:
    result = subprocess.run(["keytool", *args], capture_output=True, text=True, timeout=300)
    if result.returncode != 0:
        raise SetupError(f"keytool failed: {(result.stdout + result.stderr).strip()}")
    return result.stdout


def fingerprint(path: str) -> str:
    """The SHA-256 fingerprint of the certificate in the key file."""
    _password()
    listing = _keytool(
        "-list", "-v", "-J-Duser.language=en", "-keystore", path,
        "-storepass:env", "SIGNING_KEY_PASSWORD", "-alias", _ALIAS,
    )
    match = re.search(r"^\s*SHA256:\s*([0-9A-F:]+)\s*$", listing, re.MULTILINE)
    if not match:
        raise SetupError("keytool did not report a SHA-256 fingerprint.")
    return match.group(1).replace(":", "").lower()


def generate(path: str) -> str:
    """Make a new key file and return its certificate fingerprint."""
    _password()
    if os.path.exists(path):
        raise SetupError(f"{path} already exists.")
    hardening = [
        f"-J-Dkeystore.pkcs12.{name}={_ITERATIONS}"
        for name in ("certPbeIterationCount", "keyPbeIterationCount", "macIterationCount")
    ]
    _keytool(
        "-genkeypair", "-J-Duser.language=en", *hardening,
        "-storetype", "PKCS12", "-keystore", path,
        "-storepass:env", "SIGNING_KEY_PASSWORD", "-alias", _ALIAS,
        "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
        "-dname", "CN=Matinee, O=Matinee, C=EG",
    )
    return fingerprint(path)


def run_gh(args: list[str], stdin: str | None = None) -> str:
    """Run gh and return its output. It reads GH_TOKEN and GH_REPO."""
    result = subprocess.run(
        ["gh", *args], input=stdin, capture_output=True, text=True, timeout=120
    )
    if result.returncode != 0:
        raise SetupError(
            f"gh {args[0]} {args[1]} failed: {result.stderr.strip()}. Check that "
            "SIGNING_SETUP_TOKEN has read and write access to Secrets and Variables."
        )
    return result.stdout


def check(gh=run_gh) -> None:
    """Stop when a key is stored already, or when that cannot be told."""
    for kind, name in (("secret", _KEYSTORE_SECRET), ("variable", _VARIABLE)):
        listed = json.loads(gh([kind, "list", "--json", "name"]) or "[]")
        if name in (item["name"] for item in listed):
            raise SetupError(
                f"The {kind} {name} already exists, so nothing was changed. Replacing "
                "a key that signed a release means uninstalling the app. To replace "
                "it anyway, delete it in the repository settings and run again."
            )


def store(path: str, gh=run_gh) -> str:
    """Upload the key in path, and the fingerprint last."""
    password = _password()
    digest = fingerprint(path)
    check(gh)
    with open(path, "rb") as file:
        keystore = base64.b64encode(file.read()).decode("ascii")
    for name, value in (
        ("ANDROID_KEYSTORE_PASSWORD", password),
        ("ANDROID_KEY_ALIAS", _ALIAS),
        ("ANDROID_KEY_PASSWORD", password),
        (_KEYSTORE_SECRET, keystore),
    ):
        gh(["secret", "set", name], value)
        print(f"Stored secret {name}")
    # Releases are published only once this is there too.
    gh(["variable", "set", _VARIABLE, "--body", digest])
    print(f"Stored variable {_VARIABLE}")
    return digest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Make and store the signing key.")
    parser.add_argument("command", choices=("check", "generate", "store"))
    parser.add_argument("keystore", nargs="?")
    args = parser.parse_args(argv)
    if args.command != "check" and not args.keystore:
        parser.error(f"{args.command} needs the key file")

    try:
        if args.command == "check":
            check()
        elif args.command == "generate":
            print(f"fingerprint={generate(args.keystore)}")
        else:
            store(args.keystore)
    except (SetupError, OSError, subprocess.TimeoutExpired) as exc:
        print(f"::error::{exc}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
