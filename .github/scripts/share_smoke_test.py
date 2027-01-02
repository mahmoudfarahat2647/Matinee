"""Emulator smoke test: shares links into the installed app and downloads one.

Usage: share_smoke_test.py <apk> [link]. Needs one booted emulator on adb, and
ffmpeg. With a link, only downloads that page's video in 360p.
"""

import argparse
import base64
import contextlib
from dataclasses import dataclass
import functools
import hashlib
import http.server
import json
import os
import re
import shlex
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET

_SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from compare_speed_and_size import find_aapt2
from verify_apk_signature import extract_cert_sha256_digests, find_apksigner
import webview_devtools

PACKAGE = "io.github.mahmoudfarahat2647.matinee"
OLD_PACKAGE = "com.example.downloader"
ACTIVITY = f"{PACKAGE}/com.example.downloader.MainActivity"
ROOT_DOWNLOADS = "/sdcard/Download"
DOWNLOADS = f"{ROOT_DOWNLOADS}/Matinee"
SAVED = f"{DOWNLOADS}/smoke_clip.mp4"
DB_PATH = f"/data/data/{PACKAGE}/databases/downloads.db"
CACHE_DIR = f"/data/data/{PACKAGE}/cache"
FILES_DIR = f"/data/data/{PACKAGE}/files"
FILES_MEDIA = f"{FILES_DIR}/media"
FILES_DOWNLOADS = f"{FILES_DIR}/downloads"
FILES_THUMBNAILS = f"{FILES_DIR}/thumbnails"
FILES_UPDATES = f"{FILES_DIR}/app_updates"
REPOSITORY = "mahmoudfarahat2647/Matinee"
NO_BACKUP_ENGINE = f"/data/data/{PACKAGE}/no_backup/youtubedl-android"
ENGINE_PREFS = f"/data/data/{PACKAGE}/shared_prefs/youtubedl-android.xml"
TITLE = "Smoke clip فيديو"
YTDLP_VERSION = "2026.12.12"
_rooted = False


# Each part starts from a fresh device and runs on its own CI machine.
PARTS = ("sharing", "downloads")


@dataclass(frozen=True)
class ApkInfo:
    """Identity, version, and signing certificate of an APK."""

    package: str
    version_code: int
    version_name: str
    cert_sha256: str


def adb_result(*args, check=True):
    result = subprocess.run(
        ["adb", *args], capture_output=True, text=True, timeout=120
    )
    if check and result.returncode != 0:
        raise RuntimeError(f"adb {args} failed: {result.stdout}{result.stderr}")
    return result


def adb(*args, check=True):
    return adb_result(*args, check=check).stdout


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


def _dump_ui_root():
    # It fails while something keeps moving, and must not leave the last answer.
    adb("shell", "rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml", check=False)
    xml = adb("shell", "cat /sdcard/ui.xml", check=False)
    try:
        return ET.fromstring(xml)
    except ET.ParseError:
        return None


def nodes():
    """Returns (label, bounds, clickable) for everything on screen."""
    root = _dump_ui_root()
    if root is None:
        return []
    found = []
    for node in root.iter("node"):
        label = " ".join(
            part
            for part in (
                node.get("text", ""),
                node.get("content-desc", ""),
                node.get("hint", ""),
            )
            if part
        ).strip()
        bounds = tuple(map(int, re.findall(r"\d+", node.get("bounds", ""))))
        if len(bounds) == 4:
            found.append((label, bounds, node.get("clickable") == "true"))
    return found


def find_edit_text():
    """Returns the first visible EditText node as (label, bounds, clickable)."""
    root = _dump_ui_root()
    if root is None:
        return None
    for node in root.iter("node"):
        if node.get("class") == "android.widget.EditText":
            bounds = tuple(map(int, re.findall(r"\d+", node.get("bounds", ""))))
            if len(bounds) == 4 and bounds[0] < bounds[2] and bounds[1] < bounds[3]:
                label = node.get("text") or node.get("hint") or "EditText"
                return (label, bounds, node.get("clickable") == "true")
    return None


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


def on_opening_screen():
    """Matches either the new Videos tab (1.2+) or the legacy v1.1.0 screen."""
    screen = nodes()
    has_chrome = all(
        any(target in n[0] for n in screen)
        for target in ("Videos", "Browser", "Paste")
    )
    if has_chrome and any(
        any(marker in n[0] for marker in ("Save your first video", "Play", "Cancel download"))
        for n in screen
    ):
        return True
    return any("Paste video URL" in n[0] for n in screen)


def video_app_packages(uri):
    """Returns the apps that Android would offer to open a video at [uri]."""
    output = adb(
        "shell",
        "cmd package query-activities --components -a android.intent.action.VIEW "
        f"-c android.intent.category.DEFAULT -d {shlex.quote(uri)} -t video/mp4",
        check=False,
    )
    return set(re.findall(r"^\s*([\w.]+)/[\w.$]+\s*$", output, re.MULTILINE))


def opened_video_app(windows, packages):
    """Returns which of [packages] is on screen in a `dumpsys window` dump, or None.

    Only the app itself counts: the home screen, a crash message and the moment
    without any focus also mean that Matinee is no longer in front.
    """
    if re.search(r"mCurrentFocus=.*(Application Error|Not Responding)", windows):
        return None
    allowed = set(packages)
    if len(allowed) > 1:
        # Android asks which one to use.
        allowed |= {"android", "com.android.intentresolver"}
    focused = re.search(r"mFocusedApp=ActivityRecord\{\S+ u\d+ ([\w.]+)/", windows)
    return focused.group(1) if focused and focused.group(1) in allowed else None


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
    """Opens the list of videos and returns its first Save button.

    From 1.2 on, a shared video link opens a question with one choice instead;
    returns that choice.
    """
    all_nodes = nodes()
    # The size follows the name when the server has told it by then.
    original = next((n for n in all_nodes if n[0].split("\n")[0] == "Original"), None)
    if original is not None and original[1][0] < original[1][2]:
        return original
    # v1.1.0, which check_release_update starts from, names it "Download video".
    button = next(
        (
            n
            for n in all_nodes
            if re.fullmatch(r"\d+ videos?|Download video", n[0])
        ),
        None,
    )
    # A hidden button is still listed, with no size.
    if button is None or button[1][0] >= button[1][2]:
        return None
    tap(button)
    time.sleep(1)
    screen = nodes()
    # A message, which is not listed, lifts the buttons. If it goes just before
    # the tap, the button for pasting a link has come down to that spot.
    if any(n[0] == "Paste video URL" for n in screen):
        cancel = next((n for n in screen if n[0] == "Cancel"), None)
        if cancel:
            tap(cancel)
            return None
    return next((n for n in screen if n[0] == "Save"), None)


class SlowServer(http.server.SimpleHTTPRequestHandler):
    """Serves files; paths starting with /slow take their time.

    With ?pause, they also stop halfway for a while: the screen can only be read
    when nothing on it moves, such as a progress bar.
    """

    BYTES_PER_SECOND = 400 * 1024
    PAUSE = 45

    def translate_path(self, path):
        return super().translate_path(re.sub(r"^/slow/", "/", path))

    def copyfile(self, source, outputfile):
        slow = self.path.startswith("/slow")
        pause_at = os.fstat(source.fileno()).st_size // 2
        paused = not self.path.endswith("?pause")
        try:
            while chunk := source.read(self.BYTES_PER_SECOND // 10):
                outputfile.write(chunk)
                if slow:
                    time.sleep(0.1)
                if not paused and source.tell() >= pause_at:
                    paused = True
                    time.sleep(self.PAUSE)
        except (BrokenPipeError, ConnectionResetError):
            pass  # The download was cancelled.

    def log_message(self, *args):
        pass


def make_dash_page(folder, port):
    """Makes a page whose video has separate picture and sound streams."""
    subprocess.run(
        [
            "ffmpeg", "-v", "error",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=20",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=20",
            "-map", "0:v", "-map", "0:v", "-map", "1:a",
            "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
            "-g", "60", "-b:v:0", "2500k", "-b:v:1", "400k",
            "-s:v:1", "640x360", "-c:a", "aac", "-b:a", "128k",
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
    for name, prefix in (("watch", ""), ("watchslow", "/slow")):
        video = {
            "@context": "https://schema.org",
            "@type": "VideoObject",
            "name": TITLE,
            "thumbnailUrl": f"http://10.0.2.2:{port}/thumb.jpg",
            "uploadDate": "2026-01-01",
            "duration": "PT20S",
            # yt-dlp resolves the pieces against this address.
            "contentUrl": f"http://10.0.2.2:{port}{prefix}/clip.mpd",
        }
        with open(
            os.path.join(folder, f"{name}.html"), "w", encoding="utf-8"
        ) as page:
            page.write(
                '<!doctype html><meta charset="utf-8"><title>page</title>'
                '<script type="application/ld+json">'
                f"{json.dumps(video, ensure_ascii=False)}</script>"
            )


def make_hls_clip(folder):
    """Makes a 20s unencrypted HLS VOD stream whose segments take time on /slow."""
    hls_dir = os.path.join(folder, "hls")
    os.makedirs(hls_dir, exist_ok=True)
    subprocess.run(
        [
            "ffmpeg", "-v", "error",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=20",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=20",
            "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
            "-g", "30", "-b:v", "3500k", "-minrate", "3500k",
            "-maxrate", "3500k", "-bufsize", "3500k",
            "-c:a", "aac", "-b:a", "128k",
            "-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod",
            "-hls_segment_filename", os.path.join(hls_dir, "seg_%03d.ts"),
            os.path.join(hls_dir, "clip.m3u8"),
        ],
        check=True,
    )


def make_loop_clip(folder):
    """Returns a small video with sound, as text to put inside a page."""
    path = os.path.join(folder, "loop.mp4")
    subprocess.run(
        [
            "ffmpeg", "-v", "error",
            "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=10:duration=8",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=8",
            "-c:v", "libx264", "-profile:v", "baseline", "-pix_fmt", "yuv420p",
            "-b:v", "40k", "-c:a", "aac", "-b:a", "32k",
            "-movflags", "+faststart", path,
        ],
        check=True,
    )
    with open(path, "rb") as clip:
        return "data:video/mp4;base64," + base64.b64encode(clip.read()).decode()


# Players a page may have: `own` in the page, `loose` a sound that is not in it,
# and `embedded` in a frame of another origin, as an embedded YouTube player is.
# `positions` asks where each one is; one that plays moves on.
PLAYERS_JS = r"""
(() => {
  const clip = CLIP;
  const players = window.smokePlayers = {};
  window.smokePlay = (name, element) => {
    players[name] = element;
    element.loop = true;
    element.src = clip;
    element.play().catch((e) => { element.smokeError = String(e); });
  };
  smokePlay('own', document.body.appendChild(document.createElement('video')));
  smokePlay('loose', new Audio());
  const frame = document.createElement('iframe');
  frame.sandbox = 'allow-scripts';
  frame.allow = 'autoplay';
  frame.srcdoc = `<video loop playsinline></video><script>
    const player = document.querySelector('video');
    const positions = () => {
      const all = { embedded: player.currentTime };
      if (window.lateSound) all.embeddedLate = lateSound.currentTime;
      if (window.lateVideo) all.embeddedAutoplay = lateVideo.currentTime;
      return all;
    };
    onmessage = (e) => {
      if (e.data.clip) { player.src = e.data.clip; player.play(); }
      if (e.data.late) {
        window.lateSound = new Audio(player.src);
        lateSound.loop = true;
        lateSound.play().catch(() => {});
        window.lateVideo = document.createElement('video');
        lateVideo.loop = lateVideo.autoplay = true;
        lateVideo.src = player.src;
        document.body.appendChild(lateVideo);
      }
      if (e.data.ask) parent.postMessage(positions(), '*');
    };
  <\/script>`;
  frame.onload = () => frame.contentWindow.postMessage({ clip }, '*');
  document.body.appendChild(frame);
  window.smokePositions = () => new Promise((resolve) => {
    // A frame that is still loading loses the question, so ask until it answers.
    const ask = () => frame.contentWindow.postMessage({ ask: true }, '*');
    const again = setInterval(ask, 200);
    onmessage = (e) => {
      clearInterval(again);
      const positions = e.data;
      for (const name in players) positions[name] = players[name].currentTime;
      resolve(positions);
    };
    ask();
  });
  window.smokePlayLate = () => {
    smokePlay('late', new Audio());
    frame.contentWindow.postMessage({ late: true }, '*');
  };
  return frame.contentDocument === null;
})()
"""


def check_leaving_browser_stops_media(folder):
    """Plays in every way a page can, and leaves the Browser tab.

    Only a real WebView shows whether a player of another site stops.
    """
    pid = adb("shell", f"pidof {PACKAGE}").split()[0]
    port = int(
        adb("forward", "tcp:0", f"localabstract:webview_devtools_remote_{pid}")
    )

    def run(script):
        return webview_devtools.evaluate(port, "example.com", script)

    def playing():
        before = run("smokePositions()")
        time.sleep(1.5)
        after = run("smokePositions()")
        return {name for name in after if after[name] != before.get(name)}

    def is_loaded():
        try:
            return run("document.readyState") == "complete"
        except (LookupError, OSError):
            return False

    try:
        wait_for("the page is loaded", is_loaded, timeout=30)
        run(PLAYERS_JS.replace("CLIP", json.dumps(make_loop_clip(folder)), 1))
        wait_for(
            "a page plays in itself, beside itself and in a frame of another site",
            lambda: playing() == {"own", "loose", "embedded"},
            timeout=30,
        )
        tap(wait_for("Videos tab is shown", lambda: on_screen("Videos")))
        wait_for(
            "Browser is left",
            lambda: on_screen("Save your first video"),
        )
        # A page still loading may start to play only now.
        run("smokePlayLate()")
        time.sleep(2)
        still_playing = playing()
        assert not still_playing, f"still playing on Videos: {still_playing}"
        print("ok: leaving Browser stops everything the page plays", flush=True)

        tap(wait_for("Browser tab is shown again", lambda: on_screen("Browser")))
        wait_for(
            "the same page is still open",
            lambda: on_screen("example.com/after-kill"),
        )
        run("smokePlay('again', new Audio())")
        wait_for(
            "the page can play again after coming back",
            lambda: "again" in playing(),
            timeout=30,
        )
    finally:
        adb("forward", "--remove", f"tcp:{port}", check=False)


def ensure_root():
    global _rooted
    if _rooted:
        return
    output = adb("root", check=False)
    print(f"adb root: {output.strip()}", flush=True)
    adb("wait-for-device")
    _rooted = True


def list_dir(path):
    """Returns entries strictly inside [path] on the emulator."""
    ensure_root()
    output = adb(
        "shell",
        f"if [ -d {shlex.quote(path)} ]; then find {shlex.quote(path)} -mindepth 1; fi",
        check=False,
    )
    return [line.strip() for line in output.splitlines() if line.strip()]


def clear_cache():
    """Empties the app's cache directory as Android may do at any time."""
    ensure_root()
    adb(
        "shell",
        f"if [ -d {shlex.quote(CACHE_DIR)} ]; then "
        f"find {shlex.quote(CACHE_DIR)} -mindepth 1 -exec rm -rf {{}} +; fi",
    )
    left = list_dir(CACHE_DIR)
    assert not left, f"cache not empty after clear: {left}"
    print("ok: emptied app cache", flush=True)


def assert_no_download_leftovers(label):
    media_left = list_dir(FILES_MEDIA)
    downloads_left = list_dir(FILES_DOWNLOADS)
    assert not media_left and not downloads_left, (
        f"{label} left files behind: media={media_left}, downloads={downloads_left}"
    )
    print(f"ok: {label} leaves nothing behind in app files", flush=True)


def saved_rows(folder):
    """Returns all saved rows from downloads.db on the emulator."""
    return [row for row in all_rows(folder) if row["state"] == "saved"]


def all_rows(folder):
    """Returns all download rows from downloads.db on the emulator."""
    return query_rows(folder, "SELECT * FROM downloads ORDER BY position ASC")


def query_rows(folder, query):
    """Returns what [query] finds in downloads.db on the emulator."""
    ensure_root()
    # The app makes the database at its first download.
    if adb("shell", f"test -f {DB_PATH} && echo yes", check=False).strip() != "yes":
        return []
    with tempfile.TemporaryDirectory(dir=folder) as db_dir:
        conn = sqlite3.connect(pull_database(db_dir))
        conn.row_factory = sqlite3.Row
        try:
            return [dict(row) for row in conn.execute(query).fetchall()]
        finally:
            conn.close()


def pull_database(db_dir):
    """Copies downloads.db from the emulator into [db_dir]."""
    local_db = os.path.join(db_dir, "downloads.db")
    adb("pull", DB_PATH, local_db)
    for suffix in ("-wal", "-shm"):
        remote = f"{DB_PATH}{suffix}"
        if adb("shell", f"test -f {remote} && echo yes", check=False).strip() == "yes":
            adb("pull", remote, f"{local_db}{suffix}")
    return local_db


def forget_update_check(folder):
    """Makes the daily check for a new version due. The app must be stopped."""
    ensure_root()
    pushed = "/data/local/tmp/smoke-downloads.db"
    with tempfile.TemporaryDirectory(dir=folder) as db_dir:
        local_db = pull_database(db_dir)
        conn = sqlite3.connect(local_db)
        with conn:
            conn.execute("DELETE FROM settings WHERE name = 'app_update_last_check_ms'")
        conn.close()
        adb("push", local_db, pushed)
    # Written into the same file, so that it stays the app's own.
    adb(
        "shell",
        f"cat {pushed} > {DB_PATH} && rm -f {pushed} {DB_PATH}-wal {DB_PATH}-shm "
        f"{DB_PATH}-journal",
    )


def wait_for_saved_row(folder, description, predicate, timeout=45):
    def probe():
        for row in saved_rows(folder):
            if predicate(row):
                return row
        return None

    try:
        return wait_for(description, probe, timeout=timeout)
    except AssertionError:
        for row in all_rows(folder):
            shown = ("state", "failure_reason", "file_name", "page_url", "thumbnail_path")
            print(f"row: { {key: row[key] for key in shown} }", flush=True)
        raise


def assert_row_matches_file(row, folder):
    """Verifies a saved row's uri, name, size and folder match Android."""
    file_uri = row["file_uri"] or ""
    file_name = row["file_name"] or ""
    size_bytes = row["size_bytes"]
    assert file_uri.startswith("content://media/external/downloads/"), (
        f"unexpected file_uri: {file_uri}"
    )
    assert file_name, f"missing file_name in row: {row}"
    assert size_bytes is not None and size_bytes > 0, f"bad size_bytes: {row}"
    assert row["finished_at_ms"] and row["finished_at_ms"] > 0, (
        f"missing finished_at_ms: {row}"
    )

    disk_path = f"{DOWNLOADS}/{file_name}"
    remote_size = adb(
        "shell", f"stat -c %s {shlex.quote(disk_path)}", check=False
    ).strip()
    assert remote_size.isdigit() and int(remote_size) == size_bytes, (
        f"size mismatch for {disk_path}: row={size_bytes}, disk={remote_size!r}"
    )

    row_id = file_uri.rstrip("/").split("/")[-1]
    query = adb(
        "shell",
        "content query --uri content://media/external/downloads "
        "--projection _id:_display_name:_size:relative_path "
        f"--where '_id={row_id}'",
    )
    assert f"_display_name={file_name}" in query, (
        f"MediaStore name mismatch for {file_name}: {query}"
    )
    assert f"_size={size_bytes}" in query, (
        f"MediaStore size mismatch for {size_bytes}: {query}"
    )
    assert "relative_path=Download/Matinee" in query, (
        f"expected Download/Matinee relative_path: {query}"
    )


def assert_small_jpeg(path, folder):
    """Verifies [path] is a small JPEG stored inside the app's own files."""
    ensure_root()
    assert path and f"/data/" in path and "/files/thumbnails/" in path, (
        f"thumbnail not in app files: {path!r}"
    )
    local_thumb = os.path.join(folder, "thumb_check.jpg")
    adb("pull", path, local_thumb)
    size = os.path.getsize(local_thumb)
    with open(local_thumb, "rb") as handle:
        magic = handle.read(3)
    os.remove(local_thumb)
    assert magic == b"\xff\xd8\xff", f"thumbnail is not a JPEG: {magic!r}"
    assert 0 < size < 512 * 1024, f"thumbnail is not small: {size} bytes"


def media_rows(name):
    """Returns Android's own rows for the file called [name] in our folder."""
    path = f"/storage/emulated/0/Download/Matinee/{name}"
    listing = adb(
        "shell",
        "content query --uri content://media/external/file "
        "--projection _id:_data:is_pending:owner_package_name "
        f"--where {shlex.quote(f"_data='{path}'")}",
    )
    return [line for line in listing.splitlines() if line.startswith("Row:")]


def remove_saved_row(row):
    """Removes a saved file and Android's row for it.

    Done as the shell user: Android refuses root, and a file that root deletes
    keeps its row. No other file can then be saved under that name.
    """
    name = row["file_name"]
    answer = adb(
        "shell",
        f"su shell content delete --uri {shlex.quote(row['file_uri'])} 2>&1; "
        f"su shell rm -f {shlex.quote(f'{DOWNLOADS}/{name}')} 2>&1",
        check=False,
    )
    left = media_rows(name)
    assert not left, f"Android still lists the removed {name}: {left}\n{answer}"


def notifications():
    """Returns the text of the app's notifications."""
    dump = adb("shell", "dumpsys notification --noredact")
    records = re.split(r"\n(?=\s*NotificationRecord\()", dump)
    return "\n".join(
        line.strip()
        for record in records
        if f"pkg={PACKAGE}" in record.split("\n")[0]
        for line in record.split("\n")
        if "android.title=" in line or "android.text=" in line
    )


def is_downloading():
    return re.search(r"text=.*(\d+%|Merging|Saving)", notifications())


def close_app():
    """Closes the app the way swiping it out of the recent apps does."""
    dump = adb("shell", "dumpsys activity activities")
    task = re.search(
        r"ActivityRecord\{\w+ u0 " + re.escape(ACTIVITY) + r" t(\d+)", dump
    )
    assert task, "the app is not open"
    adb("shell", f"am stack remove {task[1]}")
    wait_for(
        "the app is closed",
        lambda: ACTIVITY
        not in adb("shell", "dumpsys activity activities | grep 'Hist '", check=False),
        timeout=20,
    )


def tap_text(text, timeout=90):
    """Taps [text] once it has stopped moving."""
    wait_for(f"'{text}' is shown", lambda: on_screen(text), timeout)
    time.sleep(1)
    node = on_screen(text)
    assert node, f"'{text}' disappeared: {nodes()}"
    tap(node)


def scroll_down():
    """Scrolls the list on screen towards its end."""
    left, top, right, bottom = wait_for("the screen can be read", nodes)[0][1]
    x, height = (left + right) // 2, bottom - top
    adb(
        "shell",
        f"input swipe {x} {top + height * 7 // 10} {x} {top + height * 3 // 10} 300",
    )


def tap_cancel():
    """Taps Cancel in the open notification shade, unfolding what hides it."""
    screen = nodes()
    # Android writes a button's text in capitals next to its description.
    cancel = next(
        (n for n in screen if n[2] and re.fullmatch(r"(?i)cancel( cancel)?", n[0])),
        None,
    )
    if cancel:
        tap(cancel)
        return True
    folded = [n for n in screen if n[0] == "Expand"]
    # The status bar shows the battery in percent too.
    row = next(
        (n[1] for n in screen if re.match(r"\d+%", n[0]) and n[1][1] > 48), None
    )
    if row:
        folded = [n for n in folded if n[1][1] <= row[1] < n[1][3]] or folded
    if folded:
        tap(folded[0])
        time.sleep(1)
    return False


def pull(pattern, folder):
    """Copies the single saved file matching [pattern] here."""
    listing = adb("shell", f"ls {DOWNLOADS}/{pattern}", check=False)
    names = [line for line in listing.splitlines() if line.startswith("/")]
    if len(names) != 1:
        return None
    target = os.path.join(folder, "pulled")
    adb("pull", names[0], target)
    return target


def streams(path):
    """Returns what [path] contains, such as [("audio", "aac", None)]."""
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-show_streams", "-of", "json", path],
        capture_output=True, text=True, check=True,
    )
    return sorted(
        (s["codec_type"], s["codec_name"], s.get("height"))
        for s in json.loads(probe.stdout)["streams"]
    )


def media_duration(path):
    """Returns duration in seconds reported by ffprobe."""
    probe = subprocess.run(
        [
            "ffprobe", "-v", "error", "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1", path,
        ],
        capture_output=True, text=True, check=True,
    )
    return float(probe.stdout.strip())


def saved_streams(pattern, folder):
    """Waits for a saved file and returns its streams."""
    wait_for(
        f"{pattern} is saved",
        lambda: "Saved to Downloads" in notifications()
        and pull(pattern, folder),
        timeout=180,
    )
    return streams(os.path.join(folder, "pulled"))


def check_background_downloads(server, folder, expected, kept_thumb):
    base = f"http://10.0.2.2:{server.server_port}"
    seen_ids = {row["id"] for row in saved_rows(folder)}

    share(f"{base}/slow/smoke_clip.mp4?background")
    tap(wait_for("a slow video is offered", open_picker))
    wait_for("the notification shows progress", is_downloading)
    close_app()
    assert is_downloading(), "closing the app stopped the download"
    wait_for(
        "the download finishes with the app closed",
        lambda: expected in adb("shell", f"sha256sum {SAVED}", check=False),
    )
    wait_for(
        "the result is announced",
        lambda: "Saved to Downloads" in notifications(),
        timeout=20,
    )
    bg_row = wait_for_saved_row(
        folder,
        "the background direct download has a saved row",
        lambda row: row["id"] not in seen_ids and row["file_name"] == "smoke_clip.mp4",
    )
    assert_row_matches_file(bg_row, folder)
    assert_no_download_leftovers("background direct download")
    seen_ids.add(bg_row["id"])
    remove_saved_row(bg_row)

    share(f"{base}/slow/smoke_clip.mp4?pause")
    tap(wait_for("a slow video is offered again", open_picker))
    wait_for("the notification shows progress again", is_downloading)
    close_app()
    reopen()
    wait_for(
        "a reopened app shows the running download",
        lambda: on_screen("Cancel download"),
    )
    adb("shell", "cmd statusbar expand-notifications")
    time.sleep(2)
    wait_for("the notification has a Cancel button", tap_cancel, timeout=40)
    wait_for("the notification is gone", lambda: not is_downloading(), timeout=30)
    adb("shell", "cmd statusbar collapse")
    assert not adb("shell", f"ls {SAVED}", check=False).startswith("/"), (
        "a cancelled download was saved"
    )
    wait_for(
        "the service ends after cancel",
        lambda: "DownloadService"
        not in adb("shell", f"dumpsys activity services {PACKAGE}"),
        timeout=20,
    )
    assert_no_download_leftovers("cancelled direct download")
    print("ok: cancelling saves nothing and leaves nothing behind", flush=True)

    # Ends the entire process, foreground service included, mid-download.
    share(f"{base}/slow/smoke_clip.mp4?resume")
    tap(wait_for("a slow video is offered to interrupt", open_picker))
    wait_for("the notification shows progress before kill", is_downloading)
    adb("shell", f"am force-stop {PACKAGE}")
    wait_for(
        "the app and service are stopped",
        lambda: not adb("shell", f"pidof {PACKAGE}", check=False).strip(),
        timeout=20,
    )
    assert not adb("shell", f"ls {SAVED}", check=False).startswith("/"), (
        "the download finished before the app was stopped"
    )
    # Plant leftover files while stopped to verify service-start cleanup runs
    # before recovery and never touches files/thumbnails.
    ensure_root()
    orphan_dir = f"{FILES_MEDIA}/orphan_job"
    leftover_direct = f"{FILES_DOWNLOADS}/vd_leftover.tmp"
    adb(
        "shell",
        f"mkdir -p {shlex.quote(orphan_dir)} && "
        f"printf 'orphan' > {shlex.quote(orphan_dir)}/media.mp4.part && "
        f"mkdir -p {shlex.quote(FILES_DOWNLOADS)} && "
        f"printf 'leftover' > {shlex.quote(leftover_direct)}",
    )
    assert adb("shell", f"test -f {shlex.quote(kept_thumb)} && echo yes", check=False).strip() == "yes"
    reopen()
    wait_for(
        "the interrupted download finishes after reopen without a tap",
        lambda: expected in adb("shell", f"sha256sum {SAVED}", check=False),
    )
    wait_for(
        "the resumed download is announced",
        lambda: "Saved to Downloads" in notifications(),
        timeout=20,
    )
    assert not list_dir(orphan_dir) and adb(
        "shell", f"test -d {shlex.quote(orphan_dir)} && echo yes", check=False
    ).strip() != "yes", f"orphan folder survived service start: {orphan_dir}"
    assert adb(
        "shell", f"test -e {shlex.quote(leftover_direct)} && echo yes", check=False
    ).strip() != "yes", f"leftover direct file survived service start: {leftover_direct}"
    assert adb(
        "shell", f"test -f {shlex.quote(kept_thumb)} && echo yes", check=False
    ).strip() == "yes", f"thumbnail was deleted by cleanup: {kept_thumb}"
    resumed_row = wait_for_saved_row(
        folder,
        "the resumed download has a saved row",
        lambda row: row["id"] not in seen_ids and row["file_name"] == "smoke_clip.mp4",
    )
    assert_row_matches_file(resumed_row, folder)
    assert_no_download_leftovers("resumed direct download")
    remove_saved_row(resumed_row)
    print("ok: interrupted download continues and startup cleanup keeps thumbnails", flush=True)


def check_cache_clear(server, folder, expected):
    """Empties Android's cache mid-download for direct files and HLS."""
    base = f"http://10.0.2.2:{server.server_port}"
    seen_ids = {row["id"] for row in saved_rows(folder)}

    # Direct download: temp file lives in files/downloads, survives cache wipe.
    share(f"{base}/slow/smoke_clip.mp4?cache-direct")
    tap(wait_for("a slow direct video is offered for cache clear", open_picker))
    wait_for("direct download shows progress before cache clear", is_downloading)
    # The notification says 0% before the server has answered; the file is only
    # made after that.
    wait_for(
        "direct temp file is created in files/downloads",
        lambda: any("vd_" in p for p in list_dir(FILES_DOWNLOADS)),
    )
    assert not any("vd_" in p for p in list_dir(CACHE_DIR)), (
        f"direct temp file unexpectedly in cache: {list_dir(CACHE_DIR)}"
    )
    clear_cache()
    wait_for(
        "direct download finishes complete after cache clear",
        lambda: expected in adb("shell", f"sha256sum {SAVED}", check=False),
    )
    direct_row = wait_for_saved_row(
        folder,
        "cache-cleared direct download has a saved row",
        lambda r: r["id"] not in seen_ids and r["file_name"] == "smoke_clip.mp4",
    )
    assert_row_matches_file(direct_row, folder)
    assert_no_download_leftovers("cache-cleared direct download")
    seen_ids.add(direct_row["id"])
    remove_saved_row(direct_row)
    print("ok: direct download completes intact after emptying cache", flush=True)

    # HLS download: work dir & output live in files/downloads, survive cache wipe.
    share(f"{base}/slow/hls/clip.m3u8")
    tap(wait_for("an HLS stream is offered for cache clear", open_picker))
    wait_for("HLS download shows progress before cache clear", is_downloading)
    wait_for(
        "HLS temp files are created in files/downloads",
        lambda: any("hls_" in p for p in list_dir(FILES_DOWNLOADS)),
    )
    assert not any(
        "hls_" in p or "vd_hls_" in p for p in list_dir(CACHE_DIR)
    ), f"HLS temp files unexpectedly in cache: {list_dir(CACHE_DIR)}"
    clear_cache()
    found = saved_streams("clip*.ts", folder)
    assert found == [("audio", "aac", None), ("video", "h264", 720)], (
        f"wrong HLS streams after cache clear: {found}"
    )
    duration = media_duration(os.path.join(folder, "pulled"))
    assert 18.0 <= duration <= 22.0, f"incomplete HLS duration: {duration}s"
    hls_row = wait_for_saved_row(
        folder,
        "cache-cleared HLS download has a saved row",
        lambda r: r["id"] not in seen_ids and (r["file_name"] or "").endswith(".ts"),
    )
    assert_row_matches_file(hls_row, folder)
    assert_no_download_leftovers("cache-cleared HLS download")
    seen_ids.add(hls_row["id"])
    remove_saved_row(hls_row)
    print("ok: HLS download completes intact after emptying cache", flush=True)


def check_ytdlp(server, folder):
    base = f"http://10.0.2.2:{server.server_port}"
    video = [("audio", "aac", None), ("video", "h264", 720)]
    seen_ids = {row["id"] for row in saved_rows(folder)}

    share(f"{base}/watch.html")
    wait_for("yt-dlp finds the title", lambda: on_screen(TITLE))
    wait_for("quality screen offers Good and Sound", lambda: on_screen("Good") and on_screen("Sound"))
    tap_text("Good")
    found = saved_streams("Smoke*.mp4", folder)
    assert found == video, f"wrong streams: {found}"
    row = wait_for_saved_row(
        folder,
        "yt-dlp video has a saved history row",
        lambda r: r["id"] not in seen_ids
        and (r["file_name"] or "").endswith(".mp4")
        and r["thumbnail_path"],
    )
    assert_row_matches_file(row, folder)
    assert row["quality_label"] == "720p", f"wrong quality: {row}"
    assert row["duration_ms"] and 18000 <= row["duration_ms"] <= 22000, (
        f"unexpected duration_ms: {row}"
    )
    assert row["page_url"] == f"{base}/watch.html", f"wrong page_url: {row}"
    assert row["video_key"], f"missing video_key: {row}"
    assert_small_jpeg(row["thumbnail_path"], folder)
    assert_no_download_leftovers("yt-dlp video download")
    seen_ids.add(row["id"])
    remove_saved_row(row)
    print("ok: picture and sound are merged and recorded", flush=True)

    share(f"{base}/watch.html")
    tap_text("Sound")
    found = saved_streams("Smoke*.m4a", folder)
    assert found == [("audio", "aac", None)], f"wrong streams: {found}"
    audio_row = wait_for_saved_row(
        folder,
        "audio download has a saved history row",
        lambda r: r["id"] not in seen_ids and (r["file_name"] or "").endswith(".m4a"),
    )
    assert_row_matches_file(audio_row, folder)
    # The picture is added after the row is saved, and the service waits for it.
    wait_for(
        "the service has ended",
        lambda: "DownloadService"
        not in adb("shell", f"dumpsys activity services {PACKAGE}"),
    )
    audio_row = next(r for r in saved_rows(folder) if r["id"] == audio_row["id"])
    assert audio_row["thumbnail_path"] is None, (
        f"expected no thumbnail for audio without cover: {audio_row}"
    )
    assert_no_download_leftovers("yt-dlp audio download")
    seen_ids.add(audio_row["id"])
    remove_saved_row(audio_row)
    print("ok: only the sound is saved and recorded without a picture", flush=True)

    share(f"{base}/watchslow.html")
    tap_text("Good")
    wait_for("yt-dlp shows progress", is_downloading)
    assert list_dir(FILES_MEDIA), (
        f"yt-dlp download files not in files/media: {list_dir(FILES_MEDIA)}"
    )
    assert not list_dir(f"{CACHE_DIR}/media"), (
        f"yt-dlp download files unexpectedly in cache/media: {list_dir(f'{CACHE_DIR}/media')}"
    )
    clear_cache()
    close_app()
    assert is_downloading(), "yt-dlp was not running after the app was closed"
    found = saved_streams("Smoke*.mp4", folder)
    assert found == video, f"wrong streams: {found}"
    duration = media_duration(os.path.join(folder, "pulled"))
    assert 18.0 <= duration <= 22.0, f"incomplete yt-dlp duration: {duration}s"
    closed_row = wait_for_saved_row(
        folder,
        "yt-dlp download finished with app closed has a full history row",
        lambda r: r["id"] not in seen_ids
        and r["page_url"] == f"{base}/watchslow.html"
        and r["thumbnail_path"],
    )
    assert_row_matches_file(closed_row, folder)
    assert closed_row["title"] == TITLE, f"wrong title: {closed_row}"
    assert closed_row["quality_label"] == "720p", f"wrong quality: {closed_row}"
    assert closed_row["duration_ms"] and 18000 <= closed_row["duration_ms"] <= 22000, (
        f"unexpected duration_ms: {closed_row}"
    )
    assert closed_row["video_key"], f"missing video_key: {closed_row}"
    assert_small_jpeg(closed_row["thumbnail_path"], folder)
    assert_no_download_leftovers("cache-cleared yt-dlp download")
    remove_saved_row(closed_row)
    print("ok: yt-dlp finishes intact after emptying cache with app closed", flush=True)
    return closed_row["thumbnail_path"]


def check_preferred_quality(server, folder):
    """Remembers Good, after which shared links are not asked about.

    Runs last: the other checks answer the question that this one turns off.
    """
    url = f"http://10.0.2.2:{server.server_port}/watch.html"
    seen_ids = {row["id"] for row in saved_rows(folder)}

    def saved_in_good(how):
        found = saved_streams("Smoke*.mp4", folder)
        assert found == [("audio", "aac", None), ("video", "h264", 720)], (
            f"wrong streams {how}: {found}"
        )
        # The picture comes last; until then the service still needs the file.
        row = wait_for_saved_row(
            folder,
            f"a video {how} has a full history row",
            lambda r: r["id"] not in seen_ids and r["thumbnail_path"],
        )
        assert row["quality_label"] == "720p", f"wrong quality {how}: {row}"
        seen_ids.add(row["id"])
        return row

    share(url)
    wait_for("the quality screen is shown", lambda: on_screen("Good"))
    scroll_down()
    tap_text("Always use what I pick")
    tap_text("Good")
    row = saved_in_good("picked with Always use what I pick")

    share(url)
    wait_for(
        "a video that is already saved says so",
        lambda: on_screen("Already downloaded") and on_screen("Download again"),
    )
    assert not is_downloading(), "a video that is already saved is downloaded again"
    adb("shell", "input keyevent KEYCODE_BACK")

    # Without its file it downloads again. Nothing is tapped, so nothing was asked.
    remove_saved_row(row)
    share(url)
    remove_saved_row(saved_in_good("shared with Good preferred"))
    print("ok: with Good a shared link saves 720p without a question", flush=True)


def check_link(apk, link):
    adb("install", "-r", apk)
    adb("shell", f"pm grant {PACKAGE} android.permission.POST_NOTIFICATIONS")
    share(link)
    wait_for(
        "yt-dlp is done with the link",
        lambda: on_screen("Sound") or on_screen("Dismiss message")
        or on_screen("Scanning page"),
        timeout=240,
    )
    print(f"on screen: {[n[0] for n in nodes() if n[0]]}", flush=True)
    if not on_screen("360p ·"):
        # The names cover only some qualities; the others are behind this button.
        scroll_down()
        tap_text("All qualities", timeout=10)
        wait_for(
            "360p is in the full list",
            lambda: on_screen("360p ·") or scroll_down(),
            timeout=30,
        )
    tap_text("360p ·", timeout=10)
    wait_for(
        "the video is saved",
        lambda: "Saved to Downloads" in notifications(),
        timeout=400,
    )
    print(adb("shell", f"ls -l {DOWNLOADS}"), flush=True)


def assert_both_installed(when):
    packages = set(adb("shell", "pm list packages").splitlines())
    for pkg in (OLD_PACKAGE, PACKAGE):
        assert f"package:{pkg}" in packages, (
            f"expected {pkg} to be installed {when}"
        )
    print(f"ok: {OLD_PACKAGE} and {PACKAGE} are both installed {when}", flush=True)


def install_alongside_old(apk, old_apk):
    """Installs the released v1.0.1 APK first, then Matinee, keeping both."""
    adb("install", "-r", old_apk)
    assert adb("shell", f"pm path {OLD_PACKAGE}", check=False).startswith("package:"), (
        f"old app {OLD_PACKAGE} did not install"
    )
    adb("install", "-r", apk)
    assert_both_installed("after installing Matinee next to v1.0.1")


def assert_launcher_activity():
    resolved = (
        adb(
            "shell",
            "cmd package resolve-activity --brief "
            f"-a android.intent.action.MAIN -c android.intent.category.LAUNCHER {PACKAGE}",
        )
        .strip()
        .splitlines()
    )
    assert resolved and resolved[-1] == ACTIVITY, (
        f"expected launcher activity {ACTIVITY}, got {resolved}"
    )
    print(f"ok: launcher activity resolves to {ACTIVITY}", flush=True)


def assert_recent_apps_label():
    """Checks the task description set from MaterialApp(title: 'Matinee')."""
    dump = adb("shell", "dumpsys activity activities")
    task_match = None
    for block in re.split(r"(?=\n\s*\* Task\{)", dump):
        if ACTIVITY in block:
            task_match = block
            break
    assert task_match, f"task for {ACTIVITY} not found in dumpsys"
    td_lines = [
        line.strip()
        for line in task_match.splitlines()
        if "taskDescription" in line
    ]
    assert any(re.search(r'label\s*[:=]\s*"?Matinee"?', line) for line in td_lines), (
        f"expected recent apps label 'Matinee', got: {td_lines}"
    )
    print("ok: recent apps label is Matinee", flush=True)


def inspect_apk_info(apk_path):
    """Reads package, versionCode, versionName, and signing SHA-256 from an APK."""
    aapt2 = find_aapt2()
    badging_proc = subprocess.run(
        [aapt2, "dump", "badging", apk_path],
        capture_output=True,
        text=True,
        check=True,
    )
    badging = badging_proc.stdout
    pkg_match = re.search(r"^package:\s+name='([^']+)'", badging, re.MULTILINE)
    if not pkg_match:
        raise RuntimeError(f"Could not read package name from {apk_path}")
    vc_match = re.search(r"^package:[^\n]*\bversionCode='(\d+)'", badging, re.MULTILINE)
    if not vc_match:
        raise RuntimeError(f"Could not read versionCode from {apk_path}")
    vn_match = re.search(r"^package:[^\n]*\bversionName='([^']*)'", badging, re.MULTILINE)
    if not vn_match:
        raise RuntimeError(f"Could not read versionName from {apk_path}")

    apksigner = find_apksigner()
    cert_proc = subprocess.run(
        [apksigner, "verify", "--print-certs", apk_path],
        capture_output=True,
        text=True,
        timeout=120,
    )
    details = f"{cert_proc.stdout}\n{cert_proc.stderr}".strip()
    if cert_proc.returncode != 0:
        raise RuntimeError(f"apksigner verify failed for {apk_path}: {details}")
    digests = extract_cert_sha256_digests(cert_proc.stdout)
    if not digests:
        digests = extract_cert_sha256_digests(cert_proc.stderr)
    unique_digests = set(digests)
    if len(unique_digests) != 1:
        raise RuntimeError(
            f"Expected 1 distinct signer certificate in {apk_path}, "
            f"found {len(unique_digests)}:\n{details}"
        )

    return ApkInfo(
        package=pkg_match.group(1),
        version_code=int(vc_match.group(1)),
        version_name=vn_match.group(1),
        cert_sha256=digests[0],
    )


def parse_package_info(dumpsys_output):
    """Returns (version_code, first_install_time) parsed from dumpsys package."""
    vc_match = re.search(r"^\s*versionCode=(\d+)\b", dumpsys_output, re.MULTILINE)
    fi_match = re.search(r"^\s*firstInstallTime=(.+?)\s*$", dumpsys_output, re.MULTILINE)
    version_code = int(vc_match.group(1)) if vc_match else None
    first_install = fi_match.group(1) if fi_match else None
    return version_code, first_install


def decide_release_update(current, release, *, release_tag=None, no_release=False):
    """Decides whether to test updating from the latest published release."""
    label = release_tag or "latest release"
    if no_release or release is None:
        return False, "skipped release update check: no published release"
    if release.package != current.package:
        return (
            False,
            f"skipped release update check from {label}: "
            f"package id differs ({release.package} != {current.package})",
        )
    if release.cert_sha256 != current.cert_sha256:
        return (
            False,
            f"skipped release update check from {label}: "
            f"signing key differs ({release.cert_sha256} != {current.cert_sha256})",
        )
    return (
        True,
        f"updating from {label} "
        f"({release.package} v{release.version_name}, versionCode {release.version_code}) "
        f"to this build (v{current.version_name}, versionCode {current.version_code})",
    )


def validate_update_pair(current, newer):
    """Checks that newer can update current in-place with a higher versionCode."""
    assert newer.package == current.package, (
        f"update APK package mismatch: {newer.package!r} != {current.package!r}"
    )
    assert newer.version_code > current.version_code, (
        f"update APK versionCode must be higher than current: "
        f"{newer.version_code} <= {current.version_code}"
    )
    assert newer.cert_sha256 == current.cert_sha256, (
        f"update APK signing key mismatch: {newer.cert_sha256} != {current.cert_sha256}"
    )


def install_without_uninstall(
    apk_path,
    package,
    *,
    expected_version_code,
    require_higher_version=True,
    run_adb=adb_result,
    install=None,
):
    """Installs apk_path over an installed package and fails if uninstalled.

    With [install], that does the installing instead of adb.
    """
    before_dump = run_adb("shell", f"dumpsys package {package}", check=True).stdout
    before_vc, before_first_install = parse_package_info(before_dump)
    assert before_vc is not None and before_first_install is not None, (
        f"{package} is not installed before update"
    )

    if install:
        install()
    else:
        install_proc = run_adb("install", "-r", apk_path, check=False)
        combined = f"{install_proc.stdout or ''}\n{install_proc.stderr or ''}".strip()
        if install_proc.returncode != 0 or "Failure [" in combined:
            raise RuntimeError(
                f"in-place update failed for {apk_path} (no uninstall allowed): {combined}"
            )

    after_dump = run_adb("shell", f"dumpsys package {package}", check=True).stdout
    after_vc, after_first_install = parse_package_info(after_dump)
    assert after_vc is not None and after_first_install is not None, (
        f"{package} is missing after update"
    )
    assert after_first_install == before_first_install, (
        f"{package} firstInstallTime changed ({before_first_install!r} -> "
        f"{after_first_install!r}); app appears to have been uninstalled"
    )
    assert after_vc == expected_version_code, (
        f"expected {package} versionCode {expected_version_code} after update, "
        f"got {after_vc}"
    )
    if require_higher_version:
        assert after_vc > before_vc, (
            f"expected higher versionCode after update: {after_vc} <= {before_vc}"
        )
    return before_vc, after_vc


def save_direct_video(server, folder, expected, query, label, seen_ids=frozenset()):
    """Shares a direct video, downloads it, and returns its new history row."""

    def intact_copies():
        # A second copy gets another name, such as "smoke_clip (1).mp4".
        return adb(
            "shell", f"sha256sum {DOWNLOADS}/smoke_clip*.mp4", check=False
        ).count(expected)

    copies = intact_copies()
    share(f"http://10.0.2.2:{server.server_port}/smoke_clip.mp4?{query}")
    tap(wait_for(f"a video is offered {label}", open_picker))
    # Before the first download there may be no database to read yet.
    wait_for(f"the video {label} is saved intact", lambda: intact_copies() > copies)
    row = wait_for_saved_row(
        folder,
        f"the video {label} has a saved history row",
        lambda r: r["id"] not in seen_ids
        and (r["file_name"] or "").startswith("smoke_clip"),
    )
    assert_row_matches_file(row, folder)
    return row


def assert_history_survived(pre_row, folder, expected):
    """Checks that the row and file of [pre_row] are still as they were."""
    post_row = next(
        (r for r in saved_rows(folder) if r["id"] == pre_row["id"]),
        None,
    )
    assert post_row is not None, f"history row {pre_row['id']} missing after update"
    preserved_fields = (
        "state",
        "file_uri",
        "file_name",
        "size_bytes",
        "page_url",
        "video_key",
        "finished_at_ms",
        "title",
        "quality_label",
        "duration_ms",
        "thumbnail_path",
    )
    for field in preserved_fields:
        assert post_row[field] == pre_row[field], (
            f"history row field {field} changed after update: "
            f"{pre_row[field]!r} -> {post_row[field]!r}"
        )
    assert_row_matches_file(post_row, folder)
    saved_path = f"{DOWNLOADS}/{post_row['file_name']}"
    assert expected in adb("shell", f"sha256sum {shlex.quote(saved_path)}", check=False), (
        f"saved file changed or missing after update: {saved_path}"
    )


def update_and_check_history(
    server,
    folder,
    new_apk,
    expected,
    *,
    seen_ids=frozenset(),
    expected_version_code,
    require_higher_version,
    install=None,
):
    """Installs new_apk over the installed app and checks that history survives."""
    pre_row = save_direct_video(
        server, folder, expected, "before-update", "before the update", seen_ids
    )
    versions = install_without_uninstall(
        new_apk,
        PACKAGE,
        expected_version_code=expected_version_code,
        require_higher_version=require_higher_version,
        install=install,
    )
    reopen()
    wait_for("the updated app opens", on_opening_screen)
    # The screen can show before the database is opened and upgraded. A new
    # download needs the database, so the old row is checked after one.
    new_row = save_direct_video(
        server,
        folder,
        expected,
        "after-update",
        "after the update",
        {*seen_ids, pre_row["id"]},
    )
    assert_history_survived(pre_row, folder, expected)
    remove_saved_row(new_row)
    remove_saved_row(pre_row)
    return versions


def check_release_update(server, folder, current_apk, latest_release_meta_path, expected):
    """Updates from the latest release to current_apk when id and key match.

    Only here do the two builds have different code, so only this check can
    catch a database upgrade that loses the history. The release is used through
    its own screens: when those differ from this build's, save_direct_video has
    to know both.
    """
    with open(latest_release_meta_path, encoding="utf-8") as handle:
        meta = json.load(handle)

    current_info = inspect_apk_info(current_apk)
    if meta.get("no_release", False):
        should_run, reason = decide_release_update(
            current_info, None, no_release=True
        )
        print(reason, flush=True)
        return should_run

    release_tag = meta.get("tag_name")
    release_apk = meta.get("x86_64_apk")
    if not release_apk or not os.path.isfile(release_apk):
        raise RuntimeError(f"latest release APK missing: {release_apk!r}")

    release_info = inspect_apk_info(release_apk)
    should_run, reason = decide_release_update(
        current_info, release_info, release_tag=release_tag
    )
    print(reason, flush=True)
    if not should_run:
        return False

    adb("install", "-r", release_apk)
    adb("shell", f"pm grant {PACKAGE} android.permission.POST_NOTIFICATIONS", check=False)
    before_vc, after_vc = update_and_check_history(
        server,
        folder,
        current_apk,
        expected,
        expected_version_code=current_info.version_code,
        require_higher_version=False,
    )
    # The checks that follow need an app without history.
    adb("uninstall", PACKAGE)
    print(
        f"ok: updated in-place from {release_tag or 'latest release'} "
        f"(versionCode {before_vc}) to this build (versionCode {after_vc}) "
        "without uninstall; history row and file survived",
        flush=True,
    )
    return True


class GitHubStandIn(http.server.BaseHTTPRequestHandler):
    """Answers as api.github.com and github.com do about one release.

    Sends half of the APK, and the rest once `go_on` is set: the screen can only
    be read when nothing on it moves.
    """

    def do_GET(self):
        server = self.server
        host = self.headers.get("Host", "")
        server.asked.append((host, self.path, dict(self.headers)))
        name = "app-x86_64-release.apk"
        apk_path = f"/{REPOSITORY}/releases/download/v{server.version}/{name}"
        if (host, self.path) == ("github.com", apk_path):
            half = len(server.apk) // 2
            self._start("application/vnd.android.package-archive", len(server.apk))
            try:
                self.wfile.write(server.apk[:half])
                server.go_on.wait(timeout=120)
                self.wfile.write(server.apk[half:])
            except OSError:
                pass  # The app stopped the download.
        elif (host, self.path) == (
            "api.github.com",
            f"/repos/{REPOSITORY}/releases/latest",
        ):
            release = {
                "tag_name": f"v{server.version}",
                "assets": [
                    {
                        "name": name,
                        "size": len(server.apk),
                        "digest": f"sha256:{hashlib.sha256(server.apk).hexdigest()}",
                        "browser_download_url": f"https://github.com{apk_path}",
                    }
                ],
            }
            body = json.dumps(release).encode()
            self._start("application/json; charset=utf-8", len(body))
            self.wfile.write(body)
        else:
            self.send_error(404)

    def _start(self, content_type, length):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(length))
        self.end_headers()

    def log_message(self, *args):
        pass


class GitHubStandInServer(http.server.ThreadingHTTPServer):
    """Writes down who connects, and why a secure connection was refused.

    Each connection is secured in its own thread: one that stays silent must not
    keep the others waiting.
    """

    def __init__(self, context, apk, version):
        super().__init__(("127.0.0.1", 0), GitHubStandIn)
        self.context, self.apk, self.version = context, apk, version
        self.asked, self.connected, self.refused = [], [], []
        self.go_on = threading.Event()

    def finish_request(self, request, client_address):
        self.connected.append(client_address)
        request.settimeout(30)
        try:
            secure = self.context.wrap_socket(request, server_side=True)
        except OSError as error:
            self.refused.append(repr(error))
            return
        with secure:
            secure.settimeout(None)
            super().finish_request(secure, client_address)


def make_github_certificate(folder):
    """Makes a certificate for GitHub's names, and the authority that signs it."""
    config = os.path.join(folder, "github.cnf")
    with open(config, "w", encoding="utf-8") as handle:
        handle.write(
            "[req]\ndistinguished_name=dn\n[dn]\n"
            "[ca]\nbasicConstraints=critical,CA:TRUE\nsubjectKeyIdentifier=hash\n"
            "keyUsage=critical,keyCertSign\n"
            "[site]\nbasicConstraints=critical,CA:FALSE\n"
            "authorityKeyIdentifier=keyid\nextendedKeyUsage=serverAuth\n"
            "subjectAltName=DNS:api.github.com,DNS:github.com\n"
        )
    authority, site = (os.path.join(folder, name) for name in ("ca.pem", "site.pem"))
    make = [
        "openssl", "req", "-x509", "-config", config, "-days", "2", "-nodes",
        "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
    ]
    for arguments in (
        ["-extensions", "ca", "-subj", "/CN=Matinee smoke test",
         "-keyout", f"{authority}.key", "-out", authority],
        ["-extensions", "site", "-subj", "/CN=api.github.com",
         "-CA", authority, "-CAkey", f"{authority}.key",
         "-keyout", f"{site}.key", "-out", site],
    ):
        subprocess.run([*make, *arguments], check=True, capture_output=True)
    return authority, site


def serve_as_github(folder, apk_path, version):
    """Starts a [GitHubStandIn] here; returns it and its certificate authority."""
    authority, site = make_github_certificate(folder)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(site, f"{site}.key")
    with open(apk_path, "rb") as handle:
        server = GitHubStandInServer(context, handle.read(), version)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, authority


# Apps get their view of the file system from zygote, so that is where the
# certificates are replaced. Android 14 moved them; Dart reads either place.
TRUST_SCRIPT = """set -e
real=/apex/com.android.conscrypt/cacerts
[ -d $real ] || real=/system/etc/security/cacerts
rm -rf STORE && mkdir STORE
cp $real/* STORE/
for name in NAMES; do cp AUTHORITY STORE/$name.0; done
chown -R root:root STORE && chmod 755 STORE && chmod 644 STORE/*
chcon -R $(ls -Zd $real | cut -d' ' -f1) STORE
for place in /system/etc/security/cacerts /apex/com.android.conscrypt/cacerts; do
  if [ -d $place ]; then
    nsenter --mount=/proc/$(pidof zygote64)/ns/mnt -- mount -o bind STORE $place
  fi
done
"""


def explain_github_stand_in(folder, server, uid, names):
    """Prints what tells a wrong setup of the stand-in from a wrong app."""
    print(f"asked of the stand-in for GitHub: {server.asked}", flush=True)
    print(f"connected to it: {server.connected}, refused: {server.refused}", flush=True)
    store = "/apex/com.android.conscrypt/cacerts"
    url = f"https://api.github.com/repos/{REPOSITORY}/releases/latest"
    for what, command in (
        ("rules", "iptables -w -t nat -L OUTPUT -v -n -x"),
        ("clock", "date -u"),
        (
            "certificates the app sees",
            f"cd /proc/$(pidof {PACKAGE})/root{store} && ls | wc -l && "
            f"ls -lZ {' '.join(f'{name}.0' for name in names)}",
        ),
        (
            "the same request from the shell as the app's user",
            "nsenter --mount=/proc/$(pidof zygote64)/ns/mnt -- "
            f"su {uid} curl -sSv -m 20 --capath {store} {url}",
        ),
    ):
        result = adb_result("shell", f"{command} 2>&1", check=False)
        print(f"--- {what}\n{result.stdout[-3000:]}", flush=True)
    print(f"runner clock: {time.strftime('%c', time.gmtime())}", flush=True)
    print(f"connected by now: {server.connected}, refused: {server.refused}", flush=True)
    settings = query_rows(folder, "SELECT * FROM settings WHERE name LIKE 'app_update%'")
    print(f"stored by the app: {settings}", flush=True)


@contextlib.contextmanager
def github_replaced(folder, apk_path, version):
    """Sends the app's HTTPS requests to a [GitHubStandIn] on this machine.

    The app itself is not changed: it asks for GitHub's own addresses, and the
    emulator leads its connections here and trusts the certificate.
    """
    ensure_root()
    server, authority = serve_as_github(folder, apk_path, version)
    store, remote_authority, script = (
        f"/data/local/tmp/smoke-{name}" for name in ("cacerts", "ca.pem", "trust.sh")
    )
    names = [
        subprocess.run(
            ["openssl", "x509", "-noout", option, "-in", authority],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
        for option in ("-subject_hash_old", "-subject_hash")
    ]
    local_script = os.path.join(folder, "trust.sh")
    with open(local_script, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(
            TRUST_SCRIPT.replace("STORE", store)
            .replace("NAMES", " ".join(names))
            .replace("AUTHORITY", remote_authority)
        )
    uid = adb("shell", f"stat -c %u /data/data/{PACKAGE}").strip()
    rule = (
        f"OUTPUT -p tcp --dport 443 -m owner --uid-owner {uid} "
        f"-j DNAT --to-destination 10.0.2.2:{server.server_port}"
    )
    try:
        adb("push", authority, remote_authority)
        adb("push", local_script, script)
        adb("shell", f"sh {script}")
        adb("shell", f"iptables -w -t nat -I {rule}")
        yield server
    except BaseException:
        explain_github_stand_in(folder, server, uid, names)
        raise
    finally:
        server.go_on.set()
        server.shutdown()
        adb("shell", f"iptables -w -t nat -D {rule}", check=False)
        for place in (
            "/system/etc/security/cacerts",
            "/apex/com.android.conscrypt/cacerts",
        ):
            adb(
                "shell",
                "nsenter --mount=/proc/$(pidof zygote64)/ns/mnt -- "
                f"umount {place}",
                check=False,
            )


def button(text):
    """Returns the button called exactly [text]; Android may write it twice."""
    return next(
        (
            n
            for n in nodes()
            if re.fullmatch(rf"(?i){re.escape(text)}( {re.escape(text)})?", n[0])
            and n[1][0] < n[1][2]
        ),
        None,
    )


def update_itself(folder, update_apk, current_info, update_info):
    """Has the app find update_apk, download it, and install it over itself."""
    version = update_info.version_name
    assert [int(n) for n in version.split(".")] > [
        int(n) for n in current_info.version_name.split(".")
    ], f"{version} is not newer than {current_info.version_name}"

    with github_replaced(folder, update_apk, version) as github:
        print(
            "in place of GitHub: a local HTTPS server that answers for "
            f"api.github.com and github.com with release v{version}, whose APK is "
            f"{os.path.basename(update_apk)}",
            flush=True,
        )
        adb("shell", f"am force-stop {PACKAGE}")
        forget_update_check(folder)
        reopen()
        wait_for(
            "the app finds the newer version by itself",
            lambda: on_screen(f"Matinee {version} is ready"),
        )
        _, _, headers = github.asked[0]
        told = {name.lower() for name in headers}
        assert told <= {"host", "user-agent", "accept", "accept-encoding", "content-length"}, (
            f"the check tells more than it has to: {headers}"
        )

        tap(wait_for("Download is offered", lambda: button("Download")))
        wait_for(
            "Download shows the progress",
            lambda: next(
                (
                    n
                    for n in nodes()
                    if re.search(rf"Downloading {re.escape(version)}, \d+%", n[0])
                ),
                None,
            ),
        )
        github.go_on.set()
        wait_for("Install is offered", lambda: button("Install"))
        assert list_dir(FILES_UPDATES) == [f"{FILES_UPDATES}/matinee-{version}.apk"], (
            f"unexpected files of the update: {list_dir(FILES_UPDATES)}"
        )
        in_downloads = adb("shell", f"find {ROOT_DOWNLOADS} -name '*.apk*'")
        assert not in_downloads.strip(), f"APK in Download: {in_downloads}"

        def ask_to_install():
            tap(wait_for("Install can be tapped", lambda: button("Install")))
            wait_for(
                "Android wants permission for installs from Matinee",
                lambda: "com.android.settings" in focused_app(),
                timeout=30,
            )

        ask_to_install()
        adb("shell", "input keyevent KEYCODE_BACK")
        wait_for(
            "without the permission Install stays",
            lambda: PACKAGE in focused_app() and button("Install"),
        )

        ask_to_install()
        tap(
            wait_for(
                "the permission can be given",
                lambda: on_screen("Allow from this source"),
            )
        )
        wait_for(
            "the permission is given",
            lambda: "REQUEST_INSTALL_PACKAGES: allow"
            in adb("shell", f"appops get {PACKAGE} REQUEST_INSTALL_PACKAGES"),
            timeout=20,
        )
        alive = adb("shell", f"pidof {PACKAGE}", check=False).strip()
        print(f"Android {'kept' if alive else 'closed'} the app meanwhile", flush=True)
        adb("shell", "input keyevent KEYCODE_BACK")

        def installer_is_open():
            front = focused_app()
            if "packageinstaller" in front:
                return True
            # An app that Android closed has to be asked again.
            if PACKAGE not in front:
                reopen()
            elif install := button("Install"):
                tap(install)
            return False

        wait_for("Android's installer opens", installer_is_open)
        tap(wait_for("the installer offers to update", lambda: button("Update")))
        wait_for(
            "the newer version is installed",
            lambda: parse_package_info(adb("shell", f"dumpsys package {PACKAGE}"))[0]
            == update_info.version_code,
            timeout=120,
        )


def check_update_install(
    server,
    folder,
    current_apk,
    update_apk,
    expected,
    kept_thumb=None,
):
    """Lets the app update itself to update_apk, and verifies data survives."""
    current_info = inspect_apk_info(current_apk)
    update_info = inspect_apk_info(update_apk)
    validate_update_pair(current_info, update_info)

    if kept_thumb:
        assert adb(
            "shell", f"test -f {shlex.quote(kept_thumb)} && echo yes", check=False
        ).strip() == "yes", f"thumbnail missing before update: {kept_thumb}"

    before_vc, after_vc = update_and_check_history(
        server,
        folder,
        update_apk,
        expected,
        seen_ids={row["id"] for row in saved_rows(folder)},
        expected_version_code=update_info.version_code,
        require_higher_version=True,
        install=lambda: update_itself(folder, update_apk, current_info, update_info),
    )
    assert not list_dir(FILES_UPDATES), (
        f"the installed APK is still there: {list_dir(FILES_UPDATES)}"
    )

    if kept_thumb:
        assert adb(
            "shell", f"test -f {shlex.quote(kept_thumb)} && echo yes", check=False
        ).strip() == "yes", f"thumbnail missing after update: {kept_thumb}"

    print(
        f"ok: the app updated itself from versionCode {before_vc} to {after_vc} "
        "without uninstall; history row and file survived",
        flush=True,
    )


def engine_is_prepared():
    """Returns True once yt-dlp, Python and FFmpeg have all finished unpacking."""
    ensure_root()
    script = (
        f"test -f {shlex.quote(NO_BACKUP_ENGINE + '/yt-dlp/yt-dlp/__main__.py')} "
        f"&& grep -q pythonLibVersion {shlex.quote(ENGINE_PREFS)} 2>/dev/null "
        f"&& grep -q ffmpegLibVersion {shlex.quote(ENGINE_PREFS)} 2>/dev/null "
        "&& echo ready"
    )
    return adb("shell", script, check=False).strip() == "ready"


def freeze_while_engine_prepares():
    """Opens the app and stops its process halfway through preparing the engine.

    Returns the process id. While it is stopped the engine cannot finish, so what
    follows does not race with it; the caller ends the process or lets it go on.
    """
    ensure_root()
    opened_at = adb("shell", "date +%s.%3N").strip()
    reopen()
    # Android writes this event once the first screen is drawn. A screen that
    # waited for the engine would be drawn only after the engine is done.
    drawn = (
        f"logcat -d -b events -T {opened_at} "
        f"| grep wm_activity_launch_time | grep -qF {shlex.quote(ACTIVITY)}"
    )
    poll = (
        "i=0; "
        f"until [ -d {shlex.quote(NO_BACKUP_ENGINE)} ] && {drawn}; do "
        "[ $i -lt 300 ] || { echo NOT_STARTED; exit 0; }; "
        "sleep 0.1; i=$((i + 1)); "
        "done; "
        f"pid=$(pidof {PACKAGE}); kill -STOP $pid; "
        f"if grep -q ffmpegLibVersion {shlex.quote(ENGINE_PREFS)} 2>/dev/null; then "
        "kill -CONT $pid; echo ALREADY_DONE; "
        "else "
        "echo IN_PROGRESS $pid; "
        "fi"
    )
    state, _, pid = adb("shell", poll).strip().partition(" ")
    assert state == "IN_PROGRESS" and pid.isdigit(), (
        f"expected a drawn screen with the engine still preparing, got {state!r} {pid!r}"
    )
    print("ok: first screen is drawn while the video engine is still preparing", flush=True)
    return pid


def share_while_engine_prepares(url):
    """Opens a freshly cleared app and shares [url] while the engine is still unpacking."""
    ensure_root()
    adb("shell", "input keyevent KEYCODE_HOME")
    adb("shell", f"am force-stop {PACKAGE}")
    adb("shell", f"pm clear {PACKAGE}")
    adb("shell", f"pm grant {PACKAGE} android.permission.POST_NOTIFICATIONS")
    assert not list_dir(NO_BACKUP_ENGINE), (
        f"engine files survived pm clear: {list_dir(NO_BACKUP_ENGINE)}"
    )
    time.sleep(1.5)
    pid = freeze_while_engine_prepares()
    adb(
        "shell",
        "am start -f 0x18000000 -a android.intent.action.SEND -t text/plain "
        f"--es android.intent.extra.TEXT {shlex.quote(url)} -n {ACTIVITY}",
    )
    adb("shell", f"kill -CONT {pid}")
    print("ok: shared link while video engine was still preparing", flush=True)


def check_engine_prepare(server):
    """Checks that the engine is prepared on open, also after a kill, and sharing mid-prepare."""
    base = f"http://10.0.2.2:{server.server_port}"
    ensure_root()
    assert not list_dir(NO_BACKUP_ENGINE), (
        f"engine already unpacked before first launch: {list_dir(NO_BACKUP_ENGINE)}"
    )
    adb("shell", f"kill -9 {freeze_while_engine_prepares()}")
    wait_for(
        "app is killed while the video engine is preparing",
        lambda: not adb("shell", f"pidof {PACKAGE}", check=False).strip(),
        timeout=20,
    )
    assert not engine_is_prepared(), "engine was complete before the app was killed"
    reopen()
    wait_for(
        "first screen opens after the kill",
        lambda: on_screen("Save your first video"),
    )
    wait_for(
        "video engine finishes preparing in background",
        engine_is_prepared,
        timeout=60,
    )

    share_while_engine_prepares(f"{base}/watch.html")
    wait_for(
        "link shared during prepare shows title",
        lambda: on_screen(TITLE),
        timeout=90,
    )
    wait_for(
        "link shared during prepare shows qualities",
        lambda: on_screen("Good"),
        timeout=30,
    )
    adb("shell", "input keyevent KEYCODE_BACK")
    adb("shell", f"am force-stop {PACKAGE}")
    wait_for(
        "app stops before cold-start share checks",
        lambda: not adb("shell", f"pidof {PACKAGE}", check=False).strip(),
        timeout=20,
    )
    print(
        "ok: video engine prepares in background and reads links shared mid-prepare",
        flush=True,
    )


def check_play(newest_row):
    """Plays the large picture on the Videos tab, which shows [newest_row]."""
    tap(wait_for("Videos tab is shown", lambda: on_screen("Videos")))
    # Texts of the Browser tab have the word "play" in them too.
    play_button = wait_for(
        "Play button is shown on Home",
        lambda: next((n for n in nodes() if n[0] == "Play"), None),
    )
    assert on_screen("Just saved") or on_screen("Latest"), (
        "Home hero card missing Just saved/Latest label"
    )
    print("ok: Videos tab shows saved video hero card with Play", flush=True)

    video_apps = video_app_packages(newest_row["file_uri"])
    print(f"apps that open a video here: {sorted(video_apps)}", flush=True)
    pid = adb("shell", f"pidof {PACKAGE}", check=False).strip()
    tap(play_button)
    if video_apps:
        opened = wait_for(
            "Play opens the video in another app",
            lambda: opened_video_app(window_focus(), video_apps),
            timeout=20,
        )
        print(f"ok: Play opened {opened}", flush=True)
    else:
        wait_for(
            "Play says that no app can play the file",
            lambda: on_screen("No app on this phone can play this file."),
            timeout=20,
        )
    assert pid and adb("shell", f"pidof {PACKAGE}", check=False).strip() == pid, (
        "Matinee did not survive Play"
    )
    if video_apps:
        reopen()
        wait_for("returned to Matinee Videos tab", lambda: on_screen("Play"), timeout=20)


def remove_failed_card():
    """Removes the one failed card from Videos. Open leaves it there."""
    tap(wait_for("Videos tab is shown", lambda: on_screen("Videos")))
    tap(wait_for("Remove button on failed card", lambda: on_screen("Remove")))
    wait_for(
        "removing the failed card returns to the Videos poster",
        lambda: on_screen("Save your first video"),
    )


def check_sharing_and_saving(server, folder, clip_size, expected):
    """Shares links into the app and saves the same direct video twice."""
    share("Look https://example.com/?cold-start")
    wait_for(
        "a share that launches the app stays on Videos as a failed card",
        lambda: on_screen("example.com/?cold-start")
        and on_screen("Open")
        and not on_screen("Go"),
    )
    assert_recent_apps_label()
    tap(wait_for("Open button on failed card", lambda: on_screen("Open")))
    wait_for(
        "tapping Open opens the link in Browser",
        lambda: on_screen("example.com/?cold-start") and on_screen("Go"),
    )

    def sites():
        return [row["url"] for row in query_rows(folder, "SELECT url FROM sites")]

    wait_for(
        "the visited site is stored",
        lambda: sites() == ["https://example.com/?cold-start"],
        timeout=30,
    )
    remove_failed_card()

    share("Look https://example.com/while-running")
    wait_for(
        "a share while running shows a failed card on Videos",
        lambda: on_screen("example.com/while-running")
        and on_screen("Open")
        and not on_screen("Go"),
    )
    assert_single_instance()
    # The failed card must survive killing and reopening the app.
    kill_in_background()
    reopen()
    wait_for(
        "the failed card stays after restarting the app",
        lambda: on_screen("example.com/while-running") and on_screen("Open"),
    )
    assert on_screen("Videos") and on_screen("Browser") and on_screen("Paste"), (
        f"missing Videos tab chrome: {nodes()}"
    )
    remove_failed_card()
    assert not on_screen("example.com/while-running"), (
        f"removed card still shown: {nodes()}"
    )
    print("ok: failed card stays after restart until removed", flush=True)

    # Opening the second failed page via Open still rejects failed pages from sites.
    share("Look https://example.com/while-running")
    tap(wait_for("Open button on failed card", lambda: on_screen("Open")))
    wait_for(
        "a page that failed says so",
        lambda: on_screen("This page didn’t load.") and on_screen("Retry"),
        timeout=30,
    )
    assert sites() == ["https://example.com/?cold-start"], (
        f"a failed page was stored as visited: {sites()}"
    )

    kill_in_background()
    reopen()
    # The card opened above is still there.
    remove_failed_card()
    assert not on_screen("example.com/while-running"), (
        f"replayed old share: {nodes()}"
    )
    print("ok: reopening shows Videos tab and does not replay an old share", flush=True)

    # Sharing text with no link shows the approved message and adds no card.
    share("just some text with no link")
    wait_for(
        "share with no link says so",
        lambda: on_screen("No link in what you shared"),
    )
    assert on_screen("Save your first video"), (
        f"share with no link added a card: {nodes()}"
    )
    print("ok: share with no link shows the approved message", flush=True)

    # Invalid link typed into the link box shows the approved error message.
    link_box = wait_for(
        "the link box is shown",
        find_edit_text,
    )
    tap(link_box)
    time.sleep(0.5)
    adb("shell", "input text not-a-link")
    adb("shell", "input keyevent KEYCODE_ENTER")
    wait_for(
        "invalid link error is shown",
        lambda: on_screen("That’s not a link"),
    )
    if "mInputShown=true" in adb("shell", "dumpsys input_method", check=False):
        adb("shell", "input keyevent KEYCODE_BACK")
    print("ok: link box rejects invalid text with the approved message", flush=True)

    # Opening Browser loads on demand on the Matinee start page with recent sites,
    # and phone Back returns to Videos.
    tap(wait_for("Browser tab is shown", lambda: on_screen("Browser")))
    wait_for(
        "Browser tab opens on Matinee start page",
        lambda: on_screen("Find a video on the web") and on_screen("Go"),
    )
    wait_for(
        "previously visited site is persisted on start page",
        lambda: on_screen("example.com"),
    )
    adb("shell", "input keyevent KEYCODE_BACK")
    wait_for(
        "phone Back returns from Browser root to Videos",
        lambda: on_screen("Save your first video"),
    )
    print("ok: Browser opens on Matinee start page with recent sites and Back returns to Videos", flush=True)

    kill_in_background()
    share("Look https://example.com/after-kill")
    wait_for(
        "a share after the app was killed shows a failed card",
        lambda: on_screen("example.com/after-kill") and on_screen("Open"),
    )
    assert_single_instance()
    tap(wait_for("Open button on after-kill card", lambda: on_screen("Open")))
    wait_for(
        "tapping Open after kill opens the link",
        lambda: on_screen("example.com/after-kill") and on_screen("Go"),
    )
    # check_leaving_browser_stops_media expects the poster on Videos.
    remove_failed_card()
    tap(wait_for("Browser tab is shown again", lambda: on_screen("Browser")))
    check_leaving_browser_stops_media(folder)

    # 10.0.2.2 is the host machine as seen from the emulator.
    direct_url = f"http://10.0.2.2:{server.server_port}/smoke_clip.mp4"
    share(direct_url)
    tap(wait_for("the shared video is offered", open_picker))

    wait_for(
        "the video is saved intact to Download/Matinee",
        lambda: expected
        in adb("shell", f"sha256sum {SAVED}", check=False),
    )
    assert_single_instance()
    first_row = wait_for_saved_row(
        folder,
        "the first direct video has a saved history row",
        lambda r: r["file_name"] == "smoke_clip.mp4",
    )
    assert_row_matches_file(first_row, folder)
    assert first_row["page_url"] == direct_url, f"wrong page_url: {first_row}"
    assert first_row["video_key"] == direct_url, f"wrong video_key: {first_row}"
    assert first_row["duration_ms"] is None, f"expected null duration: {first_row}"
    assert first_row["quality_label"] is None, f"expected null quality: {first_row}"
    print("ok: direct video saved in Download/Matinee with identity and page URL", flush=True)

    # Download the same filename again without deleting the first one to
    # prove Android's renamed file name is written into the history row.
    share(f"{direct_url}?copy=2")
    tap(wait_for("the duplicate video is offered", open_picker))
    renamed_row = wait_for_saved_row(
        folder,
        "the duplicate download stores Android's changed name",
        lambda r: r["id"] != first_row["id"]
        and (r["file_name"] or "").startswith("smoke_clip")
        and r["file_name"] != "smoke_clip.mp4",
    )
    assert_row_matches_file(renamed_row, folder)
    assert renamed_row["size_bytes"] == clip_size, f"wrong duplicate size: {renamed_row}"
    assert renamed_row["file_uri"] != first_row["file_uri"], (
        f"duplicate reused first URI: {renamed_row}"
    )
    print(f"ok: duplicate saved as {renamed_row['file_name']}", flush=True)

    check_play(renamed_row)
    check_share_delete_and_missing(folder, first_row, renamed_row)


def check_share_delete_and_missing(folder, first_row, renamed_row):
    """Checks Share, rename sync, external delete -> File missing, and Delete."""
    pid = adb("shell", f"pidof {PACKAGE}", check=False).strip()

    # 1. Share opens Android's share sheet with the file.
    tap(wait_for("Share button is shown on Home", lambda: on_screen("Share")))
    def chooser_open():
        focus = window_focus()
        return (
            "Chooser" in focus
            or "intentresolver" in focus
            or "ResolverActivity" in focus
        )

    wait_for("Share opens Android chooser", chooser_open, timeout=20)
    print("ok: Share opened Android chooser", flush=True)
    adb("shell", "input keyevent KEYCODE_BACK")
    wait_for("returned to Matinee after Share", lambda: on_screen("Play"), timeout=20)
    assert pid and adb("shell", f"pidof {PACKAGE}", check=False).strip() == pid, (
        "Matinee did not survive Share"
    )

    # 2. Rename and move the newest file through MediaStore on the same storage
    # (as a file manager does); Android 11+ keeps the URI, so Matinee must still
    # find the file and read the new display name back.
    new_name = "renamed_smoke.mp4"
    new_path = f"/sdcard/Movies/{new_name}"
    row_id = renamed_row["file_uri"].rsplit("/", 1)[-1]
    adb(
        "shell",
        f"content update --uri content://media/external/file/{row_id} "
        f"--bind _display_name:s:{shlex.quote(new_name)} "
        "--bind relative_path:s:Movies/",
    )
    wait_for(
        "renamed file is moved on disk",
        lambda: adb(
            "shell", f"test -f {shlex.quote(new_path)} && echo yes", check=False
        ).strip()
        == "yes",
        timeout=15,
    )
    adb("shell", "input keyevent KEYCODE_HOME")
    reopen()
    wait_for_saved_row(
        folder,
        "renamed file name is read again from Android",
        lambda r: r["id"] == renamed_row["id"] and r["file_name"] == new_name,
        timeout=25,
    )
    wait_for("moved file is still playable", lambda: on_screen("Play"))
    assert not on_screen("File missing"), "a moved file is shown as missing"
    print(f"ok: moved file synced as {new_name}", flush=True)

    # 3. Delete newest file outside the app -> shows File missing, never leaves
    # list by itself, and promotes first_row to the hero card.
    adb("shell", f"rm -f {shlex.quote(new_path)}")
    adb("shell", "input keyevent KEYCODE_HOME")
    reopen()
    missing_node = wait_for(
        "File missing appears for removed newest file",
        lambda: on_screen("File missing"),
        timeout=25,
    )
    assert wait_for("Play stays visible for promoted hero video", lambda: on_screen("Play")), (
        "Existing video was not promoted to the hero card"
    )
    still_there = query_rows(
        folder,
        f"SELECT id FROM downloads WHERE id = {renamed_row['id']!r}",
    )
    assert len(still_there) == 1, "missing file row left the list by itself"
    print("ok: missing newest file shows File missing and promotes older video", flush=True)

    # 4. Tap File missing -> offers Download again and Remove from list.
    tap(missing_node)
    wait_for("Download again option is shown", lambda: on_screen("Download again"))
    remove_btn = wait_for(
        "Remove from list option is shown",
        lambda: on_screen("Remove from list"),
    )
    tap(remove_btn)
    wait_for(
        "Remove from list deletes only the row",
        lambda: not query_rows(
            folder,
            f"SELECT id FROM downloads WHERE id = {renamed_row['id']!r}",
        ),
        timeout=20,
    )
    print("ok: Remove from list cleared missing row", flush=True)

    # 5. Delete via More asks first, Keep it preserves file+row, Delete removes both.
    tap(wait_for("More button is shown on hero", lambda: on_screen("More")))
    wait_for("Delete menu item is shown", lambda: on_screen("Delete"))
    tap(on_screen("Delete"))
    wait_for(
        "Delete confirmation asks first",
        lambda: on_screen("Delete this video?"),
    )
    tap(wait_for("Keep it cancels delete", lambda: on_screen("Keep it")))
    first_path = f"{DOWNLOADS}/{first_row['file_name']}"
    assert adb("shell", f"test -f {shlex.quote(first_path)} && echo yes", check=False).strip() == "yes", (
        "Keep it deleted the file"
    )
    print("ok: Keep it cancelled Delete", flush=True)

    tap(wait_for("More button is shown again", lambda: on_screen("More")))
    tap(wait_for("Delete menu item is shown again", lambda: on_screen("Delete")))
    wait_for(
        "Delete confirmation appears again",
        lambda: on_screen("Delete this video?"),
    )
    delete_buttons = [n for n in nodes() if n[0] == "Delete"]
    tap(delete_buttons[-1])
    # The message lasts four seconds, so look again without a pause.
    deadline = time.monotonic() + 20
    while not on_screen("Video deleted"):
        assert time.monotonic() < deadline, f"no Video deleted: {nodes()}"
    print("ok: Video deleted message is shown", flush=True)
    wait_for(
        "Delete removes row from database",
        lambda: not query_rows(
            folder,
            f"SELECT id FROM downloads WHERE id = {first_row['id']!r}",
        ),
        timeout=20,
    )
    assert adb("shell", f"test -f {shlex.quote(first_path)} && echo yes", check=False).strip() != "yes", (
        "Delete left the file on the phone"
    )
    print("ok: Delete removed file from phone and row from list", flush=True)


def window_focus():
    """Returns Android's focused window and app lines from dumpsys window."""
    return adb(
        "shell",
        "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp'",
        check=False,
    )


def focused_app():
    """Returns Android's focused app line from dumpsys window."""
    return adb("shell", "dumpsys window | grep mFocusedApp", check=False)


def is_settings_window_focused(windows):
    """Returns True once a real Android Settings window has focus."""
    focus = re.search(r"mCurrentFocus=Window\{[^\n]*", windows)
    if not focus:
        return False
    line = focus.group(0)
    if "com.android.settings/" not in line:
        return False
    if "DeepLinkHomepageActivity" in line or "Splash Screen" in line:
        return False
    app = re.search(r"mFocusedApp=ActivityRecord\{[^\n]*", windows)
    return bool(
        app
        and "com.android.settings/" in app.group(0)
        and "DeepLinkHomepageActivity" not in app.group(0)
    )


def browser_page_says(script):
    """Returns what [script] gives in the example.com page of the Browser tab."""
    pid = adb("shell", f"pidof {PACKAGE}").split()[0]
    port = int(
        adb("forward", "tcp:0", f"localabstract:webview_devtools_remote_{pid}")
    )
    try:
        return webview_devtools.evaluate(port, "example.com", script)
    finally:
        adb("forward", "--remove", f"tcp:{port}", check=False)


def settings_row(text):
    """Returns the row of Settings with [text].

    Scrolls it to the upper part of the screen, as far as the list goes: a
    message may lie over the lower part.
    """
    last_bounds = None

    def reached():
        nonlocal last_bounds
        screen = nodes()
        if not screen:
            return None
        left, top, right, bottom = screen[0][1]
        row = next((n for n in screen if text in n[0]), None)
        if row:
            middle = (row[1][1] + row[1][3]) / 2
            if middle < top + (bottom - top) * 0.6 or row[1] == last_bounds:
                return row
            last_bounds = row[1]
        # Slow, so that the list does not run on past the row.
        x, height = (left + right) // 2, bottom - top
        adb(
            "shell",
            f"input swipe {x} {top + height * 13 // 20} {x} {top + height * 8 // 20} 700",
        )
        return None

    return wait_for(f"Settings shows '{text}'", reached)


def tap_clear_of(text):
    """Taps the Clear button in the row of Settings with [text]."""
    row = settings_row(text)
    buttons = [n for n in nodes() if n[0] == "Clear"]
    assert buttons, f"no Clear button: {nodes()}"
    tap(min(buttons, key=lambda n: abs(n[1][1] + n[1][3] - row[1][1] - row[1][3])))


def open_settings():
    tap(wait_for("Settings button is shown", lambda: on_screen("Settings")))
    wait_for(
        "the Settings screen shows the 1.2 settings",
        lambda: on_screen("Preferred quality") and on_screen("Theme"),
    )


def check_settings(folder):
    """Uses the settings that only a real phone can prove."""
    stored = "document.cookie + '|' + localStorage.getItem('smoke')"
    browser_page_says(
        "document.cookie = 'smoke=1; max-age=3600; path=/';"
        "localStorage.setItem('smoke', '1')"
    )
    before = browser_page_says(stored)
    assert "smoke=1" in before and before.endswith("|1"), f"nothing stored: {before}"
    assert query_rows(folder, "SELECT host FROM sites"), "no recent site to clear"

    open_settings()
    for later in ("Downloads at once", "Wi-Fi only", "Playback speed"):
        assert not on_screen(later), f"a later version setting is shown: {later}"

    for name in ("Light", "Dark"):
        tap(
            wait_for(
                f"the theme {name} is offered",
                lambda: next((n for n in nodes() if n[0] == name), None),
            )
        )
        wait_for(
            f"the theme {name} is stored",
            lambda: query_rows(
                folder, "SELECT value FROM settings WHERE name = 'theme'"
            )
            == [{"value": name.lower()}],
        )

    # The permission was granted before the first start.
    tap(settings_row("Progress, and questions that need you."))
    wait_for(
        "Notifications opens Android's settings",
        lambda: is_settings_window_focused(window_focus()),
        timeout=20,
    )
    adb("shell", "input keyevent KEYCODE_BACK")
    last_focus = ""

    def matinee_in_front():
        nonlocal last_focus
        last_focus = window_focus()
        app = re.search(r"mFocusedApp=ActivityRecord\{[^\n]*", last_focus)
        return bool(app and PACKAGE in app.group(0))

    try:
        wait_for("Matinee is back in front", matinee_in_front, timeout=20)
    except AssertionError as error:
        raise AssertionError(f"{error}\nwindow_focus: {last_focus!r}") from error

    tap_clear_of("Browser data")
    wait_for("clearing asks first", lambda: on_screen("Clear browser data?"))
    tap(next(n for n in nodes() if n[0] == "Clear"))
    wait_for(
        "the recent sites are gone",
        lambda: not query_rows(folder, "SELECT host FROM sites"),
        timeout=20,
    )
    wait_for(
        "the cookies and stored data of sites are gone",
        lambda: browser_page_says(stored) == "|null",
        timeout=20,
    )

    # Proves that Python and yt-dlp really run on Android.
    settings_row(f"yt-dlp {YTDLP_VERSION}")

    tap(settings_row("Licenses and source code"))
    tap_text("Source code")

    def source_is_open():
        return "InAppBrowserActivity" in focused_app()

    wait_for("the link to the source code opens", source_is_open, timeout=20)
    adb("shell", "input keyevent KEYCODE_BACK")
    wait_for("the source code is closed", lambda: not source_is_open(), timeout=20)
    adb("shell", "input keyevent KEYCODE_BACK")
    adb("shell", "input keyevent KEYCODE_BACK")
    wait_for("Settings is closed", lambda: on_screen("Paste"))


def check_unfinished_files(server, folder):
    """Clears what a failed download left; its Retry then starts over."""
    url = f"http://10.0.2.2:{server.server_port}/watch.html"
    away = os.path.join(folder, "away")
    os.mkdir(away)
    # Stream 2 is the sound, which yt-dlp gets after the picture.
    sound = [
        name for name in os.listdir(folder) if re.fullmatch(r".*-stream2.*\.m4s", name)
    ]
    assert sound, f"no sound to take away: {os.listdir(folder)}"
    for name in sound:
        os.rename(os.path.join(folder, name), os.path.join(away, name))

    share(url)
    tap_text("Good")
    failed = wait_for(
        "a download without its sound fails",
        lambda: next(
            (r for r in all_rows(folder) if r["state"] == "failed" and r["job_json"]),
            None,
        ),
        timeout=120,
    )
    for name in sound:
        os.rename(os.path.join(away, name), os.path.join(folder, name))
    info_file = json.loads(failed["job_json"])["infoFilePath"]

    def left():
        return [
            path
            for path in list_dir(FILES_MEDIA)
            if f"/{failed['id']}" in path or path.endswith(os.path.basename(info_file))
        ]

    assert len(left()) > 2, f"the failed download left too little: {left()}"

    open_settings()
    tap_clear_of("from downloads that failed")
    wait_for("the failed download's files are gone", lambda: not left(), timeout=20)
    settings_row("Nothing to clear.")
    adb("shell", "input keyevent KEYCODE_BACK")

    wait_for("Settings is closed", lambda: on_screen("Paste"))
    # The highest one is on the card; a message may offer Retry too.
    retries = wait_for(
        "the failed card stays",
        lambda: [n for n in nodes() if n[0] == "Retry"],
    )
    tap(min(retries, key=lambda n: n[1][1]))
    found = saved_streams("Smoke*.mp4", folder)
    assert found == [("audio", "aac", None), ("video", "h264", 720)], (
        f"wrong streams after Retry: {found}"
    )
    row = wait_for_saved_row(
        folder,
        "Retry after Clear saves the same download",
        lambda r: r["id"] == failed["id"] and r["thumbnail_path"],
    )
    remove_saved_row(row)


@contextlib.contextmanager
def local_https_site(folder, directory, host="example.com"):
    """Serves [directory] over HTTPS for [host] using a trusted smoke cert."""
    ensure_root()
    cert_dir = os.path.join(folder, "local_https")
    os.makedirs(cert_dir, exist_ok=True)
    config = os.path.join(cert_dir, "site.cnf")
    with open(config, "w", encoding="utf-8") as handle:
        handle.write(
            "[req]\ndistinguished_name=dn\n[dn]\n"
            "[ca]\nbasicConstraints=critical,CA:TRUE\nsubjectKeyIdentifier=hash\n"
            "keyUsage=critical,keyCertSign\n"
            "[site]\nbasicConstraints=critical,CA:FALSE\n"
            "authorityKeyIdentifier=keyid\nextendedKeyUsage=serverAuth\n"
            f"subjectAltName=DNS:{host}\n"
        )
    authority, site = (
        os.path.join(cert_dir, name) for name in ("ca.pem", "site.pem")
    )
    make = [
        "openssl", "req", "-x509", "-config", config, "-days", "2", "-nodes",
        "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
    ]
    for arguments in (
        ["-extensions", "ca", "-subj", "/CN=Matinee video button smoke",
         "-keyout", f"{authority}.key", "-out", authority],
        ["-extensions", "site", f"-subj", f"/CN={host}",
         "-CA", authority, "-CAkey", f"{authority}.key",
         "-keyout", f"{site}.key", "-out", site],
    ):
        subprocess.run([*make, *arguments], check=True, capture_output=True)

    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(site, f"{site}.key")
    handler = functools.partial(
        http.server.SimpleHTTPRequestHandler, directory=directory
    )
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()

    store, remote_authority, script = (
        f"/data/local/tmp/smoke-vb-{name}"
        for name in ("cacerts", "ca.pem", "trust.sh")
    )
    names = [
        subprocess.run(
            ["openssl", "x509", "-noout", option, "-in", authority],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
        for option in ("-subject_hash_old", "-subject_hash")
    ]
    local_script = os.path.join(cert_dir, "trust.sh")
    with open(local_script, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(
            TRUST_SCRIPT.replace("STORE", store)
            .replace("NAMES", " ".join(names))
            .replace("AUTHORITY", remote_authority)
        )
    uid = adb("shell", f"stat -c %u /data/data/{PACKAGE}").strip()
    rule = (
        f"OUTPUT -p tcp --dport 443 -m owner --uid-owner {uid} "
        f"-j DNAT --to-destination 10.0.2.2:{server.server_port}"
    )
    try:
        adb("push", authority, remote_authority)
        adb("push", local_script, script)
        adb("shell", f"sh {script}")
        adb("shell", f"iptables -w -t nat -I {rule}")
        yield server
    finally:
        server.shutdown()
        server.server_close()
        adb("shell", f"iptables -w -t nat -D {rule}", check=False)
        for place in (
            "/system/etc/security/cacerts",
            "/apex/com.android.conscrypt/cacerts",
        ):
            adb(
                "shell",
                "nsenter --mount=/proc/$(pidof zygote64)/ns/mnt -- "
                f"umount {place}",
                check=False,
            )


def make_video_button_page(folder):
    """Builds a multi-video page and returns the SHA-256 of the second clip."""
    site_dir = os.path.join(folder, "video_buttons")
    os.makedirs(site_dir, exist_ok=True)
    clips = (
        ("video_one.mp4", "blue"),
        ("video_two.mp4", "red"),
        ("video_three.mp4", "green"),
    )
    digests = {}
    for name, color in clips:
        path = os.path.join(site_dir, name)
        subprocess.run(
            [
                "ffmpeg", "-v", "error",
                "-f", "lavfi", "-i", f"color=c={color}:s=320x180:d=1",
                "-c:v", "libx264", "-profile:v", "baseline",
                "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                "-y", path,
            ],
            check=True,
        )
        with open(path, "rb") as handle:
            digests[name] = hashlib.sha256(handle.read()).hexdigest()

    html = """<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Video buttons test</title>
</head>
<body style="margin:0;padding:8px;background:#111;">
  <div id="card1" style="position:relative;width:300px;height:160px;margin-bottom:12px;">
    <video id="v1" src="/video_one.mp4" muted playsinline style="width:300px;height:160px;display:block;"></video>
  </div>
  <div id="card2" style="position:relative;width:300px;height:160px;margin-bottom:12px;">
    <video id="v2" src="/video_two.mp4" muted playsinline style="width:300px;height:160px;display:block;"></video>
    <button id="ctrl2" type="button" aria-label="Menu" style="position:absolute;top:6px;right:6px;width:40px;height:36px;z-index:10;">...</button>
  </div>
  <div id="card3" style="position:relative;width:300px;height:160px;">
    <video id="v3" src="/video_three.mp4" muted playsinline style="width:300px;height:160px;display:block;"></video>
  </div>
<script>
window.__siteClicks = 0;
function countClick() { window.__siteClicks += 1; }
['card1', 'card2', 'card3', 'v1', 'v2', 'v3', 'ctrl2'].forEach(function(id) {
  var el = document.getElementById(id);
  if (el) el.addEventListener('click', countClick);
});
</script>
</body>
</html>
"""
    with open(os.path.join(site_dir, "video-buttons.html"), "w", encoding="utf-8") as handle:
        handle.write(html)
    return site_dir, digests["video_two.mp4"]


def find_webview_bounds():
    """Returns (left, top, right, bottom) of the visible WebView, or None."""
    root = _dump_ui_root()
    if root is None:
        return None
    for node in root.iter("node"):
        if node.get("class") == "android.webkit.WebView":
            bounds = tuple(map(int, re.findall(r"\d+", node.get("bounds", ""))))
            if len(bounds) == 4 and bounds[0] < bounds[2] and bounds[1] < bounds[3]:
                return bounds
    return None


def _css_to_screen(wv_bounds, viewport_w, viewport_h, css_x, css_y):
    left, top, right, bottom = wv_bounds
    sx = left + int(round((css_x / viewport_w) * (right - left)))
    sy = top + int(round((css_y / viewport_h) * (bottom - top)))
    return sx, sy


def check_video_button(server, folder):
    """Checks in a real WebView that tapping a video button saves that video."""
    site_dir, expected_two = make_video_button_page(folder)
    page_url = "https://example.com/video-buttons.html"
    before_ids = {r["id"] for r in all_rows(folder)}

    with local_https_site(folder, site_dir, host="example.com"):
        if not on_screen("Paste"):
            reopen()
            wait_for("app is on Videos tab", lambda: on_screen("Paste"))
        tap_text("Browser")
        field = wait_for("address bar is shown", find_edit_text, timeout=30)
        tap(field)
        adb("shell", f"input text {shlex.quote(page_url)}")
        adb("shell", "input keyevent KEYCODE_ENTER")

        inspect_js = """(function(){
          var v2 = document.getElementById('v2');
          var ctrl2 = document.getElementById('ctrl2');
          if (!v2 || !ctrl2) return null;
          var vr = v2.getBoundingClientRect();
          var cr = ctrl2.getBoundingClientRect();
          var btns = document.querySelectorAll('[role="button"][aria-label="Download video"]');
          var v2Btn = null;
          for (var i = 0; i < btns.length; i++) {
            var br = btns[i].getBoundingClientRect();
            var cx = (br.left + br.right) / 2;
            var cy = (br.top + br.bottom) / 2;
            if (cx >= vr.left && cx <= vr.right && cy >= vr.top && cy <= vr.bottom) {
              v2Btn = {left: br.left, top: br.top, right: br.right, bottom: br.bottom};
              break;
            }
          }
          if (!v2Btn || btns.length < 2) return null;
          return JSON.stringify({
            buttonCount: btns.length,
            viewportW: window.innerWidth,
            viewportH: window.innerHeight,
            video: {left: vr.left, top: vr.top, right: vr.right, bottom: vr.bottom},
            ctrl: {left: cr.left, top: cr.top, right: cr.right, bottom: cr.bottom},
            btn: v2Btn,
            clicks: window.__siteClicks || 0
          });
        })()"""

        def buttons_ready():
            try:
                raw = browser_page_says(inspect_js)
                return json.loads(raw) if raw else None
            except Exception:
                return None

        info = wait_for("video buttons appear on multiple videos", buttons_ready, timeout=45)
        btn = info["btn"]
        video = info["video"]
        ctrl = info["ctrl"]
        assert btn["left"] >= video["left"] - 1 and btn["right"] <= video["right"] + 1, (
            f"button outside video horizontally: {btn} vs {video}"
        )
        assert btn["top"] >= video["top"] - 1 and btn["bottom"] <= video["bottom"] + 1, (
            f"button outside video vertically: {btn} vs {video}"
        )
        assert btn["top"] >= ctrl["bottom"] - 2, (
            f"button overlaps site control: {btn} vs {ctrl}"
        )
        print(f"ok: video button placed inside video and below site control ({btn} vs {ctrl})", flush=True)

        wv_bounds = wait_for("WebView bounds", find_webview_bounds, timeout=20)
        bx, by = _css_to_screen(
            wv_bounds,
            info["viewportW"],
            info["viewportH"],
            (btn["left"] + btn["right"]) / 2,
            (btn["top"] + btn["bottom"]) / 2,
        )
        adb("shell", f"input tap {bx} {by}")

        choice_js = """(function(){
          var v2 = document.getElementById('v2');
          if (!v2) return null;
          var vr = v2.getBoundingClientRect();
          var dialogs = document.querySelectorAll('[role="dialog"]');
          for (var i = 0; i < dialogs.length; i++) {
            var rows = dialogs[i].querySelectorAll('[role="button"]');
            for (var j = 0; j < rows.length; j++) {
              if ((rows[j].textContent || '').indexOf('Original') !== -1) {
                var rr = rows[j].getBoundingClientRect();
                return JSON.stringify({
                  viewportW: window.innerWidth,
                  viewportH: window.innerHeight,
                  row: {left: rr.left, top: rr.top, right: rr.right, bottom: rr.bottom},
                  clicks: window.__siteClicks || 0
                });
              }
            }
          }
          return null;
        })()"""

        def original_ready():
            try:
                raw = browser_page_says(choice_js)
                return json.loads(raw) if raw else None
            except Exception:
                return None

        choice = wait_for("Original choice appears on video 2", original_ready, timeout=30)
        assert choice["clicks"] == 0, f"tap reached the site: {choice['clicks']}"
        print("ok: tapping video button did not reach the site", flush=True)

        row_rect = choice["row"]
        rx, ry = _css_to_screen(
            wv_bounds,
            choice["viewportW"],
            choice["viewportH"],
            (row_rect["left"] + row_rect["right"]) / 2,
            (row_rect["top"] + row_rect["bottom"]) / 2,
        )
        adb("shell", f"input tap {rx} {ry}")

        saved_row = wait_for_saved_row(
            folder,
            "video button saves tapped video",
            lambda r: r["id"] not in before_ids and r["file_name"],
            timeout=60,
        )
        saved_path = f"{DOWNLOADS}/{saved_row['file_name']}"
        actual_sha = adb("shell", f"sha256sum {shlex.quote(saved_path)}").split()[0]
        assert actual_sha == expected_two, (
            f"wrong video saved: got {actual_sha}, expected video_two {expected_two}"
        )
        clicks_after = browser_page_says("window.__siteClicks || 0")
        assert clicks_after == 0, f"choice tap reached the site: {clicks_after}"
        print("ok: tapped video button downloaded video_two.mp4 without reaching the site", flush=True)

        remove_saved_row(saved_row)
        tap_text("Videos")
        wait_for("returned to Videos tab", lambda: on_screen("Paste"), timeout=20)


def main(apk, old_apk=None, update_apk=None, latest_release_meta=None, part=None):
    """Runs every check, or one of PARTS. CI runs the parts side by side."""
    if update_apk:
        validate_update_pair(inspect_apk_info(apk), inspect_apk_info(update_apk))

    with tempfile.TemporaryDirectory() as folder:
        clip = os.urandom(8 * 1024 * 1024)
        with open(os.path.join(folder, "smoke_clip.mp4"), "wb") as handle:
            handle.write(clip)
        server = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0),
            functools.partial(SlowServer, directory=folder),
        )
        threading.Thread(target=server.serve_forever, daemon=True).start()

        expected = hashlib.sha256(clip).hexdigest()

        make_dash_page(folder, server.server_port)
        make_hls_clip(folder)

        if latest_release_meta and part in (None, "sharing"):
            check_release_update(server, folder, apk, latest_release_meta, expected)

        if old_apk:
            install_alongside_old(apk, old_apk)
        else:
            adb("install", "-r", apk)
        assert_launcher_activity()
        adb("shell", f"pm grant {PACKAGE} android.permission.POST_NOTIFICATIONS")

        existing_file = f"{ROOT_DOWNLOADS}/already_here.txt"
        adb("shell", f"printf 'keep-me' > {existing_file}")

        if part in (None, "sharing"):
            check_engine_prepare(server)
            check_sharing_and_saving(server, folder, len(clip), expected)
            check_settings(folder)
            check_unfinished_files(server, folder)

        if part in (None, "downloads"):
            kept_thumb = check_ytdlp(server, folder)
            check_cache_clear(server, folder, expected)
            check_background_downloads(server, folder, expected, kept_thumb)

            if update_apk:
                check_update_install(
                    server, folder, apk, update_apk, expected, kept_thumb=kept_thumb
                )
            check_video_button(server, folder)
            check_preferred_quality(server, folder)

        kept = adb("shell", f"cat {existing_file}", check=False)
        assert kept == "keep-me", f"existing Download file moved or changed: {kept!r}"
        adb("shell", f"rm -f {existing_file}", check=False)
        print("ok: existing files in Download stay where they are", flush=True)

        if old_apk:
            assert_both_installed("at the end of the smoke test")


def report_failure():
    """Prints what the device was doing; job logs outlive the artifacts."""
    commands = {
        "resumed activity": "dumpsys activity activities"
        " | grep -E 'ResumedActivity|topResumedActivity'",
        "crash log": "logcat -d -b crash",
        "activity events": "logcat -d -b events"
        " | grep -E 'wm_|am_(proc|kill|crash|anr)' | tail -n 80",
        "saving files": "logcat -d"
        " | grep -E 'MediaProvider: |SQLiteConstraint' | tail -n 60",
        "last log lines": "logcat -d | tail -n 200",
    }
    for title, command in commands.items():
        print(f"--- {title}", flush=True)
        try:
            print(adb("shell", command, check=False), flush=True)
        except Exception as error:
            print(f"unavailable: {error}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", help="Path to the Matinee APK to test")
    parser.add_argument("link", nargs="?", help="Optional real link to download")
    parser.add_argument(
        "--old-apk",
        help="Optional v1.0.1 APK to install first to check side-by-side install",
    )
    parser.add_argument(
        "--update-apk",
        help="Optional newer-versionCode APK to install over apk without uninstalling",
    )
    parser.add_argument(
        "--latest-release-meta",
        help="Optional release.json from compare_speed_and_size.py fetch-latest",
    )
    parser.add_argument(
        "--part", choices=PARTS, help="Run one part of the checks; all of them by default"
    )
    args = parser.parse_args()
    try:
        if args.link:
            check_link(args.apk, args.link)
        else:
            main(
                args.apk,
                old_apk=args.old_apk,
                update_apk=args.update_apk,
                latest_release_meta=args.latest_release_meta,
                part=args.part,
            )
    except BaseException:
        with open("smoke-screen.png", "wb") as shot:
            subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=shot)
        with open("smoke-logcat.txt", "wb") as log:
            subprocess.run(["adb", "logcat", "-d"], stdout=log)
        report_failure()
        raise
