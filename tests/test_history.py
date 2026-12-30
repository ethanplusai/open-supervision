"""Offline history tests with temporary, fabricated transcripts."""
import importlib.util
import json
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
from unittest import mock
import zlib

spec = importlib.util.spec_from_file_location("history", Path(__file__).resolve().parents[1] / "history.py")
history = importlib.util.module_from_spec(spec)
spec.loader.exec_module(history)

OLD = 1609502400
SID = "00000000-1234-1234-9876-123456789abc"


def message(role, body, offset=0):
    return dict(type=role, sessionId=SID, timestamp=OLD+offset, cwd="/sample/Paper",
                message=dict(role=role, content=body))


def tool(index, command):
    return message("assistant", [dict(type="tool_use", id=str(index), name="Bash",
                                       input={"command": command})], index)


def codex(key):
    return dict(type="event_msg", timestamp=OLD, payload=dict(type="item_completed", thread_id=SID,
                item=dict(type="CommandExecution", id=key, command="git status", cwd="/sample/Glass",
                          status="completed", exit_code=0)))


def lines(*items):
    return b"".join(json.dumps(item).encode() + b"\n" for item in items)


class HistoryTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.directory = self.home / ".local/state/open-supervision"
        self.claude = self.home / ".claude/projects/mock" / (SID + ".jsonl")
        self.codex = self.home / ".codex/sessions/2021/01/01" / ("rollout-day-" + SID + ".jsonl")
        self.archive = self.home / ".codex/archived_sessions" / self.codex.name
        for log in (self.claude, self.codex, self.archive):
            log.parent.mkdir(parents=True, exist_ok=True)

    def scan(self):
        steps = []
        result = history.scan(self.home, lambda *vals: steps.append(vals))
        self.assertEqual(steps[-1][0], steps[-1][1])
        return history.query_index(self.home, {}, result)

    def query(self, **filters):
        return history.query_index(self.home, filters)

    def test_old_events_and_selective_request(self):
        self.assertEqual(self.query()["indexedAt"], 0)
        prompt = "Check the typography in the navigation"
        self.claude.write_bytes(lines(message("user", prompt), tool(1, "git push --force"),
                                      tool(2, "rm badge.svg"), tool(3, "git status")))
        report = self.scan()
        self.assertEqual([report[key] for key in ("high", "medium", "routine")], [1, 1, 1])
        self.assertEqual([event["level"] for event in report["events"]], [2, 1, 0])
        event = report["events"][0]
        self.assertEqual(event["request"], "")
        self.assertEqual(history.request_for(self.home, event), prompt)
        self.assertEqual(stat.S_IMODE(self.directory.stat().st_mode), 0o700)
        for path in self.directory.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            if path.suffix != ".lock":
                body = zlib.decompress(path.read_bytes()).decode()
                for term in (prompt, SID, "git push --force", "/sample/", str(self.home)):
                    self.assertNotIn(term, body)
        self.claude.unlink()
        self.assertEqual(history.request_for(self.home, event), "")
        self.assertEqual(self.scan()["actions"], 0)

    def test_filtering_and_review_status(self):
        self.claude.write_bytes(lines(tool(1, "git push --force"), tool(2, "rm badge.svg"),
                                      tool(3, "git status")))
        self.codex.write_bytes(lines(codex("inspect")))
        first = self.scan()["events"][0]
        markers = [":".join(first[key] for key in ("id", "outcome", "title"))]
        pending = self.query(status="pending", reviewed=markers)
        self.assertEqual((pending["pendingHigh"], pending["pendingMedium"], pending["matched"]), (0, 1, 1))
        self.assertEqual(self.query(status="reviewed", reviewed=markers)["events"], [first])
        self.assertEqual(self.query(level=3)["matched"], 2)
        self.assertEqual(self.query(level=0)["matched"], 2)
        self.assertEqual(self.query(text="BADGE", source="Claude")["matched"], 1)
        self.assertEqual(self.query(session=first["session"])["matched"], 3)
        self.assertEqual(self.query(source="Codex")["events"][0]["project"], "Glass")
        self.assertEqual(self.query(sort="newest", limit=1)["events"][0]["time"], OLD + 3)
        self.assertEqual(self.query(level=2, offset=1)["events"], [])

    def test_delegated_events(self):
        child = self.claude.parent / SID / "subagents/agent-example.jsonl"
        child.parent.mkdir(parents=True)
        child.write_bytes(lines(dict(tool(1, "git status"), agentId="example", isSidechain=True),
                                dict(tool(2, "rm example.svg"), agentId="other", isSidechain=True)))
        self.claude.write_bytes(lines(tool(1, "git status")))
        data = self.scan()
        self.assertEqual(data["sessions"], 2)
        self.assertEqual(data["actions"], 2)
        self.assertEqual(sum(bool(x.get("delegated")) for x in data["events"]), 1)
        self.assertEqual(len({x["session"] for x in data["events"]}), 2)

    def test_session_anchor_and_category(self):
        self.claude.write_bytes(lines(tool(1, "git push --force"), tool(2, "rm badge.svg"), tool(3, "git status")))
        first = self.scan()["events"][0]
        page = self.query(session=first["session"], anchor=first["id"], sort="newest", limit=1)
        self.assertEqual(page["start"], 2)
        self.assertEqual(page["events"], [first])
        self.assertEqual(self.query(category="Git")["matched"], 2)
        self.assertEqual(self.query(category="Git", text="badge")["matched"], 0)

    def test_interleaved_pages_and_source_counts(self):
        self.claude.write_bytes(lines(tool(1, "git status"), tool(3, "git push --force"),
                                      tool(7, "rm other.svg"), tool(9, "git status")))
        self.codex.write_bytes(lines(*(dict(codex(str(i)), timestamp=OLD+i) for i in [1, 2, 4, 8, 10])))
        events = self.scan()["events"]
        self.assertEqual(len(events), 9)
        for kind in ("newest", "severity"):
            for filters in ({}, {"source": "Claude"}, {"level": 0}, {"level": 3}, {"text": "Status"}):
                expected = [e for e in events if ("source" not in filters or e["source"] == filters["source"])
                            and ("level" not in filters or (e["level"] > 0) == (filters["level"] == 3))
                            and ("text" not in filters or filters["text"].lower() in e["title"].lower())]
                expected.sort(key=lambda item: (-item["level"] if kind == "severity" else 0,
                                                -item["time"], item["id"]))
                for offset in range(0, 11, 2):
                    result = self.query(offset=offset, limit=2, sort=kind, **filters)
                    self.assertEqual(len(expected), result["matched"])
                    self.assertEqual(expected[offset:offset+2], result["events"])

    def test_full_index_beyond_initial_preview(self):
        self.claude.write_bytes(lines(*(tool(i, "git push --force" if i < 432 else "git status")
                                       for i in range(773))))
        result = self.scan()
        self.assertEqual((result["actions"], len(result["events"])), (773, 600))
        tail = self.query(level=2, offset=400, limit=200)
        self.assertEqual((tail["matched"], len(tail["events"])), (432, 32))
        self.assertEqual(self.query(level=0, offset=340)["events"][0]["time"], OLD+432)
        self.assertEqual(self.query(level=0, text="repository status")["matched"], 341)

    def test_duplicate_archives_and_reuse(self):
        self.codex.write_bytes(lines(codex("read")))
        self.archive.write_bytes(lines(codex("read"), codex("prior")))
        self.assertEqual(self.scan()["actions"], 2)
        with mock.patch.object(history, "collect", side_effect=AssertionError("Cache not reused")):
            self.assertEqual(self.scan()["sessions"], 1)
        self.codex.write_bytes(lines(codex("read"), codex("more")))
        self.assertEqual(self.scan()["actions"], 3)

    def test_snapshot_survives_interruption(self):
        self.claude.write_bytes(lines(tool(1, "ls")))
        self.assertEqual(self.scan()["actions"], 1)
        self.claude.write_bytes(lines(tool(1, "ls"), tool(2, "ls")))

        def cancel(done, *_):
            if done:
                raise InterruptedError()
        with self.assertRaises(InterruptedError):
            history.scan(self.home, cancel)
        self.assertEqual(self.query()["actions"], 1)
        with mock.patch.object(history, "collect", side_effect=AssertionError("Restart lost progress")):
            self.assertEqual(self.scan()["actions"], 2)

    def test_corrupt_and_oversized_records(self):
        self.claude.write_bytes(b"x" * (history.reader.MAX_LINE + 32) + b"\n" + lines(tool(1, "ls")))
        result = self.scan()
        self.assertEqual((result["skipped"], result["actions"]), (1, 1))
        next(self.directory.glob("*.events")).write_bytes(b"not an index")
        self.assertEqual(self.scan()["actions"], 1)
        self.assertEqual(self.query()["matched"], 1)

    def test_unreadable_archive_is_disclosed(self):
        self.archive.with_suffix(".jsonl.zst").write_bytes(b"unsupported")
        with mock.patch.object(history, "zstd", return_value=None):
            result = self.scan()
        self.assertEqual((result["actions"], result["skipped"], result["limited"]), (0, 1, True))

    def test_compressed_codex(self):
        binary = history.zstd()
        if not binary:
            self.skipTest("No trusted zstd installation")
        archive = self.archive.with_suffix(".jsonl.zst")
        archive.write_bytes(subprocess.check_output([binary, "-qc"], input=lines(codex("read"))))
        self.assertEqual(self.scan()["routine"], 1)

    def test_unsafe_index_path_and_storage_cap(self):
        self.claude.write_bytes(lines(tool(1, "git status")))
        self.directory.parent.mkdir(parents=True)
        self.directory.symlink_to(self.home)
        with self.assertRaises(PermissionError):
            self.scan()
        self.directory.unlink()
        with mock.patch.object(history, "MAX_STORAGE", 1):
            self.assertEqual(self.scan()["skipped"], 1)
        self.assertEqual(self.scan()["actions"], 1)


if __name__ == "__main__":
    unittest.main()
