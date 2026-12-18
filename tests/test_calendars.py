"""Tests for multi-calendar providers (Spark Desktop, Google Calendar, Microsoft Outlook)."""
from __future__ import annotations

import json
import sqlite3
import tempfile
import time
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

from fastapi.testclient import TestClient

from meeting_scribe.config import Config
from meeting_scribe.daemon import db as db_mod
from meeting_scribe.daemon import server as server_mod
from meeting_scribe.integrations import calendars


def _make_spark_db(path: Path, event_start: datetime, event_end: datetime) -> None:
    conn = sqlite3.connect(str(path))
    conn.executescript(
        """
        CREATE TABLE RDCALAPIAccount (pk INTEGER PRIMARY KEY, title TEXT);
        CREATE TABLE RDCALAPICollection (
            pk INTEGER PRIMARY KEY,
            refAccountPK INTEGER,
            hidden INTEGER DEFAULT 0,
            displayname TEXT,
            overridedDisplayname TEXT
        );
        CREATE TABLE RDCALAPIEvent (
            pk INTEGER PRIMARY KEY,
            refCollectionPK INTEGER,
            uid TEXT,
            summary TEXT,
            dstart INTEGER,
            dend INTEGER,
            allDay INTEGER DEFAULT 0,
            rrule TEXT
        );
        CREATE TABLE RecurringEventInstance (
            pk INTEGER PRIMARY KEY,
            dstart INTEGER,
            dend INTEGER,
            uid TEXT,
            collectionPk INTEGER
        );
        CREATE TABLE RDCALAPIOrganizer (pk INTEGER PRIMARY KEY, refEventPK INTEGER, name TEXT, email TEXT);
        CREATE TABLE RDCALAPIAttendee (pk INTEGER PRIMARY KEY, refEventPK INTEGER, name TEXT, email TEXT);
        """
    )
    ts_s = int(event_start.timestamp())
    ts_e = int(event_end.timestamp())
    conn.execute("INSERT INTO RDCALAPIAccount VALUES (1, 'Work')")
    conn.execute("INSERT INTO RDCALAPICollection VALUES (10, 1, 0, 'Work Calendar', '')")
    conn.execute("INSERT INTO RDCALAPICollection VALUES (11, 1, 1, 'Hidden Calendar', '')")
    # All-day banner (should be ignored)
    conn.execute(
        "INSERT INTO RDCALAPIEvent VALUES (100, 10, 'uid-allday', 'Company Holiday', ?, ?, 1, '')",
        (ts_s - 3600, ts_e + 3600),
    )
    # Recurring weekly event matched via RecurringEventInstance
    conn.execute(
        "INSERT INTO RDCALAPIEvent VALUES (101, 10, 'uid-weekly', 'Product Weekly', ?, ?, 0, 'FREQ=WEEKLY')",
        (ts_s - 7 * 86400, ts_e - 7 * 86400),
    )
    conn.execute(
        "INSERT INTO RecurringEventInstance VALUES (201, ?, ?, 'uid-weekly', 10)",
        (ts_s, ts_e),
    )
    conn.execute("INSERT INTO RDCALAPIOrganizer VALUES (1, 101, 'Alex Lead', 'alex@acme.example')")
    conn.execute("INSERT INTO RDCALAPIAttendee VALUES (1, 101, 'Sam Dev', 'sam@acme.example')")
    # Hidden calendar event (should be ignored)
    conn.execute(
        "INSERT INTO RDCALAPIEvent VALUES (102, 11, 'uid-hidden', 'Secret Block', ?, ?, 0, '')",
        (ts_s, ts_e),
    )
    conn.commit()
    conn.close()


class MultiCalendarTests(unittest.TestCase):
    def test_spark_reads_recurring_instances_and_ignores_all_day_and_hidden(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            spark_db = Path(tmp) / "calendarsapi.sqlite"
            start = datetime(2026, 12, 18, 15, 0, 0, tzinfo=timezone.utc)
            end = start + timedelta(minutes=30)
            _make_spark_db(spark_db, start, end)

            cfg = Config({
                "calendars": {
                    "storage_dir": str(Path(tmp) / "cal"),
                    "spark": {"enabled": True, "db_path": str(spark_db)},
                }
            }, None)

            st = calendars.spark_status(cfg)
            self.assertTrue(st["detected"])
            self.assertEqual(st["account_count"], 1)
            self.assertEqual(st["calendar_count"], 1)

            local_start = start.astimezone().replace(tzinfo=None).isoformat(timespec="seconds")
            matched = calendars.match_meeting_event(cfg, local_start, duration_sec=1800)
            self.assertIsNotNone(matched)
            self.assertEqual(matched["title"], "Product Weekly")
            self.assertEqual(matched["calendar_name"], "Work Calendar")
            self.assertEqual(matched["source"], "spark")
            emails = {a["email"] for a in matched["attendees"]}
            self.assertEqual(emails, {"alex@acme.example", "sam@acme.example"})

    def test_google_and_microsoft_events_and_account_management(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cal_dir = Path(tmp) / "cals"
            gdir = cal_dir / "google"
            mdir = cal_dir / "microsoft"
            gdir.mkdir(parents=True)
            mdir.mkdir(parents=True)
            (gdir / "work-gmail.json").write_text(json.dumps({"email": "work@example.com"}))
            (mdir / "work-outlook.json").write_text(json.dumps({
                "email": "user@contoso.example",
                "access_token": "tok-123",
                "expires_at": int(time.time()) + 3600,
            }))

            cfg = Config({
                "calendars": {
                    "storage_dir": str(cal_dir),
                    "spark": {"enabled": False, "db_path": str(Path(tmp) / "nope.sqlite")},
                    "microsoft": {"client_id": "ms-client-id"},
                }
            }, None)

            self.assertEqual(len(calendars.list_google_accounts(cfg)), 1)
            self.assertEqual(len(calendars.list_microsoft_accounts(cfg)), 1)

            fake_ms_response = {
                "value": [
                    {
                        "subject": "Contoso Architecture Sync",
                        "isAllDay": False,
                        "isCancelled": False,
                        "start": {"dateTime": "2026-12-18T16:00:00.0000000"},
                        "end": {"dateTime": "2026-12-18T16:45:00.0000000"},
                        "organizer": {"emailAddress": {"name": "Dana", "address": "dana@contoso.example"}},
                        "attendees": [{"emailAddress": {"name": "Pat", "address": "pat@contoso.example"}}],
                    }
                ]
            }
            w_start = datetime(2026, 12, 18, 15, 45, 0, tzinfo=timezone.utc)
            w_end = datetime(2026, 12, 18, 17, 0, 0, tzinfo=timezone.utc)
            with mock.patch.object(calendars, "_http_get_json", return_value=fake_ms_response):
                evs = calendars.microsoft_events(cfg, w_start, w_end)
            self.assertEqual(len(evs), 1)
            self.assertEqual(evs[0]["title"], "Contoso Architecture Sync")
            self.assertEqual(evs[0]["source"], "microsoft")
            self.assertEqual({a["email"] for a in evs[0]["attendees"]}, {"dana@contoso.example", "pat@contoso.example"})

            self.assertTrue(calendars.disconnect_google_account(cfg, "work-gmail"))
            self.assertTrue(calendars.disconnect_microsoft_account(cfg, "work-outlook"))
            self.assertEqual(calendars.list_google_accounts(cfg), [])
            self.assertEqual(calendars.list_microsoft_accounts(cfg), [])

    def test_daemon_calendars_status_and_sync_enriches_meetings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            spark_db = Path(tmp) / "calendarsapi.sqlite"
            start = datetime(2026, 12, 18, 15, 0, 0, tzinfo=timezone.utc)
            _make_spark_db(spark_db, start, start + timedelta(minutes=30))
            local_start = start.astimezone().replace(tzinfo=None).isoformat(timespec="seconds")

            cfg = Config({
                "calendars": {
                    "storage_dir": str(Path(tmp) / "cals"),
                    "spark": {"enabled": True, "db_path": str(spark_db)},
                }
            }, None)
            db = db_mod.Database(Path(tmp) / "meetings.db")
            prev_db, prev_tok = server_mod.DB, server_mod.TOKEN
            server_mod.DB = db
            server_mod.TOKEN = "tok"
            client = TestClient(server_mod.app)
            headers = {"Authorization": "Bearer tok"}
            try:
                f_prod = db.create_folder("Product")
                db.upsert_meeting("m1", status="done", started_at=local_start, duration_sec=1800, title="Sync", summary_md="Notes")

                with mock.patch.object(server_mod, "cfg", return_value=cfg):
                    r = client.get("/v1/calendars", headers=headers)
                    self.assertEqual(r.status_code, 200)
                    self.assertTrue(r.json()["spark"]["detected"])

                    r = client.post("/v1/calendars/sync", headers=headers, json={})
                    self.assertEqual(r.status_code, 200)
                    self.assertEqual(r.json()["enriched"], 1)
                    self.assertEqual(r.json()["suggested"], 1)

                m = db.get_meeting("m1")
                self.assertIn("Product Weekly", m["calendar_json"])
                self.assertEqual(m["suggested_folder_id"], f_prod["id"])
            finally:
                server_mod.DB, server_mod.TOKEN = prev_db, prev_tok
                db.close()


if __name__ == "__main__":
    unittest.main()
