"""Tests for folder auto-recommendations and calendar signal matching."""
from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from fastapi.testclient import TestClient

from meeting_scribe import recommend
from meeting_scribe.config import Config
from meeting_scribe.daemon import db as db_mod
from meeting_scribe.daemon import server as server_mod
from meeting_scribe.integrations import t3code


def _cfg() -> Config:
    return Config({}, None)


class FolderRecommendationTests(unittest.TestCase):
    def test_recommends_by_recurring_attendees_ignoring_self_email(self) -> None:
        folders = [
            {"id": "f-glide", "name": "Glide", "t3_project": "/dev/glide"},
            {"id": "f-faos", "name": "FAOS", "t3_project": "/dev/faos"},
        ]
        filed = [
            {
                "id": "m-old-1",
                "folder_id": "f-glide",
                "title": "Support Sync",
                "summary_md": "Reviewed tickets with Amanda and Vishnu.",
                "calendar_json": json.dumps({
                    "title": "Weekly Support Sync",
                    "calendar_name": "Work",
                    "attendees": [
                        {"name": "Corey", "email": "corey@example.com"},
                        {"name": "Amanda", "email": "amanda@withglide.com"},
                        {"name": "Vishnu", "email": "vishnu@withglide.com"},
                    ],
                }),
            },
            {
                "id": "m-old-2",
                "folder_id": "f-faos",
                "title": "NetSuite Ops",
                "summary_md": "Celigo inventory sync with Dave.",
                "calendar_json": json.dumps({
                    "title": "FAOS Operations",
                    "calendar_name": "FAOS",
                    "attendees": [
                        {"name": "Corey", "email": "corey@example.com"},
                        {"name": "Dave", "email": "dave@faos.example"},
                    ],
                }),
            },
        ]
        new_meeting = {
            "id": "m-new",
            "title": "1:1 Catchup",
            "summary_md": "Discussed Q1 staffing and escalation queue.",
            "calendar_json": json.dumps({
                "title": "Corey / Amanda 1:1",
                "calendar_name": "Work",
                "attendees": [
                    {"name": "Corey", "email": "corey@example.com"},
                    {"name": "Amanda", "email": "amanda@withglide.com"},
                ],
            }),
        }

        rec = recommend.recommend_folder(_cfg(), new_meeting, folders, filed, use_llm=False)
        self.assertIsNotNone(rec)
        self.assertEqual(rec.folder_id, "f-glide")
        self.assertIn("Amanda", rec.reason)
        self.assertGreaterEqual(rec.confidence, 0.7)

    def test_recommends_by_direct_folder_name_without_history(self) -> None:
        folders = [
            {"id": "f-glide", "name": "Glide", "t3_project": "/dev/glide"},
            {"id": "f-faos", "name": "FAOS", "t3_project": "/dev/faos"},
        ]
        new_meeting = {
            "id": "m-new",
            "title": "2026-12-18 Glide onboarding triage",
            "summary_md": "## Action Items\n- [ ] Check Glide staging config",
        }
        rec = recommend.recommend_folder(_cfg(), new_meeting, folders, [], use_llm=False)
        self.assertIsNotNone(rec)
        self.assertEqual(rec.folder_id, "f-glide")

    def test_llm_fallback_classifies_when_signals_are_ambiguous(self) -> None:
        folders = [
            {"id": "f-theatre", "name": "Spotlight Theatre", "t3_project": "/dev/spotlight"},
            {"id": "f-glide", "name": "Glide", "t3_project": "/dev/glide"},
        ]
        new_meeting = {
            "id": "m-new",
            "title": "Stage lighting budget",
            "summary_md": "Discussed rehearsal schedule, tickets, and microphones for Into the Woods.",
        }
        fake_llm_reply = json.dumps({
            "folder_id": "f-theatre",
            "confidence": 0.88,
            "reason": "Covers rehearsals and stage production for Spotlight Theatre.",
        })
        with mock.patch("meeting_scribe.llm._generate", return_value=fake_llm_reply):
            rec = recommend.recommend_folder(_cfg(), new_meeting, folders, [], use_llm=True)
        self.assertIsNotNone(rec)
        self.assertEqual(rec.folder_id, "f-theatre")
        self.assertEqual(rec.source, "llm")
        self.assertAlmostEqual(rec.confidence, 0.88)

    def test_daemon_calendar_recommend_and_dismiss_endpoints(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db = db_mod.Database(Path(tmp) / "meetings.db")
            prev_db, prev_tok = server_mod.DB, server_mod.TOKEN
            server_mod.DB = db
            server_mod.TOKEN = "tok"
            client = TestClient(server_mod.app)
            headers = {"Authorization": "Bearer tok"}
            try:
                f_glide = db.create_folder("Glide", t3_project="/dev/glide")
                db.create_folder("FAOS", t3_project="/dev/faos")
                db.upsert_meeting(
                    "m-past", status="done", title="Glide Weekly",
                    folder_id=f_glide["id"],
                    calendar_json=json.dumps({
                        "title": "Glide Weekly",
                        "calendar_name": "Work",
                        "attendees": [{"name": "Vishnu", "email": "vishnu@withglide.com"}],
                    }),
                )
                db.upsert_meeting("m-new", status="done", title="Quick chat", summary_md="Follow up on tickets")

                r = client.put(
                    "/v1/meetings/m-new/calendar",
                    headers=headers,
                    json={
                        "title": "Glide Weekly",
                        "calendar_name": "Work",
                        "attendees": [{"name": "Vishnu", "email": "vishnu@withglide.com"}],
                    },
                )
                self.assertEqual(r.status_code, 200)
                m = r.json()["meeting"]
                self.assertEqual(m["suggested_folder_id"], f_glide["id"])
                self.assertEqual(m["calendar"]["title"], "Glide Weekly")

                # Dismissing clears and suppresses future auto-suggestions
                r = client.post("/v1/meetings/m-new/dismiss-suggestion", headers=headers)
                self.assertEqual(r.status_code, 200)
                r = client.post("/v1/meetings/m-new/recommend-folder", headers=headers, json={"use_llm": False})
                self.assertIsNone(r.json()["meeting"]["suggested_folder_id"])

                # Moving to a folder clears any pending suggestion
                db.update_meeting("m-new", suggestion_dismissed=0, suggested_folder_id=f_glide["id"])
                r = client.patch("/v1/meetings/m-new", headers=headers, json={"folder_id": f_glide["id"]})
                self.assertEqual(r.json()["meeting"]["folder_id"], f_glide["id"])
                self.assertIsNone(r.json()["meeting"]["suggested_folder_id"])
            finally:
                server_mod.DB, server_mod.TOKEN = prev_db, prev_tok
                db.close()

    def test_t3_list_projects_reads_active_projects_sorted(self) -> None:
        import sqlite3
        with tempfile.TemporaryDirectory() as tmp:
            t3_home = Path(tmp)
            ud = t3_home / "userdata"
            ud.mkdir()
            conn = sqlite3.connect(str(ud / "statev2.sqlite"))
            conn.executescript(
                """
                CREATE TABLE projection_projects (
                  project_id TEXT PRIMARY KEY,
                  title TEXT,
                  workspace_root TEXT,
                  pinned_at TEXT,
                  archived_at TEXT,
                  deleted_at TEXT
                );
                INSERT INTO projection_projects VALUES
                  ('p-scratch', 'No project', '/Users/u/.t3/scratch', NULL, NULL, NULL),
                  ('p-beta', 'beta-app', '/Users/u/dev/beta', NULL, NULL, NULL),
                  ('p-alpha', 'alpha-app', '/Users/u/dev/alpha', '2026-12-01T00:00:00Z', NULL, NULL),
                  ('p-arch', 'old-app', '/Users/u/dev/old', NULL, '2026-11-01T00:00:00Z', NULL),
                  ('p-del', 'gone-app', '/Users/u/dev/gone', NULL, NULL, '2026-11-02T00:00:00Z');
                """
            )
            conn.close()
            projects = t3code.list_projects(home_dir=t3_home)
            self.assertEqual([p["title"] for p in projects], ["alpha-app", "beta-app", "No project"])
            self.assertTrue(projects[0]["pinned"])
            self.assertTrue(projects[-1]["is_scratch"])

            # Missing home returns empty cleanly
            self.assertEqual(t3code.list_projects(home_dir=Path(tmp) / "missing"), [])

    def test_bulk_auto_categorize_plan_and_apply(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            db = db_mod.Database(Path(tmp) / "meetings.db")
            prev_db, prev_tok = server_mod.DB, server_mod.TOKEN
            server_mod.DB = db
            server_mod.TOKEN = "tok"
            client = TestClient(server_mod.app)
            headers = {"Authorization": "Bearer tok"}
            try:
                db.upsert_meeting("m1", status="done", title="Alpha roadmap", summary_md="Plan Q1 alpha release")
                db.upsert_meeting("m2", status="done", title="Alpha bugs", summary_md="Triage alpha staging bugs")
                db.upsert_meeting("m3", status="done", title="Beta design", summary_md="Review beta homepage")

                fake_t3_projects = [
                    {"id": "p1", "title": "alpha", "workspace_root": "/Users/u/dev/alpha", "pinned": True, "is_scratch": False},
                    {"id": "p2", "title": "beta", "workspace_root": "/Users/u/dev/beta", "pinned": False, "is_scratch": False},
                ]
                fake_llm_plan = json.dumps({
                    "folders": [
                        {"key": "new:1", "name": "Alpha", "t3_project": "/Users/u/dev/alpha"},
                        {"key": "new:2", "name": "Beta", "t3_project": "/Users/u/dev/beta"},
                    ],
                    "assignments": [
                        {"meeting_id": "m1", "folder_key": "new:1", "confidence": 0.92, "reason": "Alpha roadmap"},
                        {"meeting_id": "m2", "folder_key": "new:1", "confidence": 0.9, "reason": "Alpha bugs"},
                        {"meeting_id": "m3", "folder_key": "new:2", "confidence": 0.88, "reason": "Beta design"},
                    ],
                })

                with mock.patch.object(t3code, "list_projects", return_value=fake_t3_projects), \
                     mock.patch("meeting_scribe.llm._generate", return_value=fake_llm_plan):
                    r = client.post("/v1/folders/auto-categorize/plan", headers=headers, json={})
                self.assertEqual(r.status_code, 200)
                plan = r.json()["plan"]
                self.assertEqual(len(plan["folders"]), 2)
                self.assertEqual(plan["folders"][0]["name"], "Alpha")
                self.assertEqual(plan["folders"][0]["t3_project"], "/Users/u/dev/alpha")
                self.assertEqual(len(plan["folders"][0]["meetings"]), 2)

                apply_body = {
                    "folders": [
                        {
                            "existing_id": f["existing_id"],
                            "name": f["name"],
                            "t3_project": f["t3_project"],
                            "meeting_ids": [m["meeting_id"] for m in f["meetings"]],
                        }
                        for f in plan["folders"]
                    ]
                }
                r = client.post("/v1/folders/auto-categorize/apply", headers=headers, json=apply_body)
                self.assertEqual(r.status_code, 200)
                self.assertEqual(r.json()["created_folders"], 2)
                self.assertEqual(r.json()["moved_meetings"], 3)
                self.assertIsNotNone(db.get_meeting("m1")["folder_id"])
                self.assertIsNotNone(db.get_meeting("m3")["folder_id"])
            finally:
                server_mod.DB, server_mod.TOKEN = prev_db, prev_tok
                db.close()


if __name__ == "__main__":
    unittest.main()
