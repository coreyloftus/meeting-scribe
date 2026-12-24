"""scribed HTTP server — the single source of truth for recording + meetings.

Run with `scribed serve` (or `scribe daemon serve`). Binds 127.0.0.1 only and
requires `Authorization: Bearer <token>` (token in ~/.local/state/meeting-scribe/
daemon.token) on every /v1 route except the Notion OAuth browser callback.
"""
from __future__ import annotations

import asyncio
import html
import json
import os
import shutil
import socket
import threading
import time
import webbrowser
from contextlib import asynccontextmanager
from datetime import datetime
from pathlib import Path

from fastapi import APIRouter, Depends, FastAPI, HTTPException, Request
from fastapi.responses import HTMLResponse, StreamingResponse
from pydantic import BaseModel

from .. import audio
from .. import config as config_mod
from .. import live as live_mod
from .. import process as process_mod
from .. import recommend as recommend_mod
from .. import recorder
from ..integrations import calendars as calendars_mod
from ..integrations import google_auth
from ..integrations import t3code as t3code_mod
from ..outputs import Note, REGISTRY, write_one
from ..recorder import HELPER_BIN
from . import DAEMON_VERSION
from . import state
from .db import Database
from .events import EventBus, sse_format
from .jobs import Job, JobQueue

BUS = EventBus()
JOBS = JobQueue()
DB: Database | None = None
TOKEN: str = ""
# Start and stop each check, then change, the session file; serialize them.
RECORDING_LOCK = threading.Lock()
# Browser consent runs on a background thread; the app learns the result via integrations_changed.
GOOGLE_CONNECT = {"running": False, "error": None}
GOOGLE_CAL_CONNECT = {"running": False, "error": None}
MICROSOFT_CAL_CONNECT = {"running": False, "error": None}
GOOGLE_TARGETS = ("gdrive", "gdocs")
# Trailing transcript of the current recording; None when not recording.
LIVE: live_mod.LiveTranscript | None = None

INTERRUPTED_STATUSES = ("queued", "transcribing", "summarizing", "writing_outputs")

SECRET_PATHS = config_mod.SECRET_PATHS
REDACTED = config_mod.REDACTED


def cfg():
    """Fresh config per use so PUT /config edits apply without a restart."""
    return config_mod.load()


# --- auth ---------------------------------------------------------------------

async def require_token(request: Request) -> None:
    auth = request.headers.get("authorization", "")
    if not TOKEN or auth != f"Bearer {TOKEN}":
        raise HTTPException(status_code=401, detail="missing or bad bearer token")


# --- serialization --------------------------------------------------------------

def meeting_public(m: dict, with_outputs: bool = True) -> dict:
    out = dict(m)
    cal_raw = out.pop("calendar_json", None)
    if cal_raw:
        try:
            out["calendar"] = json.loads(cal_raw)
        except ValueError:
            out["calendar"] = None
    else:
        out["calendar"] = None
    if with_outputs and DB is not None:
        out["outputs"] = DB.outputs_for(m["id"])
    return out


def meeting_detail(m: dict) -> dict:
    out = meeting_public(m)
    out["transcript"] = _read_optional(m.get("transcript_path"))
    out["user_notes"] = _read_optional(m.get("notes_path"))
    return out


def _read_optional(path: str | None) -> str | None:
    if path and Path(path).is_file():
        try:
            return Path(path).read_text()
        except OSError:
            return None
    return None


def _session_public() -> dict | None:
    s = recorder.load_session()
    if not s or not recorder.is_recording():
        return None
    elapsed = None
    try:
        started = datetime.fromisoformat(s.started_at)
        elapsed = int((datetime.now() - started).total_seconds())
    except ValueError:
        pass
    return {
        "meeting_id": Path(s.base).name,
        "started_at": s.started_at,
        "elapsed_sec": elapsed,
        "system_wav": s.system_wav,
        "mic_wav": s.mic_wav,
    }


def _note_from_meeting(m: dict) -> Note:
    """Rebuild a Note from indexed data + persisted files, for push jobs."""
    if not m.get("summary_md"):
        raise HTTPException(status_code=409,
                            detail="meeting has no summary yet — process it first")
    slug = m.get("slug") or "meeting-notes"
    date = (m.get("started_at") or m["id"])[:10]
    return Note(
        title=m.get("title") or f"{date} {slug.replace('-', ' ')}",
        date=date,
        slug=slug,
        summary_md=m["summary_md"],
        transcript=_read_optional(m.get("transcript_path")) or "",
        audio_path=_audio_label(m),
        audio_files=[m[k] for k in ("system_wav", "mic_wav") if m.get(k)],
        user_notes=_read_optional(m.get("notes_path")),
        warnings=[w for w in (m.get("warnings") or "").split("\n") if w],
        previous_urls=_previous_urls(m["id"]),
    )


def _audio_label(m: dict, compressed: bool | None = None) -> str | None:
    if not m.get("base_path"):
        return None
    if compressed is None:
        compressed = str(m.get("mic_wav") or m.get("system_wav") or "").endswith(".flac")
    return m["base_path"] + (".*.flac" if compressed else ".*.wav")


def _compress_audio(meeting_id: str, m: dict) -> None:
    """Swap the meeting's wavs for lossless FLAC. Failures keep the wav and only log."""
    moved: dict[str, str] = {}
    for key in ("system_wav", "mic_wav"):
        p = Path(m.get(key) or "")
        if p.suffix == ".wav" and p.is_file():
            try:
                moved[key] = str(audio.compress_to_flac(p))
            except Exception as e:
                print(f"[scribed] compress {p.name} failed: {e}")
    if moved:
        DB.update_meeting(meeting_id, **moved)


def _previous_urls(meeting_id: str) -> dict[str, str]:
    """Latest successful url per target (outputs_for is newest first)."""
    urls: dict[str, str] = {}
    for o in DB.outputs_for(meeting_id):
        if o["status"] == "ok" and o.get("url"):
            urls.setdefault(o["target"], o["url"])
    return urls


# --- job handlers ----------------------------------------------------------------

def _enrich_meeting_calendar(meeting_id: str, force: bool = False) -> bool:
    """Attach the best overlapping calendar event from server-side providers (Spark/Google/Microsoft)."""
    m = DB.get_meeting(meeting_id)
    if m is None or (m.get("calendar_json") and not force):
        return False
    ev = calendars_mod.match_meeting_event(cfg(), m.get("started_at"), m.get("duration_sec"))
    if not ev:
        return False
    DB.update_meeting(meeting_id, calendar_json=json.dumps(ev))
    return True


def _recommend_and_save(meeting_id: str, use_llm: bool = True, force: bool = False) -> bool:
    """Compute and persist a folder suggestion for an unfiled meeting. Non-fatal."""
    try:
        _enrich_meeting_calendar(meeting_id)
    except Exception:
        pass
    m = DB.get_meeting(meeting_id)
    if m is None or m.get("folder_id"):
        return False
    if not force and m.get("suggestion_dismissed"):
        return False
    folders = DB.list_folders()
    if not folders:
        return False
    filed = DB.list_filed_meetings()
    transcript = _read_optional(m.get("transcript_path"))
    rec = recommend_mod.recommend_folder(
        cfg(), m, folders, filed, transcript=transcript, use_llm=use_llm
    )
    if rec is not None:
        DB.update_meeting(
            meeting_id,
            suggested_folder_id=rec.folder_id,
            suggested_folder_reason=rec.reason,
            suggested_folder_confidence=rec.confidence,
            suggestion_dismissed=0,
        )
        return True
    if force and m.get("suggested_folder_id"):
        DB.update_meeting(
            meeting_id,
            suggested_folder_id=None,
            suggested_folder_reason=None,
            suggested_folder_confidence=None,
        )
    return False


def _handle_process(job: Job) -> None:
    m = DB.get_meeting(job.meeting_id)
    if m is None:
        raise RuntimeError(f"unknown meeting {job.meeting_id}")
    if not (m.get("system_wav") or m.get("mic_wav")):
        raise RuntimeError("meeting has no audio files on disk")

    def on_phase(phase: str, pct: float | None) -> None:
        job.phase, job.pct = phase, pct
        DB.update_meeting(job.meeting_id, status=phase)
        BUS.publish("job_progress", job_id=job.id, meeting_id=job.meeting_id,
                    phase=phase, pct=pct)

    try:
        result = process_mod.process(
            cfg(), m.get("system_wav"), m.get("mic_wav"),
            audio_label=_audio_label(m, compressed=cfg().compress_audio),
            meeting_date=(m.get("started_at") or m["id"])[:10],
            title=m.get("title") if m.get("title_edited") else None,
            on_phase=on_phase,
            # Reprocess re-transcribes; a retry after a failed summary may reuse the transcript.
            force_transcribe=(job.type == "reprocess"
                              and not job.options.get("reuse_transcript")),
            previous_urls=_previous_urls(job.meeting_id), defer_drive=True)
    except Exception as e:
        DB.update_meeting(job.meeting_id, status="failed", error=str(e))
        BUS.publish("meeting_updated", meeting_id=job.meeting_id, status="failed",
                    error=str(e))
        raise

    note = result.note
    DB.update_meeting(
        job.meeting_id, status="done", error=None, summary_edited=0,
        title=note.title, slug=note.slug, summary_md=note.summary_md,
        warnings="\n".join(result.warnings) if result.warnings else None,
        transcript_path=str(result.transcript_path) if result.transcript_path else None)
    for r in result.outputs:
        DB.add_output(job.meeting_id, r.target, r.ok, r.url, r.detail)
        BUS.publish("output_pushed", meeting_id=job.meeting_id, target=r.target,
                    ok=r.ok, url=r.url, detail=r.detail)
        _announce_google_expired(r.target, r.ok)
    try:
        _enrich_meeting_calendar(job.meeting_id)
    except Exception as e:
        print(f"[scribed] calendar enrichment failed for {job.meeting_id}: {e}")
    try:
        _recommend_and_save(job.meeting_id, use_llm=True)
    except Exception as e:
        print(f"[scribed] folder recommendation failed for {job.meeting_id}: {e}")
    BUS.publish("meeting_updated", meeting_id=job.meeting_id, status="done")
    if cfg().compress_audio:
        _compress_audio(job.meeting_id, m)
    if "gdrive" in cfg().enabled_outputs():
        JOBS.submit("push", job.meeting_id, {"target": "gdrive"})


def _announce_google_expired(target: str, ok: bool) -> None:
    """Tell the app to show its reconnect prompt when an upload hits an expired sign-in."""
    if not ok and target in GOOGLE_TARGETS and google_auth.needs_reconnect(cfg()):
        BUS.publish("integrations_changed")


def _retry_google_uploads() -> int:
    """Queue every upload that failed only because of the Google sign-in. Returns how many."""
    busy = {(j.meeting_id, j.options.get("target")) for j in [JOBS.active(), *JOBS.queued()] if j}
    count = 0
    for target in GOOGLE_TARGETS:
        if target not in cfg().enabled_outputs():
            continue
        for row in DB.failed_outputs(target):
            if google_auth.is_auth_failure(row["detail"]) and (row["meeting_id"], target) not in busy:
                JOBS.submit("push", row["meeting_id"], {"target": target})
                count += 1
    if count:
        print(f"[scribed] retrying {count} upload(s) after Google sign-in", flush=True)
    return count


def _handle_push(job: Job) -> None:
    m = DB.get_meeting(job.meeting_id)
    if m is None:
        raise RuntimeError(f"unknown meeting {job.meeting_id}")
    note = _note_from_meeting(m)
    target = job.options.get("target", "")
    r = write_one(cfg(), note, target, job.options.get("options"))
    DB.add_output(job.meeting_id, r.target, r.ok, r.url, r.detail)
    BUS.publish("output_pushed", meeting_id=job.meeting_id, target=r.target,
                ok=r.ok, url=r.url, detail=r.detail)
    BUS.publish("meeting_updated", meeting_id=job.meeting_id, status=m["status"])
    _announce_google_expired(r.target, r.ok)
    if not r.ok:
        raise RuntimeError(f"push to {target} failed: {r.detail}")


JOBS.register("process", _handle_process)
JOBS.register("reprocess", _handle_process)
JOBS.register("push", _handle_push)


# --- startup reconcile -------------------------------------------------------------

def reconcile(db: Database) -> None:
    added = db.rebuild_from_disk(cfg())
    if added:
        print(f"[scribed] index: added {added} meeting(s) from disk")

    # Interrupted jobs -> failed; the audio is safe and reprocess re-queues.
    for m in db.meetings_in_status(*INTERRUPTED_STATUSES):
        db.update_meeting(m["id"], status="failed",
                          error="daemon restarted while processing — audio is safe, retry")

    # A live recording survives a daemon restart; a dead one becomes `recorded`.
    s = recorder.load_session()
    if s is not None:
        mid = Path(s.base).name
        base = {"base_path": s.base, "started_at": s.started_at,
                "system_wav": s.system_wav, "mic_wav": s.mic_wav}
        if recorder.is_recording():
            db.upsert_meeting(mid, status="recording", **base)
            _start_live(s)
            print(f"[scribed] resumed tracking live recording {mid}")
        else:
            db.upsert_meeting(mid, status="recorded",
                              ended_at=datetime.now().isoformat(timespec="seconds"), **base)
            recorder.SESSION_FILE.unlink(missing_ok=True)
            print(f"[scribed] found stale session {mid}; marked recorded")

    for m in db.meetings_in_status("recording"):
        if not recorder.is_recording() or Path(recorder.load_session().base).name != m["id"]:
            db.update_meeting(m["id"], status="recorded")


def _start_live(s: recorder.Session) -> None:
    global LIVE
    _stop_live()
    c = cfg()
    if c.engine != "parakeet":
        return
    mid = Path(s.base).name
    LIVE = live_mod.LiveTranscript(
        c, mid, s.system_wav, s.mic_wav,
        on_update=lambda: BUS.publish("live_transcript", meeting_id=mid))
    LIVE.start()


def _stop_live() -> None:
    global LIVE
    if LIVE is not None:
        LIVE.stop()
        LIVE = None


async def _ticker() -> None:
    while True:
        await asyncio.sleep(1)
        s = _session_public()
        if s:
            BUS.publish("tick", meeting_id=s["meeting_id"], elapsed_sec=s["elapsed_sec"])


# --- app ---------------------------------------------------------------------------

@asynccontextmanager
async def lifespan(app: FastAPI):
    loop = asyncio.get_running_loop()
    BUS.attach_loop(loop)
    JOBS.start()
    # Reconcile in a worker thread WITHOUT awaiting it: scanning the recordings
    # or notes folders can block indefinitely on a macOS folder-permission (TCC)
    # check — that must never keep /v1/status from answering. The index fills
    # in as soon as the scan completes (or the user grants access).
    loop.run_in_executor(None, _reconcile_safely)
    tick_task = asyncio.create_task(_ticker())
    yield
    tick_task.cancel()


def _reconcile_safely() -> None:
    try:
        reconcile(DB)
        print("[scribed] startup reconcile complete")
    except Exception as e:
        print(f"[scribed] startup reconcile failed: {e}")


app = FastAPI(title="scribed", version=DAEMON_VERSION, lifespan=lifespan)
# Every route needs the bearer token except the Notion OAuth callback (a browser redirect).
api = APIRouter(dependencies=[Depends(require_token)])


class PushBody(BaseModel):
    target: str
    options: dict | None = None


class NotesBody(BaseModel):
    notes: str


class ReprocessBody(BaseModel):
    options: dict | None = None


class MeetingPatch(BaseModel):
    title: str | None = None
    summary_md: str | None = None
    folder_id: str | None = None


class FolderCreate(BaseModel):
    name: str
    t3_project: str | None = None


class FolderPatch(BaseModel):
    name: str | None = None
    t3_project: str | None = None


class T3CodeBody(BaseModel):
    project: str | None = None


class CalendarAttendee(BaseModel):
    name: str = ""
    email: str = ""


class CalendarEventBody(BaseModel):
    title: str = ""
    calendar_name: str = ""
    start: str | None = None
    end: str | None = None
    attendees: list[CalendarAttendee] = []


class RecommendBody(BaseModel):
    use_llm: bool = True
    force: bool = False


class BulkPlanBody(BaseModel):
    limit: int = 80


class BulkApplyFolder(BaseModel):
    existing_id: str | None = None
    name: str
    t3_project: str | None = None
    meeting_ids: list[str] = []


class BulkApplyBody(BaseModel):
    folders: list[BulkApplyFolder] = []


class SparkCalendarToggleBody(BaseModel):
    enabled: bool


class CalendarSyncBody(BaseModel):
    limit: int = 40
    force: bool = False


@api.get("/v1/status")
def get_status():
    active = JOBS.active()
    return {
        "recording": recorder.is_recording(),
        "session": _session_public(),
        "active_job": active.public() if active else None,
        "queued_jobs": [j.public() for j in JOBS.queued()],
        "daemon_version": DAEMON_VERSION,
    }


@api.get("/v1/events")
async def get_events():
    async def stream():
        q = BUS.subscribe()
        try:
            yield sse_format({"type": "hello", "status": get_status()})
            while True:
                try:
                    event = await asyncio.wait_for(q.get(), timeout=15)
                    yield sse_format(event)
                except asyncio.TimeoutError:
                    yield ": keepalive\n\n"
        finally:
            BUS.unsubscribe(q)
    return StreamingResponse(stream(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-cache"})


@api.post("/v1/start")
def post_start():
    with RECORDING_LOCK:
        return _start()


def _start():
    try:
        s = recorder.start(cfg())
    except recorder.RecorderError as e:
        code = 409 if "Already recording" in str(e) else 500
        raise HTTPException(status_code=code, detail=str(e))
    mid = Path(s.base).name
    DB.upsert_meeting(mid, base_path=s.base, started_at=s.started_at,
                      status="recording", system_wav=s.system_wav, mic_wav=s.mic_wav)
    _start_live(s)
    BUS.publish("recording_started", meeting_id=mid, started_at=s.started_at)
    return {"meeting": meeting_public(DB.get_meeting(mid))}


@api.post("/v1/stop")
def post_stop():
    with RECORDING_LOCK:
        return _stop()


def _stop():
    t0 = time.monotonic()
    try:
        s = recorder.stop(cfg())
    except recorder.RecorderError as e:
        raise HTTPException(status_code=409, detail=str(e))
    finally:
        _stop_live()
    print(f"[scribed] captures stopped in {time.monotonic() - t0:.2f}s", flush=True)
    mid = Path(s.base).name
    ended = datetime.now().isoformat(timespec="seconds")
    duration = None
    try:
        duration = int((datetime.fromisoformat(ended)
                        - datetime.fromisoformat(s.started_at)).total_seconds())
    except ValueError:
        pass
    DB.upsert_meeting(mid, base_path=s.base, started_at=s.started_at,
                      ended_at=ended, duration_sec=duration, status="queued",
                      system_wav=s.system_wav, mic_wav=s.mic_wav)
    job = JOBS.submit("process", mid)
    BUS.publish("recording_stopped", meeting_id=mid, job_id=job.id)
    return {"meeting_id": mid, "job_id": job.id}


@api.get("/v1/meetings")
def list_meetings(limit: int = 100, offset: int = 0, q: str | None = None,
                  folder_id: str | None = None):
    return {"meetings": [meeting_public(m) for m in DB.list_meetings(limit, offset, q, folder_id)]}


@api.get("/v1/meetings/{meeting_id}")
def get_meeting(meeting_id: str):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    return {"meeting": meeting_detail(m)}


@api.patch("/v1/meetings/{meeting_id}")
def patch_meeting(meeting_id: str, body: MeetingPatch):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    fields = body.model_dump(exclude_unset=True)
    if "title" in fields:
        fields["title"] = (fields["title"] or "").strip() or None
        fields["title_edited"] = 1 if fields["title"] else 0
    if "summary_md" in fields:
        fields["summary_edited"] = 1
    folder_changed = False
    if "folder_id" in fields:
        fid = (fields["folder_id"] or "").strip() or None
        if fid is not None and DB.get_folder(fid) is None:
            raise HTTPException(status_code=404, detail="unknown folder")
        fields["folder_id"] = fid
        if fid is not None:
            fields["suggested_folder_id"] = None
            fields["suggested_folder_reason"] = None
            fields["suggested_folder_confidence"] = None
            fields["suggestion_dismissed"] = 0
        folder_changed = True
    if not fields:
        raise HTTPException(status_code=400, detail="nothing to update")
    DB.update_meeting(meeting_id, **fields)
    BUS.publish("meeting_updated", meeting_id=meeting_id, status=m["status"])
    if folder_changed:
        BUS.publish("folders_changed")
    return {"meeting": meeting_public(DB.get_meeting(meeting_id))}


@api.get("/v1/folders")
def list_folders():
    return {"folders": DB.list_folders()}


@api.post("/v1/folders")
def create_folder(body: FolderCreate):
    try:
        folder = DB.create_folder(body.name, t3_project=body.t3_project)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    BUS.publish("folders_changed")
    return {"folder": folder}


@api.patch("/v1/folders/{folder_id}")
def patch_folder(folder_id: str, body: FolderPatch):
    fields = body.model_dump(exclude_unset=True)
    if not fields:
        raise HTTPException(status_code=400, detail="nothing to update")
    try:
        folder = DB.update_folder(folder_id, **fields)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    if folder is None:
        raise HTTPException(status_code=404, detail="unknown folder")
    BUS.publish("folders_changed")
    return {"folder": folder}


@api.delete("/v1/folders/{folder_id}")
def delete_folder(folder_id: str):
    if not DB.delete_folder(folder_id):
        raise HTTPException(status_code=404, detail="unknown folder")
    BUS.publish("folders_changed")
    BUS.publish("meeting_updated", meeting_id="*", status="folder_deleted")
    return {"ok": True}


@api.get("/v1/t3code/projects")
def list_t3code_projects():
    return {"projects": t3code_mod.list_projects(cfg())}


@api.get("/v1/calendars")
def get_calendars():
    c = cfg()
    return {
        "spark": calendars_mod.spark_status(c),
        "google": {
            "client_configured": bool(c.google_client_id and c.google_client_secret),
            "connecting": GOOGLE_CAL_CONNECT["running"],
            "error": GOOGLE_CAL_CONNECT["error"],
            "accounts": calendars_mod.list_google_accounts(c),
        },
        "microsoft": {
            "client_configured": bool(c.microsoft_client_id),
            "connecting": MICROSOFT_CAL_CONNECT["running"],
            "error": MICROSOFT_CAL_CONNECT["error"],
            "accounts": calendars_mod.list_microsoft_accounts(c),
        },
    }


@api.put("/v1/calendars/spark")
def put_spark_calendar(body: SparkCalendarToggleBody):
    config_mod.write_patch({"calendars": {"spark": {"enabled": body.enabled}}})
    BUS.publish("calendars_changed")
    return get_calendars()


@api.post("/v1/calendars/google/connect")
def connect_google_calendar():
    c = cfg()
    if not (c.google_client_id and c.google_client_secret):
        raise HTTPException(
            status_code=409,
            detail="No Google OAuth client is configured. Install a release with a shared client "
                   "or add a desktop client under Google Docs & Drive → Advanced in Settings.",
        )
    if GOOGLE_CAL_CONNECT["running"]:
        return {"ok": True, "pending": True}
    GOOGLE_CAL_CONNECT.update(running=True, error=None)

    def run() -> None:
        try:
            calendars_mod.connect_google_account(c)
        except Exception as e:
            GOOGLE_CAL_CONNECT["error"] = str(e)
        finally:
            GOOGLE_CAL_CONNECT["running"] = False
            BUS.publish("calendars_changed")

    threading.Thread(target=run, name="google-cal-connect", daemon=True).start()
    return {"ok": True, "pending": True}


@api.delete("/v1/calendars/google/{account_id}")
def delete_google_calendar(account_id: str):
    if not calendars_mod.disconnect_google_account(cfg(), account_id):
        raise HTTPException(status_code=404, detail="unknown Google Calendar account")
    BUS.publish("calendars_changed")
    return {"ok": True}


@api.post("/v1/calendars/microsoft/connect")
def connect_microsoft_calendar():
    c = cfg()
    if not c.microsoft_client_id:
        raise HTTPException(
            status_code=409,
            detail="Add your Microsoft Azure OAuth Client ID under Calendars → Microsoft Outlook first.",
        )
    if MICROSOFT_CAL_CONNECT["running"]:
        return {"ok": True, "pending": True}
    MICROSOFT_CAL_CONNECT.update(running=True, error=None)

    def run() -> None:
        try:
            calendars_mod.connect_microsoft_account(c)
        except Exception as e:
            MICROSOFT_CAL_CONNECT["error"] = str(e)
        finally:
            MICROSOFT_CAL_CONNECT["running"] = False
            BUS.publish("calendars_changed")

    threading.Thread(target=run, name="ms-cal-connect", daemon=True).start()
    return {"ok": True, "pending": True}


@api.delete("/v1/calendars/microsoft/{account_id}")
def delete_microsoft_calendar(account_id: str):
    if not calendars_mod.disconnect_microsoft_account(cfg(), account_id):
        raise HTTPException(status_code=404, detail="unknown Microsoft Calendar account")
    BUS.publish("calendars_changed")
    return {"ok": True}


@api.post("/v1/calendars/sync")
def post_calendars_sync(body: CalendarSyncBody | None = None):
    opts = body or CalendarSyncBody()
    limit = max(1, min(opts.limit, 100))
    meetings = DB.list_meetings(limit=limit)
    enriched = 0
    for m in meetings:
        if m.get("status") == "recording":
            continue
        try:
            if _enrich_meeting_calendar(m["id"], force=opts.force):
                enriched += 1
        except Exception:
            pass
    suggested = 0
    if DB.list_folders():
        for m in meetings:
            if not m.get("folder_id") and not m.get("suggestion_dismissed") and m.get("status") == "done":
                try:
                    if _recommend_and_save(m["id"], use_llm=False, force=False):
                        suggested += 1
                except Exception:
                    pass
    if enriched or suggested:
        BUS.publish("meeting_updated", meeting_id="*", status="calendar_synced")
    return {"ok": True, "enriched": enriched, "suggested": suggested}


@api.post("/v1/folders/auto-categorize/plan")
def post_bulk_categorize_plan(body: BulkPlanBody | None = None):
    limit = max(1, min((body.limit if body else 80), 150))
    c = cfg()
    unfiled = [
        m for m in DB.list_meetings(limit=limit, folder_id="__unfiled__")
        if m.get("status") == "done" and (m.get("summary_md") or m.get("title"))
    ]
    # Enrich unfiled meetings with local/connected calendar context before planning.
    has_spark = c.spark_calendar_enabled and calendars_mod.resolve_spark_db(c) is not None
    has_remote = bool(calendars_mod.list_google_accounts(c) or calendars_mod.list_microsoft_accounts(c))
    if has_spark or has_remote:
        enrich_cap = limit if has_spark and not has_remote else min(limit, 25)
        for m in unfiled[:enrich_cap]:
            if not m.get("calendar_json"):
                try:
                    if _enrich_meeting_calendar(m["id"]):
                        refreshed = DB.get_meeting(m["id"])
                        if refreshed:
                            m["calendar_json"] = refreshed.get("calendar_json")
                except Exception:
                    pass
    existing_folders = DB.list_folders()
    filed = DB.list_filed_meetings()
    t3_projects = t3code_mod.list_projects(c)
    plan = recommend_mod.plan_bulk_categorization(
        c, unfiled, existing_folders, filed, t3_projects=t3_projects, max_meetings=limit
    )
    return {"plan": plan}


@api.post("/v1/folders/auto-categorize/apply")
def post_bulk_categorize_apply(body: BulkApplyBody):
    existing_by_id = {f["id"]: f for f in DB.list_folders()}
    existing_by_lower = {f["name"].strip().lower(): f for f in existing_by_id.values()}
    created = 0
    moved = 0

    for item in body.folders:
        clean_name = item.name.strip()
        if not clean_name or not item.meeting_ids:
            continue
        folder = (
            existing_by_id.get(item.existing_id) if item.existing_id else None
        ) or existing_by_lower.get(clean_name.lower())
        if folder is None:
            try:
                folder = DB.create_folder(clean_name, t3_project=item.t3_project)
                created += 1
            except ValueError:
                # Race or duplicate name: resolve existing
                folder = next(
                    (f for f in DB.list_folders() if f["name"].strip().lower() == clean_name.lower()),
                    None,
                )
                if folder is None:
                    continue
            existing_by_id[folder["id"]] = folder
            existing_by_lower[folder["name"].strip().lower()] = folder
        elif item.t3_project and not folder.get("t3_project"):
            updated = DB.update_folder(folder["id"], t3_project=item.t3_project)
            if updated:
                folder = updated

        for mid in item.meeting_ids:
            m = DB.get_meeting(mid)
            if m is None:
                continue
            DB.update_meeting(
                mid,
                folder_id=folder["id"],
                suggested_folder_id=None,
                suggested_folder_reason=None,
                suggested_folder_confidence=None,
                suggestion_dismissed=0,
            )
            moved += 1

    BUS.publish("folders_changed")
    BUS.publish("meeting_updated", meeting_id="*", status="bulk_categorized")
    return {"ok": True, "created_folders": created, "moved_meetings": moved}


@api.put("/v1/meetings/{meeting_id}/calendar")
def put_meeting_calendar(meeting_id: str, body: CalendarEventBody):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    payload = body.model_dump()
    DB.update_meeting(meeting_id, calendar_json=json.dumps(payload))
    try:
        _recommend_and_save(meeting_id, use_llm=True)
    except Exception as e:
        print(f"[scribed] calendar recommendation failed for {meeting_id}: {e}")
    BUS.publish("meeting_updated", meeting_id=meeting_id, status=m["status"])
    return {"meeting": meeting_detail(DB.get_meeting(meeting_id))}


@api.post("/v1/meetings/{meeting_id}/recommend-folder")
def post_recommend_folder(meeting_id: str, body: RecommendBody | None = None):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    opts = body or RecommendBody()
    changed = _recommend_and_save(meeting_id, use_llm=opts.use_llm, force=opts.force)
    if changed or opts.force:
        BUS.publish("meeting_updated", meeting_id=meeting_id, status=m["status"])
    return {"meeting": meeting_detail(DB.get_meeting(meeting_id))}


@api.post("/v1/meetings/{meeting_id}/dismiss-suggestion")
def post_dismiss_suggestion(meeting_id: str):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    DB.update_meeting(
        meeting_id,
        suggested_folder_id=None,
        suggested_folder_reason=None,
        suggested_folder_confidence=None,
        suggestion_dismissed=1,
    )
    BUS.publish("meeting_updated", meeting_id=meeting_id, status=m["status"])
    return {"ok": True}


@api.post("/v1/meetings/{meeting_id}/t3code")
def post_t3code(meeting_id: str, body: T3CodeBody | None = None):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    transcript = _read_optional(m.get("transcript_path"))
    user_notes = _read_optional(m.get("notes_path"))
    if not ((transcript and transcript.strip()) or (m.get("summary_md") and m["summary_md"].strip())):
        raise HTTPException(status_code=409,
                            detail="meeting has no transcript or action items yet — process it first")
    folder = DB.get_folder(m["folder_id"]) if m.get("folder_id") else None
    override = body.project if body else None
    try:
        result = t3code_mod.start_thread(
            cfg(), m, transcript=transcript, user_notes=user_notes,
            folder=folder, project_override=override,
        )
    except t3code_mod.T3CodeError as e:
        raise HTTPException(status_code=502, detail=str(e))
    DB.add_output(
        meeting_id, "t3code", True, result.get("url"),
        detail=f"project: {result.get('project', '')}",
    )
    BUS.publish("output_pushed", meeting_id=meeting_id, target="t3code",
                ok=True, url=result.get("url"), detail=result.get("project", ""))
    BUS.publish("meeting_updated", meeting_id=meeting_id, status=m["status"])
    return {"ok": True, **result}


@api.put("/v1/meetings/{meeting_id}/notes")
def put_meeting_notes(meeting_id: str, body: NotesBody):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    base = m.get("base_path") or ""
    if not base:
        raise HTTPException(status_code=409, detail="meeting has no base path")
    notes_path = process_mod.notes_path_for(Path(base))
    notes_path.parent.mkdir(parents=True, exist_ok=True)
    notes_path.write_text(body.notes)
    DB.update_meeting(meeting_id, notes_path=str(notes_path))
    BUS.publish("meeting_updated", meeting_id=meeting_id, status=m["status"])
    return {"ok": True, "notes_path": str(notes_path)}


@api.put("/v1/session/notes")
def put_session_notes(body: NotesBody):
    s = recorder.load_session()
    if s is None or not recorder.is_recording():
        raise HTTPException(status_code=409, detail="no active recording")
    return put_meeting_notes(Path(s.base).name, body)


@api.get("/v1/session/live-transcript")
def get_live_transcript():
    live = LIVE
    if live is None:
        return {"meeting_id": None, "state": "off", "error": None, "lines": []}
    return live.snapshot()


@api.post("/v1/meetings/{meeting_id}/reprocess")
def post_reprocess(meeting_id: str, body: ReprocessBody | None = None):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    if m["status"] == "recording":
        raise HTTPException(status_code=409, detail="meeting is still recording")
    if m["status"] in INTERRUPTED_STATUSES:
        raise HTTPException(status_code=409, detail="meeting is already being processed")
    if not (m.get("system_wav") or m.get("mic_wav")):
        raise HTTPException(status_code=409, detail="no audio on disk for this meeting")
    DB.update_meeting(meeting_id, status="queued", error=None)
    job = JOBS.submit("reprocess", meeting_id,
                      (body.options if body else None) or {})
    BUS.publish("meeting_updated", meeting_id=meeting_id, status="queued")
    return {"job_id": job.id}


@api.post("/v1/meetings/{meeting_id}/push")
def post_push(meeting_id: str, body: PushBody):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    if body.target not in REGISTRY:
        raise HTTPException(status_code=400,
                            detail=f"unknown target {body.target!r} (known: {', '.join(REGISTRY)})")
    _note_from_meeting(m)  # 409s early if there is nothing to push
    job = JOBS.submit("push", meeting_id,
                      {"target": body.target, "options": body.options})
    return {"job_id": job.id}


@api.delete("/v1/meetings/{meeting_id}")
def delete_meeting(meeting_id: str, delete_files: bool = False):
    m = DB.get_meeting(meeting_id)
    if m is None:
        raise HTTPException(status_code=404, detail="unknown meeting")
    if m["status"] == "recording":
        raise HTTPException(status_code=409, detail="stop the recording first")
    if m["status"] in INTERRUPTED_STATUSES:
        raise HTTPException(status_code=409, detail="wait for processing to finish")
    removed: list[str] = []
    if delete_files and m.get("base_path"):
        base = m["base_path"]
        for f in Path(base).parent.glob(Path(base).name + ".*"):
            try:
                f.unlink()
                removed.append(str(f))
            except OSError:
                pass
    DB.delete_meeting(meeting_id)
    BUS.publish("meeting_updated", meeting_id=meeting_id, status="deleted")
    return {"ok": True, "deleted_files": removed}


# --- config / integrations / doctor -------------------------------------------------

def _get_path(d: dict, path: tuple) -> object:
    for k in path:
        if not isinstance(d, dict) or k not in d:
            return None
        d = d[k]
    return d


def _del_path(d: dict, path: tuple) -> None:
    for k in path[:-1]:
        if not isinstance(d, dict) or k not in d:
            return
        d = d[k]
    if isinstance(d, dict):
        d.pop(path[-1], None)


@api.get("/v1/config")
def get_config():
    c = cfg()
    return {"config": config_mod.redacted(c.data), "source": str(c.source) if c.source else None}


@api.put("/v1/config")
def put_config(body: dict):
    # Don't let the redaction placeholder or a blank field overwrite a real secret.
    for path in SECRET_PATHS:
        if _get_path(body, path) in (REDACTED, ""):
            _del_path(body, path)
    try:
        config_mod.write_patch(body)
    except config_mod.ConfigError as e:
        raise HTTPException(status_code=500, detail=str(e))
    return get_config()


@api.get("/v1/integrations")
def get_integrations():
    c = cfg()
    enabled = set(c.enabled_outputs())
    items = []
    for key, spec in REGISTRY.items():
        items.append({
            "key": key,
            "label": spec.label,
            "enabled": key in enabled,
            "configured": spec.is_configured(c),
        })
    return {"outputs": items,
            "google": {"connected": google_auth.is_connected(c),
                       "needs_reconnect": google_auth.needs_reconnect(c),
                       "client_configured": bool(c.google_client_id and c.google_client_secret),
                       "connecting": GOOGLE_CONNECT["running"],
                       "error": GOOGLE_CONNECT["error"]},
            "notion": {"connected": bool(c.notion_token),
                       "workspace_name": c.get("outputs", "notion", "workspace_name", default="") or "",
                       "database_id": c.get("outputs", "notion", "database_id", default="") or "",
                       "oauth_available": bool(c.notion_broker_url)},
            "t3code": t3code_mod.status(c)}


@api.post("/v1/integrations/google/connect")
def google_connect():
    c = cfg()
    if not (c.google_client_id and c.google_client_secret):
        raise HTTPException(status_code=409,
                            detail="This installation has no Google OAuth client. Install a release "
                                   "with a shared client or add a desktop client under Advanced in Settings.")
    if GOOGLE_CONNECT["running"]:
        return {"ok": True, "pending": True}
    GOOGLE_CONNECT.update(running=True, error=None)

    def run() -> None:
        try:
            google_auth.connect_interactive(c)
            _retry_google_uploads()
        except Exception as e:
            GOOGLE_CONNECT["error"] = str(e)
        finally:
            GOOGLE_CONNECT["running"] = False
            BUS.publish("integrations_changed")

    threading.Thread(target=run, name="google-connect", daemon=True).start()
    return {"ok": True, "pending": True}


@api.post("/v1/integrations/google/retry-uploads")
def google_retry_uploads():
    if not google_auth.is_connected(cfg()):
        raise HTTPException(status_code=409, detail="Google is not connected")
    BUS.publish("integrations_changed")
    return {"queued": _retry_google_uploads()}


_DRIVE_FOLDER_LOCK = threading.Lock()


@api.post("/v1/integrations/google/folder")
def google_folder():
    with _DRIVE_FOLDER_LOCK:
        try:
            folder_id = google_auth.meeting_folder(cfg())
            config_mod.write_patch({"outputs": {"gdrive": {"folder_id": folder_id}}})
        except Exception as e:
            raise HTTPException(status_code=502, detail=f"Could not set up Drive folder: {e}") from e
    BUS.publish("integrations_changed")
    return {"id": folder_id}


class NotionDatabaseBody(BaseModel):
    id: str
    title_property: str = "Name"
    date_property: str = ""


@api.post("/v1/integrations/notion/connect")
def notion_connect(request: Request):
    from ..integrations import notion_auth
    try:
        url = notion_auth.start(cfg(), request.url.port or state.DEFAULT_PORT)
    except notion_auth.NotionAuthError as e:
        raise HTTPException(status_code=409, detail=str(e))
    webbrowser.open(url)
    return {"ok": True, "url": url}


def _oauth_page(title: str, body: str, status: int) -> HTMLResponse:
    close = "<script>window.close()</script>" if status < 300 else ""
    return HTMLResponse(status_code=status, content=(
        f"<!doctype html><meta charset=utf-8><title>{html.escape(title)}</title>"
        "<body style='font:16px -apple-system,sans-serif;max-width:32em;margin:4em auto'>"
        f"<h2>{html.escape(title)}</h2><p>{html.escape(body)}</p>{close}</body>"))


# No bearer token: the browser lands here from the broker. The single-use state is the guard.
@app.get("/v1/integrations/notion/callback", include_in_schema=False)
def notion_callback(state: str = "", code: str = "", error: str = ""):
    from ..integrations import notion_auth
    if error:
        return _oauth_page("Notion not connected",
                           f"Notion returned: {error}. Try again from Meeting Scribe Settings.", 400)
    try:
        info = notion_auth.finish(cfg(), code, state)
    except notion_auth.NotionAuthError as e:
        return _oauth_page("Notion not connected", str(e), 400)
    BUS.publish("integrations_changed")
    ws = info.get("workspace_name") or "your workspace"
    next_step = (f"Notes will go to {info['database_title']}." if info.get("database_title")
                 else "Return to Meeting Scribe to pick a database.")
    return _oauth_page("Notion connected",
                       f"Connected to {ws}. {next_step} You can close this tab.", 200)


@api.post("/v1/integrations/notion/disconnect")
def notion_disconnect():
    from ..integrations import notion_auth
    notion_auth.disconnect(cfg())
    BUS.publish("integrations_changed")
    return {"ok": True}


@api.get("/v1/integrations/notion/databases")
def notion_databases():
    from ..integrations import notion_auth
    c = cfg()
    if not c.notion_token:
        raise HTTPException(status_code=409, detail="Notion is not connected")
    try:
        return {"databases": notion_auth.list_databases(c)}
    except notion_auth.NotionAuthError as e:
        raise HTTPException(status_code=502, detail=str(e))


@api.put("/v1/integrations/notion/database")
def notion_set_database(body: NotionDatabaseBody):
    config_mod.write_patch({"outputs": {"notion": {
        "database_id": body.id, "title_property": body.title_property,
        "date_property": body.date_property}}})
    BUS.publish("integrations_changed")
    return {"ok": True}


@api.get("/v1/doctor")
def get_doctor():
    c = cfg()
    checks = []

    def check(key: str, ok: bool, detail: str):
        checks.append({"key": key, "ok": ok, "detail": detail})

    tools = ["ffmpeg", "ffprobe", "SwitchAudioSource"]
    if c.engine != "parakeet":
        tools.insert(2, c.whisper_cli)
    for tool in tools:
        path = shutil.which(tool)
        check(f"tool:{tool}", bool(path), path or "not found on PATH")
    check("helper:syscap", HELPER_BIN.exists(),
          str(HELPER_BIN) if HELPER_BIN.exists() else "not built — run scripts/build_helper.sh")
    if c.engine == "parakeet":
        import importlib.util
        pk = importlib.util.find_spec("parakeet_mlx") is not None
        check("engine:parakeet", pk,
              c.parakeet_model if pk else "parakeet-mlx not installed")
    else:
        model = c.whisper_model
        check("engine:whisper", bool(model and Path(model).is_file()), str(model or "(unset)"))
    check("config", bool(c.source), str(c.source or "defaults only"))
    if c.llm_backend == "claude_cli":
        cli = shutil.which(c.claude_cli)
        check("llm", bool(cli), f"claude_cli backend ({cli or 'claude not on PATH'})")
    else:
        check("llm", bool(c.anthropic_key),
              "api backend" + ("" if c.anthropic_key else " — no ANTHROPIC_API_KEY"))
    for item in get_integrations()["outputs"]:
        if item["enabled"]:
            check(f"output:{item['key']}", item["configured"],
                  "configured" if item["configured"] else "enabled but not configured")
    check("index", DB is not None, f"{len(DB.list_meetings(limit=100000))} meetings indexed" if DB else "no db")
    check("screen_recording", True,
          "cannot be verified from here — if system capture dies instantly, grant "
          "Screen Recording to the process that runs scribed")
    return {"checks": checks, "daemon_version": DAEMON_VERSION}


app.include_router(api)


# --- entry point ---------------------------------------------------------------------

def _pick_port(host: str, want: int) -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind((host, want))
            return want
        except OSError:
            pass
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind((host, 0))
        return s.getsockname()[1]


def serve(host: str = state.DEFAULT_HOST, port: int | None = None) -> None:
    global DB, TOKEN
    import uvicorn
    import signal as _signal
    # A daemon launched as a shell background job inherits SIGINT/SIGQUIT
    # ignored, and ignored dispositions survive exec — so ffmpeg/syscap would
    # never see our stop signal. Restore defaults before spawning anything.
    for _sig in (_signal.SIGINT, _signal.SIGQUIT):
        if _signal.getsignal(_sig) == _signal.SIG_IGN:
            _signal.signal(_sig, _signal.SIG_DFL)
            print(f"[scribed] reset inherited SIG_IGN for {_sig.name}", flush=True)
    # A daemon spawned outside a login shell (app fallback, launchd) may get a
    # bare PATH without Homebrew, where ffmpeg/ffprobe/whisper-cli live.
    _path = os.environ.get("PATH", "")
    for _dir in ("/usr/local/bin", "/opt/homebrew/bin"):
        if os.path.isdir(_dir) and _dir not in _path.split(os.pathsep):
            _path = _dir + os.pathsep + _path
    os.environ["PATH"] = _path
    # Recordings, transcripts and the index stay private to this user.
    os.umask(0o077)
    state.trim_log()
    TOKEN = state.ensure_token()
    DB = Database(state.DB_FILE)
    actual_port = _pick_port(host, port or state.DEFAULT_PORT)
    state.write_info(host, actual_port, DAEMON_VERSION)
    print(f"[scribed] v{DAEMON_VERSION} listening on http://{host}:{actual_port}")
    # No access log (2 s status polls, OAuth codes); the open SSE stream would block a graceful stop.
    uvicorn.run(app, host=host, port=actual_port, log_level="info", access_log=False,
                timeout_graceful_shutdown=3)


def main(argv: list[str] | None = None) -> int:
    import argparse
    p = argparse.ArgumentParser(prog="scribed", description="meeting-scribe daemon")
    sub = p.add_subparsers(dest="command")
    sp = sub.add_parser("serve", help="run the daemon (default)")
    sp.add_argument("--host", default=state.DEFAULT_HOST)
    sp.add_argument("--port", type=int, default=None)
    args = p.parse_args(argv)
    serve(host=getattr(args, "host", state.DEFAULT_HOST),
          port=getattr(args, "port", None))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
