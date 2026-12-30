"""Tests for create_signing_key.py, with the real keytool and a fake gh."""

import base64
import hashlib
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

_DIR = os.path.dirname(os.path.abspath(__file__))
_SPEC = importlib.util.spec_from_file_location(
    "create_signing_key", os.path.join(_DIR, "create_signing_key.py")
)
assert _SPEC and _SPEC.loader
creator = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(creator)

_PASSWORD = "correct-horse-battery-staple"


class FakeGh:
    """Answers the gh commands the script runs and records what it is given."""

    def __init__(self, secrets=(), variables=(), fail=""):
        self.secrets = {name: "old" for name in secrets}
        self.variables = {name: "old" for name in variables}
        self.fail = fail
        self.writes = []

    def __call__(self, args, stdin=None):
        call = " ".join(args)
        if self.fail and call.startswith(self.fail):
            raise creator.SetupError("fake gh failure")
        kind, action = args[0], args[1]
        store = self.secrets if kind == "secret" else self.variables
        if action == "list":
            return json.dumps([{"name": name} for name in store])
        self.writes.append(f"{kind} {args[2]}")
        store[args[2]] = stdin if kind == "secret" else args[args.index("--body") + 1]
        return ""


class CreateSigningKeyTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.key = os.path.join(cls.tmp.name, "key.jks")
        with mock.patch.dict(os.environ, {"SIGNING_KEY_PASSWORD": _PASSWORD}):
            cls.fingerprint = creator.generate(cls.key)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        patcher = mock.patch.dict(os.environ, {"SIGNING_KEY_PASSWORD": _PASSWORD})
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_fingerprint_is_that_of_the_certificate(self):
        certificate = subprocess.run(
            ["keytool", "-exportcert", "-keystore", self.key, "-alias", "matinee",
             "-storepass:env", "SIGNING_KEY_PASSWORD"],
            capture_output=True, check=True,
        ).stdout
        self.assertEqual(self.fingerprint, hashlib.sha256(certificate).hexdigest())

    def test_key_file_resists_password_guessing(self):
        with open(self.key, "rb") as file:
            data = file.read()
        # 600000 as a DER integer, for the key, the certificate and the MAC.
        self.assertGreaterEqual(data.count(b"\x02\x03\x09\x27\xc0"), 3)

    def test_weak_passwords_are_refused(self):
        for bad in ("", "short", "a" * 19, "with a space in the password",
                    _PASSWORD + "\n", "كلمة-سر-طويلة-جدا-جدا-جدا"):
            with mock.patch.dict(os.environ, {"SIGNING_KEY_PASSWORD": bad}):
                with self.assertRaises(creator.SetupError, msg=repr(bad)):
                    creator.generate(os.path.join(self.tmp.name, "weak.jks"))
        self.assertFalse(os.path.exists(os.path.join(self.tmp.name, "weak.jks")))

    def test_generate_never_overwrites_a_file(self):
        with self.assertRaises(creator.SetupError):
            creator.generate(self.key)

    def test_store_uploads_everything_with_the_fingerprint_last(self):
        gh = FakeGh()
        creator.store(self.key, gh)
        with open(self.key, "rb") as file:
            self.assertEqual(
                base64.b64decode(gh.secrets["ANDROID_KEYSTORE_BASE64"]), file.read()
            )
        self.assertEqual(gh.secrets["ANDROID_KEYSTORE_PASSWORD"], _PASSWORD)
        self.assertEqual(gh.secrets["ANDROID_KEY_PASSWORD"], _PASSWORD)
        self.assertEqual(gh.secrets["ANDROID_KEY_ALIAS"], "matinee")
        self.assertEqual(gh.variables["ANDROID_CERT_SHA256"], self.fingerprint)
        self.assertEqual(gh.writes[-1], "variable ANDROID_CERT_SHA256")

    def test_an_existing_key_is_never_replaced(self):
        for gh in (FakeGh(secrets=["ANDROID_KEYSTORE_BASE64"]),
                   FakeGh(variables=["ANDROID_CERT_SHA256"])):
            with self.assertRaises(creator.SetupError):
                creator.check(gh)
            with self.assertRaises(creator.SetupError):
                creator.store(self.key, gh)
            self.assertEqual(gh.writes, [])

    def test_nothing_is_written_when_github_cannot_be_read(self):
        for command in ("secret list", "variable list"):
            gh = FakeGh(fail=command)
            with self.assertRaises(creator.SetupError):
                creator.store(self.key, gh)
            self.assertEqual(gh.writes, [])


if __name__ == "__main__":
    unittest.main()
