"""SQLite meetings index. Written only by the daemon; a rebuildable CACHE.

The durable truth is the filesystem — wav/log/transcript/notes files in the
recordings dir and the markdown notes in the output dir. `rebuild_from_disk`
repopulates the index by scanning those, so deleting meetings.db loses nothing.
"""
from __future__ import annotations

import re
import sqlite3
import threading
import uuid
from datetime import datetime
from pathlib import Path

from ..config import Config, expand
from .. import audio

STATUSES = ("recording", "recorded", "queued", "transcribing", "summarizing",
            "writing_outputs", "done", "failed")

_SCHEMA = """
CREATE TABLE IF NOT EXISTS folders (
  id         TEXT PRIMARY KEY,
  name       TEXT NOT NULL UNIQUE COLLATE NOCASE,
  t3_project TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS meetings (
  id              TEXT PRIMARY KEY,      -- recording stamp, e.g. 2026-07-06_10-00-00
  base_path       TEXT NOT NULL,
  started_at      TEXT,
  ended_at        TEXT,
  status          TEXT NOT NULL,
  title           TEXT,
  title_edited    INTEGER NOT NULL DEFAULT 0,  -- 1 = user-set title; reprocess keeps it
  summary_edited  INTEGER NOT NULL DEFAULT 0,  -- 1 = user-edited summary; app confirms before reprocess
  slug            TEXT,
  duration_sec    INTEGER,
  system_wav      TEXT,
  mic_wav         TEXT,
  transcript_path TEXT,
  notes_path      TEXT,
  summary_md      TEXT,
  warnings        TEXT,                  -- newline-joined capture warnings
  error           TEXT,
  folder_id       TEXT REFERENCES folders(id) ON DELETE SET NULL,
  calendar_json   TEXT,                  -- matched calendar event metadata (JSON)
  suggested_folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
  suggested_folder_reason TEXT,
  suggested_folder_confidence REAL,
  suggestion_dismissed INTEGER NOT NULL DEFAULT 0,
  created_at      TEXT NOT NULL,
  updated_at      TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS outputs (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  target     TEXT NOT NULL,
  status     TEXT NOT NULL,              -- ok | failed
  url        TEXT,
  detail     TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_meetings_started ON meetings(started_at DESC);
CREATE INDEX IF NOT EXISTS idx_outputs_meeting ON outputs(meeting_id);
"""

STAMP_RE = re.compile(r"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}$")


def _now() -> str:
    return datetime.now().isoformat(timespec="seconds")


def stamp_to_iso(stamp: str) -> str | None:
    try:
        return datetime.strptime(stamp, "%Y-%m-%d_%H-%M-%S").isoformat(timespec="seconds")
    except ValueError:
        return None


class Database:
    """Small thread-safe wrapper; one connection guarded by a lock (the daemon
    has exactly two writers: the request handlers and the job worker)."""

    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self._conn = sqlite3.connect(str(path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._conn.execute("PRAGMA journal_mode=WAL")
        self._conn.execute("PRAGMA foreign_keys=ON")
        self._conn.executescript(_SCHEMA)
        # CREATE TABLE IF NOT EXISTS never alters an existing table, so columns
        # added to _SCHEMA after a db was created need an explicit migration.
        cols = {r[1] for r in self._conn.execute("PRAGMA table_info(meetings)")}
        if "warnings" not in cols:
            self._conn.execute("ALTER TABLE meetings ADD COLUMN warnings TEXT")
            self._conn.commit()
        if "title_edited" not in cols:
            self._conn.execute(
                "ALTER TABLE meetings ADD COLUMN title_edited INTEGER NOT NULL DEFAULT 0")
            self._conn.commit()
        if "summary_edited" not in cols:
            self._conn.execute(
                "ALTER TABLE meetings ADD COLUMN summary_edited INTEGER NOT NULL DEFAULT 0")
            self._conn.commit()
        if "folder_id" not in cols:
            self._conn.execute(
                "ALTER TABLE meetings ADD COLUMN folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL")
            self._conn.commit()
        if "calendar_json" not in cols:
            self._conn.execute("ALTER TABLE meetings ADD COLUMN calendar_json TEXT")
            self._conn.commit()
        if "suggested_folder_id" not in cols:
            self._conn.execute(
                "ALTER TABLE meetings ADD COLUMN suggested_folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL")
            self._conn.commit()
        if "suggested_folder_reason" not in cols:
            self._conn.execute("ALTER TABLE meetings ADD COLUMN suggested_folder_reason TEXT")
            self._conn.commit()
        if "suggested_folder_confidence" not in cols:
            self._conn.execute("ALTER TABLE meetings ADD COLUMN suggested_folder_confidence REAL")
            self._conn.commit()
        if "suggestion_dismissed" not in cols:
            self._conn.execute(
                "ALTER TABLE meetings ADD COLUMN suggestion_dismissed INTEGER NOT NULL DEFAULT 0")
            self._conn.commit()
        self._conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_meetings_folder ON meetings(folder_id)")
        self._conn.commit()
        self._lock = threading.Lock()

    def close(self) -> None:
        self._conn.close()

    # --- meetings ------------------------------------------------------------

    def upsert_meeting(self, id: str, **fields) -> None:
        with self._lock:
            now = _now()
            row = self._conn.execute("SELECT id FROM meetings WHERE id=?", (id,)).fetchone()
            if row is None:
                fields.setdefault("status", "recorded")
                fields.setdefault("base_path", "")
                cols = ["id", "created_at", "updated_at", *fields]
                vals = [id, now, now, *fields.values()]
                self._conn.execute(
                    f"INSERT INTO meetings ({','.join(cols)}) VALUES ({','.join('?' * len(cols))})", vals)
            else:
                sets = ", ".join(f"{k}=?" for k in fields)
                self._conn.execute(
                    f"UPDATE meetings SET {sets}, updated_at=? WHERE id=?",
                    [*fields.values(), now, id])
            self._conn.commit()

    def update_meeting(self, id: str, **fields) -> None:
        with self._lock:
            sets = ", ".join(f"{k}=?" for k in fields)
            self._conn.execute(
                f"UPDATE meetings SET {sets}, updated_at=? WHERE id=?",
                [*fields.values(), _now(), id])
            self._conn.commit()

    def get_meeting(self, id: str) -> dict | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM meetings WHERE id=?", (id,)).fetchone()
        return dict(row) if row else None

    def list_meetings(self, limit: int = 100, offset: int = 0, q: str | None = None,
                      folder_id: str | None = None) -> list[dict]:
        sql = "SELECT * FROM meetings"
        where: list[str] = []
        args: list = []
        if q:
            where.append("(title LIKE ? OR slug LIKE ? OR summary_md LIKE ? OR id LIKE ?)")
            like = f"%{q}%"
            args += [like, like, like, like]
        if folder_id == "__unfiled__":
            where.append("folder_id IS NULL")
        elif folder_id:
            where.append("folder_id = ?")
            args.append(folder_id)
        if where:
            sql += " WHERE " + " AND ".join(where)
        sql += " ORDER BY COALESCE(started_at, id) DESC LIMIT ? OFFSET ?"
        args += [limit, offset]
        with self._lock:
            rows = self._conn.execute(sql, args).fetchall()
        return [dict(r) for r in rows]

    def delete_meeting(self, id: str) -> None:
        with self._lock:
            self._conn.execute("DELETE FROM meetings WHERE id=?", (id,))
            self._conn.commit()

    def meetings_in_status(self, *statuses: str) -> list[dict]:
        marks = ",".join("?" * len(statuses))
        with self._lock:
            rows = self._conn.execute(
                f"SELECT * FROM meetings WHERE status IN ({marks})", statuses).fetchall()
        return [dict(r) for r in rows]

    def list_filed_meetings(self, limit: int = 400) -> list[dict]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT id, folder_id, title, slug, summary_md, calendar_json, started_at "
                "FROM meetings WHERE folder_id IS NOT NULL "
                "ORDER BY COALESCE(started_at, id) DESC LIMIT ?",
                (limit,),
            ).fetchall()
        return [dict(r) for r in rows]

    # --- outputs -------------------------------------------------------------

    def add_output(self, meeting_id: str, target: str, ok: bool,
                   url: str | None, detail: str = "") -> None:
        with self._lock:
            self._conn.execute(
                "INSERT INTO outputs (meeting_id, target, status, url, detail, created_at) "
                "VALUES (?,?,?,?,?,?)",
                (meeting_id, target, "ok" if ok else "failed", url, detail, _now()))
            self._conn.commit()

    def outputs_for(self, meeting_id: str) -> list[dict]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM outputs WHERE meeting_id=? ORDER BY created_at DESC, id DESC",
                (meeting_id,)).fetchall()
        return [dict(r) for r in rows]

    def failed_outputs(self, target: str) -> list[dict]:
        """Summarized meetings whose latest push to `target` failed, oldest first."""
        with self._lock:
            rows = self._conn.execute(
                "SELECT o.meeting_id, o.detail FROM outputs o JOIN meetings m ON m.id = o.meeting_id "
                "WHERE o.target = ? AND o.status != 'ok' AND m.summary_md IS NOT NULL AND m.summary_md != '' "
                "AND o.id = (SELECT MAX(x.id) FROM outputs x "
                "            WHERE x.meeting_id = o.meeting_id AND x.target = o.target) "
                "ORDER BY o.id", (target,)).fetchall()
        return [dict(r) for r in rows]

    # --- folders -------------------------------------------------------------

    def list_folders(self) -> list[dict]:
        sql = """
            SELECT f.*, COUNT(m.id) AS meeting_count
            FROM folders f
            LEFT JOIN meetings m ON m.folder_id = f.id
            GROUP BY f.id
            ORDER BY LOWER(f.name) ASC
        """
        with self._lock:
            rows = self._conn.execute(sql).fetchall()
        return [dict(r) for r in rows]

    def get_folder(self, id: str) -> dict | None:
        sql = """
            SELECT f.*, COUNT(m.id) AS meeting_count
            FROM folders f
            LEFT JOIN meetings m ON m.folder_id = f.id
            WHERE f.id = ?
            GROUP BY f.id
        """
        with self._lock:
            row = self._conn.execute(sql, (id,)).fetchone()
        return dict(row) if row else None

    def create_folder(self, name: str, t3_project: str | None = None) -> dict:
        clean_name = name.strip()
        if not clean_name:
            raise ValueError("folder name cannot be empty")
        clean_project = (t3_project or "").strip() or None
        folder_id = uuid.uuid4().hex[:12]
        now = _now()
        with self._lock:
            try:
                self._conn.execute(
                    "INSERT INTO folders (id, name, t3_project, created_at, updated_at) "
                    "VALUES (?,?,?,?,?)",
                    (folder_id, clean_name, clean_project, now, now))
                self._conn.commit()
            except sqlite3.IntegrityError as e:
                raise ValueError(f"a folder named {clean_name!r} already exists") from e
        return self.get_folder(folder_id)

    def update_folder(self, id: str, **fields) -> dict | None:
        clean: dict = {}
        if "name" in fields:
            name = (fields["name"] or "").strip()
            if not name:
                raise ValueError("folder name cannot be empty")
            clean["name"] = name
        if "t3_project" in fields:
            clean["t3_project"] = (fields["t3_project"] or "").strip() or None
        if not clean:
            return self.get_folder(id)
        sets = ", ".join(f"{k}=?" for k in clean)
        with self._lock:
            try:
                cur = self._conn.execute(
                    f"UPDATE folders SET {sets}, updated_at=? WHERE id=?",
                    [*clean.values(), _now(), id])
                self._conn.commit()
            except sqlite3.IntegrityError as e:
                raise ValueError(f"a folder named {clean.get('name')!r} already exists") from e
            if cur.rowcount == 0:
                return None
        return self.get_folder(id)

    def delete_folder(self, id: str) -> bool:
        with self._lock:
            cur = self._conn.execute("DELETE FROM folders WHERE id=?", (id,))
            self._conn.commit()
        return cur.rowcount > 0

    # --- rebuild from disk ---------------------------------------------------

    def rebuild_from_disk(self, cfg: Config) -> int:
        """Scan the recordings dir (and markdown output dir) and add any
        meetings the index doesn't know about. Never overwrites existing rows.
        Returns the number of meetings added."""
        rec_dir = cfg.recordings_dir
        if not rec_dir or not rec_dir.is_dir():
            return 0

        bases: dict[str, dict] = {}
        for f in rec_dir.iterdir():
            name = f.name
            for suffix, key in ((".system.wav", "system_wav"), (".mic.wav", "mic_wav"),
                                (".system.flac", "system_wav"), (".mic.flac", "mic_wav"),
                                (".transcript.txt", "transcript_path"), (".notes.md", "notes_path")):
                if name.endswith(suffix):
                    stamp = name[:-len(suffix)]
                    if STAMP_RE.match(stamp):
                        bases.setdefault(stamp, {})[key] = str(f)
                    break

        added = 0
        for stamp, files in sorted(bases.items()):
            existing = self.get_meeting(stamp)
            if existing is not None:
                # Audio compressed outside the daemon: point the row at the .flac.
                moved = {k: files[k] for k in ("system_wav", "mic_wav")
                         if files.get(k) and existing.get(k) != files[k]
                         and not Path(existing.get(k) or "").is_file()}
                if moved:
                    self.update_meeting(stamp, **moved)
                continue
            wav = files.get("system_wav") or files.get("mic_wav")
            duration = audio.probe_duration_sec(Path(wav)) if wav else None
            self.upsert_meeting(
                stamp,
                base_path=str(rec_dir / stamp),
                started_at=stamp_to_iso(stamp),
                status="recorded",
                duration_sec=duration,
                **files,
            )
            added += 1

        self._link_markdown_outputs(cfg)
        return added

    def _link_markdown_outputs(self, cfg: Config) -> None:
        """Best-effort: pair `<date>-<slug>.md` notes with meetings by date.
        Only links when the date has exactly one meeting and one note file, so
        we never mis-attribute; ambiguous days stay `recorded` and can be
        reprocessed."""
        md_dir = expand(cfg.get("outputs", "markdown", "dir",
                                default="~/Documents/meeting-transcripts"))
        if not md_dir or not md_dir.is_dir():
            return

        notes_by_date: dict[str, list[Path]] = {}
        for f in md_dir.glob("*.md"):
            m = re.match(r"^(\d{4}-\d{2}-\d{2})-(.+)\.md$", f.name)
            if m:
                notes_by_date.setdefault(m.group(1), []).append(f)

        pending = [m for m in self.meetings_in_status("recorded") if not m["summary_md"]]
        by_date: dict[str, list[dict]] = {}
        for m in pending:
            by_date.setdefault(m["id"][:10], []).append(m)

        for date, meetings in by_date.items():
            notes = notes_by_date.get(date, [])
            if len(meetings) != 1 or len(notes) != 1:
                continue
            meeting, note_file = meetings[0], notes[0]
            slug = note_file.stem[11:]  # strip "YYYY-MM-DD-"
            try:
                text = note_file.read_text()
            except OSError:
                continue
            summary = _extract_summary(text)
            fields: dict = dict(
                status="done",
                slug=slug,
                title=f"{date} {slug.replace('-', ' ')}",
                summary_md=summary or None,
            )
            # The transcript must exist as its own durable file, or a later
            # re-push would rebuild the note with an empty transcript and
            # overwrite this one. Extract it back out of the note.
            if not meeting.get("transcript_path") and meeting.get("base_path"):
                transcript = _extract_section(text, "## Full Transcript")
                if transcript:
                    tp = Path(meeting["base_path"] + ".transcript.txt")
                    try:
                        if not tp.is_file():
                            tp.write_text(transcript)
                        fields["transcript_path"] = str(tp)
                    except OSError:
                        pass
            self.update_meeting(meeting["id"], **fields)
            self.add_output(meeting["id"], "markdown", True, str(note_file),
                            detail="linked on index rebuild")


def _extract_section(full_md: str, heading: str) -> str:
    """Text under `heading` (to the next same-level heading or EOF)."""
    idx = full_md.find(f"\n{heading}")
    if idx == -1:
        return ""
    body = full_md[idx + len(heading) + 1:]
    nxt = body.find("\n## ")
    if nxt != -1:
        body = body[:nxt]
    return body.strip()


def _extract_summary(full_md: str) -> str:
    """Pull the summary section back out of a full note file (everything after
    the metadata lines, before the My Notes / Full Transcript sections)."""
    lines = full_md.splitlines()
    body_start = 0
    for i, line in enumerate(lines[:8]):
        if line.startswith("_Date:") or line.startswith("_Audio:") or line.startswith("# "):
            body_start = i + 1
    body = "\n".join(lines[body_start:])
    for marker in ("\n## My Notes", "\n## Full Transcript"):
        idx = body.find(marker)
        if idx != -1:
            body = body[:idx]
    return body.strip().removesuffix("---").strip()
