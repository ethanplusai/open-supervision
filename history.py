"""Offline history index. Only normalized event summaries leave the reader."""
from contextlib import contextmanager
import fcntl
import hashlib
import heapq
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
import zlib

# Isolated Python mode excludes the script directory from the import path.
_spec = importlib.util.spec_from_file_location("monitor", Path(__file__).with_name("monitor.py"))
reader = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(reader)

SCHEMA = "1:" + hashlib.sha256(Path(reader.__file__).read_bytes()).hexdigest()[:16]
MAX_STORAGE = 246 * 1024**2
MAX_RECORDS = 60_000
MAX_INFLATED = 8 * 1024**3
MAX_SHARD = 64 * 1024**2
CATALOG = "history.index"
SHARD = re.compile(r"[a-f0-9]{24}\.events")
BAD_ROW = (ValueError, OverflowError, OSError, AttributeError, RecursionError, KeyError, TypeError)
CODEX = (b'"item_completed"', b'"session_meta"', b'"turn_context"', b'"role":"user"',
         b'"role": "user"', b'"function_call"', b'"custom_tool_call"', b'"function_call_output"',
         b'"custom_tool_call_output"')
CLAUDE = (b'"tool_use"', b'"tool_result"', b'"user"', b'"queued_command"')


def state_directory(home):
    directory = home / ".local/state/open-supervision"
    if directory.resolve() != directory:
        raise PermissionError("Unsafe index location")
    directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    st = directory.lstat()
    if st.st_uid != os.getuid() or not stat.S_ISDIR(st.st_mode) or st.st_mode & 0o077:
        raise PermissionError("Index must be private")
    return directory


def packed(value):
    raw = json.dumps(value, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode()
    if len(raw) > MAX_SHARD:
        raise ValueError("Index entry is too large")
    return zlib.compress(raw, 2)


def write_atomic(target, data):
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False, prefix=".history-") as handle:
        tmp = Path(handle.name)
        try:
            handle.write(data)
            handle.close()
            os.replace(tmp, target)
        finally:
            tmp.unlink(missing_ok=True)


def read_packed(target):
    fd = os.open(target, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        st = os.fstat(handle.fileno())
        if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid()
                or st.st_mode & 0o077 or st.st_size > MAX_SHARD):
            raise PermissionError("Unsafe index entry")
        decoder = zlib.decompressobj()
        raw = decoder.decompress(handle.read(MAX_SHARD), MAX_SHARD + 1)
        if not decoder.eof or len(raw) > MAX_SHARD:
            raise ValueError("Invalid index entry")
        return json.loads(raw)


def zstd():
    """Only accept standard system or Homebrew installations, never search PATH."""
    for root in (Path("/usr"), Path("/opt/homebrew"), Path("/usr/local")):
        try:
            binary = (root / "bin/zstd").resolve(strict=True)
            if not binary.is_relative_to(root) or binary.name != "zstd":
                continue
            st = binary.stat()
            if stat.S_ISREG(st.st_mode) and st.st_uid in (0, os.getuid()) and not st.st_mode & 0o022:
                return str(binary)
        except (OSError, RuntimeError):
            continue


def discover(home):
    """Group uncompressed, archived and compressed copies by logical session."""
    groups, available, errors = {}, set(), set()
    roots = [(name, folder, pattern) for name, (folder, pattern) in reader.SOURCES.items()]
    roots.append(("Claude", ".claude/projects", "*/*/subagents/agent-*.jsonl"))
    roots.append(("Codex", ".codex/archived_sessions", "rollout-*.jsonl"))
    for source, folder, pattern in roots:
        root = home / folder
        try:
            if not root.is_dir():
                continue
            if root.resolve() != root:
                errors.add(source)
                continue
            if source != "Grok Build":
                available.add(source)
            patterns = (pattern, pattern + ".zst") if source == "Codex" else (pattern,)
            for mask in patterns:
                for _, _, path, st in reader.recent_logs(root, mask, 0, source, errors):
                    stem = path.with_suffix("").stem if path.suffix == ".zst" else path.stem
                    sid = stem[-36:] if source == "Codex" else stem
                    if source == "Claude" and mask.endswith("/subagents/agent-*.jsonl"):
                        sid = path.parents[1].name + "/" + stem[len("agent-"):]
                    session = reader.digest(source + ":" + sid)
                    groups.setdefault(session, []).append((path, st, source, sid))
        except (OSError, RuntimeError):
            errors.add(source)
    for items in groups.values():
        items.sort(key=lambda item: (item[1].st_mtime_ns, str(item[0])), reverse=True)
    return groups, available, errors


def signature(items, binary):
    # The filename contains a digest only. Never store transcript paths or raw identifiers.
    key = [(str(p), st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
           for p, st, _, _ in items]
    return reader.digest(repr((SCHEMA, bool(binary), key))) + ".events"


@contextmanager
def stream_log(path, original, binary):
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        current = os.fstat(fd)
        if not os.path.samestat(current, original) or not stat.S_ISREG(current.st_mode):
            raise OSError("Source changed")
        if path.suffix != ".zst":
            yield handle
            return
        if not binary:
            raise OSError("Missing zstd")
        # No shell, filenames or arguments from the transcript reach the decoder.
        with subprocess.Popen([binary, "-qdc", "-M128MB"], stdin=handle, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, env={"PATH": "/usr/bin:/bin"}) as proc:
            try:
                yield proc.stdout
                proc.stdout.close()
                if proc.wait() != 0:
                    raise OSError("Incomplete archive")
            finally:
                if proc.poll() is None:
                    proc.terminate()


def parse(stream, session, limit):
    consumed = 0
    while consumed < limit:
        line = stream.readline(min(limit - consumed, reader.MAX_LINE + 1))
        if not line:
            break
        consumed += len(line)
        if len(line) > reader.MAX_LINE:
            session.limited = True
            while not line.endswith(b"\n") and consumed < limit:
                line = stream.readline(min(limit - consumed, reader.MAX_LINE))
                if not line:
                    break
                consumed += len(line)
            continue
        if session.source == "Codex":
            head = line[:1536]
            if not any(key in head for key in CODEX):
                continue
        elif session.source == "Claude" and not any(key in line for key in CLAUDE):
            continue
        try:
            row = json.loads(line)
            if isinstance(row, dict):
                session.ingest(row)
        except BAD_ROW:
            session.limited = True
        if len(session.events) + len(session.fallback) >= MAX_RECORDS:
            session.limited = True
            break
    if consumed == MAX_INFLATED:
        session.limited = True
    session.finish()


class DelegatedSession(reader.Session):
    """Keep a separate identity for each matching parent and worker pair."""

    def __init__(self, source, sid, now):
        super().__init__(source, sid, now, since=1)
        self.sid, self.child = sid.split("/", 1)

    def ingest(self, row):
        if row.get("sessionId") != self.sid or row.get("agentId") != self.child or row.get("isSidechain") is not True:
            self.limited = True
            return
        super().ingest(dict(row, isSidechain=False))


def collect(items, binary, now, request_id=None):
    events, incomplete, dated = {}, False, False
    for path, st, source, sid in items:
        delegated = source == "Claude" and "/" in sid
        session = DelegatedSession(source, sid, now) if delegated else reader.Session(source, sid, now, since=1)
        try:
            with stream_log(path, st, binary) as stream:
                limit = MAX_INFLATED if path.suffix == ".zst" else min(st.st_size, MAX_INFLATED)
                parse(stream, session, limit)
        except OSError:
            incomplete = True
            continue
        dated |= session.dated
        incomplete |= session.limited
        for row in session.events.values():
            if request_id and row["id"] == request_id:
                return row["request"]
            if delegated:
                row["delegated"] = True
            row["request"] = ""
            events.setdefault(row["id"], row)
        if len(events) >= MAX_RECORDS:
            incomplete = True
            break
    if request_id:
        return ""
    return {"rows": list(events.values()), "limited": incomplete, "dated": dated}


def progress(done, total, skipped):
    print(json.dumps(dict(scanned=done, total=total, skipped=skipped)), flush=True)


def scan(home, emit=progress):
    directory = state_directory(home)
    fd = os.open(directory / "history.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+b") as lock:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return build(home, directory, emit)


def build(home, directory, emit):
    groups, available, errors = discover(home)
    binary = zstd()
    ordered = sorted(groups, key=lambda key: groups[key][0][1].st_mtime_ns, reverse=True)
    names = {key: signature(groups[key], binary) for key in ordered}
    try:
        previous = read_packed(directory / CATALOG)["files"]
    except (OSError, KeyError, ValueError, zlib.error):
        previous = {}
    keep = set(names.values()) | set(previous)
    occupied = 0
    for file in directory.iterdir():
        if SHARD.fullmatch(file.name):
            if file.name not in keep:
                file.unlink()
            else:
                occupied += file.lstat().st_blocks * 512
    files, flags = {}, []
    counts = {name: dict(name=name, sessions=0, actions=0) for name in reader.SOURCES}
    skipped = 0
    last = 0
    emit(0, len(groups), 0)
    now = time.time()
    for done, key in enumerate(ordered, 1):
        file = directory / names[key]
        source = groups[key][0][2]
        try:
            try:
                shard = read_packed(file)
            except (ValueError, OSError, zlib.error):
                shard = collect(groups[key], binary, now)
                data = packed(shard)
                if occupied + len(data) + 4096 > MAX_STORAGE:
                    raise OSError("Local index limit")
                write_atomic(file, data)
                occupied += file.stat().st_blocks * 512
            if shard["dated"]:
                available.add(source)
            if shard["limited"] or not shard["dated"]:
                skipped += 1
            rows = shard["rows"]
            if rows:
                counts[source]["actions"] += len(rows)
                counts[source]["sessions"] += 1
                flags.extend(row for row in rows if row["level"])
            files[file.name] = dict(source=source, session=key, newest=max(
                (row["time"] for row in rows if row["level"] == 0), default=0))
        except (OSError, ValueError, KeyError, zlib.error):
            skipped += 1
        if time.monotonic() - last > 0.25 or done == len(groups):
            emit(done, len(groups), skipped)
            last = time.monotonic()
    for source in counts:
        counts[source]["available"] = source in available
    actions = sum(c["actions"] for c in counts.values())
    sessions = sum(c["sessions"] for c in counts.values())
    high = sum(row["level"] == 2 for row in flags)
    summary = dict(actions=actions, sessions=sessions, sources=list(counts.values()), high=high,
                   medium=len(flags)-high, routine=actions-len(flags), total=len(groups),
                   scanned=len(groups), skipped=skipped, limited=bool(skipped or errors),
                   indexedAt=time.time())
    catalog = dict(summary=summary, files=files, flags=flags)
    write_atomic(directory / CATALOG, packed(catalog))
    return catalog


def request_for(home, query):
    event_id = query["id"]
    if not re.fullmatch(r"[0-9a-f]{24}", event_id):
        return ""
    key = query.get("session")
    if not key:
        catalog = read_packed(state_directory(home) / CATALOG)
        key = next((row["session"] for row in catalog["flags"] if row["id"] == event_id), None)
    items = discover(home)[0].get(key)
    return collect(items, zstd(), time.time(), event_id) if items else ""


def query_index(home, filters, catalog=None):
    """Read the last atomic snapshot. The review path never opens routine shards."""
    directory = state_directory(home)
    preview = catalog is not None
    if catalog is None:
        try:
            catalog = read_packed(directory / CATALOG)
        except FileNotFoundError:
            return dict(actions=0, sessions=0, sources=[], events=[], limited=True, high=0, medium=0,
                        routine=0, pendingHigh=0, pendingMedium=0, skipped=0, scanned=0, total=0,
                        matched=0, indexedAt=0)
    summary = catalog["summary"].copy()
    reviewed = set(filters.get("reviewed", []))
    level = filters.get("level", -1)
    status = filters.get("status", "all")
    text = filters.get("text", "").casefold().strip()
    category = filters.get("category")
    source = filters.get("source")
    session = filters.get("session")
    offset = max(0, int(filters.get("offset", 0)))
    limit = max(1, min(int(filters.get("limit", 200)), 600))
    severity = filters.get("sort", "severity") != "newest"

    def order(row):
        return (-row["level"] if severity else 0, -row["time"], row["id"])

    def matches(row):
        if category and row["category"] != category:
            return False
        return not text or any(text in row[key].casefold() for key in
                               ("source", "project", "title", "category", "detail", "outcome"))

    def included(row):
        return (not source or source == row["source"]) and (not session or session == row["session"])

    flags, pending = [], [0, 0, 0]
    for event in catalog["flags"]:
        key = event["id"] + ":" + event["outcome"] + ":" + event["title"]
        seen = key in reviewed
        if not seen:
            pending[event["level"]] += 1
        if ((status == "reviewed" and not seen) or (status == "pending" and seen)
                or level not in (-1, 3, event["level"]) or not included(event) or not matches(event)):
            continue
        flags.append(event)
    fields = dict(pendingHigh=pending[2], pendingMedium=pending[1])
    if session and filters.get("anchor") and level == -1 and not severity and status == "all":
        # Open the page containing the selected event even in a very long session.
        for file, meta in catalog["files"].items():
            if meta["session"] == session and SHARD.fullmatch(file):
                rows = [e for e in read_packed(directory / file)["rows"] if included(e) and matches(e)]
                rows.sort(key=order)
                position = next((i for i, e in enumerate(rows) if e["id"] == filters["anchor"]), 0)
                start = position // limit * limit
                summary.update(fields, start=start, events=rows[start:start+limit], matched=len(rows))
                return summary
    num = len(flags)
    flags.sort(key=order)
    if preview:
        rows = flags[:400]
        offset, limit = 0, 200
    elif severity or level not in (-1, 0) or status != "all":
        rows = flags[offset:offset+limit]
        offset = max(0, offset - num)
        limit -= len(rows)
    else:
        rows = []

    if level in (-1, 0) and status == "all":
        # A whole session can overlap many others. Merge by time using compact
        # references, so a deep page never holds or repeatedly sorts all prior rows.
        known = not (text or session or category)
        if known:
            if not source:
                num += summary["routine"]
            else:
                total = sum(item["actions"] for item in summary["sources"] if item["name"] == source)
                num += total - sum(row["source"] == source for row in catalog["flags"])

        pending_rows, page = [], []
        if not severity:
            pending_rows = [(-row["time"], row["id"], "", i) for i, row in enumerate(flags)]
            heapq.heapify(pending_rows)

        def drain(before):
            nonlocal offset
            while pending_rows and pending_rows[0][0] < before and len(page) < limit:
                _, _, filename, index = heapq.heappop(pending_rows)
                if offset:
                    offset -= 1
                else:
                    page.append((filename, index))

        def read_rows(filename):
            if not SHARD.fullmatch(filename):
                raise ValueError("Invalid cache entry")
            try:
                return read_packed(directory / filename)["rows"]
            except (OSError, ValueError, KeyError, zlib.error):
                summary["limited"] = True
                return []

        files = sorted(catalog["files"].items(), key=lambda item: -item[1]["newest"])
        for file, meta in files:
            if not meta["newest"] or not included(meta):
                continue
            # No unopened session can contain a more recent routine event.
            drain(-meta["newest"])
            if known and len(page) == limit:
                break
            for i, row in enumerate(read_rows(file)):
                if row["level"] or not matches(row):
                    continue
                if not known:
                    num += 1
                if len(page) < limit:
                    heapq.heappush(pending_rows, (-row["time"], row["id"], file, i))
        drain(float("inf"))

        # Rehydrate only this page, one file at a time.
        selected = {}
        for file, index in page:
            selected.setdefault(file, set()).add(index)
        events = {}
        for file, indices in selected.items():
            stored = read_rows(file) if file else flags
            for index in indices:
                if index < len(stored):
                    events[file, index] = stored[index]
        rows.extend(events[ref] for ref in page if ref in events)
    summary.update(fields, events=rows, matched=num)
    return summary


def main():
    os.umask(0o077)
    home = Path.home().resolve()
    if len(sys.argv) == 1:
        reply = query_index(home, {}, scan(home))
    else:
        filters = json.loads(sys.stdin.buffer.read(2 * 1024**2))
        if sys.argv[1] == "--request":
            reply = {"request": request_for(home, filters)}
        elif sys.argv[1] == "--query":
            reply = query_index(home, filters)
        else:
            return 2
    print(json.dumps(reply, separators=(",", ":"), allow_nan=False), flush=True)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, TypeError, KeyError, zlib.error):
        sys.exit(1)
