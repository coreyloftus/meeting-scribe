"""Multi-calendar event lookup for meeting folder recommendations.

Supported server-side calendar providers:
  1. Spark Desktop (local macOS SQLite cache — read-only, zero login required)
  2. Google Calendar (OAuth loopback, supports multiple Google accounts)
  3. Microsoft Outlook / Microsoft 365 (OAuth PKCE + Graph API, supports multiple accounts)

Apple Calendar (EventKit) is handled natively by MeetingScribe.app and uploaded via
PUT /v1/meetings/{id}/calendar.
"""
from __future__ import annotations

import base64
import hashlib
import html
import json
import os
import re
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

from ..config import Config
from . import google_auth

GOOGLE_CALENDAR_SCOPES = [
    "https://www.googleapis.com/auth/calendar.readonly",
    "https://www.googleapis.com/auth/userinfo.email",
    "openid",
]

MICROSOFT_SCOPES = "offline_access openid profile email User.Read Calendars.Read"

DEFAULT_SPARK_DB_PATHS = (
    Path.home() / "Library" / "Application Support" / "Spark Desktop" / "core-data" / "calendarsapi.sqlite",
)


class CalendarProviderError(Exception):
    pass


# --- shared helpers -----------------------------------------------------------

def _safe_account_id(email_or_label: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", (email_or_label or "").lower()).strip("-")
    return slug[:64] or secrets.token_hex(6)


def _write_secret_json(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w") as f:
            f.write(json.dumps(payload, indent=2) + "\n")
        os.replace(tmp, path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def _parse_meeting_window(started_at: str | None, duration_sec: int | None) -> tuple[datetime, datetime] | None:
    """Parse daemon's local ISO timestamp into timezone-aware local (start, end) datetimes."""
    if not started_at:
        return None
    try:
        dt = datetime.fromisoformat(started_at)
    except ValueError:
        return None
    local_tz = datetime.now().astimezone().tzinfo
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=local_tz)
    dur = max(int(duration_sec or 1800), 300)
    return dt, dt + timedelta(seconds=dur)


def _iso_local(dt: datetime) -> str:
    return dt.astimezone().replace(tzinfo=None).isoformat(timespec="seconds")


def _parse_api_timestamp(raw: str | None) -> datetime | None:
    if not raw:
        return None
    s = raw.strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    # Microsoft Graph may return 7 fractional digits (.0000000); Python handles up to 6.
    s = re.sub(r"(\.\d{6})\d+", r"\1", s)
    try:
        dt = datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt


def _dedupe_attendees(items: list[dict]) -> list[dict]:
    seen: set[str] = set()
    out: list[dict] = []
    for item in items:
        name = (item.get("name") or "").strip()
        email = (item.get("email") or "").strip()
        key = (email or name).lower()
        if not key or key in seen:
            continue
        seen.add(key)
        out.append({"name": name, "email": email})
    return out


def _pick_best_event(
    candidates: list[dict],
    meeting_start: datetime,
    meeting_end: datetime,
) -> dict | None:
    """Choose the single best overlapping non-all-day event for a recording window."""
    best_key: tuple | None = None
    best_event: dict | None = None
    for ev in candidates:
        ev_start: datetime | None = ev.get("_start_dt")
        ev_end: datetime | None = ev.get("_end_dt")
        if ev_start is None or ev_end is None:
            continue
        overlap_start = max(meeting_start, ev_start)
        overlap_end = min(meeting_end, ev_end)
        overlap_sec = max(0.0, (overlap_end - overlap_start).total_seconds())
        start_diff = abs((ev_start - meeting_start).total_seconds())
        if overlap_sec <= 0 and start_diff > 15 * 60:
            continue
        has_attendees = 1 if ev.get("attendees") else 0
        # Prefer events with real attendees, then larger overlap, then closer start time.
        rank = (overlap_sec > 0, has_attendees, overlap_sec, -start_diff)
        if best_key is None or rank > best_key:
            best_key = rank
            best_event = {
                "title": ev.get("title") or "",
                "calendar_name": ev.get("calendar_name") or "",
                "source": ev.get("source") or "",
                "start": _iso_local(ev_start),
                "end": _iso_local(ev_end),
                "attendees": _dedupe_attendees(ev.get("attendees") or []),
            }
    return best_event


# --- 1. Spark Desktop (local read-only SQLite) --------------------------------

def resolve_spark_db(cfg: Config) -> Path | None:
    custom = cfg.spark_calendar_db_path
    if custom and custom.is_file():
        return custom
    for candidate in DEFAULT_SPARK_DB_PATHS:
        if candidate.is_file():
            return candidate
    return None


def spark_status(cfg: Config) -> dict:
    db_path = resolve_spark_db(cfg)
    info = {
        "detected": db_path is not None,
        "enabled": cfg.spark_calendar_enabled,
        "db_path": str(db_path) if db_path else "",
        "account_count": 0,
        "calendar_count": 0,
    }
    if db_path is None:
        return info
    conn = None
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
        info["account_count"] = int(conn.execute("SELECT COUNT(*) FROM RDCALAPIAccount").fetchone()[0])
        info["calendar_count"] = int(
            conn.execute("SELECT COUNT(*) FROM RDCALAPICollection WHERE COALESCE(hidden, 0) = 0").fetchone()[0]
        )
    except sqlite3.Error:
        pass
    finally:
        if conn is not None:
            try:
                conn.close()
            except sqlite3.Error:
                pass
    return info


def spark_events(cfg: Config, window_start: datetime, window_end: datetime) -> list[dict]:
    """Query overlapping non-all-day events from Spark Desktop's local calendarsapi.sqlite."""
    if not cfg.spark_calendar_enabled:
        return []
    db_path = resolve_spark_db(cfg)
    if db_path is None:
        return []

    start_ts = int(window_start.timestamp())
    end_ts = int(window_end.timestamp())
    conn = None
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
        conn.row_factory = sqlite3.Row

        # Match both standalone events and pre-expanded recurring event instances.
        rows = conn.execute(
            """
            SELECT
                e.pk AS event_pk,
                e.summary AS title,
                e.dstart AS dstart,
                e.dend AS dend,
                COALESCE(NULLIF(c.overridedDisplayname, ''), c.displayname, '') AS calendar_name
            FROM RDCALAPIEvent e
            LEFT JOIN RDCALAPICollection c ON c.pk = e.refCollectionPK
            WHERE COALESCE(e.allDay, 0) = 0
              AND COALESCE(c.hidden, 0) = 0
              AND e.dstart IS NOT NULL AND e.dend IS NOT NULL
              AND e.dend >= ? AND e.dstart <= ?
              AND COALESCE(e.rrule, '') = ''

            UNION ALL

            SELECT
                e.pk AS event_pk,
                e.summary AS title,
                ri.dstart AS dstart,
                ri.dend AS dend,
                COALESCE(NULLIF(c.overridedDisplayname, ''), c.displayname, '') AS calendar_name
            FROM RecurringEventInstance ri
            JOIN RDCALAPIEvent e
              ON e.uid = ri.uid AND e.refCollectionPK = ri.collectionPk
            LEFT JOIN RDCALAPICollection c ON c.pk = ri.collectionPk
            WHERE COALESCE(e.allDay, 0) = 0
              AND COALESCE(c.hidden, 0) = 0
              AND ri.dend >= ? AND ri.dstart <= ?
            """,
            (start_ts, end_ts, start_ts, end_ts),
        ).fetchall()

        if not rows:
            return []

        pks = sorted({int(r["event_pk"]) for r in rows})
        marks = ",".join("?" * len(pks))
        att_by_pk: dict[int, list[dict]] = {pk: [] for pk in pks}

        for org in conn.execute(
            f"SELECT refEventPK, name, email FROM RDCALAPIOrganizer WHERE refEventPK IN ({marks})",
            pks,
        ).fetchall():
            att_by_pk[int(org["refEventPK"])].append({
                "name": org["name"] or "",
                "email": org["email"] or "",
            })

        for att in conn.execute(
            f"SELECT refEventPK, name, email FROM RDCALAPIAttendee WHERE refEventPK IN ({marks})",
            pks,
        ).fetchall():
            att_by_pk[int(att["refEventPK"])].append({
                "name": att["name"] or "",
                "email": att["email"] or "",
            })

        out: list[dict] = []
        seen_instances: set[tuple] = set()
        for r in rows:
            ev_pk = int(r["event_pk"])
            ds, de = int(r["dstart"]), int(r["dend"])
            inst_key = (ev_pk, ds, de)
            if inst_key in seen_instances:
                continue
            seen_instances.add(inst_key)
            out.append({
                "title": (r["title"] or "").strip(),
                "calendar_name": (r["calendar_name"] or "").strip(),
                "source": "spark",
                "_start_dt": datetime.fromtimestamp(ds, tz=timezone.utc),
                "_end_dt": datetime.fromtimestamp(de, tz=timezone.utc),
                "attendees": _dedupe_attendees(att_by_pk.get(ev_pk, [])),
            })
        return out
    except (sqlite3.Error, OSError):
        return []
    finally:
        if conn is not None:
            try:
                conn.close()
            except sqlite3.Error:
                pass


# --- 2. Google Calendar (multi-account OAuth) ---------------------------------

def _google_dir(cfg: Config) -> Path:
    return cfg.calendars_storage_dir / "google"


def list_google_accounts(cfg: Config) -> list[dict]:
    gdir = _google_dir(cfg)
    if not gdir.is_dir():
        return []
    accounts: list[dict] = []
    for f in sorted(gdir.glob("*.json")):
        try:
            data = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        accounts.append({
            "id": f.stem,
            "email": data.get("email") or f.stem,
        })
    return accounts


def disconnect_google_account(cfg: Config, account_id: str) -> bool:
    path = _google_dir(cfg) / f"{account_id}.json"
    if path.is_file():
        path.unlink(missing_ok=True)
        return True
    return False


def connect_google_account(cfg: Config) -> dict:
    """Run loopback Google OAuth for calendar.readonly and save under calendars/google/."""
    _, _, AuthorizedSession, InstalledAppFlow = google_auth._imports()
    client_cfg = google_auth._client_config(cfg)
    flow = InstalledAppFlow.from_client_config(
        client_cfg, GOOGLE_CALENDAR_SCOPES, autogenerate_code_verifier=True
    )
    try:
        creds = flow.run_local_server(
            port=0, open_browser=True, authorization_prompt_message="", timeout_seconds=300
        )
    except Exception as e:
        raise CalendarProviderError(f"Google Calendar consent did not finish: {e}") from e

    email = ""
    try:
        r = AuthorizedSession(creds).get("https://www.googleapis.com/oauth2/v2/userinfo", timeout=15)
        email = (r.json().get("email") or "").strip()
    except Exception:
        pass

    account_id = _safe_account_id(email or "google-calendar")
    payload = json.loads(creds.to_json())
    payload["email"] = email or account_id
    _write_secret_json(_google_dir(cfg) / f"{account_id}.json", payload)
    return {"id": account_id, "email": payload["email"]}


def _load_google_calendar_session(path: Path):
    Credentials, Request, AuthorizedSession, _ = google_auth._imports()
    data = json.loads(path.read_text())
    creds = Credentials.from_authorized_user_info(data, GOOGLE_CALENDAR_SCOPES)
    if creds.expired and creds.refresh_token:
        creds.refresh(Request())
        updated = json.loads(creds.to_json())
        updated["email"] = data.get("email") or path.stem
        _write_secret_json(path, updated)
    return AuthorizedSession(creds), data.get("email") or path.stem


def google_events(cfg: Config, window_start: datetime, window_end: datetime) -> list[dict]:
    gdir = _google_dir(cfg)
    if not gdir.is_dir():
        return []
    time_min = window_start.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
    time_max = window_end.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
    out: list[dict] = []

    for f in sorted(gdir.glob("*.json")):
        try:
            sess, _email = _load_google_calendar_session(f)
            cals_resp = sess.get(
                "https://www.googleapis.com/calendar/v3/users/me/calendarList",
                params={"fields": "items(id,summary,selected)"},
                timeout=12,
            )
            if cals_resp.status_code >= 300:
                continue
            calendars = [
                c for c in (cals_resp.json().get("items") or [])
                if c.get("selected", True)
            ][:15]
            for cal in calendars:
                cal_id = urllib.parse.quote(cal["id"], safe="")
                cal_name = (cal.get("summary") or "").strip()
                ev_resp = sess.get(
                    f"https://www.googleapis.com/calendar/v3/calendars/{cal_id}/events",
                    params={
                        "singleEvents": "true",
                        "orderBy": "startTime",
                        "timeMin": time_min,
                        "timeMax": time_max,
                        "maxResults": "25",
                    },
                    timeout=12,
                )
                if ev_resp.status_code >= 300:
                    continue
                for ev in ev_resp.json().get("items") or []:
                    if ev.get("status") == "cancelled":
                        continue
                    # All-day events have `date` instead of `dateTime`; skip them.
                    start_raw = (ev.get("start") or {}).get("dateTime")
                    end_raw = (ev.get("end") or {}).get("dateTime")
                    if not start_raw or not end_raw:
                        continue
                    dt_s = _parse_api_timestamp(start_raw)
                    dt_e = _parse_api_timestamp(end_raw)
                    if not dt_s or not dt_e:
                        continue
                    attendees: list[dict] = []
                    org = ev.get("organizer") or {}
                    if org.get("email") or org.get("displayName"):
                        attendees.append({"name": org.get("displayName") or "", "email": org.get("email") or ""})
                    for att in ev.get("attendees") or []:
                        if att.get("resource"):
                            continue
                        attendees.append({"name": att.get("displayName") or "", "email": att.get("email") or ""})
                    out.append({
                        "title": (ev.get("summary") or "").strip(),
                        "calendar_name": cal_name,
                        "source": "google",
                        "_start_dt": dt_s,
                        "_end_dt": dt_e,
                        "attendees": _dedupe_attendees(attendees),
                    })
        except Exception:
            continue
    return out


# --- 3. Microsoft Outlook / 365 (PKCE OAuth + Graph API) ----------------------

def _microsoft_dir(cfg: Config) -> Path:
    return cfg.calendars_storage_dir / "microsoft"


def list_microsoft_accounts(cfg: Config) -> list[dict]:
    mdir = _microsoft_dir(cfg)
    if not mdir.is_dir():
        return []
    accounts: list[dict] = []
    for f in sorted(mdir.glob("*.json")):
        try:
            data = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        accounts.append({
            "id": f.stem,
            "email": data.get("email") or f.stem,
        })
    return accounts


def disconnect_microsoft_account(cfg: Config, account_id: str) -> bool:
    path = _microsoft_dir(cfg) / f"{account_id}.json"
    if path.is_file():
        path.unlink(missing_ok=True)
        return True
    return False


def _pkce_pair() -> tuple[str, str]:
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode("ascii")
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


def _http_post_form(url: str, data: dict[str, str], timeout: int = 20) -> dict:
    encoded = urllib.parse.urlencode(data).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=encoded,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="ignore")
        raise CalendarProviderError(f"Microsoft OAuth failed ({e.code}): {body[:300]}") from e
    except Exception as e:
        raise CalendarProviderError(f"Microsoft OAuth request failed: {e}") from e


def _http_get_json(url: str, bearer: str, headers: dict[str, str] | None = None, timeout: int = 15) -> dict:
    hdrs = {"Authorization": f"Bearer {bearer}", "Accept": "application/json"}
    if headers:
        hdrs.update(headers)
    req = urllib.request.Request(url, headers=hdrs, method="GET")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def connect_microsoft_account(cfg: Config) -> dict:
    """Run loopback PKCE OAuth against Microsoft identity platform for Calendars.Read."""
    client_id = cfg.microsoft_client_id
    if not client_id:
        raise CalendarProviderError(
            "Microsoft OAuth Client ID is not configured. Add an Azure public client ID under "
            "Settings → Destinations → Calendars → Microsoft Outlook."
        )
    tenant = cfg.microsoft_tenant or "common"
    verifier, challenge = _pkce_pair()
    state_token = secrets.token_urlsafe(16)
    result: dict[str, str | None] = {"code": None, "error": None}
    done = threading.Event()

    class CallbackHandler(BaseHTTPRequestHandler):
        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            if (qs.get("state") or [""])[0] != state_token:
                result["error"] = "OAuth state mismatch"
                status = 400
                msg = "Sign-in state mismatch. Try again from Meeting Scribe."
            elif "error" in qs:
                result["error"] = (qs.get("error_description") or qs.get("error") or ["unknown"])[0]
                status = 400
                msg = f"Microsoft returned an error: {result['error']}"
            elif "code" in qs:
                result["code"] = qs["code"][0]
                status = 200
                msg = "Microsoft Calendar connected. You can close this tab."
            else:
                result["error"] = "missing authorization code"
                status = 400
                msg = "Missing authorization code."

            self.send_response(status)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            body = (
                "<!doctype html><meta charset=utf-8><title>Meeting Scribe</title>"
                "<body style='font:16px -apple-system,sans-serif;max-width:32em;margin:4em auto'>"
                f"<h2>{html.escape(msg)}</h2></body>"
            )
            self.wfile.write(body.encode("utf-8"))
            done.set()

        def log_message(self, format, *args):
            pass

    server = HTTPServer(("127.0.0.1", 0), CallbackHandler)
    port = server.server_address[1]
    redirect_uri = f"http://localhost:{port}"
    server.timeout = 1.0

    auth_params = urllib.parse.urlencode({
        "client_id": client_id,
        "response_type": "code",
        "redirect_uri": redirect_uri,
        "response_mode": "query",
        "scope": MICROSOFT_SCOPES,
        "state": state_token,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
        "prompt": "select_account",
    })
    auth_url = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize?{auth_params}"
    webbrowser.open(auth_url)

    deadline = time.monotonic() + 300
    try:
        while not done.is_set() and time.monotonic() < deadline:
            server.handle_request()
    finally:
        server.server_close()

    if result["error"]:
        raise CalendarProviderError(f"Microsoft sign-in failed: {result['error']}")
    if not result["code"]:
        raise CalendarProviderError("Microsoft sign-in timed out.")

    token_url = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token"
    tokens = _http_post_form(token_url, {
        "client_id": client_id,
        "grant_type": "authorization_code",
        "code": result["code"],
        "redirect_uri": redirect_uri,
        "code_verifier": verifier,
        "scope": MICROSOFT_SCOPES,
    })
    access_token = tokens.get("access_token") or ""
    if not access_token:
        raise CalendarProviderError("Microsoft did not return an access token.")

    email = ""
    try:
        me = _http_get_json("https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName", access_token)
        email = (me.get("mail") or me.get("userPrincipalName") or "").strip()
    except Exception:
        pass

    account_id = _safe_account_id(email or "microsoft-calendar")
    payload = {
        "email": email or account_id,
        "tenant": tenant,
        "client_id": client_id,
        "access_token": access_token,
        "refresh_token": tokens.get("refresh_token") or "",
        "expires_at": int(time.time()) + int(tokens.get("expires_in") or 3600) - 60,
    }
    _write_secret_json(_microsoft_dir(cfg) / f"{account_id}.json", payload)
    return {"id": account_id, "email": payload["email"]}


def _load_microsoft_access_token(cfg: Config, path: Path) -> str | None:
    data = json.loads(path.read_text())
    token = data.get("access_token") or ""
    expires_at = int(data.get("expires_at") or 0)
    if token and time.time() < expires_at:
        return token
    refresh_token = data.get("refresh_token") or ""
    client_id = data.get("client_id") or cfg.microsoft_client_id
    tenant = data.get("tenant") or cfg.microsoft_tenant or "common"
    if not (refresh_token and client_id):
        return token or None
    tokens = _http_post_form(
        f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token",
        {
            "client_id": client_id,
            "grant_type": "refresh_token",
            "refresh_token": refresh_token,
            "scope": MICROSOFT_SCOPES,
        },
    )
    new_token = tokens.get("access_token") or ""
    if not new_token:
        return None
    data["access_token"] = new_token
    if tokens.get("refresh_token"):
        data["refresh_token"] = tokens["refresh_token"]
    data["expires_at"] = int(time.time()) + int(tokens.get("expires_in") or 3600) - 60
    _write_secret_json(path, data)
    return new_token


def microsoft_events(cfg: Config, window_start: datetime, window_end: datetime) -> list[dict]:
    mdir = _microsoft_dir(cfg)
    if not mdir.is_dir():
        return []
    start_iso = window_start.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    end_iso = window_end.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    qs = urllib.parse.urlencode({
        "startDateTime": start_iso,
        "endDateTime": end_iso,
        "$top": "25",
        "$select": "subject,start,end,isAllDay,isCancelled,organizer,attendees",
    })
    url = f"https://graph.microsoft.com/v1.0/me/calendarView?{qs}"
    out: list[dict] = []

    for f in sorted(mdir.glob("*.json")):
        try:
            email = json.loads(f.read_text()).get("email") or "Outlook"
            token = _load_microsoft_access_token(cfg, f)
            if not token:
                continue
            resp = _http_get_json(url, token, headers={"Prefer": 'outlook.timezone="UTC"'})
            for ev in resp.get("value") or []:
                if ev.get("isAllDay") or ev.get("isCancelled"):
                    continue
                dt_s = _parse_api_timestamp((ev.get("start") or {}).get("dateTime"))
                dt_e = _parse_api_timestamp((ev.get("end") or {}).get("dateTime"))
                if not dt_s or not dt_e:
                    continue
                attendees: list[dict] = []
                org = (ev.get("organizer") or {}).get("emailAddress") or {}
                if org.get("address") or org.get("name"):
                    attendees.append({"name": org.get("name") or "", "email": org.get("address") or ""})
                for att in ev.get("attendees") or []:
                    ea = att.get("emailAddress") or {}
                    attendees.append({"name": ea.get("name") or "", "email": ea.get("address") or ""})
                out.append({
                    "title": (ev.get("subject") or "").strip(),
                    "calendar_name": email,
                    "source": "microsoft",
                    "_start_dt": dt_s,
                    "_end_dt": dt_e,
                    "attendees": _dedupe_attendees(attendees),
                })
        except Exception:
            continue
    return out


# --- unified query ------------------------------------------------------------

def match_meeting_event(
    cfg: Config,
    started_at: str | None,
    duration_sec: int | None = None,
) -> dict | None:
    """Find the best overlapping event across all enabled server-side calendar providers."""
    window = _parse_meeting_window(started_at, duration_sec)
    if window is None:
        return None
    m_start, m_end = window
    pad = timedelta(minutes=15)
    q_start, q_end = m_start - pad, m_end + pad

    candidates: list[dict] = []
    candidates.extend(spark_events(cfg, q_start, q_end))
    candidates.extend(google_events(cfg, q_start, q_end))
    candidates.extend(microsoft_events(cfg, q_start, q_end))

    return _pick_best_event(candidates, m_start, m_end)
