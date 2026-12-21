"""Folder Splitter metadata stream. Runs under python3 -ISB on the pinned SSH channel."""
import collections
import ctypes
import json
import os
import re
import stat
import struct
import sys
import time

os.nice(10)
out = sys.stdout.buffer
out.write(b"FSC3")
out.flush()
source = sys.stdin.buffer
folders, virtual, trash, depth_limit, dir_limit, entry_limit, byte_limit, block = json.loads(source.readline())
roots = set(folders)
invalid = re.compile(r"[\x00-\x1f\x7f-\x9f\ud800-\udfff]").search
header = struct.Struct("<iii").pack
notification = struct.Struct("iIII")

# Keep most of the user's kernel budget available to editors and other sessions.
fd = -1
try:
    libc = ctypes.CDLL(None)
    with open("/proc/sys/fs/inotify/max_user_watches", "rb") as limits:
        capacity = min(8192, int(limits.read()) // 8)
    if capacity:
        fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
except (OSError, ValueError, AttributeError):
    pass
watched = {}
by_path = {}
recent = collections.OrderedDict()
# CREATE, DELETE, MOVED_FROM/TO, DELETE_SELF, MOVE_SELF, ATTRIB, ONLYDIR, DONT_FOLLOW
mask = 0x00000fc4 | 0x03000000


def unwatch(path):
    wd = by_path.pop(path, None)
    if wd is not None:
        watched.pop(wd, None)
        libc.inotify_rm_watch(fd, wd)
    recent.pop(path, None)


def watch(path, priority):
    if fd < 0 or path in by_path:
        if path in recent:
            recent.move_to_end(path)
        return
    if not priority and len(watched) >= capacity * 3 // 4:
        return
    if len(watched) >= capacity and recent:
        unwatch(next(iter(recent)))
    if len(watched) >= capacity:
        return
    wd = libc.inotify_add_watch(fd, os.fsencode(path), mask)
    if wd >= 0 and wd not in watched:
        watched[wd] = path
        by_path[path] = wd
        if priority and path not in roots:
            recent[path] = None


# A failed directory stays in the rotation so restored permissions and re-created
# roots are discovered. Keep directory metadata only, never every file name.
stamps = collections.OrderedDict()
children = {}
pending = collections.deque()
enqueued = set()
unreadable = set()
limited = 0
bad_names = {}
repair = 0


def queue(path):
    if path not in enqueued:
        enqueued.add(path)
        pending.append(path)


def forget(path):
    for child in children.pop(path, ()):
        forget(child)
    unwatch(path)
    stamps.pop(path, None)
    bad_names.pop(path, None)
    unreadable.discard(path)


def stamp(path):
    try:
        info = os.stat(path, follow_symlinks=False)
        if stat.S_ISDIR(info.st_mode):
            return (info.st_ctime_ns, info.st_mtime_ns, info.st_ino)
    except OSError:
        pass
    return None


def events():
    global repair
    if fd < 0:
        return
    # Bound each drain even under continuous writes. The listing, not the event
    # name, is authoritative for atomic saves and both sides of a rename.
    for _ in range(16):
        try:
            data = os.read(fd, 65536)
        except BlockingIOError:
            return
        pos = 0
        while pos < len(data):
            wd, flags, cookie, length = notification.unpack_from(data, pos)
            pos += notification.size + length
            if flags & 0x4000:  # IN_Q_OVERFLOW
                repair = len(stamps)
            path = watched.get(wd)
            if path is not None:
                if flags & 0x8000:  # IN_IGNORED
                    watched.pop(wd, None)
                    by_path.pop(path, None)
                    recent.pop(path, None)
                queue(path)
                if flags & 0x40000000 and flags & 0x180:  # Replacement at an existing path
                    name = os.fsdecode(data[pos - length:pos].rstrip(b"\0"))
                    child = os.path.join(path, name)
                    if child in stamps:
                        queue(child)


def send(folder, data, count):
    global byte_limit, dir_limit, entry_limit, limited
    byte_limit -= len(folder) + len(data)
    dir_limit -= 1
    entry_limit -= count
    if min(byte_limit, dir_limit, entry_limit) < 0:
        limited = 1
        pending.clear()
        enqueued.clear()
        return False
    out.write(header(len(folder), len(data), count))
    out.write(folder)
    out.write(data)
    return True


def remove(path):
    raw = path.encode()
    out.write(header(len(raw), -1, 0))
    out.write(raw)


def scan(path, initial):
    global limited
    folder = path.encode()
    data = bytearray()
    count = 0
    found = []
    before = stamp(path)
    stamps[path] = before
    bad_names.pop(path, None)
    try:
        if before is None:
            raise NotADirectoryError()
        watch(path, path in roots or not initial)
        with os.scandir(path) as listing:
            for item in listing:
                name = item.name
                if invalid(name):
                    bad_names[path] = bad_names.get(path, 0) + 1
                    continue
                directory = item.is_dir(follow_symlinks=False)
                if directory:
                    if name == trash:
                        continue
                    if item.path not in roots and not (path == "/" and name in virtual):
                        if item.path not in stamps and (len(stamps) + len(pending) + len(found) >= max_paths or
                                                       item.path.count("/") > depth_limit + root_depth):
                            limited = 1
                        else:
                            found.append(item.path)
                data.append(100 if directory else 102)
                data.extend(name.encode())
                data.append(0)
                count += 1
                if len(data) >= block:
                    if not send(folder, data, count):
                        return
                    data.clear()
                    count = 0
        if not send(folder, data, count):
            return
        unreadable.discard(path)
    except OSError:
        unreadable.add(path)
        unwatch(path)
        if not initial:
            remove(path)
        found.clear()
    old = children.pop(path, ())
    if old:
        for child in set(old).difference(found):
            forget(child)
            remove(child)
    if found:
        children[path] = set(found) if len(found) > 16 else found
        for child in found:
            if child not in stamps:
                queue(child)


def finish():
    out.write(header(0, len(unreadable) + sum(bad_names.values()), limited))
    out.write(header(len(watched), len(stamps), repair + len(pending)))
    out.flush()


max_paths = dir_limit
budgets = (dir_limit, entry_limit, byte_limit)
root_depth = max(path.count("/") for path in roots)
for folder in folders:
    queue(folder)
while pending:
    current = pending.popleft()
    enqueued.discard(current)
    scan(current, True)
finish()

# Requests are also leases: EOF on disconnect ends the process and releases all
# watches. No daemon, package installation or server-side cache is necessary.
last_check = time.monotonic()
for request in source:
    dir_limit, entry_limit, byte_limit = budgets
    events()
    for path in json.loads(request):
        while path not in stamps and path != "/":
            path = os.path.dirname(path)
        if path in stamps:
            watch(path, True)
            queue(path)
    now = time.monotonic()
    # Spread one metadata pass over a minute; never relist unchanged directories.
    batch = min(len(stamps), 32000, max(128, int(len(stamps) * (now - last_check) / 60)))
    last_check = now
    if repair:
        batch = min(len(stamps), 32000)
        repair = max(0, repair - batch)
    for _ in range(batch):
        path = next(iter(stamps))
        stamps.move_to_end(path)
        if stamp(path) != stamps[path]:
            queue(path)
    for _ in range(4096):
        if not pending:
            break
        current = pending.popleft()
        enqueued.discard(current)
        if current in roots or current in stamps or current in children.get(os.path.dirname(current), ()):
            scan(current, False)
    finish()
