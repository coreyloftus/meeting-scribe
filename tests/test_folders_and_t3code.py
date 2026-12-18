"""Tests for meeting folders and T3 Code thread handoff."""
from __future__ import annotations

import json
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from fastapi.testclient import TestClient

from meeting_scribe.config import Config
from meeting_scribe.daemon import db as db_mod
from meeting_scribe.daemon import server as server_mod
from meeting_scribe.integrations import t3code


def _cfg(**overrides) -> Config:
    data = {
        "t3code": {
            "cli": "/fake/bin/t3",
            "default_project": "~/.t3/scratch",
            "prompt": "",
        }
    }
    data["t3code"].update(overrides)
    return Config(data, None)


class FolderDatabaseTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = Path(self._tmp.name) / "meetings.db"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_migrates_legacy_database_without_folders(self) -> None:
        conn = sqlite3.connect(str(self.db_path))
        conn.executescript(
            """
            CREATE TABLE meetings (
              id TEXT PRIMARY KEY,
              base_path TEXT NOT NULL,
              started_at TEXT,
              status TEXT NOT NULL,
              title TEXT,
              slug TEXT,
              summary_md TEXT,
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
            );
            INSERT INTO meetings (id, base_path, started_at, status, title, created_at, updated_at)
            VALUES ('2026-12-01_10-00-00', '/tmp/m1', '2026-12-01T10:00:00', 'done', 'Legacy Call', '2026-12-01T10:00:00', '2026-12-01T10:00:00');
            """
        )
        conn.close()

        db = db_mod.Database(self.db_path)
        try:
            m = db.get_meeting("2026-12-01_10-00-00")
            self.assertIsNotNone(m)
            self.assertIsNone(m["folder_id"])
            folder = db.create_folder("Glide", t3_project="/Users/dev/glide")
            db.update_meeting("2026-12-01_10-00-00", folder_id=folder["id"])
            self.assertEqual(db.get_meeting("2026-12-01_10-00-00")["folder_id"], folder["id"])
        finally:
            db.close()

    def test_folder_crud_filtering_and_delete_unassigns_meetings(self) -> None:
        db = db_mod.Database(self.db_path)
        try:
            f1 = db.create_folder("Glide", t3_project="/Users/dev/glide")
            f2 = db.create_folder("FAOS")
            with self.assertRaises(ValueError):
                db.create_folder("glide")  # case-insensitive duplicate

            db.upsert_meeting("m1", status="done", title="Standup", folder_id=f1["id"])
            db.upsert_meeting("m2", status="done", title="Unfiled Call")

            folders = {f["name"]: f for f in db.list_folders()}
            self.assertEqual(folders["Glide"]["meeting_count"], 1)
            self.assertEqual(folders["FAOS"]["meeting_count"], 0)

            self.assertEqual([m["id"] for m in db.list_meetings(folder_id=f1["id"])], ["m1"])
            self.assertEqual([m["id"] for m in db.list_meetings(folder_id="__unfiled__")], ["m2"])

            updated = db.update_folder(f2["id"], name="FAOS Ops", t3_project="/Users/dev/faos")
            self.assertEqual(updated["name"], "FAOS Ops")
            self.assertEqual(updated["t3_project"], "/Users/dev/faos")

            self.assertTrue(db.delete_folder(f1["id"]))
            self.assertIsNone(db.get_meeting("m1")["folder_id"])
        finally:
            db.close()


class T3CodeIntegrationTests(unittest.TestCase):
    def test_extract_action_items_and_build_prompt(self) -> None:
        summary = (
            "## Action Items\n"
            "- [ ] Corey to ship PR #42\n"
            "- [ ] Alex to test staging\n\n"
            "## Key Decisions\n"
            "- Launch Friday\n"
        )
        items = t3code.extract_action_items(summary)
        self.assertIn("Corey to ship PR #42", items)
        self.assertNotIn("Launch Friday", items)

        prompt = t3code.build_prompt(
            {
                "id": "2026-12-18_10-00-00",
                "title": "2026-12-18 Sprint Review",
                "started_at": "2026-12-18T10:00:00",
                "summary_md": summary,
                "transcript_path": "/tmp/call.transcript.txt",
            },
            transcript="Me: Let's ship PR #42 today.\nThem: Sounds good.",
            user_notes="Check error logs first",
            folder={"name": "Glide"},
        )
        self.assertIn("Corey to ship PR #42", prompt)
        self.assertIn("Me: Let's ship PR #42 today.", prompt)
        self.assertIn("Check error logs first", prompt)
        self.assertIn("**Folder:** Glide", prompt)

    def test_build_prompt_truncates_oversized_transcript(self) -> None:
        huge = "Me: hello world. " * 10_000
        prompt = t3code.build_prompt(
            {
                "id": "m1",
                "title": "Long Call",
                "summary_md": "## Action Items\n- [ ] Follow up",
                "transcript_path": "/tmp/long.transcript.txt",
            },
            transcript=huge,
        )
        self.assertLessEqual(len(prompt), t3code.MAX_MESSAGE_CHARS)
        self.assertIn("/tmp/long.transcript.txt", prompt)
        self.assertIn("truncated", prompt)

    def test_project_resolution_precedence_and_deep_link(self) -> None:
        cfg = _cfg(default_project="~/.t3/scratch")
        self.assertEqual(
            t3code.resolve_target_project(cfg, folder={"t3_project": "/dev/glide"}, override_project="proj-id-1"),
            "proj-id-1",
        )
        self.assertEqual(
            t3code.resolve_target_project(cfg, folder={"t3_project": "/dev/glide"}),
            "/dev/glide",
        )
        self.assertEqual(
            t3code.resolve_target_project(cfg, folder={"t3_project": None}),
            str(Path("~/.t3/scratch").expanduser()),
        )
        self.assertEqual(
            t3code.web_link_to_app_link("https://app.t3.codes/threads/env-1/thr%3A2"),
            "t3code://threads/env-1/thr%3A2",
        )

    def test_start_thread_runs_cli_and_fetches_link(self) -> None:
        cfg = _cfg()
        calls: list[list[str]] = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[1:3] == ["thread", "start"]:
                self.assertIn("Action Items", kwargs["input"])
                self.assertIn("Me: Hi", kwargs["input"])
                return subprocess.CompletedProcess(
                    cmd, 0, stdout=json.dumps({"threadId": "thr-1", "projectId": "proj-1", "runId": "r1"}), stderr=""
                )
            if cmd[1:3] == ["thread", "show"]:
                return subprocess.CompletedProcess(
                    cmd, 0, stdout=json.dumps({"thread": {"threadId": "thr-1", "link": "https://app.t3.codes/threads/env-1/thr-1"}}), stderr=""
                )
            raise AssertionError(f"unexpected cmd {cmd}")

        with mock.patch.object(t3code, "resolve_cli", return_value="/fake/bin/t3"), \
             mock.patch("meeting_scribe.integrations.t3code.subprocess.run", side_effect=fake_run):
            result = t3code.start_thread(
                cfg,
                {"id": "m1", "title": "2026-12-18 Client Sync", "summary_md": "## Action Items\n- [ ] Reply"},
                transcript="Me: Hi",
                folder={"name": "Glide", "t3_project": "/dev/glide"},
            )

        self.assertEqual(calls[0][-2:], ["/dev/glide", "-"])
        self.assertEqual(result["thread_id"], "thr-1")
        self.assertEqual(result["url"], "https://app.t3.codes/threads/env-1/thr-1")
        self.assertEqual(result["app_url"], "t3code://threads/env-1/thr-1")


class DaemonEndpointTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)
        self.db = db_mod.Database(self.tmp_path / "meetings.db")
        self._prev_db = server_mod.DB
        self._prev_token = server_mod.TOKEN
        server_mod.DB = self.db
        server_mod.TOKEN = "test-token"
        self.client = TestClient(server_mod.app)
        self.headers = {"Authorization": "Bearer test-token"}

    def tearDown(self) -> None:
        server_mod.DB = self._prev_db
        server_mod.TOKEN = self._prev_token
        self.db.close()
        self._tmp.cleanup()

    def test_folder_routes_and_t3code_handoff_route(self) -> None:
        tx_path = self.tmp_path / "m1.transcript.txt"
        tx_path.write_text("Me: We need to fix billing.\nThem: I will open a ticket.")
        self.db.upsert_meeting(
            "m1",
            base_path=str(self.tmp_path / "m1"),
            started_at="2026-12-18T11:00:00",
            status="done",
            title="Billing Sync",
            transcript_path=str(tx_path),
            summary_md="## Action Items\n- [ ] Open billing ticket",
        )

        # Create folder mapped to a T3 project
        r = self.client.post(
            "/v1/folders",
            headers=self.headers,
            json={"name": "Glide", "t3_project": "/Users/dev/glide"},
        )
        self.assertEqual(r.status_code, 200)
        folder_id = r.json()["folder"]["id"]

        # Assign meeting to folder
        r = self.client.patch(
            "/v1/meetings/m1",
            headers=self.headers,
            json={"folder_id": folder_id},
        )
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json()["meeting"]["folder_id"], folder_id)

        # Send to T3 Code and confirm folder's project is passed and output is stored
        fake_result = {
            "thread_id": "thr-99",
            "project_id": "proj-glide",
            "project": "/Users/dev/glide",
            "title": "Meeting: Billing Sync",
            "url": "https://app.t3.codes/threads/env-1/thr-99",
            "app_url": "t3code://threads/env-1/thr-99",
        }
        with mock.patch.object(t3code, "start_thread", return_value=fake_result) as start_mock:
            r = self.client.post("/v1/meetings/m1/t3code", headers=self.headers, json={})
        self.assertEqual(r.status_code, 200)
        body = r.json()
        self.assertEqual(body["app_url"], "t3code://threads/env-1/thr-99")
        self.assertEqual(start_mock.call_args.kwargs["folder"]["t3_project"], "/Users/dev/glide")

        outputs = self.db.outputs_for("m1")
        self.assertEqual(len(outputs), 1)
        self.assertEqual(outputs[0]["target"], "t3code")
        self.assertEqual(outputs[0]["url"], "https://app.t3.codes/threads/env-1/thr-99")


if __name__ == "__main__":
    unittest.main()
