"""Emulator smoke test: shares links into the installed app and downloads one.

Usage: share_smoke_test.py <apk>. Needs one booted emulator on adb.
"""

import functools
import hashlib
import http.server
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET

PACKAGE = "com.example.downloader"
ACTIVITY = f"{PACKAGE}/.MainActivity"
SAVED = "/sdcard/Download/smoke_clip.mp4"
YTDLP_VERSION = "2026.12.12"


def adb(*args, check=True):
    result = subprocess.run(
        ["adb", *args], capture_output=True, text=True, timeout=120
    )
    if check and result.returncode != 0:
        raise RuntimeError(f"adb {args} failed: {result.stdout}{result.stderr}")
    return result.stdout


def share(text):
    # Shares come from another app, so ours is never the one on screen; Android
    # would otherwise reuse the visible activity whatever its launch mode.
    adb("shell", "input keyevent KEYCODE_HOME")
    time.sleep(2)
    # MULTIPLE_TASK asks for a new copy, as a share from another app does with
    # a standard/singleTop activity. Only singleTask keeps a single instance.
    adb(
        "shell",
        f"am start -f 0x18000000 -a android.intent.action.SEND -t text/plain "
        f"--es android.intent.extra.TEXT '{text}' -n {ACTIVITY}",
    )


def kill_in_background():
    """Kills the app as Android does to free memory, keeping its task."""
    adb("shell", "input keyevent KEYCODE_HOME")
    time.sleep(5)
    adb("shell", f"am kill {PACKAGE}")
    wait_for(
        "the app is killed in the background",
        lambda: not adb("shell", f"pidof {PACKAGE}", check=False).strip(),
        timeout=20,
    )


def reopen():
    """Opens the app the way its launcher icon does."""
    adb(
        "shell",
        "am start -a android.intent.action.MAIN "
        f"-c android.intent.category.LAUNCHER -n {ACTIVITY}",
    )


def nodes():
    """Returns (label, bounds, clickable) for everything on screen."""
    adb("shell", "uiautomator dump /sdcard/ui.xml", check=False)
    xml = adb("shell", "cat /sdcard/ui.xml", check=False)
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    found = []
    for node in root.iter("node"):
        label = f"{node.get('text', '')} {node.get('content-desc', '')}".strip()
        bounds = tuple(map(int, re.findall(r"\d+", node.get("bounds", ""))))
        if len(bounds) == 4:
            found.append((label, bounds, node.get("clickable") == "true"))
    return found


def wait_for(what, probe, timeout=90):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = probe()
        if value:
            print(f"ok: {what}", flush=True)
            return value
        time.sleep(1)
    raise AssertionError(f"timed out: {what}\non screen: {nodes()}")


def on_screen(text):
    return next((n for n in nodes() if text in n[0]), None)


def tap(node):
    label, (left, top, right, bottom), _ = node
    print(
        f"tap: '{label}' at {(left + right) // 2},{(top + bottom) // 2} "
        f"in {(left, top, right, bottom)}",
        flush=True,
    )
    adb("shell", f"input tap {(left + right) // 2} {(top + bottom) // 2}")


def assert_single_instance():
    dump = adb("shell", "dumpsys activity activities")
    records = set(
        re.findall(r"ActivityRecord\{(\w+) u0 " + re.escape(ACTIVITY), dump)
    )
    assert len(records) == 1, f"expected one app instance, found {records}"
    print("ok: single app instance", flush=True)


def open_picker():
    """Taps the download button, which sits below the paste button."""
    screen = nodes()
    paste = next((n for n in screen if "Paste video URL" in n[0]), None)
    if paste is None:
        return None
    left, _, right, bottom = paste[1]
    for node in screen:
        _, bounds, clickable = node
        overlaps = bounds[0] < right and bounds[2] > left
        # A hidden button is still listed, with no size.
        if clickable and overlaps and bounds[1] >= bottom and bounds[2] > bounds[0]:
            tap(node)
            time.sleep(1)
            return next((n for n in nodes() if n[0] == "Save"), None)
    return None


def main(apk):
    with tempfile.TemporaryDirectory() as folder:
        clip = os.urandom(8 * 1024 * 1024)
        with open(os.path.join(folder, "smoke_clip.mp4"), "wb") as handle:
            handle.write(clip)
        server = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0),
            functools.partial(
                http.server.SimpleHTTPRequestHandler, directory=folder
            ),
        )
        threading.Thread(target=server.serve_forever, daemon=True).start()

        adb("install", "-r", apk)

        share("Look https://example.com/cold-start")
        wait_for(
            "a share that launches the app opens the link",
            lambda: on_screen("example.com/cold-start"),
        )

        share("Look https://example.com/while-running")
        wait_for(
            "a share while running opens the link",
            lambda: on_screen("example.com/while-running"),
        )
        assert_single_instance()

        kill_in_background()
        reopen()
        wait_for("the app reopens", lambda: on_screen("Paste video URL"))
        time.sleep(10)
        assert on_screen("google.com"), f"unexpected page: {nodes()}"
        print("ok: reopening does not replay an old share", flush=True)

        kill_in_background()
        share("Look https://example.com/after-kill")
        wait_for(
            "a share after the app was killed opens the link",
            lambda: on_screen("example.com/after-kill"),
        )
        assert_single_instance()

        # Proves that Python and yt-dlp really run on Android.
        tap(on_screen("Downloader settings"))
        wait_for(
            "yt-dlp runs on the device",
            lambda: on_screen(f"yt-dlp {YTDLP_VERSION}"),
        )
        adb("shell", "input keyevent KEYCODE_BACK")

        # 10.0.2.2 is the host machine as seen from the emulator.
        share(f"http://10.0.2.2:{server.server_port}/smoke_clip.mp4")
        tap(wait_for("the shared video is offered", open_picker))

        expected = hashlib.sha256(clip).hexdigest()
        wait_for(
            "the video is saved intact to Downloads",
            lambda: expected
            in adb("shell", f"sha256sum {SAVED}", check=False),
        )
        assert_single_instance()


def report_failure():
    """Prints what the device was doing; job logs outlive the artifacts."""
    commands = {
        "resumed activity": "dumpsys activity activities"
        " | grep -E 'ResumedActivity|topResumedActivity'",
        "crash log": "logcat -d -b crash",
        "activity events": "logcat -d -b events"
        " | grep -E 'wm_|am_(proc|kill|crash|anr)' | tail -n 80",
        "last log lines": "logcat -d | tail -n 200",
    }
    for title, command in commands.items():
        print(f"--- {title}", flush=True)
        try:
            print(adb("shell", command, check=False), flush=True)
        except Exception as error:
            print(f"unavailable: {error}", flush=True)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except BaseException:
        with open("smoke-screen.png", "wb") as shot:
            subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=shot)
        with open("smoke-logcat.txt", "wb") as log:
            subprocess.run(["adb", "logcat", "-d"], stdout=log)
        report_failure()
        raise
