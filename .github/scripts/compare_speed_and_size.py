"""Compares launch speed, qualities-load speed, and arm64 APK size against the latest release.

Subcommands:
  check-size <arm64_apk>
  fetch-latest --repo <owner/repo> --out-dir <dir>
  compare --apk <x86_64_apk> --arm64-apk <arm64_apk> [--baseline-meta <release.json>] [--rounds 3]
"""

import argparse
from dataclasses import dataclass
from decimal import Decimal
import functools
import glob
import http.server
import json
import os
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

MAX_ARM64_BYTES = 70_000_000
SLOWDOWN_WARN_NUMERATOR = 6  # 120% = 6/5 (exact rational boundary for +20%)
SLOWDOWN_WARN_DENOMINATOR = 5
MIN_RUNS = 3
DEFAULT_ROUNDS = 3
# The speeds that can be measured, each on its own CI machine.
METRICS = ("launch", "qualities", "first_link")
# Launches are short and vary the most, so they get more runs.
LAUNCHES_PER_ROUND = 3
SHARES_PER_ROUND = 2
FIRST_LINKS_PER_ROUND = 1
# Fixed open time after fresh install / clear before timing the first shared link.
FIRST_LINK_OPEN_WAIT_SECONDS = 10.0

ARM64_ASSET_NAME = "app-arm64-v8a-release.apk"
X86_64_ASSET_NAME = "app-x86_64-release.apk"

# New Videos tab screen (1.2+) and legacy single-screen browser (<= 1.1.0).
LAUNCH_INDICATOR_TEXTS = ("Videos", "Browser", "Save your first video", "Paste")
LAUNCH_ANCHOR_TEXTS = ("Videos", "Browser", "Save your first video", "Paste")
LEGACY_LAUNCH_INDICATOR_TEXTS = ("Paste video URL",)
LEGACY_LAUNCH_ANCHOR_TEXTS = ("Paste video URL", "Downloader settings", "Go")
LAUNCH_SCREEN_SPECS = (
    (LAUNCH_INDICATOR_TEXTS, LAUNCH_ANCHOR_TEXTS),
    (LEGACY_LAUNCH_INDICATOR_TEXTS, LEGACY_LAUNCH_ANCHOR_TEXTS),
)
# New quality screen (1.2+) and legacy bottom sheet (<= 1.1.0).
QUALITIES_INDICATOR_TEXTS = ("Good", "Sound")
LEGACY_QUALITIES_INDICATOR_TEXTS = ("720p ·", "Audio only")
QUALITIES_SCREEN_SPECS = (
    QUALITIES_INDICATOR_TEXTS,
    LEGACY_QUALITIES_INDICATOR_TEXTS,
)
SAMPLE_TITLE = "Bench clip فيديو"

PIXEL_DIFF_THRESHOLD = 8.0
UI_ROW_STEP = 2
UI_COL_STEP = 4

_USER_AGENT = "matinee-ci-compare"


@dataclass(frozen=True)
class ReleaseInfo:
    """Metadata for the latest published GitHub release."""

    tag_name: str
    x86_64_url: str
    x86_64_size: int | None
    arm64_size: int | None


@dataclass(frozen=True)
class ApkMetadata:
    """Package and launchable activity parsed from an APK via aapt2."""

    package: str
    activity: str


@dataclass(frozen=True)
class Build:
    """One of the two builds being compared."""

    label: str
    apk_path: str
    package: str


@dataclass(frozen=True)
class PreparedBuild:
    """An installed, warmed-up build with the pixels its timed runs wait for."""

    label: str
    package: str
    activity: str
    watch_url: str
    launch_indicators: tuple[str, ...]
    launch_ref: bytes
    launch_slices: list[tuple[int, int]]
    qual_ref: bytes
    qual_slices: list[tuple[int, int]]
    qual_indicators: tuple[str, ...] = QUALITIES_INDICATOR_TEXTS


@dataclass(frozen=True)
class TimingResult:
    """Measured run times (ms) and per-run polling half-interval errors (ms)."""

    samples_ms: list[float]
    poll_errors_ms: list[float]

    @property
    def median_ms(self) -> float:
        return compute_median(self.samples_ms)

    @property
    def median_poll_error_ms(self) -> float:
        return compute_median(self.poll_errors_ms)

    @property
    def max_poll_error_ms(self) -> float:
        return max(self.poll_errors_ms)


@dataclass(frozen=True)
class ComparisonReport:
    """Full comparison result for one CI run."""

    baseline_tag: str | None
    no_release: bool
    launch_baseline: TimingResult | None
    launch_current: TimingResult | None
    qualities_baseline: TimingResult | None
    qualities_current: TimingResult | None
    arm64_baseline_bytes: int | None
    arm64_current_bytes: int
    first_link_baseline: TimingResult | None = None
    first_link_current: TimingResult | None = None


def _emit_annotation(level: str, message: str) -> None:
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::{level}::{message}", flush=True)
    else:
        print(f"{level.upper()}: {message}", flush=True)


def compute_median(samples: list[float]) -> float:
    """Returns the median of a non-empty list of numbers."""
    if not samples:
        raise ValueError("Cannot compute median of an empty list")
    ordered = sorted(samples)
    mid = len(ordered) // 2
    if len(ordered) % 2 == 1:
        return float(ordered[mid])
    return (float(ordered[mid - 1]) + float(ordered[mid])) / 2.0


def check_slowdown(baseline_ms: float, current_ms: float) -> tuple[float, bool]:
    """Returns (delta_ratio, warns_over_20_percent).

    Uses exact Decimal rational math so exactly +20% does not warn.
    """
    if baseline_ms <= 0:
        raise ValueError(f"baseline_ms must be positive, got {baseline_ms}")
    if current_ms < 0:
        raise ValueError(f"current_ms must be non-negative, got {current_ms}")
    ratio = (current_ms - baseline_ms) / baseline_ms
    warns = (
        Decimal(str(current_ms)) * SLOWDOWN_WARN_DENOMINATOR
        > Decimal(str(baseline_ms)) * SLOWDOWN_WARN_NUMERATOR
    )
    return ratio, warns


def check_arm64_size(size_bytes: int, limit_bytes: int = MAX_ARM64_BYTES) -> bool:
    """Returns True when size_bytes is at or below limit_bytes."""
    if size_bytes < 0:
        raise ValueError(f"size_bytes must be non-negative, got {size_bytes}")
    return size_bytes <= limit_bytes


def _github_headers(token: str | None = None, accept: str = "application/vnd.github+json") -> dict[str, str]:
    headers = {
        "Accept": accept,
        "User-Agent": _USER_AGENT,
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def fetch_latest_release(
    repo: str,
    token: str | None = None,
    urlopen=None,
) -> ReleaseInfo | None:
    """Fetches the latest published GitHub release for repo.

    Returns None only when GitHub responds with HTTP 404 (no published release).
    Raises RuntimeError for any API error, network failure, or missing x86_64 APK.
    """
    if urlopen is None:
        urlopen = urllib.request.urlopen
    url = f"https://api.github.com/repos/{repo}/releases/latest"
    req = urllib.request.Request(url, headers=_github_headers(token))
    try:
        with urlopen(req, timeout=60) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        detail = ""
        try:
            detail = exc.read().decode("utf-8", errors="replace")[:300]
        except Exception:
            pass
        raise RuntimeError(f"GitHub API error {exc.code} for {url}: {detail}") from exc
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise RuntimeError(f"Failed to query latest release at {url}: {exc}") from exc

    try:
        payload = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"Invalid JSON from {url}: {exc}") from exc

    tag_name = payload.get("tag_name")
    if not isinstance(tag_name, str) or not tag_name:
        raise RuntimeError(f"Latest release response missing tag_name: {payload!r}")

    assets = payload.get("assets")
    if not isinstance(assets, list):
        raise RuntimeError(f"Latest release {tag_name} response missing assets list")

    by_name = {
        a["name"]: a
        for a in assets
        if isinstance(a, dict) and isinstance(a.get("name"), str)
    }
    x86_asset = by_name.get(X86_64_ASSET_NAME)
    if not x86_asset or not isinstance(x86_asset.get("browser_download_url"), str):
        raise RuntimeError(
            f"Latest release {tag_name} is missing asset {X86_64_ASSET_NAME}"
        )

    arm64_asset = by_name.get(ARM64_ASSET_NAME)
    arm64_size = (
        int(arm64_asset["size"])
        if arm64_asset and isinstance(arm64_asset.get("size"), int)
        else None
    )
    x86_size = (
        int(x86_asset["size"])
        if isinstance(x86_asset.get("size"), int)
        else None
    )
    return ReleaseInfo(
        tag_name=tag_name,
        x86_64_url=x86_asset["browser_download_url"],
        x86_64_size=x86_size,
        arm64_size=arm64_size,
    )


def download_asset(
    url: str,
    dest: str,
    expected_size: int | None = None,
    token: str | None = None,
    urlopen=None,
) -> int:
    """Downloads url atomically to dest, failing on any error or size mismatch."""
    if urlopen is None:
        urlopen = urllib.request.urlopen
    os.makedirs(os.path.dirname(os.path.abspath(dest)), exist_ok=True)
    use_token = token if url.startswith("https://api.github.com/") else None
    req = urllib.request.Request(
        url,
        headers=_github_headers(use_token, accept="application/octet-stream"),
    )
    fd, tmp_path = tempfile.mkstemp(
        prefix=".download-", dir=os.path.dirname(os.path.abspath(dest))
    )
    total = 0
    try:
        with os.fdopen(fd, "wb") as out:
            with urlopen(req, timeout=180) as resp:
                while True:
                    chunk = resp.read(256 * 1024)
                    if not chunk:
                        break
                    out.write(chunk)
                    total += len(chunk)
        if total == 0:
            raise RuntimeError(f"Downloaded file from {url} is empty")
        if expected_size is not None and total != expected_size:
            raise RuntimeError(
                f"Downloaded size mismatch for {url}: expected {expected_size} bytes, got {total}"
            )
        os.replace(tmp_path, dest)
        return total
    except urllib.error.HTTPError as exc:
        _safe_unlink(tmp_path)
        raise RuntimeError(f"Download failed with HTTP {exc.code} for {url}") from exc
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        _safe_unlink(tmp_path)
        raise RuntimeError(f"Download failed for {url}: {exc}") from exc
    except Exception:
        _safe_unlink(tmp_path)
        raise


def _safe_unlink(path: str) -> None:
    try:
        os.unlink(path)
    except OSError:
        pass


def adb_result(*args: str, check: bool = True, timeout: int = 120) -> subprocess.CompletedProcess:
    """Runs an adb command and returns the CompletedProcess."""
    proc = subprocess.run(
        ["adb", *args],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if check and proc.returncode != 0:
        raise RuntimeError(f"adb {args} failed ({proc.returncode}): {proc.stdout}{proc.stderr}")
    return proc


def adb(*args: str, check: bool = True, timeout: int = 120) -> str:
    return adb_result(*args, check=check, timeout=timeout).stdout


def install_apk(apk_path: str, package: str, adb_result=adb_result) -> bool:
    """Installs apk_path, uninstalling package first if keys differ or version downgrades.

    Returns True if the existing package had to be uninstalled first.
    """
    proc = adb_result("install", "-r", apk_path, check=False)
    combined = f"{proc.stdout or ''}\n{proc.stderr or ''}".strip()
    if proc.returncode == 0 and "Failure [" not in combined:
        return False
    if (
        "INSTALL_FAILED_UPDATE_INCOMPATIBLE" in combined
        or "INSTALL_FAILED_VERSION_DOWNGRADE" in combined
    ):
        print(
            f"note: reinstalling {package} cleanly after incompatible update/downgrade",
            flush=True,
        )
        uninstall = adb_result("uninstall", package, check=True)
        if uninstall.returncode != 0:
            raise RuntimeError(
                f"adb uninstall {package} failed: {uninstall.stdout}{uninstall.stderr}"
            )
        fresh = adb_result("install", apk_path, check=True)
        fresh_out = f"{fresh.stdout or ''}\n{fresh.stderr or ''}".strip()
        if fresh.returncode != 0 or "Failure [" in fresh_out:
            raise RuntimeError(f"adb install {apk_path} failed: {fresh_out}")
        return True
    raise RuntimeError(f"adb install -r {apk_path} failed: {combined}")


def find_aapt2() -> str:
    """Locates the newest aapt2 binary from PATH or ANDROID_HOME."""
    found = shutil.which("aapt2")
    if found:
        return found
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or ""
    candidates = sorted(
        glob.glob(os.path.join(sdk, "build-tools", "*", "aapt2")),
        key=lambda p: tuple(
            int(x) for x in re.findall(r"\d+", os.path.basename(os.path.dirname(p)))
        ),
    )
    if not candidates:
        raise RuntimeError(f"aapt2 not found in PATH or ANDROID_HOME={sdk!r}")
    return candidates[-1]


def inspect_apk(apk_path: str, aapt2: str | None = None, run=subprocess.run) -> ApkMetadata:
    """Reads package name and launchable activity from apk_path via aapt2."""
    tool = aapt2 or find_aapt2()
    proc = run([tool, "dump", "badging", apk_path], capture_output=True, text=True, check=True)
    badging = proc.stdout
    pkg_match = re.search(r"^package:\s+name='([^']+)'", badging, re.MULTILINE)
    if not pkg_match:
        raise RuntimeError(f"Could not find package name in aapt2 output for {apk_path}")
    act_match = re.search(r"^launchable-activity:\s+name='([^']+)'", badging, re.MULTILINE)
    if not act_match:
        raise RuntimeError(f"Could not find launchable-activity in aapt2 output for {apk_path}")
    pkg = pkg_match.group(1)
    act = act_match.group(1)
    if act.startswith("."):
        act = f"{pkg}{act}"
    component = act if "/" in act else f"{pkg}/{act}"
    return ApkMetadata(package=pkg, activity=component)


def parse_screencap_raw(data: bytes) -> tuple[int, int, int]:
    """Parses Android raw screencap header -> (width, height, header_size)."""
    if len(data) < 16:
        raise ValueError(f"Screencap buffer too small: {len(data)} bytes")
    width, height, _pixel_format = struct.unpack_from("<III", data, 0)
    if width == 0 or height == 0:
        raise ValueError(f"Invalid screencap dimensions: {width}x{height}")
    header_size = len(data) - (width * height * 4)
    if header_size not in (12, 16):
        raise ValueError(
            f"Unexpected screencap size {len(data)} for {width}x{height} (header={header_size})"
        )
    return width, height, header_size


def sample_boxes(
    raw: bytes,
    width: int,
    height: int,
    header_size: int,
    boxes: list[tuple[int, int, int, int]],
    row_step: int = UI_ROW_STEP,
    col_step: int = UI_COL_STEP,
) -> bytes:
    """Samples RGB bytes inside the given bounding boxes for fast screen comparison."""
    out = bytearray()
    row_stride = width * 4
    pixel_step = col_step * 4
    for left, top, right, bottom in boxes:
        x0 = max(0, min(width, left))
        x1 = max(0, min(width, right))
        y0 = max(0, min(height, top))
        y1 = max(0, min(height, bottom))
        if x1 <= x0 or y1 <= y0:
            continue
        for y in range(y0, y1, row_step):
            row_start = header_size + y * row_stride
            offset = row_start + x0 * 4
            end = row_start + x1 * 4
            while offset < end:
                out.extend(raw[offset : offset + 3])
                offset += pixel_step
    return bytes(out)


def mean_abs_diff(sig_a: bytes, sig_b: bytes) -> float:
    """Computes mean absolute difference (0..255) between two equal-length signatures."""
    if not sig_a or len(sig_a) != len(sig_b):
        raise ValueError(f"Incompatible signatures: {len(sig_a)} vs {len(sig_b)}")
    total = sum(abs(a - b) for a, b in zip(sig_a, sig_b))
    return total / len(sig_a)


def capture_screencap_raw() -> bytes:
    """Captures the raw uncompressed framebuffer via adb exec-out screencap."""
    proc = subprocess.run(
        ["adb", "exec-out", "screencap"],
        capture_output=True,
        timeout=30,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"adb exec-out screencap failed ({proc.returncode})")
    return proc.stdout


def build_row_slices(
    width: int,
    height: int,
    header_size: int,
    boxes: list[tuple[int, int, int, int]],
    rows_per_box: int = 3,
) -> list[tuple[int, int]]:
    """Returns (skip_pixels, count_pixels) in 4-byte units for fast on-device dd reads."""
    if header_size % 4 != 0:
        raise ValueError(f"header_size must be divisible by 4, got {header_size}")
    hdr_pixels = header_size // 4
    slices: list[tuple[int, int]] = []
    for left, top, right, bottom in boxes:
        x0 = max(0, min(width, left))
        x1 = max(0, min(width, right))
        y0 = max(0, min(height, top))
        y1 = max(0, min(height, bottom))
        box_w = x1 - x0
        box_h = y1 - y0
        if box_w <= 0 or box_h <= 0:
            continue
        ys = []
        for idx in range(rows_per_box):
            y = y0 + ((idx + 1) * box_h) // (rows_per_box + 1)
            y = max(y0, min(y1 - 1, y))
            if y not in ys:
                ys.append(y)
        for y in ys:
            slices.append((hdr_pixels + y * width + x0, box_w))
    return slices


def extract_slices_from_raw(raw: bytes, slices: list[tuple[int, int]]) -> bytes:
    """Extracts the exact byte slices described by build_row_slices from a raw screencap."""
    out = bytearray()
    for skip_px, count_px in slices:
        start = skip_px * 4
        end = start + count_px * 4
        out.extend(raw[start:end])
    return bytes(out)


def build_poll_shell_script(trigger_cmd: str, slices: list[tuple[int, int]]) -> str:
    """Builds a POSIX sh script that triggers an action and streams tiny row slices with device ms timestamps."""
    frame_path = "/data/local/tmp/bench_frame.raw"
    dd_cmds = "; ".join(
        f'dd if="{frame_path}" bs=4 skip={skip_px} count={count_px} 2>/dev/null'
        for skip_px, count_px in slices
    )
    return (
        f'F="{frame_path}"; '
        f'trap \'rm -f "$F"\' EXIT INT TERM; '
        f't_start=$(date +%s%3N); '
        f'({trigger_cmd}) >/dev/null 2>&1 & '
        f'echo "S $t_start"; '
        f'while :; do '
        f't0=$(date +%s%3N); '
        f'screencap > "$F" 2>/dev/null; '
        f't1=$(date +%s%3N); '
        f'echo "F $t0 $t1"; '
        f'{{ {dd_cmds}; }} | base64; '
        f'echo "E"; '
        f'done'
    )


def _measure_event_on_device(
    trigger_cmd: str,
    ref_slice_bytes: bytes,
    slices: list[tuple[int, int]],
    timeout: float = 120.0,
    threshold: float = PIXEL_DIFF_THRESHOLD,
) -> tuple[float, float, float]:
    """Runs trigger_cmd and polls on-device row slices until ref_slice_bytes matches.

    Uses a single persistent adb shell and device-side date +%s%3N timestamps so
    neither adb process creation nor 10 MB framebuffer transfers inflate poll error.
    """
    import base64

    script = build_poll_shell_script(trigger_cmd, slices)
    deadline = time.monotonic() + timeout
    proc = subprocess.Popen(
        ["adb", "shell", script],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )
    assert proc.stdout is not None
    t_start: int | None = None
    prev_t0: int | None = None
    last_score = float("inf")
    poll_count = 0
    try:
        while time.monotonic() < deadline:
            line = proc.stdout.readline()
            if not line:
                break
            line = line.strip()
            if line.startswith("S "):
                raw_start = line[2:].strip()
                if not raw_start.isdigit() or len(raw_start) < 12:
                    raise RuntimeError(f"Unexpected device millisecond timestamp: {raw_start!r}")
                t_start = int(raw_start)
                prev_t0 = t_start
                continue
            if line.startswith("F "):
                parts = line.split()
                if len(parts) != 3 or t_start is None:
                    continue
                t0 = int(parts[1])
                t1 = int(parts[2])
                b64_lines: list[str] = []
                while True:
                    chunk = proc.stdout.readline()
                    if not chunk:
                        break
                    s = chunk.strip()
                    if s == "E":
                        break
                    if s:
                        b64_lines.append(s)
                if not b64_lines:
                    continue
                try:
                    data = base64.b64decode("".join(b64_lines))
                except ValueError:
                    continue
                if len(data) != len(ref_slice_bytes):
                    continue
                score = mean_abs_diff(ref_slice_bytes, data)
                last_score = score
                poll_count += 1
                if score <= threshold:
                    assert prev_t0 is not None
                    lo_ms = float(prev_t0 - t_start)
                    hi_ms = float(t1 - t_start)
                    elapsed_ms = (lo_ms + hi_ms) / 2.0
                    error_ms = (hi_ms - lo_ms) / 2.0
                    return elapsed_ms, error_ms, score
                prev_t0 = t0
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
        adb("shell", "rm -f /data/local/tmp/bench_frame.raw", check=False)

    raise TimeoutError(
        f"Timed out after {timeout}s waiting for screen match "
        f"(polls={poll_count}, last diff={last_score:.1f}, threshold={threshold})"
    )


def dump_nodes() -> list[tuple[str, tuple[int, int, int, int]]]:
    """Returns (label, bounds) pairs from uiautomator dump."""
    adb("shell", "rm -f /sdcard/bench_ui.xml; uiautomator dump /sdcard/bench_ui.xml", check=False)
    xml_text = adb("shell", "cat /sdcard/bench_ui.xml", check=False)
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        return []
    found = []
    for node in root.iter("node"):
        label = f"{node.get('text', '')} {node.get('content-desc', '')}".strip()
        bounds = tuple(map(int, re.findall(r"\d+", node.get("bounds", ""))))
        if len(bounds) == 4 and bounds[0] < bounds[2] and bounds[1] < bounds[3]:
            found.append((label, bounds))
    return found


def find_boxes(nodes: list[tuple[str, tuple[int, int, int, int]]], labels: tuple[str, ...]) -> list[tuple[int, int, int, int]]:
    """Collects non-empty bounding boxes matching each label."""
    boxes = []
    for target in labels:
        match = next((bounds for label, bounds in nodes if target in label), None)
        if match is not None:
            boxes.append(match)
    return boxes


def wait_for_ui_texts(
    required_texts: tuple[str, ...],
    description: str,
    timeout: float = 120.0,
) -> list[tuple[str, tuple[int, int, int, int]]]:
    """Polls uiautomator dump until all required texts appear (used outside timed runs)."""
    deadline = time.monotonic() + timeout
    last_nodes: list[tuple[str, tuple[int, int, int, int]]] = []
    while time.monotonic() < deadline:
        last_nodes = dump_nodes()
        if all(any(req in label for label, _ in last_nodes) for req in required_texts):
            return last_nodes
        time.sleep(0.5)
    raise AssertionError(
        f"Timed out waiting for {description} ({required_texts}). On screen: {[n[0] for n in last_nodes if n[0]]}"
    )


def match_launch_screen(
    nodes: list[tuple[str, tuple[int, int, int, int]]],
) -> tuple[tuple[str, ...], tuple[str, ...]] | None:
    """Returns (indicators, anchors) for whichever opening screen is shown."""
    for indicators, anchors in LAUNCH_SCREEN_SPECS:
        if all(any(req in label for label, _ in nodes) for req in indicators):
            return indicators, anchors
    return None


def match_qualities_screen(
    nodes: list[tuple[str, tuple[int, int, int, int]]],
) -> tuple[str, ...] | None:
    """Returns indicator texts for whichever quality screen is shown."""
    for indicators in QUALITIES_SCREEN_SPECS:
        if all(any(req in label for label, _ in nodes) for req in indicators):
            return indicators
    return None


def wait_for_qualities_screen(
    description: str,
    timeout: float = 180.0,
) -> tuple[tuple[str, ...], list[tuple[int, int, int, int]]]:
    """Polls uiautomator dump until either the new or legacy quality screen appears."""
    deadline = time.monotonic() + timeout
    last_nodes: list[tuple[str, tuple[int, int, int, int]]] = []
    while time.monotonic() < deadline:
        last_nodes = dump_nodes()
        matched = match_qualities_screen(last_nodes)
        if matched is not None:
            return matched, last_nodes
        time.sleep(0.5)
    raise AssertionError(
        f"Timed out waiting for {description} ({QUALITIES_SCREEN_SPECS}). On screen: {[n[0] for n in last_nodes if n[0]]}"
    )


def wait_for_launch_screen(
    description: str,
    timeout: float = 120.0,
) -> tuple[tuple[str, ...], tuple[str, ...], list[tuple[str, tuple[int, int, int, int]]]]:
    """Polls uiautomator dump until either the new or legacy opening screen appears."""
    deadline = time.monotonic() + timeout
    last_nodes: list[tuple[str, tuple[int, int, int, int]]] = []
    while time.monotonic() < deadline:
        last_nodes = dump_nodes()
        matched = match_launch_screen(last_nodes)
        if matched is not None:
            indicators, anchors = matched
            return indicators, anchors, last_nodes
        time.sleep(0.5)
    raise AssertionError(
        f"Timed out waiting for {description} ({LAUNCH_SCREEN_SPECS}). On screen: {[n[0] for n in last_nodes if n[0]]}"
    )


def _capture_slice_reference(
    boxes: list[tuple[int, int, int, int]],
) -> tuple[bytes, list[tuple[int, int]]]:
    raw = capture_screencap_raw()
    width, height, hdr = parse_screencap_raw(raw)
    slices = build_row_slices(width, height, hdr, boxes)
    if not slices:
        raise RuntimeError(f"Empty row slices for boxes={boxes} on {width}x{height}")
    ref_bytes = extract_slices_from_raw(raw, slices)
    if not ref_bytes:
        raise RuntimeError(f"Empty slice signature for boxes={boxes} on {width}x{height}")
    return ref_bytes, slices


def _wait_until_differs(
    ref_bytes: bytes,
    slices: list[tuple[int, int]],
    description: str,
    timeout: float = 20.0,
    threshold: float = PIXEL_DIFF_THRESHOLD,
) -> float:
    deadline = time.monotonic() + timeout
    last_score = 0.0
    while time.monotonic() < deadline:
        raw = capture_screencap_raw()
        try:
            parse_screencap_raw(raw)
            sig = extract_slices_from_raw(raw, slices)
            if len(sig) == len(ref_bytes):
                last_score = mean_abs_diff(ref_bytes, sig)
                if last_score > threshold:
                    return last_score
        except ValueError:
            pass
        time.sleep(0.1)
    raise RuntimeError(
        f"Reference for {description} still matched idle screen (diff={last_score:.1f} <= {threshold})"
    )


def _launch_cmd(activity: str) -> str:
    return (
        "am start -a android.intent.action.MAIN "
        f"-c android.intent.category.LAUNCHER -n {shlex.quote(activity)}"
    )


def _share_cmd(activity: str, url: str) -> str:
    return (
        "am start -f 0x18000000 -a android.intent.action.SEND -t text/plain "
        f"--es android.intent.extra.TEXT {shlex.quote(url)} -n {shlex.quote(activity)}"
    )


def _dispatch_launch(activity: str) -> None:
    adb("shell", _launch_cmd(activity))


def _dispatch_share(activity: str, url: str) -> None:
    adb("shell", _share_cmd(activity, url))


class _QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def make_dash_fixture(folder: str, port: int) -> None:
    """Builds a short local DASH page matching the smoke test fixture structure."""
    subprocess.run(
        [
            "ffmpeg", "-v", "error",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=4",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=4",
            "-map", "0:v", "-map", "0:v", "-map", "1:a",
            "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
            "-g", "60", "-b:v:0", "1500k", "-b:v:1", "300k",
            "-s:v:1", "640x360", "-c:a", "aac", "-b:a", "96k",
            "-seg_duration", "2",
            "-adaptation_sets", "id=0,streams=v id=1,streams=a",
            "-f", "dash", os.path.join(folder, "clip.mpd"),
        ],
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg", "-v", "error",
            "-f", "lavfi", "-i", "color=c=blue:s=640x360:d=1",
            "-frames:v", "1", os.path.join(folder, "thumb.jpg"),
        ],
        check=True,
    )
    video = {
        "@context": "https://schema.org",
        "@type": "VideoObject",
        "name": SAMPLE_TITLE,
        "thumbnailUrl": f"http://10.0.2.2:{port}/thumb.jpg",
        "uploadDate": "2026-01-01",
        "duration": "PT4S",
        "contentUrl": f"http://10.0.2.2:{port}/clip.mpd",
    }
    with open(os.path.join(folder, "watch.html"), "w", encoding="utf-8") as page:
        page.write(
            '<!doctype html><meta charset="utf-8"><title>bench</title>'
            '<script type="application/ld+json">'
            f"{json.dumps(video, ensure_ascii=False)}</script>"
        )


def build_schedule(rounds: int, has_baseline: bool) -> list[tuple[str, int]]:
    """Returns which build is measured when, as (build, rounds in a row).

    The speed of a CI machine drifts, so the builds take turns, and swap who
    goes first every round. Neighbouring rounds of one build are joined, which
    saves an install and a warm-up.
    """
    if not has_baseline:
        return [("current", rounds)]
    schedule: list[tuple[str, int]] = []
    for index in range(rounds):
        pair = ("baseline", "current") if index % 2 == 0 else ("current", "baseline")
        for build in pair:
            if schedule and schedule[-1][0] == build:
                schedule[-1] = (build, schedule[-1][1] + 1)
            else:
                schedule.append((build, 1))
    return schedule


def prepare_build(
    label: str,
    apk_path: str,
    watch_url: str,
    other_package: str | None = None,
) -> PreparedBuild:
    """Installs apk_path with no data and warms it up, without counting anything.

    Runs at every turn, because installing one build removes the other when both
    have the same id and different keys.
    """
    meta = inspect_apk(apk_path)
    print(f"\n=== Preparing {label} ({meta.package}) ===", flush=True)
    if other_package and other_package != meta.package:
        adb("shell", f"am force-stop {shlex.quote(other_package)}", check=False)

    install_apk(apk_path, meta.package)
    adb("shell", f"pm clear {shlex.quote(meta.package)}", check=False)
    adb("shell", f"pm grant {shlex.quote(meta.package)} android.permission.POST_NOTIFICATIONS", check=False)

    # Warm-up launch (not counted): capture usable-screen anchor boxes and reference pixels.
    adb("shell", f"am force-stop {shlex.quote(meta.package)}")
    adb("shell", "input keyevent KEYCODE_HOME")
    time.sleep(1.0)
    print(f"[{label}] warm-up launch (not counted)...", flush=True)
    _dispatch_launch(meta.activity)
    launch_indicators, launch_anchors, launch_nodes = wait_for_launch_screen(
        f"{label} warm-up launch", timeout=120.0
    )
    time.sleep(0.5)
    launch_boxes = find_boxes(launch_nodes, launch_anchors)
    if not launch_boxes:
        raise RuntimeError(f"No launch anchor boxes found for {label}: {launch_nodes}")
    launch_ref, launch_slices = _capture_slice_reference(launch_boxes)

    # Verify Home screen does not match the usable-screen reference.
    adb("shell", "input keyevent KEYCODE_HOME")
    home_diff = _wait_until_differs(launch_ref, launch_slices, f"{label} launch home screen")
    print(
        f"[{label}] launch reference ready ({len(launch_boxes)} box(es), "
        f"{len(launch_slices)} slice(s), home diff={home_diff:.1f})",
        flush=True,
    )

    # Warm-up share (not counted): unpacks yt-dlp and captures quality-row reference pixels.
    print(f"[{label}] warm-up share -> qualities (unpacks yt-dlp, not counted)...", flush=True)
    _dispatch_share(meta.activity, watch_url)
    qual_indicators, qual_nodes = wait_for_qualities_screen(
        f"{label} warm-up qualities", timeout=180.0
    )
    time.sleep(0.5)
    qual_boxes = find_boxes(qual_nodes, qual_indicators)
    if len(qual_boxes) != len(qual_indicators):
        raise RuntimeError(f"Missing quality anchor boxes for {label}: {qual_nodes}")
    qual_ref, qual_slices = _capture_slice_reference(qual_boxes)

    # Dismiss sheet and verify closed state does not match qualities reference.
    adb("shell", "input keyevent KEYCODE_BACK")
    closed_diff = _wait_until_differs(qual_ref, qual_slices, f"{label} qualities dismissed screen")
    print(
        f"[{label}] qualities reference ready ({len(qual_boxes)} box(es), "
        f"{len(qual_slices)} slice(s), dismissed diff={closed_diff:.1f})",
        flush=True,
    )

    return PreparedBuild(
        label=label,
        package=meta.package,
        activity=meta.activity,
        watch_url=watch_url,
        launch_indicators=launch_indicators,
        launch_ref=launch_ref,
        launch_slices=launch_slices,
        qual_indicators=qual_indicators,
        qual_ref=qual_ref,
        qual_slices=qual_slices,
    )


def time_launch(build: PreparedBuild, number: int) -> tuple[float, float]:
    """Times one cold start and returns (elapsed_ms, poll_error_ms)."""
    adb("shell", f"am force-stop {shlex.quote(build.package)}")
    adb("shell", "input keyevent KEYCODE_HOME")
    time.sleep(0.8)
    _wait_until_differs(build.launch_ref, build.launch_slices, f"{build.label} pre-launch #{number}")
    elapsed_ms, err_ms, score = _measure_event_on_device(
        _launch_cmd(build.activity), build.launch_ref, build.launch_slices, timeout=90.0
    )
    # Confirm outside the timer that the real accessibility node is present.
    wait_for_ui_texts(build.launch_indicators, f"{build.label} launch #{number} confirm", timeout=15.0)
    print(
        f"[{build.label}] launch {number}: {elapsed_ms / 1000:.2f} s (±{err_ms / 1000:.2f} s, diff={score:.1f})",
        flush=True,
    )
    return elapsed_ms, err_ms


def time_share(build: PreparedBuild, number: int) -> tuple[float, float]:
    """Times one share to the running app and returns (elapsed_ms, poll_error_ms)."""
    adb("shell", "input keyevent KEYCODE_HOME")
    time.sleep(0.8)
    pid = adb("shell", f"pidof {shlex.quote(build.package)}", check=False).strip()
    if not pid:
        raise RuntimeError(f"[{build.label}] app process died before qualities run #{number}")
    _wait_until_differs(build.qual_ref, build.qual_slices, f"{build.label} pre-share #{number}")
    elapsed_ms, err_ms, score = _measure_event_on_device(
        _share_cmd(build.activity, build.watch_url), build.qual_ref, build.qual_slices, timeout=120.0
    )
    wait_for_ui_texts(build.qual_indicators, f"{build.label} qualities #{number} confirm", timeout=15.0)
    print(
        f"[{build.label}] qualities {number}: {elapsed_ms / 1000:.2f} s (±{err_ms / 1000:.2f} s, diff={score:.1f})",
        flush=True,
    )
    adb("shell", "input keyevent KEYCODE_BACK")
    _wait_until_differs(build.qual_ref, build.qual_slices, f"{build.label} post-share #{number}")
    return elapsed_ms, err_ms


def engine_is_unpacked(package: str) -> bool:
    """Whether FFmpeg, the last part of the video engine, is unpacked. Needs root."""
    prefs = shlex.quote(f"/data/data/{package}/shared_prefs/youtubedl-android.xml")
    count = adb("shell", f"grep -c ffmpegLibVersion {prefs} 2>/dev/null", check=False).strip()
    return count not in ("", "0")


def time_first_link(build: PreparedBuild, number: int) -> tuple[float, float]:
    """Resets app data, keeps the app open for a fixed time, then times the first share."""
    adb("shell", "input keyevent KEYCODE_HOME")
    adb("shell", f"am force-stop {shlex.quote(build.package)}")
    adb("shell", f"pm clear {shlex.quote(build.package)}")
    adb(
        "shell",
        f"pm grant {shlex.quote(build.package)} android.permission.POST_NOTIFICATIONS",
        check=False,
    )
    time.sleep(1.5)
    _dispatch_launch(build.activity)
    wait_for_ui_texts(
        build.launch_indicators,
        f"{build.label} first-link open #{number}",
        timeout=120.0,
    )
    time.sleep(FIRST_LINK_OPEN_WAIT_SECONDS)
    # Shows in the log what was timed: only a build that prepares the engine has it by now.
    unpacked = "yes" if engine_is_unpacked(build.package) else "no"
    adb("shell", "input keyevent KEYCODE_HOME")
    time.sleep(0.8)
    pid = adb("shell", f"pidof {shlex.quote(build.package)}", check=False).strip()
    if not pid:
        raise RuntimeError(f"[{build.label}] app process died before first-link run #{number}")
    _wait_until_differs(build.qual_ref, build.qual_slices, f"{build.label} pre-first-link #{number}")
    elapsed_ms, err_ms, score = _measure_event_on_device(
        _share_cmd(build.activity, build.watch_url),
        build.qual_ref,
        build.qual_slices,
        timeout=180.0,
    )
    wait_for_ui_texts(
        build.qual_indicators,
        f"{build.label} first-link #{number} confirm",
        timeout=15.0,
    )
    print(
        f"[{build.label}] first link {number}: {elapsed_ms / 1000:.2f} s "
        f"(±{err_ms / 1000:.2f} s, diff={score:.1f}, engine unpacked before the share: {unpacked})",
        flush=True,
    )
    adb("shell", "input keyevent KEYCODE_BACK")
    _wait_until_differs(build.qual_ref, build.qual_slices, f"{build.label} post-first-link #{number}")
    return elapsed_ms, err_ms


def measure_builds(
    baseline: Build | None,
    current: Build,
    watch_url: str,
    rounds: int = DEFAULT_ROUNDS,
    metrics: tuple[str, ...] = METRICS,
) -> tuple[
    tuple[TimingResult | None, TimingResult | None, TimingResult | None] | None,
    tuple[TimingResult | None, TimingResult | None, TimingResult | None],
]:
    """Measures both builds in turns and returns (launch, qualities, first_link) for each.

    A metric left out of metrics is returned as None.
    """
    per_round = {
        "launch": LAUNCHES_PER_ROUND,
        "qualities": SHARES_PER_ROUND,
        "first_link": FIRST_LINKS_PER_ROUND,
    }
    if rounds * min(per_round[m] for m in metrics) < MIN_RUNS:
        raise ValueError(f"{rounds} round(s) give fewer than {MIN_RUNS} runs")

    if "first_link" in metrics:
        adb("root", check=False)
        adb("wait-for-device")

    builds = {"current": current}
    if baseline is not None:
        builds["baseline"] = baseline
    launches: dict[str, list[tuple[float, float]]] = {name: [] for name in builds}
    shares: dict[str, list[tuple[float, float]]] = {name: [] for name in builds}
    first_links: dict[str, list[tuple[float, float]]] = {name: [] for name in builds}

    for name, count in build_schedule(rounds, has_baseline=baseline is not None):
        build = builds[name]
        other = next((b.package for n, b in builds.items() if n != name), None)
        prepared = prepare_build(build.label, build.apk_path, watch_url, other_package=other)
        if "launch" in metrics:
            for _ in range(count * LAUNCHES_PER_ROUND):
                launches[name].append(time_launch(prepared, len(launches[name]) + 1))
        elif "qualities" in metrics:
            # Shares are timed on an app that was just started. On the app that
            # did the warm-up share they take about twice as long.
            time_launch(prepared, 0)
        # The warm-up and the launches leave the app running, which the shares need.
        for _ in range(count * SHARES_PER_ROUND if "qualities" in metrics else 0):
            shares[name].append(time_share(prepared, len(shares[name]) + 1))
        for _ in range(count * FIRST_LINKS_PER_ROUND if "first_link" in metrics else 0):
            first_links[name].append(time_first_link(prepared, len(first_links[name]) + 1))

    def result(runs: list[tuple[float, float]]) -> TimingResult | None:
        if not runs:
            return None
        return TimingResult(
            samples_ms=[elapsed for elapsed, _ in runs],
            poll_errors_ms=[error for _, error in runs],
        )

    return (
        (
            result(launches["baseline"]),
            result(shares["baseline"]),
            result(first_links["baseline"]),
        )
        if baseline is not None
        else None,
        (
            result(launches["current"]),
            result(shares["current"]),
            result(first_links["current"]),
        ),
    )


def evaluate_report(report: ComparisonReport) -> tuple[int, list[str], list[str]]:
    """Evaluates warnings (>20% slower) and errors (arm64 > 70,000,000 bytes)."""
    warnings: list[str] = []
    errors: list[str] = []

    if not check_arm64_size(report.arm64_current_bytes):
        errors.append(
            f"arm64 APK size {report.arm64_current_bytes:,} bytes exceeds the "
            f"{MAX_ARM64_BYTES:,} byte limit."
        )

    if not report.no_release:
        pairs = [
            ("App launch to usable screen", report.launch_baseline, report.launch_current),
            ("Share link to qualities visible", report.qualities_baseline, report.qualities_current),
            (
                "First link after open to qualities visible",
                report.first_link_baseline,
                report.first_link_current,
            ),
        ]
        for metric_name, base, curr in pairs:
            if base is None or curr is None:
                continue
            ratio, warns = check_slowdown(base.median_ms, curr.median_ms)
            if warns:
                warnings.append(
                    f"{metric_name} is {ratio * 100:.1f}% slower than {report.baseline_tag} "
                    f"({curr.median_ms / 1000:.2f} s vs {base.median_ms / 1000:.2f} s; warning only)."
                )

    exit_code = 1 if errors else 0
    return exit_code, warnings, errors


def _fmt_sec(ms: float) -> str:
    return f"{ms / 1000:.2f} s"


def _fmt_diff_time(base_ms: float, curr_ms: float) -> str:
    diff_ms = curr_ms - base_ms
    ratio = diff_ms / base_ms
    sign = "+" if diff_ms >= 0 else ""
    return f"{sign}{diff_ms / 1000:.2f} s ({sign}{ratio * 100:.1f}%)"


def _fmt_diff_size(base_bytes: int, curr_bytes: int) -> str:
    diff = curr_bytes - base_bytes
    sign = "+" if diff >= 0 else ""
    ratio = (diff / base_bytes) * 100 if base_bytes > 0 else 0.0
    return f"{sign}{diff:,} B ({sign}{ratio:.1f}%)"


def format_summary_markdown(
    report: ComparisonReport,
    warnings: list[str],
    errors: list[str],
) -> str:
    """Formats the Markdown job summary table."""
    lines = ["## Speed and size comparison", ""]
    if report.no_release:
        lines.append(
            "No published release yet to compare with — showing this build alone."
        )
        baseline_header = "Latest release"
    else:
        baseline_header = f"Latest release ({report.baseline_tag})"
    lines.append("")
    lines.append(
        f"| Metric | {baseline_header} | This build | Difference | Poll error (median) | Status |"
    )
    lines.append("| --- | --- | --- | --- | --- | --- |")

    def add_time_row(name: str, base: TimingResult | None, curr: TimingResult | None) -> None:
        if curr is None:
            return
        curr_cell = _fmt_sec(curr.median_ms)
        err_cell = f"±{_fmt_sec(curr.median_poll_error_ms)}"
        if base is None:
            lines.append(f"| {name} | — | {curr_cell} | — | {err_cell} | OK |")
            return
        base_cell = _fmt_sec(base.median_ms)
        diff_cell = _fmt_diff_time(base.median_ms, curr.median_ms)
        _, warns = check_slowdown(base.median_ms, curr.median_ms)
        status = "Warning (>20% slower)" if warns else "OK"
        lines.append(
            f"| {name} | {base_cell} | {curr_cell} | {diff_cell} | {err_cell} | {status} |"
        )

    add_time_row("App launch to usable screen", report.launch_baseline, report.launch_current)
    add_time_row(
        "Share link to qualities visible",
        report.qualities_baseline,
        report.qualities_current,
    )
    add_time_row(
        "First link after open to qualities visible",
        report.first_link_baseline,
        report.first_link_current,
    )

    size_ok = check_arm64_size(report.arm64_current_bytes)
    size_curr = f"{report.arm64_current_bytes:,} B ({report.arm64_current_bytes / 1_000_000:.2f} MB)"
    if report.arm64_baseline_bytes is None:
        size_base = "—"
        size_diff = "—"
    else:
        size_base = f"{report.arm64_baseline_bytes:,} B ({report.arm64_baseline_bytes / 1_000_000:.2f} MB)"
        size_diff = _fmt_diff_size(report.arm64_baseline_bytes, report.arm64_current_bytes)
    size_status = "OK" if size_ok else f"Fail (>{MAX_ARM64_BYTES:,} B)"
    lines.append(
        f"| arm64 APK size (limit {MAX_ARM64_BYTES / 1_000_000:.0f} MB) | {size_base} | {size_curr} | {size_diff} | — | {size_status} |"
    )

    lines.append("")
    counts = " and ".join(
        f"{len(timing.samples_ms)} {runs}"
        for timing, runs in (
            (report.launch_current, "launches"),
            (report.qualities_current, "shares"),
            (report.first_link_current, "first links"),
        )
        if timing is not None
    )
    first_link_note = (
        f"Each first-link run clears app data, keeps the app open for {FIRST_LINK_OPEN_WAIT_SECONDS:g} s, then shares the first link. "
        if report.first_link_current is not None
        else "An uncounted warm-up (unpacks yt-dlp) follows every install. "
    )
    lines.append(
        f"Measured on the same emulator: median of {counts} per build. "
        + ("" if report.no_release else "The builds take turns, so a slow moment hits both. ")
        + first_link_note
        + "Slowdown over 20% warns only; arm64 APK over 70,000,000 bytes fails."
    )
    lines.append("")
    lines.append("All runs (seconds):")
    if report.launch_baseline:
        lines.append(
            "- Release launch: "
            + ", ".join(_fmt_sec(s) for s in report.launch_baseline.samples_ms)
        )
    if report.launch_current:
        lines.append(
            "- This build launch: "
            + ", ".join(_fmt_sec(s) for s in report.launch_current.samples_ms)
        )
    if report.qualities_baseline:
        lines.append(
            "- Release qualities: "
            + ", ".join(_fmt_sec(s) for s in report.qualities_baseline.samples_ms)
        )
    if report.qualities_current:
        lines.append(
            "- This build qualities: "
            + ", ".join(_fmt_sec(s) for s in report.qualities_current.samples_ms)
        )
    if report.first_link_baseline:
        lines.append(
            "- Release first link: "
            + ", ".join(_fmt_sec(s) for s in report.first_link_baseline.samples_ms)
        )
    if report.first_link_current:
        lines.append(
            "- This build first link: "
            + ", ".join(_fmt_sec(s) for s in report.first_link_current.samples_ms)
        )

    if warnings:
        lines.append("")
        for msg in warnings:
            lines.append(f"- **Warning:** {msg}")
    if errors:
        lines.append("")
        for msg in errors:
            lines.append(f"- **Error:** {msg}")

    return "\n".join(lines) + "\n"


def _report_to_dict(report: ComparisonReport, warnings: list[str], errors: list[str]) -> dict:
    def timing_dict(t: TimingResult | None) -> dict | None:
        if t is None:
            return None
        return {
            "median_ms": t.median_ms,
            "samples_ms": t.samples_ms,
            "poll_errors_ms": t.poll_errors_ms,
            "median_poll_error_ms": t.median_poll_error_ms,
            "max_poll_error_ms": t.max_poll_error_ms,
        }

    return {
        "baseline_tag": report.baseline_tag,
        "no_release": report.no_release,
        "launch_baseline": timing_dict(report.launch_baseline),
        "launch_current": timing_dict(report.launch_current),
        "qualities_baseline": timing_dict(report.qualities_baseline),
        "qualities_current": timing_dict(report.qualities_current),
        "first_link_baseline": timing_dict(report.first_link_baseline),
        "first_link_current": timing_dict(report.first_link_current),
        "arm64_baseline_bytes": report.arm64_baseline_bytes,
        "arm64_current_bytes": report.arm64_current_bytes,
        "max_arm64_bytes": MAX_ARM64_BYTES,
        "warnings": warnings,
        "errors": errors,
    }


def _cmd_check_size(arm64_apk: str) -> int:
    if not os.path.isfile(arm64_apk):
        _emit_annotation("error", f"arm64 APK not found: {arm64_apk}")
        return 1
    size = os.path.getsize(arm64_apk)
    if check_arm64_size(size):
        print(
            f"ok: {arm64_apk} is {size:,} bytes ({size / 1_000_000:.2f} MB), "
            f"within {MAX_ARM64_BYTES:,} byte limit",
            flush=True,
        )
        return 0
    _emit_annotation(
        "error",
        f"arm64 APK size {size:,} bytes exceeds the {MAX_ARM64_BYTES:,} byte limit.",
    )
    return 1


def _cmd_fetch_latest(repo: str, out_dir: str) -> int:
    os.makedirs(out_dir, exist_ok=True)
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or None
    meta_path = os.path.join(out_dir, "release.json")
    try:
        info = fetch_latest_release(repo, token=token)
    except RuntimeError as exc:
        _emit_annotation("error", str(exc))
        return 1

    if info is None:
        with open(meta_path, "w", encoding="utf-8") as f:
            json.dump({"no_release": True}, f, indent=2)
        print(f"note: no published release found for {repo}", flush=True)
        return 0

    apk_path = os.path.join(out_dir, X86_64_ASSET_NAME)
    try:
        downloaded = download_asset(
            info.x86_64_url,
            apk_path,
            expected_size=info.x86_64_size,
            token=token,
        )
    except RuntimeError as exc:
        _emit_annotation("error", str(exc))
        return 1

    with open(meta_path, "w", encoding="utf-8") as f:
        json.dump(
            {
                "no_release": False,
                "tag_name": info.tag_name,
                "x86_64_apk": apk_path,
                "x86_64_size": downloaded,
                "arm64_size": info.arm64_size,
            },
            f,
            indent=2,
        )
    print(
        f"ok: downloaded {info.tag_name} {X86_64_ASSET_NAME} ({downloaded:,} bytes)",
        flush=True,
    )
    return 0


def _cmd_compare(args: argparse.Namespace) -> int:
    if not os.path.isfile(args.apk):
        _emit_annotation("error", f"x86_64 APK not found: {args.apk}")
        return 1
    if not os.path.isfile(args.arm64_apk):
        _emit_annotation("error", f"arm64 APK not found: {args.arm64_apk}")
        return 1

    baseline_tag: str | None = None
    baseline_apk: str | None = None
    baseline_arm64_bytes: int | None = None
    no_release = True

    if args.baseline_meta:
        with open(args.baseline_meta, encoding="utf-8") as f:
            meta = json.load(f)
        if not meta.get("no_release", False):
            no_release = False
            baseline_tag = meta["tag_name"]
            baseline_apk = meta["x86_64_apk"]
            baseline_arm64_bytes = meta.get("arm64_size")
            if not baseline_apk or not os.path.isfile(baseline_apk):
                _emit_annotation(
                    "error",
                    f"Baseline release APK missing: {baseline_apk!r}",
                )
                return 1

    current_meta = inspect_apk(args.apk)
    baseline_meta = inspect_apk(baseline_apk) if baseline_apk else None

    with tempfile.TemporaryDirectory() as folder:
        server = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0),
            functools.partial(_QuietHandler, directory=folder),
        )
        threading.Thread(target=server.serve_forever, daemon=True).start()
        make_dash_fixture(folder, server.server_port)
        watch_url = f"http://10.0.2.2:{server.server_port}/watch.html"

        try:
            base_result, (launch_curr, qual_curr, first_link_curr) = measure_builds(
                Build(f"latest release ({baseline_tag})", baseline_apk, baseline_meta.package)
                if baseline_apk and baseline_meta
                else None,
                Build("this build", args.apk, current_meta.package),
                watch_url,
                rounds=args.rounds,
                metrics=(args.metric,) if args.metric else METRICS,
            )
            launch_base, qual_base, first_link_base = base_result or (None, None, None)
        except BaseException:
            with open("compare-screen.png", "wb") as shot:
                subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=shot)
            with open("compare-logcat.txt", "wb") as log:
                subprocess.run(["adb", "logcat", "-d"], stdout=log)
            raise
        finally:
            server.shutdown()

    report = ComparisonReport(
        baseline_tag=baseline_tag,
        no_release=no_release,
        launch_baseline=launch_base,
        launch_current=launch_curr,
        qualities_baseline=qual_base,
        qualities_current=qual_curr,
        first_link_baseline=first_link_base,
        first_link_current=first_link_curr,
        arm64_baseline_bytes=baseline_arm64_bytes,
        arm64_current_bytes=os.path.getsize(args.arm64_apk),
    )
    exit_code, warnings, errors = evaluate_report(report)
    summary_md = format_summary_markdown(report, warnings, errors)
    print("\n" + summary_md, flush=True)

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as f:
            f.write(summary_md)
    if args.summary_out:
        with open(args.summary_out, "w", encoding="utf-8") as f:
            f.write(summary_md)
    if args.json_out:
        with open(args.json_out, "w", encoding="utf-8") as f:
            json.dump(_report_to_dict(report, warnings, errors), f, indent=2)

    for msg in warnings:
        _emit_annotation("warning", msg)
    for msg in errors:
        _emit_annotation("error", msg)
    return exit_code


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_size = sub.add_parser("check-size", help="Check arm64 APK against the 70,000,000 byte limit")
    p_size.add_argument("arm64_apk")

    p_fetch = sub.add_parser("fetch-latest", help="Download the latest published release APK")
    p_fetch.add_argument("--repo", required=True)
    p_fetch.add_argument("--out-dir", required=True)

    p_cmp = sub.add_parser("compare", help="Measure and compare speed and size on an emulator")
    p_cmp.add_argument("--apk", required=True, help="Path to this build's x86_64 APK")
    p_cmp.add_argument("--arm64-apk", required=True, help="Path to this build's arm64 APK")
    p_cmp.add_argument("--baseline-meta", help="Path to release.json produced by fetch-latest")
    p_cmp.add_argument("--rounds", type=int, default=DEFAULT_ROUNDS)
    p_cmp.add_argument("--metric", choices=METRICS, help="Measure one speed only; all by default")
    p_cmp.add_argument("--summary-out", help="Optional path to write Markdown summary")
    p_cmp.add_argument("--json-out", help="Optional path to write JSON report")

    args = parser.parse_args(argv)
    if args.command == "check-size":
        return _cmd_check_size(args.arm64_apk)
    if args.command == "fetch-latest":
        return _cmd_fetch_latest(args.repo, args.out_dir)
    if args.command == "compare":
        return _cmd_compare(args)
    raise AssertionError(f"Unhandled command: {args.command}")


if __name__ == "__main__":
    raise SystemExit(main())
