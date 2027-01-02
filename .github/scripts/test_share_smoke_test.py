"""Unit tests for update-install and release-update helpers in share_smoke_test.py."""

import contextlib
import hashlib
import http.client
import io
import json
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

_SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import share_smoke_test as smoke

_CERT_A = "a" * 64
_CERT_B = "b" * 64


def _info(
    package=smoke.PACKAGE,
    version_code=4002,
    version_name="1.0.1",
    cert_sha256=_CERT_A,
):
    return smoke.ApkInfo(
        package=package,
        version_code=version_code,
        version_name=version_name,
        cert_sha256=cert_sha256,
    )


class DecideReleaseUpdateTest(unittest.TestCase):
    def test_skips_when_no_release_exists(self):
        should_run, reason = smoke.decide_release_update(
            _info(), None, no_release=True
        )
        self.assertFalse(should_run)
        self.assertIn("skip", reason.lower())
        self.assertIn("no published release", reason.lower())

    def test_skips_when_package_id_differs(self):
        release = _info(package="com.example.downloader", version_code=4002)
        should_run, reason = smoke.decide_release_update(
            _info(), release, release_tag="v1.0.1"
        )
        self.assertFalse(should_run)
        self.assertIn("skip", reason.lower())
        self.assertIn("v1.0.1", reason)
        self.assertIn("package id", reason.lower())
        self.assertIn("com.example.downloader", reason)
        self.assertIn(smoke.PACKAGE, reason)

    def test_skips_when_signing_key_differs(self):
        release = _info(cert_sha256=_CERT_B, version_code=4002)
        should_run, reason = smoke.decide_release_update(
            _info(cert_sha256=_CERT_A), release, release_tag="v1.1.0"
        )
        self.assertFalse(should_run)
        self.assertIn("skip", reason.lower())
        self.assertIn("v1.1.0", reason)
        self.assertIn("signing key", reason.lower())
        self.assertIn(_CERT_B, reason)
        self.assertIn(_CERT_A, reason)

    def test_runs_when_package_id_and_signing_key_match(self):
        release = _info(version_code=4002, version_name="1.1.0", cert_sha256=_CERT_A)
        current = _info(version_code=4003, version_name="1.2.0", cert_sha256=_CERT_A)
        should_run, reason = smoke.decide_release_update(
            current, release, release_tag="v1.1.0"
        )
        self.assertTrue(should_run)
        self.assertIn("v1.1.0", reason)

    def test_runs_when_matching_release_has_same_version_code(self):
        release = _info(version_code=4002, version_name="1.1.0", cert_sha256=_CERT_A)
        current = _info(version_code=4002, version_name="1.1.0", cert_sha256=_CERT_A)
        should_run, _ = smoke.decide_release_update(
            current, release, release_tag="v1.1.0"
        )
        self.assertTrue(should_run)


class ValidateUpdatePairTest(unittest.TestCase):
    def test_accepts_same_package_same_key_and_higher_version_code(self):
        smoke.validate_update_pair(
            _info(version_code=4002), _info(version_code=4003)
        )

    def test_rejects_equal_version_code(self):
        with self.assertRaisesRegex(AssertionError, "versionCode"):
            smoke.validate_update_pair(
                _info(version_code=4002), _info(version_code=4002)
            )

    def test_rejects_lower_version_code(self):
        with self.assertRaisesRegex(AssertionError, "versionCode"):
            smoke.validate_update_pair(
                _info(version_code=4002), _info(version_code=4001)
            )

    def test_rejects_different_package_id(self):
        with self.assertRaisesRegex(AssertionError, "package"):
            smoke.validate_update_pair(
                _info(package=smoke.PACKAGE),
                _info(package="com.example.other", version_code=4003),
            )

    def test_rejects_different_signing_key(self):
        with self.assertRaisesRegex(AssertionError, "signing key"):
            smoke.validate_update_pair(
                _info(cert_sha256=_CERT_A),
                _info(version_code=4003, cert_sha256=_CERT_B),
            )


class ParseMetadataTest(unittest.TestCase):
    def test_parse_package_info_reads_version_code_and_first_install_time(self):
        dumpsys = (
            "Packages:\n"
            f"  Package [{smoke.PACKAGE}] (abc123):\n"
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    versionName=1.0.1\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
            "    lastUpdateTime=2026-12-30 14:05:00\n"
        )
        vc, first_install = smoke.parse_package_info(dumpsys)
        self.assertEqual(vc, 4002)
        self.assertEqual(first_install, "2026-12-30 14:00:00")

    def test_parse_package_info_returns_none_when_missing(self):
        self.assertEqual(smoke.parse_package_info("Unable to find package"), (None, None))

    def test_inspect_apk_info_reads_badging_and_cert_sha256(self):
        badging = (
            f"package: name='{smoke.PACKAGE}' versionCode='4002' versionName='1.0.1' "
            "compileSdkVersion='36'\n"
            "application-label:'Matinee'\n"
        )
        certs = (
            "Signer #1 certificate DN: CN=Matinee\n"
            f"Signer #1 certificate SHA-256 digest: {_CERT_A}\n"
        )
        procs = [
            subprocess.CompletedProcess([], 0, badging, ""),
            subprocess.CompletedProcess([], 0, certs, ""),
        ]
        with (
            mock.patch.object(smoke, "find_aapt2", return_value="/bin/aapt2"),
            mock.patch.object(smoke, "find_apksigner", return_value="/bin/apksigner"),
            mock.patch.object(smoke.subprocess, "run", side_effect=procs),
        ):
            info = smoke.inspect_apk_info("app.apk")

        self.assertEqual(info, _info())


class InstallWithoutUninstallTest(unittest.TestCase):
    def test_succeeds_when_in_place_update_keeps_first_install_time(self):
        calls = []
        before = (
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        after = (
            "    versionCode=4003 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        responses = [
            subprocess.CompletedProcess([], 0, before, ""),
            subprocess.CompletedProcess([], 0, "Performing Streamed Install\nSuccess\n", ""),
            subprocess.CompletedProcess([], 0, after, ""),
        ]

        def fake_adb(*args, check=True):
            calls.append(args)
            return responses.pop(0)

        before_vc, after_vc = smoke.install_without_uninstall(
            "newer.apk",
            smoke.PACKAGE,
            expected_version_code=4003,
            require_higher_version=True,
            run_adb=fake_adb,
        )
        self.assertEqual((before_vc, after_vc), (4002, 4003))
        self.assertEqual(calls[1], ("install", "-r", "newer.apk"))
        self.assertFalse(any("uninstall" in c for c in calls))

    def test_fails_without_uninstalling_when_install_reports_incompatible(self):
        calls = []
        before = (
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        responses = [
            subprocess.CompletedProcess([], 0, before, ""),
            subprocess.CompletedProcess(
                [],
                1,
                "",
                "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match]",
            ),
        ]

        def fake_adb(*args, check=True):
            calls.append(args)
            return responses.pop(0)

        with self.assertRaisesRegex(RuntimeError, "INSTALL_FAILED_UPDATE_INCOMPATIBLE"):
            smoke.install_without_uninstall(
                "newer.apk",
                smoke.PACKAGE,
                expected_version_code=4003,
                require_higher_version=True,
                run_adb=fake_adb,
            )
        self.assertFalse(any("uninstall" in c for c in calls))

    def test_fails_when_first_install_time_changes(self):
        before = (
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        after = (
            "    versionCode=4003 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:10:00\n"
        )
        responses = [
            subprocess.CompletedProcess([], 0, before, ""),
            subprocess.CompletedProcess([], 0, "Success\n", ""),
            subprocess.CompletedProcess([], 0, after, ""),
        ]

        with self.assertRaisesRegex(AssertionError, "firstInstallTime"):
            smoke.install_without_uninstall(
                "newer.apk",
                smoke.PACKAGE,
                expected_version_code=4003,
                require_higher_version=True,
                run_adb=lambda *args, check=True: responses.pop(0),
            )

    def test_fails_when_higher_version_required_but_unchanged(self):
        before = (
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        after = (
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        responses = [
            subprocess.CompletedProcess([], 0, before, ""),
            subprocess.CompletedProcess([], 0, "Success\n", ""),
            subprocess.CompletedProcess([], 0, after, ""),
        ]

        with self.assertRaisesRegex(AssertionError, "versionCode"):
            smoke.install_without_uninstall(
                "newer.apk",
                smoke.PACKAGE,
                expected_version_code=4002,
                require_higher_version=True,
                run_adb=lambda *args, check=True: responses.pop(0),
            )

    def test_fails_when_package_not_installed_before_update(self):
        responses = [
            subprocess.CompletedProcess([], 0, "Unable to find package", ""),
        ]
        with self.assertRaisesRegex(AssertionError, "not installed"):
            smoke.install_without_uninstall(
                "newer.apk",
                smoke.PACKAGE,
                expected_version_code=4003,
                require_higher_version=True,
                run_adb=lambda *args, check=True: responses.pop(0),
            )

    def test_fails_when_adb_returns_zero_but_prints_failure(self):
        before = (
            "    versionCode=4002 minSdk=21 targetSdk=34\n"
            "    firstInstallTime=2026-12-30 14:00:00\n"
        )
        responses = [
            subprocess.CompletedProcess([], 0, before, ""),
            subprocess.CompletedProcess(
                [], 0, "Failure [INSTALL_FAILED_VERSION_DOWNGRADE]\n", ""
            ),
        ]
        with self.assertRaisesRegex(RuntimeError, "INSTALL_FAILED_VERSION_DOWNGRADE"):
            smoke.install_without_uninstall(
                "older.apk",
                smoke.PACKAGE,
                expected_version_code=4001,
                require_higher_version=False,
                run_adb=lambda *args, check=True: responses.pop(0),
            )


    def test_the_app_can_do_the_installing_itself(self):
        dumps = [
            "    versionCode=4002 minSdk=21\n    firstInstallTime=2026-12-30 14:00:00\n",
            "    versionCode=4003 minSdk=21\n    firstInstallTime=2026-12-30 14:00:00\n",
        ]
        steps = []

        def fake_adb(*args, check=True):
            steps.append(args[0])
            return subprocess.CompletedProcess([], 0, dumps.pop(0), "")

        versions = smoke.install_without_uninstall(
            "newer.apk",
            smoke.PACKAGE,
            expected_version_code=4003,
            run_adb=fake_adb,
            install=lambda: steps.append("the app installs"),
        )
        self.assertEqual(versions, (4002, 4003))
        self.assertEqual(steps, ["shell", "the app installs", "shell"])


class GitHubStandInTest(unittest.TestCase):
    """Asks the stand-in as the app does: by GitHub's names, over checked HTTPS."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.apk = bytes(range(256)) * 40
        path = os.path.join(folder.name, "newer.apk")
        with open(path, "wb") as handle:
            handle.write(self.apk)
        self.server, authority = smoke.serve_as_github(folder.name, path, "1.2.1")
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.context = ssl.create_default_context(cafile=authority)

    def _get(self, host, path):
        raw = socket.create_connection(("127.0.0.1", self.server.server_port), 10)
        connection = http.client.HTTPSConnection(host)
        connection.sock = self.context.wrap_socket(raw, server_hostname=host)
        self.addCleanup(connection.close)
        connection.request("GET", path)
        return connection.getresponse()

    def test_the_release_describes_the_apk_that_it_links_to(self):
        api = f"/repos/{smoke.REPOSITORY}/releases/latest"
        release = json.load(self._get("api.github.com", api))
        self.assertEqual(release["tag_name"], "v1.2.1")
        (asset,) = release["assets"]
        self.assertEqual(asset["name"], "app-x86_64-release.apk")
        self.assertEqual(asset["size"], len(self.apk))
        self.assertEqual(
            asset["digest"], f"sha256:{hashlib.sha256(self.apk).hexdigest()}"
        )

        scheme, _, host, path = asset["browser_download_url"].split("/", 3)
        self.assertEqual((scheme, host), ("https:", "github.com"))
        response = self._get(host, f"/{path}")
        half = len(self.apk) // 2
        self.assertEqual(response.read(half), self.apk[:half])
        self.server.go_on.set()
        self.assertEqual(response.read(), self.apk[half:])
        self.assertEqual(
            [asked[:2] for asked in self.server.asked],
            [("api.github.com", api), ("github.com", f"/{path}")],
        )

    def test_anything_else_is_not_there(self):
        self.assertEqual(self._get("api.github.com", "/user").status, 404)
        self.assertEqual(self._get("github.com", "/").status, 404)

    def test_a_client_that_trusts_nobody_is_written_down_and_blocks_nobody(self):
        address = ("127.0.0.1", self.server.server_port)
        silent = socket.create_connection(address, 10)
        self.addCleanup(silent.close)
        stranger = ssl.create_default_context()
        with socket.create_connection(address, 10) as raw:
            with self.assertRaises(ssl.SSLCertVerificationError):
                stranger.wrap_socket(raw, server_hostname="api.github.com")

        self.assertEqual(self._get("github.com", "/").status, 404)
        smoke.wait_for("the refusal", lambda: self.server.refused, timeout=10)
        self.assertEqual(len(self.server.connected), 3)
        self.assertEqual(len(self.server.refused), 1)


class UpdateItselfTest(unittest.TestCase):
    def test_refuses_an_update_that_the_app_would_not_offer(self):
        with self.assertRaisesRegex(AssertionError, "not newer"):
            smoke.update_itself(
                "folder",
                "newer.apk",
                _info(version_name="1.10.0"),
                _info(version_name="1.9.0", version_code=4003),
            )

    def test_the_workflow_gives_the_update_a_newer_name(self):
        path = os.path.join(_SCRIPT_DIR, "..", "workflows", "android.yml")
        with open(path, encoding="utf-8") as handle:
            workflow = handle.read()
        self.assertEqual(workflow.count('--build-name="$NEXT_NAME"'), 2)

    def test_android_may_write_a_button_twice(self):
        box = (0, 0, 10, 10)
        for label, found in (
            ("Update", True),
            ("UPDATE Update", True),
            ("Do you want to update this app?", False),
            ("Updates", False),
        ):
            with mock.patch.object(smoke, "nodes", return_value=[(label, box, True)]):
                self.assertEqual(smoke.button("Update") is not None, found, label)


def _row(row_id, **changes):
    row = {
        "id": row_id,
        "state": "saved",
        "file_uri": f"content://media/external/downloads/{row_id}",
        "file_name": "smoke_clip.mp4",
        "size_bytes": 8,
        "page_url": "http://10.0.2.2/smoke_clip.mp4",
        "video_key": "key",
        "finished_at_ms": 1,
        "title": "smoke_clip",
        "quality_label": None,
        "duration_ms": None,
        "thumbnail_path": None,
    }
    row.update(changes)
    return row


class CheckReleaseUpdateTest(unittest.TestCase):
    """Runs the release check against a fake device that logs what happens."""

    def setUp(self):
        self.steps = []
        self.release = _info(version_code=4002, version_name="1.1.0")
        self.current = _info(version_code=4003, version_name="1.2.0")
        # What the history holds once the update is installed and in use.
        self.rows_after = [_row("old"), _row("new")]
        self.file_survives = True

    def _check(self, no_release=False):
        def save(server, folder, expected, query, label, seen_ids=frozenset()):
            updated = any(step.startswith("update") for step in self.steps)
            self.steps.append(f"save {'new' if updated else 'old'}")
            return _row("new" if updated else "old")

        def adb(*args, check=True):
            if args[0] in ("install", "uninstall"):
                self.steps.append(" ".join(args))
            if "sha256sum" in args[-1]:
                return "expected-hash" if self.file_survives else ""
            return ""

        def update(apk, package, **kwargs):
            self.assertEqual(kwargs["expected_version_code"], 4003)
            self.assertFalse(kwargs["require_higher_version"])
            self.steps.append(f"update {apk}")
            return 4002, 4003

        with tempfile.TemporaryDirectory() as tmp:
            release_apk = os.path.join(tmp, "release.apk")
            open(release_apk, "wb").close()
            meta_path = os.path.join(tmp, "release.json")
            with open(meta_path, "w", encoding="utf-8") as handle:
                json.dump(
                    {
                        "no_release": no_release,
                        "tag_name": "v1.1.0",
                        "x86_64_apk": release_apk,
                    },
                    handle,
                )
            output = io.StringIO()
            with (
                mock.patch.object(
                    smoke,
                    "inspect_apk_info",
                    side_effect=lambda apk: self.release
                    if apk == release_apk
                    else self.current,
                ),
                mock.patch.object(smoke, "adb", adb),
                mock.patch.object(smoke, "save_direct_video", save),
                mock.patch.object(smoke, "install_without_uninstall", update),
                mock.patch.object(smoke, "reopen"),
                mock.patch.object(smoke, "wait_for"),
                mock.patch.object(
                    smoke, "saved_rows", side_effect=lambda folder: self.rows_after
                ),
                mock.patch.object(smoke, "assert_row_matches_file"),
                mock.patch.object(
                    smoke,
                    "remove_saved_row",
                    side_effect=lambda row: self.steps.append(f"remove {row['id']}"),
                ),
                contextlib.redirect_stdout(output),
            ):
                ran = smoke.check_release_update(
                    mock.Mock(server_port=1), tmp, "this.apk", meta_path, "expected-hash"
                )
            self.steps = [step.replace(release_apk, "release.apk") for step in self.steps]
            return ran, output.getvalue()

    def test_skips_and_logs_reason_when_latest_release_has_different_id(self):
        self.release = _info(package="com.example.downloader")
        ran, output = self._check()
        self.assertFalse(ran)
        self.assertEqual(self.steps, [])
        self.assertIn("skipped", output)
        self.assertIn("com.example.downloader", output)

    def test_skips_and_logs_reason_without_a_release(self):
        ran, output = self._check(no_release=True)
        self.assertFalse(ran)
        self.assertEqual(self.steps, [])
        self.assertIn("no published release", output)

    def test_saves_a_video_on_both_sides_of_the_update_and_cleans_up(self):
        ran, _ = self._check()
        self.assertTrue(ran)
        self.assertEqual(
            self.steps,
            [
                "install -r release.apk",
                "save old",
                "update this.apk",
                "save new",
                "remove new",
                "remove old",
                f"uninstall {smoke.PACKAGE}",
            ],
        )

    def test_fails_when_the_update_loses_the_history_row(self):
        self.rows_after = [_row("new")]
        with self.assertRaisesRegex(AssertionError, "missing after update"):
            self._check()

    def test_fails_when_the_update_changes_the_history_row(self):
        self.rows_after = [_row("old", quality_label="720p"), _row("new")]
        with self.assertRaisesRegex(AssertionError, "quality_label"):
            self._check()

    def test_fails_when_the_update_loses_the_file(self):
        self.file_survives = False
        with self.assertRaisesRegex(AssertionError, "saved file changed or missing"):
            self._check()


class AllRowsTest(unittest.TestCase):
    """A part starts on a fresh device, where no download has made the database."""

    def test_no_database_yet_means_no_rows(self):
        def adb(*args, check=True):
            if args[0] == "pull":
                raise RuntimeError("failed to stat remote object")
            return ""

        with mock.patch.object(smoke, "adb", adb), mock.patch.object(smoke, "ensure_root"):
            with tempfile.TemporaryDirectory() as folder:
                self.assertEqual(smoke.all_rows(folder), [])


class PartsTest(unittest.TestCase):
    """CI runs main in parts on separate machines; no check may fall between them."""

    CHECKS = (
        "check_release_update",
        "install_alongside_old",
        "assert_launcher_activity",
        "check_engine_prepare",
        "check_sharing_and_saving",
        "check_settings",
        "check_unfinished_files",
        "check_ytdlp",
        "check_cache_clear",
        "check_background_downloads",
        "check_update_install",
        "check_video_button",
        "check_preferred_quality",
        "assert_both_installed",
    )

    def _run(self, part):
        ran = []

        def record(name):
            return lambda *args, **kwargs: ran.append(name) or "thumb.jpg"

        def adb(*args, check=True):
            return "keep-me" if args[-1].startswith("cat ") else ""

        patches = [mock.patch.object(smoke, name, record(name)) for name in self.CHECKS]
        patches += [
            mock.patch.object(smoke, name)
            for name in (
                "inspect_apk_info",
                "validate_update_pair",
                "make_dash_page",
                "make_hls_clip",
            )
        ]
        patches.append(mock.patch.object(smoke, "adb", adb))
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        with contextlib.redirect_stdout(io.StringIO()):
            smoke.main(
                "this.apk",
                old_apk="old.apk",
                update_apk="update.apk",
                latest_release_meta="release.json",
                part=part,
            )
        for patch in patches:
            patch.stop()
        self._cleanups.clear()
        return ran

    def test_the_parts_together_run_every_check(self):
        ran = set()
        for part in smoke.PARTS:
            ran.update(self._run(part))
        self.assertEqual(ran, set(self.CHECKS))
        self.assertEqual(set(self._run(None)), set(self.CHECKS))

    def test_each_part_checks_the_side_by_side_install(self):
        for part in smoke.PARTS:
            ran = self._run(part)
            self.assertIn("install_alongside_old", ran)
            self.assertEqual(ran[-1], "assert_both_installed")

    def test_engine_prepare_runs_in_the_sharing_part_before_sharing_checks(self):
        ran = self._run("sharing")
        self.assertLess(
            ran.index("check_engine_prepare"), ran.index("check_sharing_and_saving")
        )

    def test_the_update_runs_after_the_thumbnail_it_must_keep(self):
        ran = self._run("downloads")
        self.assertLess(ran.index("check_ytdlp"), ran.index("check_update_install"))

    def test_nothing_that_needs_a_question_runs_after_good_is_remembered(self):
        for part in ("downloads", None):
            ran = self._run(part)
            self.assertEqual(
                ran[-2:], ["check_preferred_quality", "assert_both_installed"], part
            )

    def test_the_workflow_runs_every_part(self):
        path = os.path.join(_SCRIPT_DIR, "..", "workflows", "android.yml")
        with open(path, encoding="utf-8") as handle:
            workflow = handle.read()
        self.assertIn(f"part: [{', '.join(smoke.PARTS)}]", workflow)
        self.assertIn("--part ${{ matrix.part }}", workflow)


class OpeningScreenTest(unittest.TestCase):
    def test_accepts_new_videos_tab(self):
        screen = [
            ("Videos", (0, 0, 10, 10), True),
            ("Browser", (0, 0, 10, 10), True),
            ("Save your first video.", (0, 0, 10, 10), False),
            ("Paste", (0, 0, 10, 10), True),
        ]
        with mock.patch.object(smoke, "nodes", return_value=screen):
            self.assertTrue(smoke.on_opening_screen())

    def test_accepts_legacy_v1_1_0_screen(self):
        screen = [("Paste video URL", (0, 0, 10, 10), True)]
        with mock.patch.object(smoke, "nodes", return_value=screen):
            self.assertTrue(smoke.on_opening_screen())

    def test_accepts_videos_tab_with_saved_or_running_videos(self):
        for shown in ("Play", "Cancel download"):
            screen = [
                ("Videos", (0, 0, 10, 10), True),
                ("Browser", (0, 0, 10, 10), True),
                (shown, (0, 0, 10, 10), True),
                ("Paste", (0, 0, 10, 10), True),
            ]
            with mock.patch.object(smoke, "nodes", return_value=screen):
                self.assertTrue(smoke.on_opening_screen(), shown)

    def test_rejects_videos_tab_before_its_content(self):
        screen = [
            ("Videos", (0, 0, 10, 10), True),
            ("Browser", (0, 0, 10, 10), True),
            ("Paste", (0, 0, 10, 10), True),
        ]
        with mock.patch.object(smoke, "nodes", return_value=screen):
            self.assertFalse(smoke.on_opening_screen())

    def test_rejects_unrelated_screen(self):
        screen = [("Launcher", (0, 0, 10, 10), False)]
        with mock.patch.object(smoke, "nodes", return_value=screen):
            self.assertFalse(smoke.on_opening_screen())


class OpenPickerTest(unittest.TestCase):
    SHEET = [("Save", (0, 50, 40, 90), True)]

    def open_from(self, *screen):
        """Returns the button tapped on [screen] and what open_picker returns."""
        with (
            mock.patch.object(smoke, "nodes", side_effect=[list(screen), self.SHEET]),
            mock.patch.object(smoke, "tap") as tap,
            mock.patch.object(smoke.time, "sleep"),
        ):
            found = smoke.open_picker()
        return (tap.call_args.args[0] if tap.called else None), found

    def test_opens_the_list_of_this_build_and_of_v1_1_0(self):
        for label in ("1 video", "3 videos", "Download video"):
            button = (label, (248, 568, 304, 624), True)
            self.assertEqual(self.open_from(button), (button, self.SHEET[0]), label)

    def test_answers_the_question_about_a_shared_video_link(self):
        # The size shows when the server has told it by then.
        for label in ("Original", "Original\n8.0 MB"):
            choice = (label, (16, 200, 304, 260), True)
            list_button = ("1 video", (248, 568, 304, 624), True)
            self.assertEqual(self.open_from(list_button, choice), (None, choice), label)

    def test_waits_while_the_button_is_hidden_or_missing(self):
        for label in ("1 video", "Download video"):
            hidden = (label, (0, 0, 0, 0), True)
            self.assertEqual(self.open_from(hidden), (None, None), label)
        page_text = ("How to Download video files", (0, 0, 10, 10), True)
        self.assertEqual(self.open_from(page_text), (None, None))


class PlayTest(unittest.TestCase):
    GALLERY = "com.android.gallery3d"

    @staticmethod
    def dump(app, window=None):
        return (
            f"  mCurrentFocus=Window{{1a2b u0 {window or app}}}\n"
            f"  mFocusedApp=ActivityRecord{{3c4d u0 {app} t12}}\n"
        )

    def test_reads_the_apps_android_would_offer(self):
        output = (
            "com.android.gallery3d/com.android.gallery3d.app.MovieActivity\n"
            "org.player/.Main$Alias\nNo activities found\n"
        )
        with mock.patch.object(smoke, "adb", return_value=output):
            self.assertEqual(
                smoke.video_app_packages("content://media/external/downloads/1"),
                {self.GALLERY, "org.player"},
            )

    def test_accepts_the_video_app(self):
        windows = self.dump(f"{self.GALLERY}/.app.MovieActivity")
        self.assertEqual(
            smoke.opened_video_app(windows, {self.GALLERY}), self.GALLERY
        )

    def test_accepts_the_question_which_app_only_when_there_is_a_choice(self):
        windows = self.dump("com.android.intentresolver/.ResolverActivity")
        self.assertIsNone(smoke.opened_video_app(windows, {self.GALLERY}))
        self.assertEqual(
            smoke.opened_video_app(windows, {self.GALLERY, "org.player"}),
            "com.android.intentresolver",
        )

    def test_rejects_a_crash_the_home_screen_and_no_focus(self):
        movie = f"{self.GALLERY}/.app.MovieActivity"
        for windows in (
            self.dump(smoke.ACTIVITY),
            self.dump("com.android.launcher3/.uioverrides.QuickstepLauncher"),
            self.dump(movie, window=f"Application Error: {self.GALLERY}"),
            self.dump(movie, window=f"Application Not Responding: {self.GALLERY}"),
            "  mCurrentFocus=null\n  mFocusedApp=null\n",
            "",
        ):
            self.assertIsNone(
                smoke.opened_video_app(windows, {self.GALLERY}), windows
            )


class FindEditTextTest(unittest.TestCase):
    def test_finds_visible_edit_text_without_hint(self):
        xml = smoke.ET.fromstring(
            '<hierarchy><node class="android.widget.EditText" '
            'text="" content-desc="" hint="" bounds="[12,580][222,628]" '
            'clickable="true" /></hierarchy>'
        )
        with mock.patch.object(smoke, "_dump_ui_root", return_value=xml):
            self.assertEqual(
                smoke.find_edit_text(),
                ("EditText", (12, 580, 222, 628), True),
            )


class EnginePrepareHelpersTest(unittest.TestCase):
    def test_engine_is_prepared_checks_ytdlp_python_and_ffmpeg(self):
        seen = []

        def fake_adb(*args, check=True):
            seen.append(args)
            return "ready\n"

        with mock.patch.object(smoke, "adb", fake_adb), mock.patch.object(smoke, "ensure_root"):
            self.assertTrue(smoke.engine_is_prepared())

        cmd = seen[0][-1]
        self.assertIn("__main__.py", cmd)
        self.assertIn("pythonLibVersion", cmd)
        self.assertIn("ffmpegLibVersion", cmd)

    def test_engine_is_prepared_returns_false_when_not_ready(self):
        with (
            mock.patch.object(smoke, "adb", return_value=""),
            mock.patch.object(smoke, "ensure_root"),
        ):
            self.assertFalse(smoke.engine_is_prepared())

    def _run(self, function, state, *args):
        """Runs [function] on a device whose engine is in [state]; returns the commands."""
        commands = []

        def fake_adb(*args, check=True):
            commands.append(args[-1])
            if "IN_PROGRESS" in args[-1]:
                return f"{state}\n"
            return "1767174858.123\n" if args[-1].startswith("date ") else ""

        with (
            mock.patch.object(smoke, "adb", fake_adb),
            mock.patch.object(smoke, "ensure_root"),
            mock.patch.object(smoke, "list_dir", return_value=[]),
            mock.patch.object(smoke.time, "sleep"),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            function(*args)
        return commands

    def test_freeze_needs_a_screen_drawn_since_this_opening(self):
        commands = self._run(smoke.freeze_while_engine_prepares, "IN_PROGRESS 4321")
        date, opened, poll = commands
        self.assertTrue(date.startswith("date "))
        self.assertIn("category.LAUNCHER", opened)
        self.assertIn("-T 1767174858.123", poll)
        self.assertIn("wm_activity_launch_time", poll)
        # The state is read only once nothing can change it any more.
        self.assertLess(poll.index("kill -STOP"), poll.index("ffmpegLibVersion"))

    def test_the_link_arrives_while_the_engine_cannot_finish(self):
        commands = self._run(
            smoke.share_while_engine_prepares,
            "IN_PROGRESS 4321",
            "http://10.0.2.2:1234/watch.html",
        )
        order = [
            next(i for i, command in enumerate(commands) if part in command)
            for part in ("am force-stop", "pm clear", "kill -STOP", "action.SEND", "kill -CONT 4321")
        ]
        self.assertEqual(order, sorted(order))

    def test_freeze_fails_if_already_done_or_not_started(self):
        for state in ("ALREADY_DONE", "NOT_STARTED", "IN_PROGRESS"):
            with self.assertRaisesRegex(AssertionError, state):
                self._run(smoke.freeze_while_engine_prepares, state)


class SettingsWindowFocusTest(unittest.TestCase):
    SETTINGS_ACTIVITY = (
        "com.android.settings/.Settings$AppNotificationSettingsActivity"
    )
    SETTINGS_WINDOW = (
        "com.android.settings/com.android.settings.Settings$AppNotificationSettingsActivity"
    )
    TRAMPOLINE = "com.android.settings/.homepage.DeepLinkHomepageActivity"

    @staticmethod
    def dump(window, app):
        return (
            f"  mCurrentFocus={window}\n"
            f"  mFocusedApp={app}\n"
        )

    def test_accepts_focused_notification_settings_window(self):
        windows = self.dump(
            f"Window{{dc4f570 u0 {self.SETTINGS_WINDOW}}}",
            f"ActivityRecord{{cb5b6f1 u0 {self.SETTINGS_ACTIVITY} t14}}",
        )
        self.assertTrue(smoke.is_settings_window_focused(windows))

    def test_rejects_unfocused_splash_trampoline_and_matinee(self):
        real_app = f"ActivityRecord{{cb5b6f1 u0 {self.SETTINGS_ACTIVITY} t14}}"
        real_win = f"Window{{dc4f570 u0 {self.SETTINGS_WINDOW}}}"
        for windows in (
            self.dump("null", real_app),
            self.dump("Window{2dc3250 Splash Screen com.android.settings}", real_app),
            self.dump(f"Window{{5b3bfe3 u0 {self.TRAMPOLINE}}}", real_app),
            self.dump(real_win, f"ActivityRecord{{2b67a6f u0 {self.TRAMPOLINE} t14}}"),
            self.dump(real_win, "null"),
            self.dump(
                f"Window{{1a2b u0 {smoke.ACTIVITY}}}",
                f"ActivityRecord{{3c4d u0 {smoke.ACTIVITY} t13}}",
            ),
            "",
        ):
            self.assertFalse(smoke.is_settings_window_focused(windows), windows)

    def test_focused_app_reads_only_m_focused_app(self):
        with mock.patch.object(smoke, "adb", return_value="") as fake_adb:
            smoke.focused_app()
        fake_adb.assert_called_once_with(
            "shell", "dumpsys window | grep mFocusedApp", check=False
        )

    def test_window_focus_reads_current_focus_and_focused_app(self):
        with mock.patch.object(smoke, "adb", return_value="") as fake_adb:
            smoke.window_focus()
        fake_adb.assert_called_once_with(
            "shell",
            "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp'",
            check=False,
        )


if __name__ == "__main__":
    unittest.main()
