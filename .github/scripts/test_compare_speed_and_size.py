"""Unit tests for compare_speed_and_size.py."""

import io
import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest
import urllib.error
from unittest import mock

_SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

import compare_speed_and_size as cmp_tool


def _make_raw_frame(width, height, color=(255, 255, 255, 255), header_size=16):
    """Builds a synthetic Android raw screencap frame."""
    header = struct.pack("<III", width, height, 1)
    if header_size == 16:
        header += struct.pack("<I", 0)
    pixels = bytes(color) * (width * height)
    return header + pixels


def _http_error(url, code, message="err", body=b"{}"):
    return urllib.error.HTTPError(
        url=url,
        code=code,
        msg=message,
        hdrs={},
        fp=io.BytesIO(body),
    )


class _FakeResponse:
    def __init__(self, body, status=200):
        self._buf = io.BytesIO(body)
        self.status = status

    def read(self, size=-1):
        return self._buf.read(size)

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class MedianTest(unittest.TestCase):
    def test_odd_count(self):
        self.assertEqual(cmp_tool.compute_median([500.0, 100.0, 300.0]), 300.0)

    def test_even_count(self):
        self.assertEqual(cmp_tool.compute_median([100.0, 400.0, 200.0, 300.0]), 250.0)

    def test_single_value(self):
        self.assertEqual(cmp_tool.compute_median([42.0]), 42.0)

    def test_empty_raises(self):
        with self.assertRaises(ValueError):
            cmp_tool.compute_median([])


class SlowdownLimitTest(unittest.TestCase):
    def test_exactly_20_percent_slower_does_not_warn(self):
        ratio, warn = cmp_tool.check_slowdown(1000.0, 1200.0)
        self.assertAlmostEqual(ratio, 0.20)
        self.assertFalse(warn)

    def test_just_over_20_percent_slower_warns(self):
        ratio, warn = cmp_tool.check_slowdown(1000.0, 1201.0)
        self.assertGreater(ratio, 0.20)
        self.assertTrue(warn)

    def test_exact_boundary_for_non_round_baseline_does_not_warn(self):
        # 1.2 * 3335 = 4002; avoids float rounding surprises like 0.20000000000000004.
        ratio, warn = cmp_tool.check_slowdown(3335.0, 4002.0)
        self.assertAlmostEqual(ratio, 0.20)
        self.assertFalse(warn)

    def test_faster_build_does_not_warn(self):
        ratio, warn = cmp_tool.check_slowdown(2000.0, 1500.0)
        self.assertAlmostEqual(ratio, -0.25)
        self.assertFalse(warn)

    def test_invalid_baseline_raises(self):
        with self.assertRaises(ValueError):
            cmp_tool.check_slowdown(0.0, 100.0)


class Arm64SizeLimitTest(unittest.TestCase):
    def test_exact_limit_passes(self):
        self.assertTrue(cmp_tool.check_arm64_size(70_000_000))

    def test_one_byte_over_limit_fails(self):
        self.assertFalse(cmp_tool.check_arm64_size(70_000_001))

    def test_negative_size_raises(self):
        with self.assertRaises(ValueError):
            cmp_tool.check_arm64_size(-1)

    def test_evaluate_report_warns_without_failing_for_slowdown(self):
        report = cmp_tool.ComparisonReport(
            baseline_tag="v1.0.1",
            no_release=False,
            launch_baseline=cmp_tool.TimingResult(samples_ms=[1000, 1000, 1000], poll_errors_ms=[50, 50, 50]),
            launch_current=cmp_tool.TimingResult(samples_ms=[1300, 1300, 1300], poll_errors_ms=[50, 50, 50]),
            qualities_baseline=cmp_tool.TimingResult(samples_ms=[5000, 5000, 5000], poll_errors_ms=[50, 50, 50]),
            qualities_current=cmp_tool.TimingResult(samples_ms=[5100, 5100, 5100], poll_errors_ms=[50, 50, 50]),
            arm64_baseline_bytes=63_101_286,
            arm64_current_bytes=64_000_000,
        )
        exit_code, warnings, errors = cmp_tool.evaluate_report(report)
        self.assertEqual(exit_code, 0)
        self.assertEqual(len(warnings), 1)
        self.assertIn("launch", warnings[0].lower())
        self.assertEqual(errors, [])

    def test_evaluate_report_fails_when_arm64_over_limit(self):
        report = cmp_tool.ComparisonReport(
            baseline_tag="v1.0.1",
            no_release=False,
            launch_baseline=cmp_tool.TimingResult(samples_ms=[1000, 1000, 1000], poll_errors_ms=[50, 50, 50]),
            launch_current=cmp_tool.TimingResult(samples_ms=[1000, 1000, 1000], poll_errors_ms=[50, 50, 50]),
            qualities_baseline=cmp_tool.TimingResult(samples_ms=[5000, 5000, 5000], poll_errors_ms=[50, 50, 50]),
            qualities_current=cmp_tool.TimingResult(samples_ms=[5000, 5000, 5000], poll_errors_ms=[50, 50, 50]),
            arm64_baseline_bytes=63_101_286,
            arm64_current_bytes=70_000_001,
        )
        exit_code, warnings, errors = cmp_tool.evaluate_report(report)
        self.assertEqual(exit_code, 1)
        self.assertEqual(warnings, [])
        self.assertEqual(len(errors), 1)
        self.assertIn("70,000,000", errors[0])

    def test_check_size_cli_exits_zero_at_limit_and_nonzero_above(self):
        with tempfile.TemporaryDirectory() as tmp:
            apk = os.path.join(tmp, "app-arm64-v8a-release.apk")
            with open(apk, "wb") as f:
                f.truncate(70_000_000)
            with mock.patch.dict(os.environ, {"GITHUB_ACTIONS": "false"}):
                self.assertEqual(cmp_tool.main(["check-size", apk]), 0)
                with open(apk, "wb") as f:
                    f.truncate(70_000_001)
                self.assertEqual(cmp_tool.main(["check-size", apk]), 1)


class LatestReleaseTest(unittest.TestCase):
    def test_404_means_no_release(self):
        def fake_urlopen(req, timeout=60):
            raise _http_error(req.full_url, 404, "Not Found", b'{"message":"Not Found"}')

        result = cmp_tool.fetch_latest_release("owner/repo", urlopen=fake_urlopen)
        self.assertIsNone(result)

    def test_500_raises_instead_of_no_release(self):
        def fake_urlopen(req, timeout=60):
            raise _http_error(req.full_url, 500, "Server Error")

        with self.assertRaises(RuntimeError):
            cmp_tool.fetch_latest_release("owner/repo", urlopen=fake_urlopen)

    def test_network_error_raises_instead_of_no_release(self):
        def fake_urlopen(req, timeout=60):
            raise urllib.error.URLError("connection reset")

        with self.assertRaises(RuntimeError):
            cmp_tool.fetch_latest_release("owner/repo", urlopen=fake_urlopen)

    def test_200_parses_latest_release_assets(self):
        payload = {
            "tag_name": "v1.2.3",
            "assets": [
                {
                    "name": "app-x86_64-release.apk",
                    "size": 12345,
                    "browser_download_url": "https://example.com/x86_64.apk",
                },
                {
                    "name": "app-arm64-v8a-release.apk",
                    "size": 63_101_286,
                    "browser_download_url": "https://example.com/arm64.apk",
                },
            ],
        }

        def fake_urlopen(req, timeout=60):
            self.assertEqual(
                req.full_url,
                "https://api.github.com/repos/owner/repo/releases/latest",
            )
            return _FakeResponse(json.dumps(payload).encode("utf-8"))

        info = cmp_tool.fetch_latest_release("owner/repo", token="tok", urlopen=fake_urlopen)
        self.assertIsNotNone(info)
        self.assertEqual(info.tag_name, "v1.2.3")
        self.assertEqual(info.x86_64_url, "https://example.com/x86_64.apk")
        self.assertEqual(info.x86_64_size, 12345)
        self.assertEqual(info.arm64_size, 63_101_286)

    def test_200_missing_x86_64_asset_raises(self):
        payload = {"tag_name": "v1.2.3", "assets": []}

        def fake_urlopen(req, timeout=60):
            return _FakeResponse(json.dumps(payload).encode("utf-8"))

        with self.assertRaises(RuntimeError):
            cmp_tool.fetch_latest_release("owner/repo", urlopen=fake_urlopen)

    def test_download_failure_raises_and_leaves_no_partial_file(self):
        def fake_urlopen(req, timeout=120):
            raise _http_error(req.full_url, 502, "Bad Gateway")

        with tempfile.TemporaryDirectory() as tmp:
            dest = os.path.join(tmp, "app-x86_64-release.apk")
            with self.assertRaises(RuntimeError):
                cmp_tool.download_asset(
                    "https://example.com/x86_64.apk",
                    dest,
                    expected_size=10,
                    urlopen=fake_urlopen,
                )
            self.assertFalse(os.path.exists(dest))

    def test_download_truncated_raises_and_leaves_no_partial_file(self):
        def fake_urlopen(req, timeout=120):
            return _FakeResponse(b"short")

        with tempfile.TemporaryDirectory() as tmp:
            dest = os.path.join(tmp, "app-x86_64-release.apk")
            with self.assertRaises(RuntimeError):
                cmp_tool.download_asset(
                    "https://example.com/x86_64.apk",
                    dest,
                    expected_size=100,
                    urlopen=fake_urlopen,
                )
            self.assertFalse(os.path.exists(dest))

    def test_fetch_latest_cli_no_release_writes_marker_and_exits_zero(self):
        def fake_urlopen(req, timeout=60):
            raise _http_error(req.full_url, 404, "Not Found")

        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(cmp_tool.urllib.request, "urlopen", side_effect=fake_urlopen):
                code = cmp_tool.main(["fetch-latest", "--repo", "owner/repo", "--out-dir", tmp])
            self.assertEqual(code, 0)
            with open(os.path.join(tmp, "release.json"), encoding="utf-8") as f:
                meta = json.load(f)
            self.assertTrue(meta["no_release"])

    def test_fetch_latest_cli_download_error_fails(self):
        payload = {
            "tag_name": "v1.2.3",
            "assets": [
                {
                    "name": "app-x86_64-release.apk",
                    "size": 100,
                    "browser_download_url": "https://example.com/x86_64.apk",
                }
            ],
        }

        def fake_urlopen(req, timeout=60):
            if "api.github.com" in req.full_url:
                return _FakeResponse(json.dumps(payload).encode("utf-8"))
            raise _http_error(req.full_url, 503, "Unavailable")

        with tempfile.TemporaryDirectory() as tmp:
            with (
                mock.patch.dict(os.environ, {"GITHUB_ACTIONS": "false"}),
                mock.patch.object(cmp_tool.urllib.request, "urlopen", side_effect=fake_urlopen),
            ):
                code = cmp_tool.main(["fetch-latest", "--repo", "owner/repo", "--out-dir", tmp])
            self.assertEqual(code, 1)

    def test_summary_for_no_release_shows_this_build_alone(self):
        report = cmp_tool.ComparisonReport(
            baseline_tag=None,
            no_release=True,
            launch_baseline=None,
            launch_current=cmp_tool.TimingResult(samples_ms=[1800, 1900, 2000], poll_errors_ms=[80, 90, 85]),
            qualities_baseline=None,
            qualities_current=cmp_tool.TimingResult(samples_ms=[4000, 4100, 4200], poll_errors_ms=[80, 85, 90]),
            arm64_baseline_bytes=None,
            arm64_current_bytes=63_101_286,
        )
        exit_code, warnings, errors = cmp_tool.evaluate_report(report)
        self.assertEqual(exit_code, 0)
        self.assertEqual(warnings, [])
        self.assertEqual(errors, [])
        md = cmp_tool.format_summary_markdown(report, warnings, errors)
        self.assertIn("No published release", md)
        self.assertIn("1.90 s", md)
        self.assertIn("4.10 s", md)
        self.assertIn("63,101,286", md)


class InstallApkTest(unittest.TestCase):
    def test_install_succeeds_directly_when_compatible(self):
        calls = []

        def fake_adb(*args, check=True):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, "Success\n", "")

        reinstalled = cmp_tool.install_apk("/tmp/app.apk", "io.example.app", adb_result=fake_adb)
        self.assertFalse(reinstalled)
        self.assertEqual(calls, [("install", "-r", "/tmp/app.apk")])

    def test_same_id_different_key_uninstalls_then_installs(self):
        calls = []

        def fake_adb(*args, check=True):
            calls.append(args)
            if args[:2] == ("install", "-r"):
                return subprocess.CompletedProcess(
                    args,
                    1,
                    "",
                    "adb: failed to install /tmp/app.apk: Failure "
                    "[INSTALL_FAILED_UPDATE_INCOMPATIBLE: Existing package "
                    "io.example.app signatures do not match newer version; ignoring!]",
                )
            return subprocess.CompletedProcess(args, 0, "Success\n", "")

        reinstalled = cmp_tool.install_apk("/tmp/app.apk", "io.example.app", adb_result=fake_adb)
        self.assertTrue(reinstalled)
        self.assertEqual(
            calls,
            [
                ("install", "-r", "/tmp/app.apk"),
                ("uninstall", "io.example.app"),
                ("install", "/tmp/app.apk"),
            ],
        )

    def test_unrelated_install_error_raises_without_uninstalling(self):
        calls = []

        def fake_adb(*args, check=True):
            calls.append(args)
            return subprocess.CompletedProcess(
                args,
                1,
                "",
                "Failure [INSTALL_FAILED_INSUFFICIENT_STORAGE]",
            )

        with self.assertRaises(RuntimeError):
            cmp_tool.install_apk("/tmp/app.apk", "io.example.app", adb_result=fake_adb)
        self.assertEqual(calls, [("install", "-r", "/tmp/app.apk")])


class AlternatingRunsTest(unittest.TestCase):
    """The machine's speed drifts, so neither build may be measured in one go."""

    def _measure(self, baseline, rounds=3, metrics=None):
        """Runs measure_builds without a device; returns (events, results)."""
        events = []

        def fake_prepare(label, apk_path, watch_url, other_package=None):
            events.append(("prepare", apk_path, other_package))
            return apk_path

        def fake_launch(prepared, number):
            events.append(("launch", prepared))
            return float(len(events)), 1.0

        def fake_share(prepared, number):
            events.append(("share", prepared))
            return float(len(events)), 2.0

        def fake_first_link(prepared, number):
            events.append(("first_link", prepared))
            return float(len(events)), 3.0

        with (
            mock.patch.object(cmp_tool, "prepare_build", side_effect=fake_prepare),
            mock.patch.object(cmp_tool, "time_launch", side_effect=fake_launch),
            mock.patch.object(cmp_tool, "time_share", side_effect=fake_share),
            mock.patch.object(cmp_tool, "time_first_link", side_effect=fake_first_link),
            mock.patch.object(cmp_tool, "adb", return_value=""),
        ):
            results = cmp_tool.measure_builds(
                baseline,
                cmp_tool.Build("this build", "new.apk", "io.example.new"),
                "http://10.0.2.2/watch.html",
                rounds=rounds,
                **({} if metrics is None else {"metrics": metrics}),
            )
        return events, results

    def test_schedule_alternates_and_swaps_who_goes_first(self):
        # One round each: old new | new old | old new. Neighbours are joined,
        # because staying on a build needs no new install.
        self.assertEqual(
            cmp_tool.build_schedule(3, has_baseline=True),
            [("baseline", 1), ("current", 2), ("baseline", 2), ("current", 1)],
        )

    def test_schedule_without_a_release_is_this_build_alone(self):
        self.assertEqual(
            cmp_tool.build_schedule(3, has_baseline=False), [("current", 3)]
        )

    def test_builds_take_turns_and_get_the_same_number_of_runs(self):
        events, (base, curr) = self._measure(
            cmp_tool.Build("latest release", "old.apk", "com.example.old")
        )
        self.assertEqual(
            [e for e in events if e[0] == "prepare"],
            [
                ("prepare", "old.apk", "io.example.new"),
                ("prepare", "new.apk", "com.example.old"),
                ("prepare", "old.apk", "io.example.new"),
                ("prepare", "new.apk", "com.example.old"),
            ],
        )
        launches = 3 * cmp_tool.LAUNCHES_PER_ROUND
        shares = 3 * cmp_tool.SHARES_PER_ROUND
        first_links = 3 * cmp_tool.FIRST_LINKS_PER_ROUND
        for result in (base, curr):
            self.assertEqual(len(result[0].samples_ms), launches)
            self.assertEqual(len(result[0].poll_errors_ms), launches)
            self.assertEqual(len(result[1].samples_ms), shares)
            self.assertEqual(result[1].poll_errors_ms, [2.0] * shares)
            self.assertEqual(len(result[2].samples_ms), first_links)
            self.assertEqual(result[2].poll_errors_ms, [3.0] * first_links)
        for apk in ("old.apk", "new.apk"):
            self.assertEqual(events.count(("launch", apk)), launches)
            self.assertEqual(events.count(("share", apk)), shares)
            self.assertEqual(events.count(("first_link", apk)), first_links)

    def test_each_run_belongs_to_the_build_prepared_just_before_it(self):
        # With one id, installing a build removes the other, so timing a build
        # that was not prepared last would time the wrong one.
        events, _ = self._measure(
            cmp_tool.Build("latest release", "old.apk", "io.example.new")
        )
        installed = None
        for event in events:
            if event[0] == "prepare":
                installed = event[1]
            else:
                self.assertEqual(event[1], installed)

    def test_no_release_measures_this_build_alone(self):
        events, (base, curr) = self._measure(None)
        self.assertIsNone(base)
        self.assertEqual(
            [e for e in events if e[0] == "prepare"], [("prepare", "new.apk", None)]
        )
        self.assertEqual(len(curr[0].samples_ms), 3 * cmp_tool.LAUNCHES_PER_ROUND)

    def test_too_few_runs_for_a_median_are_refused(self):
        with self.assertRaises(ValueError):
            self._measure(None, rounds=1)

    def test_summary_says_how_the_runs_were_taken(self):
        launch = cmp_tool.TimingResult(samples_ms=[1000] * 9, poll_errors_ms=[50] * 9)
        share = cmp_tool.TimingResult(samples_ms=[5000] * 6, poll_errors_ms=[50] * 6)
        report = cmp_tool.ComparisonReport(
            baseline_tag="v1.0.1",
            no_release=False,
            launch_baseline=launch,
            launch_current=launch,
            qualities_baseline=share,
            qualities_current=share,
            arm64_baseline_bytes=63_101_286,
            arm64_current_bytes=63_101_286,
        )
        md = cmp_tool.format_summary_markdown(report, [], [])
        self.assertIn("median of 9 launches and 6 shares", md)
        self.assertIn("take turns", md)

    def test_one_metric_alone_keeps_the_turns_and_the_number_of_runs(self):
        old = cmp_tool.Build("latest release", "old.apk", "com.example.old")
        both, _ = self._measure(old)
        for metric, kind, runs in (
            ("launch", "launch", 3 * cmp_tool.LAUNCHES_PER_ROUND),
            ("qualities", "share", 3 * cmp_tool.SHARES_PER_ROUND),
            ("first_link", "first_link", 3 * cmp_tool.FIRST_LINKS_PER_ROUND),
        ):
            events, (base, curr) = self._measure(old, metrics=(metric,))
            expected = [e for e in both if e[0] in ("prepare", kind)]
            if metric == "qualities":
                # Shares are timed after a cold start, as when launches ran first.
                expected = [
                    step
                    for e in expected
                    for step in ([e, ("launch", e[1])] if e[0] == "prepare" else [e])
                ]
            self.assertEqual(events, expected)
            index = cmp_tool.METRICS.index(metric)
            for result in (base, curr):
                self.assertEqual(len(result[index].samples_ms), runs)
                for other_index in range(len(cmp_tool.METRICS)):
                    if other_index != index:
                        self.assertIsNone(result[other_index])

    def test_summary_of_one_metric_has_no_row_for_the_other(self):
        launch = cmp_tool.TimingResult(samples_ms=[1000] * 9, poll_errors_ms=[50] * 9)
        slower = cmp_tool.TimingResult(samples_ms=[2000] * 9, poll_errors_ms=[50] * 9)
        report = cmp_tool.ComparisonReport(
            baseline_tag="v1.0.1",
            no_release=False,
            launch_baseline=launch,
            launch_current=slower,
            qualities_baseline=None,
            qualities_current=None,
            arm64_baseline_bytes=63_101_286,
            arm64_current_bytes=63_101_286,
        )
        exit_code, warnings, _ = cmp_tool.evaluate_report(report)
        md = cmp_tool.format_summary_markdown(report, warnings, [])
        self.assertEqual(exit_code, 0)
        self.assertEqual(len(warnings), 1)
        self.assertIn("App launch to usable screen", md)
        self.assertNotIn("qualities", md.lower())
        self.assertIn("median of 9 launches per build", md)

    def test_summary_of_first_link_reports_faster_result_without_warning(self):
        base = cmp_tool.TimingResult(samples_ms=[14000] * 3, poll_errors_ms=[150] * 3)
        curr = cmp_tool.TimingResult(samples_ms=[7000] * 3, poll_errors_ms=[150] * 3)
        report = cmp_tool.ComparisonReport(
            baseline_tag="v1.1.0",
            no_release=False,
            launch_baseline=None,
            launch_current=None,
            qualities_baseline=None,
            qualities_current=None,
            first_link_baseline=base,
            first_link_current=curr,
            arm64_baseline_bytes=63_087_038,
            arm64_current_bytes=63_087_038,
        )
        exit_code, warnings, errors = cmp_tool.evaluate_report(report)
        md = cmp_tool.format_summary_markdown(report, warnings, errors)
        self.assertEqual(exit_code, 0)
        self.assertEqual(warnings, [])
        self.assertEqual(errors, [])
        self.assertIn("First link after open to qualities visible", md)
        self.assertIn("14.00 s", md)
        self.assertIn("7.00 s", md)
        self.assertIn("median of 3 first links per build", md)
        self.assertIn("- Release first link:", md)
        self.assertIn("- This build first link:", md)

    def test_time_first_link_clears_data_waits_fixed_time_then_shares(self):
        adb_calls = []
        sleeps = []
        unpacked = "1\n"

        def fake_adb(*args, check=True, timeout=120):
            adb_calls.append(args)
            if args[-1].startswith("pidof "):
                return "12345\n"
            if args[-1].startswith("grep -c ffmpegLibVersion "):
                return unpacked
            return ""

        prepared = cmp_tool.PreparedBuild(
            label="this build",
            package="io.github.mahmoudfarahat2647.matinee",
            activity="io.github.mahmoudfarahat2647.matinee/com.example.downloader.MainActivity",
            watch_url="http://10.0.2.2:8080/watch.html",
            # The released v1.1.0 opens on the old screen.
            launch_indicators=cmp_tool.LEGACY_LAUNCH_INDICATOR_TEXTS,
            launch_ref=b"L",
            launch_slices=[(0, 1)],
            qual_ref=b"Q",
            qual_slices=[(0, 1)],
        )
        with (
            mock.patch.object(cmp_tool, "adb", side_effect=fake_adb),
            mock.patch.object(cmp_tool.time, "sleep", side_effect=sleeps.append),
            mock.patch.object(cmp_tool, "wait_for_ui_texts", return_value=[]) as wait_mock,
            mock.patch.object(cmp_tool, "_wait_until_differs", return_value=20.0),
            mock.patch.object(
                cmp_tool, "_measure_event_on_device", return_value=(6500.0, 150.0, 0.0)
            ) as measure_mock,
            mock.patch("builtins.print") as print_mock,
        ):
            elapsed, err = cmp_tool.time_first_link(prepared, 1)

        self.assertEqual((elapsed, err), (6500.0, 150.0))
        self.assertEqual(
            [call.args[0] for call in wait_mock.call_args_list],
            [cmp_tool.LEGACY_LAUNCH_INDICATOR_TEXTS, cmp_tool.QUALITIES_INDICATOR_TEXTS],
        )
        shell_cmds = [c[-1] for c in adb_calls]
        force_stop_idx = next(i for i, cmd in enumerate(shell_cmds) if "am force-stop" in cmd)
        clear_idx = next(i for i, cmd in enumerate(shell_cmds) if "pm clear" in cmd)
        self.assertLess(force_stop_idx, clear_idx)
        self.assertTrue(any("POST_NOTIFICATIONS" in cmd for cmd in shell_cmds))
        self.assertIn(cmp_tool.FIRST_LINK_OPEN_WAIT_SECONDS, sleeps)
        self.assertIn("watch.html", measure_mock.call_args.args[0])
        self.assertIn("unpacked before the share: yes", print_mock.call_args.args[0])

    def test_engine_is_unpacked_reads_the_mark_of_its_last_part(self):
        # grep prints a count, or nothing when the file does not exist yet.
        for reply, expected in (("1\n", True), ("0\n", False), ("", False)):
            with mock.patch.object(cmp_tool, "adb", return_value=reply):
                self.assertIs(cmp_tool.engine_is_unpacked("com.example"), expected)

    def test_the_workflow_measures_every_metric(self):
        path = os.path.join(_SCRIPT_DIR, "..", "workflows", "android.yml")
        with open(path, encoding="utf-8") as handle:
            workflow = handle.read()
        self.assertIn(f"metric: [{', '.join(cmp_tool.METRICS)}]", workflow)
        self.assertIn("--metric ${{ matrix.metric }}", workflow)

    def test_match_qualities_screen_supports_new_and_legacy(self):
        new_nodes = [
            ("Good", (0, 0, 100, 40)),
            ("Sound", (0, 50, 100, 90)),
        ]
        legacy_nodes = [
            ("720p · MP4", (0, 0, 100, 40)),
            ("Audio only · M4A", (0, 50, 100, 90)),
        ]
        self.assertEqual(
            cmp_tool.match_qualities_screen(new_nodes),
            cmp_tool.QUALITIES_INDICATOR_TEXTS,
        )
        self.assertEqual(
            cmp_tool.match_qualities_screen(legacy_nodes),
            cmp_tool.LEGACY_QUALITIES_INDICATOR_TEXTS,
        )
        self.assertIsNone(cmp_tool.match_qualities_screen([("Other", (0, 0, 10, 10))]))


class ScreencapHelpersTest(unittest.TestCase):
    def test_parse_screencap_supports_12_and_16_byte_headers(self):
        for header_size in (12, 16):
            raw = _make_raw_frame(16, 12, color=(10, 20, 30, 255), header_size=header_size)
            width, height, parsed_hdr = cmp_tool.parse_screencap_raw(raw)
            self.assertEqual((width, height, parsed_hdr), (16, 12, header_size))

    def test_sample_boxes_and_diff_distinguish_screens(self):
        boxes = [(2, 2, 10, 6)]
        ref = _make_raw_frame(16, 12, color=(20, 20, 20, 255))
        same = _make_raw_frame(16, 12, color=(22, 20, 18, 255))
        different = _make_raw_frame(16, 12, color=(240, 240, 240, 255))
        w, h, hdr = cmp_tool.parse_screencap_raw(ref)
        ref_sig = cmp_tool.sample_boxes(ref, w, h, hdr, boxes)
        same_sig = cmp_tool.sample_boxes(same, w, h, hdr, boxes)
        diff_sig = cmp_tool.sample_boxes(different, w, h, hdr, boxes)
        self.assertLessEqual(cmp_tool.mean_abs_diff(ref_sig, same_sig), cmp_tool.PIXEL_DIFF_THRESHOLD)
        self.assertGreater(cmp_tool.mean_abs_diff(ref_sig, diff_sig), cmp_tool.PIXEL_DIFF_THRESHOLD * 3)

    def test_build_row_slices_and_extract_exact_pixels(self):
        for header_size in (12, 16):
            raw = bytearray(_make_raw_frame(16, 12, color=(0, 0, 0, 255), header_size=header_size))
            # Paint pixel (x, y) uniquely as (x, y, 7, 255).
            for y in range(12):
                for x in range(16):
                    off = header_size + (y * 16 + x) * 4
                    raw[off : off + 4] = bytes((x, y, 7, 255))
            boxes = [(2, 3, 10, 9)]
            slices = cmp_tool.build_row_slices(16, 12, header_size, boxes)
            self.assertEqual(len(slices), 3)
            extracted = cmp_tool.extract_slices_from_raw(bytes(raw), slices)
            self.assertEqual(len(extracted), sum(c for _, c in slices) * 4)
            # First pixel of first slice starts at x=2 in the box.
            self.assertEqual(extracted[0], 2)
            self.assertEqual(extracted[2], 7)
            self.assertEqual(extracted[3], 255)


class LaunchScreenMatchingTest(unittest.TestCase):
    def test_matches_new_videos_tab_screen(self):
        nodes = [
            ("Videos", (0, 0, 200, 100)),
            ("Browser", (220, 0, 420, 100)),
            ("Save your first video.", (100, 600, 980, 720)),
            ("Paste", (800, 1800, 1040, 1940)),
        ]
        matched = cmp_tool.match_launch_screen(nodes)
        self.assertEqual(
            matched,
            (cmp_tool.LAUNCH_INDICATOR_TEXTS, cmp_tool.LAUNCH_ANCHOR_TEXTS),
        )

    def test_matches_legacy_v1_1_0_screen(self):
        nodes = [
            ("Paste video URL", (800, 1600, 950, 1750)),
            ("Downloader settings", (950, 50, 1050, 150)),
            ("Go", (850, 50, 940, 150)),
        ]
        matched = cmp_tool.match_launch_screen(nodes)
        self.assertEqual(
            matched,
            (
                cmp_tool.LEGACY_LAUNCH_INDICATOR_TEXTS,
                cmp_tool.LEGACY_LAUNCH_ANCHOR_TEXTS,
            ),
        )

    def test_returns_none_when_home_screen_is_shown(self):
        nodes = [("Launcher", (0, 0, 1080, 2400))]
        self.assertIsNone(cmp_tool.match_launch_screen(nodes))


if __name__ == "__main__":
    unittest.main()
