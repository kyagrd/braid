#!/usr/bin/env python3
"""Generate braid's files.json from the files in _build/.

This is a drop-in replacement for the top-level Makefile target
'update-files-json', which uses find, stat, sha256sum and jq. The output is
byte-identical to that recipe (same schema, key order and jq formatting).

Modes:
  one-shot (default)  Scan _build/ once and write files.json atomically
                      (temporary file + os.replace, retried on transient
                      Windows sharing violations). Pure standard library
                      and platform-neutral.
  --watch             Keep files.json up to date while running. The directory
                      is watched with a swappable backend:
                        inotify   Linux kernel notifications (ctypes, stdlib)
                        watchdog  the optional third-party 'watchdog' package
                        poll      stdlib os.scandir mtime/size scan every
                                  --poll-interval seconds (default 0.1)
                      'auto' picks inotify on Linux, then watchdog if it is
                      installed, then poll. Changes are debounced (default
                      50 ms) and only changed files are re-read and rehashed.

Usage:
  python3 files-json.py                      # one-shot
  python3 files-json.py --watch              # watch with the auto backend
  python3 files-json.py --watch --backend poll
  python3 files-json.py --build-dir _build --output files.json
"""

import argparse
import errno
import hashlib
import json
import os
import stat
import sys
import tempfile
import time

DEFAULT_DEBOUNCE = 0.05
DEFAULT_POLL_INTERVAL = 0.1


# --------------------------------------------------------------------------
# files.json generation (matches the shell recipe)
# --------------------------------------------------------------------------

def format_mtime(st):
    """Format a stat result like GNU 'stat -c %y': local time with
    nanoseconds and a numeric UTC offset, e.g. '2026-12-27 00:30:22.557860417 +0900'."""
    ns = st.st_mtime_ns
    secs, nsec = divmod(ns, 1_000_000_000)
    lt = time.localtime(secs)
    # UTC offset of this local time, honouring DST.
    offset = -(time.altzone if lt.tm_isdst > 0 else time.timezone)
    sign = "+" if offset >= 0 else "-"
    offset = abs(offset)
    return "%04d-%02d-%02d %02d:%02d:%02d.%09d %s%02d%02d" % (
        lt.tm_year, lt.tm_mon, lt.tm_mday, lt.tm_hour, lt.tm_min, lt.tm_sec,
        nsec, sign, offset // 3600, (offset % 3600) // 60)


def make_entry(build_dir, name):
    """Return (signature, entry dict) for one regular file, or None if the
    file disappeared or is not a regular file."""
    path = os.path.join(build_dir, name)
    try:
        st = os.stat(path, follow_symlinks=False)
        if not stat.S_ISREG(st.st_mode):
            return None
        with open(path, "rb") as fh:
            data = fh.read()
            st = os.fstat(fh.fileno())
    except (FileNotFoundError, IsADirectoryError, PermissionError):
        return None
    # The shell recipe hashes the content with CR bytes removed
    # ('tr -d "\r"') and stores the content with CRLF converted to LF.
    digest = hashlib.sha256(data.replace(b"\r", b"")).hexdigest()
    text = data.decode("utf-8", "replace").replace("\r\n", "\n")
    entry = {
        "file": name,
        "size": st.st_size,
        "modified_at": format_mtime(st),
        "content": text,
        "sha256": digest,
    }
    signature = (st.st_mtime_ns, st.st_ctime_ns, st.st_size, st.st_ino)
    return signature, entry


def list_build_files(build_dir):
    """Map file name -> signature for the regular files directly in build_dir
    (like 'find DIR -maxdepth 1 -type f', excluding a file named files.json)."""
    result = {}
    try:
        with os.scandir(build_dir) as it:
            for de in it:
                if de.name == "files.json":
                    continue
                try:
                    if not de.is_file(follow_symlinks=False):
                        continue
                    st = de.stat(follow_symlinks=False)
                except FileNotFoundError:
                    continue
                result[de.name] = (st.st_mtime_ns, st.st_ctime_ns, st.st_size, st.st_ino)
    except FileNotFoundError:
        pass
    return result


def dumps_jq(entries):
    """Serialize like 'jq -s .': two-space indent, UTF-8 output, trailing
    newline. jq additionally escapes DEL (U+007F) as \\u007f, which
    json.dumps leaves as-is."""
    if not entries:
        return "[]\n"
    text = json.dumps(entries, indent=2, ensure_ascii=False)
    text = text.replace("\x7f", "\\u007f")
    return text + "\n"


# On Windows, os.replace() fails with PermissionError (WinError 5 or 32) while
# another process (e.g., 'typst watch') has the target file open. Such
# conflicts are short-lived, so retry with a small backoff before giving up.
REPLACE_RETRIES = 20
REPLACE_RETRY_DELAY = 0.025
REPLACE_RETRY_MAX_DELAY = 0.2


def replace_with_retry(src, dst):
    """os.replace() that retries on transient PermissionError on Windows."""
    if os.name != "nt":
        os.replace(src, dst)
        return
    delay = REPLACE_RETRY_DELAY
    for attempt in range(REPLACE_RETRIES):
        try:
            os.replace(src, dst)
            return
        except PermissionError:
            if attempt == REPLACE_RETRIES - 1:
                raise
            time.sleep(delay)
            delay = min(delay * 2, REPLACE_RETRY_MAX_DELAY)


def write_atomic(output, text):
    """Write text to a temporary file next to output and replace output."""
    directory = os.path.dirname(os.path.abspath(output))
    fd, tmp = tempfile.mkstemp(prefix=os.path.basename(output) + ".", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(text)
        try:
            mode = stat.S_IMODE(os.stat(output).st_mode)
        except FileNotFoundError:
            umask = os.umask(0)
            os.umask(umask)
            mode = 0o666 & ~umask
        os.chmod(tmp, mode)
        replace_with_retry(tmp, output)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


class FilesJsonState:
    """In-memory copy of the files.json entries, updated incrementally."""

    def __init__(self, build_dir, output):
        self.build_dir = build_dir
        self.output = output
        self.entries = {}     # name -> entry dict
        self.signatures = {}  # name -> signature
        self.last_text = None

    def full_scan(self):
        current = list_build_files(self.build_dir)
        self.entries = {}
        self.signatures = {}
        for name in current:
            self._refresh(name)
        return self.render_if_changed(force=True)

    def update_names(self, names):
        """Re-read only the named files. Returns True if files.json was written."""
        for name in names:
            if name == "files.json":
                continue
            self._refresh(name)
        return self.render_if_changed()

    def update_by_scan(self):
        """Compare a directory scan with the cached signatures and re-read
        only new or changed files. Returns True if files.json was written."""
        current = list_build_files(self.build_dir)
        for name in list(self.signatures):
            if name not in current:
                self.entries.pop(name, None)
                self.signatures.pop(name, None)
        for name, sig in current.items():
            if self.signatures.get(name) != sig:
                self._refresh(name)
        return self.render_if_changed()

    def _refresh(self, name):
        got = make_entry(self.build_dir, name)
        if got is None:
            self.entries.pop(name, None)
            self.signatures.pop(name, None)
        else:
            self.signatures[name], self.entries[name] = got

    def render_if_changed(self, force=False):
        names = sorted(self.entries, key=os.fsencode)
        text = dumps_jq([self.entries[n] for n in names])
        if not force and text == self.last_text and os.path.exists(self.output):
            return False
        write_atomic(self.output, text)
        self.last_text = text
        return True


def one_shot(build_dir, output):
    state = FilesJsonState(build_dir, output)
    state.full_scan()


# --------------------------------------------------------------------------
# Watch backends
# --------------------------------------------------------------------------

class PollBackend:
    """Portable backend: scan the directory every 'interval' seconds."""

    name = "poll"
    event_driven = False

    def __init__(self, build_dir, interval=DEFAULT_POLL_INTERVAL):
        self.build_dir = build_dir
        self.interval = interval

    def start(self):
        pass

    def wait(self, timeout):
        """Sleep up to timeout seconds (None = forever, capped at interval)."""
        if timeout is None:
            timeout = self.interval
        time.sleep(max(0.0, min(timeout, self.interval)))
        return None  # no names: the caller rescans

    def close(self):
        pass


class InotifyBackend:
    """Linux backend using inotify through ctypes (no third-party module)."""

    name = "inotify"
    event_driven = True

    IN_MODIFY = 0x00000002
    IN_ATTRIB = 0x00000004
    IN_CLOSE_WRITE = 0x00000008
    IN_MOVED_FROM = 0x00000040
    IN_MOVED_TO = 0x00000080
    IN_CREATE = 0x00000100
    IN_DELETE = 0x00000200
    IN_DELETE_SELF = 0x00000400
    IN_MOVE_SELF = 0x00000800
    IN_Q_OVERFLOW = 0x00004000
    IN_IGNORED = 0x00008000
    IN_ONLYDIR = 0x01000000
    IN_CLOEXEC = 0x00080000
    IN_NONBLOCK = 0x00000800
    MASK = (IN_MODIFY | IN_ATTRIB | IN_CLOSE_WRITE | IN_MOVED_FROM | IN_MOVED_TO
            | IN_CREATE | IN_DELETE | IN_DELETE_SELF | IN_MOVE_SELF)

    def __init__(self, build_dir, interval=DEFAULT_POLL_INTERVAL):
        import ctypes
        import struct
        self._ctypes = ctypes
        self._struct = struct
        self.libc = ctypes.CDLL(None, use_errno=True)
        self.build_dir = os.path.abspath(build_dir)
        self.parent_dir = os.path.dirname(self.build_dir)
        self.interval = interval
        self.fd = -1
        self.wd_build = -1
        self.wd_parent = -1

    @classmethod
    def available(cls):
        if not sys.platform.startswith("linux"):
            return False
        try:
            import ctypes
            libc = ctypes.CDLL(None, use_errno=True)
            fd = libc.inotify_init1(cls.IN_CLOEXEC)
            if fd < 0:
                return False
            os.close(fd)
            return True
        except (OSError, AttributeError):
            return False

    def start(self):
        self.fd = self.libc.inotify_init1(self.IN_CLOEXEC | self.IN_NONBLOCK)
        if self.fd < 0:
            err = self._ctypes.get_errno()
            raise OSError(err, os.strerror(err))
        # Watch the parent so that creation/removal of the build directory
        # itself is noticed.
        self.wd_parent = self._add(self.parent_dir)
        self._add_build()

    def _add(self, path):
        wd = self.libc.inotify_add_watch(self.fd, os.fsencode(path), self.MASK | self.IN_ONLYDIR)
        return wd

    def _add_build(self):
        self.wd_build = self._add(self.build_dir)

    def wait(self, timeout):
        """Wait for events. Returns a set of changed names, the string 'all'
        if a full rescan is needed, or None on timeout."""
        import select
        if self.wd_build < 0:
            # Build directory missing: retry adding the watch periodically.
            self._add_build()
            if self.wd_build >= 0:
                return "all"
            if timeout is None or timeout > self.interval:
                timeout = self.interval
        ready, _, _ = select.select([self.fd], [], [], timeout)
        if not ready:
            return None
        names = set()
        rescan = False
        while True:
            try:
                buf = os.read(self.fd, 65536)
            except BlockingIOError:
                break
            except OSError as exc:
                if exc.errno == errno.EINTR:
                    continue
                raise
            if not buf:
                break
            offset = 0
            hdr = self._struct.Struct("iIII")
            while offset + hdr.size <= len(buf):
                wd, mask, _cookie, length = hdr.unpack_from(buf, offset)
                offset += hdr.size
                raw = buf[offset:offset + length]
                offset += length
                name = os.fsdecode(raw.split(b"\0", 1)[0]) if length else ""
                if mask & self.IN_Q_OVERFLOW:
                    rescan = True
                elif wd == self.wd_parent:
                    if name == os.path.basename(self.build_dir):
                        rescan = True
                        if self.wd_build < 0:
                            self._add_build()
                elif wd == self.wd_build:
                    if mask & (self.IN_DELETE_SELF | self.IN_MOVE_SELF | self.IN_IGNORED):
                        self.wd_build = -1
                        rescan = True
                    elif name:
                        names.add(name)
            if len(buf) < 65536:
                # Drain once more only if the buffer was full.
                break
        if rescan:
            return "all"
        return names

    def close(self):
        if self.fd >= 0:
            os.close(self.fd)
            self.fd = -1


class WatchdogBackend:
    """Backend using the optional third-party 'watchdog' package."""

    name = "watchdog"
    event_driven = True

    def __init__(self, build_dir, interval=DEFAULT_POLL_INTERVAL):
        import queue
        self.build_dir = os.path.abspath(build_dir)
        self.queue = queue.Queue()
        self.observer = None
        self.interval = interval

    @staticmethod
    def available():
        try:
            import watchdog.observers  # noqa: F401
            import watchdog.events  # noqa: F401
            return True
        except ImportError:
            return False

    def start(self):
        from watchdog.observers import Observer
        from watchdog.events import FileSystemEventHandler
        q = self.queue
        build_dir = self.build_dir

        class Handler(FileSystemEventHandler):
            def on_any_event(self, event):
                if event.is_directory:
                    if os.path.abspath(event.src_path) == build_dir:
                        q.put("all")
                    return
                for p in (event.src_path, getattr(event, "dest_path", None)):
                    if p and os.path.dirname(os.path.abspath(p)) == build_dir:
                        q.put(os.path.basename(p))
                    elif p and os.path.abspath(p) == build_dir:
                        q.put("all")

        self.observer = Observer()
        # Watch the parent directory recursively so that a missing build
        # directory is handled too.
        self.observer.schedule(Handler(), os.path.dirname(build_dir), recursive=True)
        self.observer.start()

    def wait(self, timeout):
        import queue
        try:
            item = self.queue.get(timeout=timeout)
        except queue.Empty:
            return None
        names = set()
        while True:
            if item == "all":
                names = "all"
            elif names != "all":
                names.add(item)
            try:
                item = self.queue.get_nowait()
            except queue.Empty:
                break
        return names

    def close(self):
        if self.observer is not None:
            self.observer.stop()
            self.observer.join()
            self.observer = None


def choose_backend(requested):
    if requested == "auto":
        if InotifyBackend.available():
            return "inotify"
        if WatchdogBackend.available():
            return "watchdog"
        return "poll"
    if requested == "inotify" and not InotifyBackend.available():
        raise SystemExit("inotify is not available on this platform")
    if requested == "watchdog" and not WatchdogBackend.available():
        raise SystemExit("the 'watchdog' package is not installed")
    return requested


def watch(build_dir, output, backend_name, debounce, poll_interval, verbose=False):
    state = FilesJsonState(build_dir, output)
    state.full_scan()
    if backend_name == "inotify":
        backend = InotifyBackend(build_dir, poll_interval)
    elif backend_name == "watchdog":
        backend = WatchdogBackend(build_dir, poll_interval)
    else:
        backend = PollBackend(build_dir, poll_interval)
    backend.start()
    if verbose:
        print("files-json.py: watching %s with the %s backend" % (build_dir, backend.name),
              file=sys.stderr, flush=True)
    try:
        while True:
            event = backend.wait(None)
            if event is None:
                if not backend.event_driven:
                    state.update_by_scan()
                continue
            pending_all = event == "all"
            pending = set() if pending_all else set(event)
            # Debounce: keep collecting until no event arrived for 'debounce'
            # seconds.
            while True:
                more = backend.wait(debounce)
                if more is None:
                    break
                if more == "all":
                    pending_all = True
                elif not pending_all:
                    pending.update(more)
            if pending_all or not backend.event_driven:
                state.update_by_scan()
            else:
                state.update_names(pending)
    except KeyboardInterrupt:
        pass
    finally:
        backend.close()


def main(argv=None):
    parser = argparse.ArgumentParser(description="Generate braid's files.json from _build/.")
    parser.add_argument("--watch", action="store_true", help="keep files.json updated")
    parser.add_argument("--backend", choices=("auto", "inotify", "watchdog", "poll"),
                        default="auto", help="watch backend (default: auto)")
    parser.add_argument("--debounce", type=float, default=DEFAULT_DEBOUNCE,
                        help="quiet period in seconds before writing (default: 0.05)")
    parser.add_argument("--poll-interval", type=float, default=DEFAULT_POLL_INTERVAL,
                        help="polling interval in seconds (default: 0.1)")
    parser.add_argument("--build-dir", default="_build", help="directory to scan (default: _build)")
    parser.add_argument("--output", default="files.json", help="output file (default: files.json)")
    parser.add_argument("-v", "--verbose", action="store_true", help="print the chosen backend")
    args = parser.parse_args(argv)

    if not args.watch:
        one_shot(args.build_dir, args.output)
        return
    backend = choose_backend(args.backend)
    watch(args.build_dir, args.output, backend, args.debounce, args.poll_interval, args.verbose)


if __name__ == "__main__":
    main()
