"""Google desktop OAuth (loopback flow) + a tiny Drive upload helper.

One-time connect: `scribe google connect` (or Settings → Connect Google in the
app) opens a browser consent page; the refresh token is cached at
config `google.token_path` (chmod 600) and refreshed automatically after that.

Uses the shared desktop OAuth client bundled with the Python package, or a
custom client from config google.client_id / google.client_secret.

Scopes: `drive.file` only sees files this app created — least privilege that
still lets us upload notes. `userinfo.email` is just to show which account is
connected in Settings.
"""
from __future__ import annotations

import json
import os

from ..config import Config

SCOPES = [
    "https://www.googleapis.com/auth/drive.file",
    "https://www.googleapis.com/auth/userinfo.email",
    "openid",
]
DOC_MIME = "application/vnd.google-apps.document"


# Every sign-in failure names this command; is_auth_failure() looks for it in saved upload errors.
RECONNECT_CMD = "scribe google connect"


class GoogleAuthError(Exception):
    pass


def _imports():
    try:
        from google.oauth2.credentials import Credentials
        from google.auth.transport.requests import Request, AuthorizedSession
        from google_auth_oauthlib.flow import InstalledAppFlow
        return Credentials, Request, AuthorizedSession, InstalledAppFlow
    except ImportError as e:
        raise GoogleAuthError(
            "Google libraries not installed. Run: pip install -e '.[google]'") from e


def _client_config(cfg: Config) -> dict:
    if not (cfg.google_client_id and cfg.google_client_secret):
        raise GoogleAuthError(
            "This installation has no Google OAuth client. Install a release with a "
            "shared client or add a desktop client under Advanced in Settings.")
    return {"installed": {
        "client_id": cfg.google_client_id,
        "client_secret": cfg.google_client_secret,
        "auth_uri": "https://accounts.google.com/o/oauth2/auth",
        "token_uri": "https://oauth2.googleapis.com/token",
        "redirect_uris": ["http://localhost"],
    }}


def _save_token(cfg: Config, creds) -> None:
    _write_token(cfg, creds.to_json())


def _write_token(cfg: Config, text: str) -> None:
    path = cfg.google_token_path
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    os.chmod(path, 0o600)


def _token_data(cfg: Config) -> dict:
    try:
        data = json.loads(cfg.google_token_path.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def needs_reconnect(cfg: Config) -> bool:
    """True once Google has rejected the saved sign-in. Connecting again replaces the file and clears it."""
    return bool(_token_data(cfg).get("needs_reconnect"))


def is_auth_failure(detail: str | None) -> bool:
    """Did this saved upload error come from the sign-in, with nothing uploaded?"""
    detail = detail or ""
    return RECONNECT_CMD in detail and (
        not detail.startswith("Uploaded ") or detail.startswith("Uploaded 0 "))


def _refresh(cfg: Config, creds) -> None:
    _, Request, _, _ = _imports()
    try:
        creds.refresh(Request())
    except Exception as e:
        if "invalid_grant" in str(e):
            data = _token_data(cfg)
            # A new sign-in may have replaced the file while this refresh ran.
            if data.get("refresh_token") == creds.refresh_token:
                _write_token(cfg, json.dumps({**data, "needs_reconnect": True}))
            raise GoogleAuthError(f"Google sign-in expired. Reconnect with: {RECONNECT_CMD}") from e
        raise GoogleAuthError(f"Google token refresh failed ({e}). Try again, or run: {RECONNECT_CMD}") from e
    _save_token(cfg, creds)


def load_credentials(cfg: Config):
    """Cached credentials, refreshed if stale. None if never connected."""
    Credentials, _, _, _ = _imports()
    path = cfg.google_token_path
    if not path.is_file():
        return None
    if needs_reconnect(cfg):
        raise GoogleAuthError(f"Google sign-in expired. Reconnect with: {RECONNECT_CMD}")
    try:
        creds = Credentials.from_authorized_user_file(str(path), SCOPES)
    except (ValueError, json.JSONDecodeError):
        return None
    if creds.expired and creds.refresh_token:
        _refresh(cfg, creds)
    return creds


def connect_interactive(cfg: Config) -> dict:
    """Run the browser consent flow; cache the token. Returns {email}."""
    _, _, AuthorizedSession, InstalledAppFlow = _imports()
    flow = InstalledAppFlow.from_client_config(_client_config(cfg), SCOPES, autogenerate_code_verifier=True)
    try:
        creds = flow.run_local_server(port=0, open_browser=True,
                                      authorization_prompt_message="", timeout_seconds=300)
    except Exception as e:
        # Includes WSGITimeoutError when the browser tab is abandoned.
        raise GoogleAuthError(f"Google consent did not finish: {e}") from e
    _save_token(cfg, creds)
    email = None
    try:
        r = AuthorizedSession(creds).get("https://www.googleapis.com/oauth2/v2/userinfo", timeout=15)
        email = r.json().get("email")
    except Exception:
        pass
    return {"email": email}


def session(cfg: Config, max_refresh_attempts: int = 2):
    """AuthorizedSession for API calls; raises if not connected."""
    _, _, AuthorizedSession, _ = _imports()
    creds = load_credentials(cfg)
    if creds is None:
        raise GoogleAuthError("Google not connected. Run: scribe google connect")
    return AuthorizedSession(creds, max_refresh_attempts=max_refresh_attempts)


def is_connected(cfg: Config) -> bool:
    try:
        return cfg.google_token_path.is_file() and not needs_reconnect(cfg)
    except Exception:
        return False


def upload_file(cfg: Config, name: str, content: str, source_mime: str,
                target_mime: str | None = None, folder_id: str | None = None) -> tuple[str, str]:
    """Multipart upload to Drive. With target_mime=DOC_MIME, Drive converts the
    content (e.g. markdown) into a native Google Doc. Returns (file_id, url)."""
    metadata: dict = {"name": name}
    if target_mime:
        metadata["mimeType"] = target_mime
    if folder_id:
        metadata["parents"] = [folder_id]

    boundary = "scribe-multipart-boundary"
    body = (
        f"--{boundary}\r\n"
        "Content-Type: application/json; charset=UTF-8\r\n\r\n"
        f"{json.dumps(metadata)}\r\n"
        f"--{boundary}\r\n"
        f"Content-Type: {source_mime}; charset=UTF-8\r\n\r\n"
        f"{content}\r\n"
        f"--{boundary}--"
    ).encode("utf-8")

    s = session(cfg)
    r = s.post(
        "https://www.googleapis.com/upload/drive/v3/files"
        "?uploadType=multipart&fields=id,webViewLink",
        headers={"Content-Type": f"multipart/related; boundary={boundary}"},
        data=body, timeout=120)
    if r.status_code >= 300:
        raise GoogleAuthError(f"Drive upload failed ({r.status_code}): {r.text[:300]}")
    data = r.json()
    return data["id"], data.get("webViewLink") or f"https://drive.google.com/file/d/{data['id']}"


def meeting_folder(cfg: Config) -> str:
    """Reuse an accessible app folder, or create one in My Drive."""
    s = session(cfg)
    r = s.get('https://www.googleapis.com/drive/v3/files', params={
        'q': "name = 'Meeting Scribe' and mimeType = 'application/vnd.google-apps.folder' and trashed = false and 'root' in parents",
        'fields': 'files(id)', 'pageSize': 1}, timeout=30)
    r.raise_for_status()
    files = r.json().get('files', [])
    if files:
        return files[0]['id']
    r = s.post('https://www.googleapis.com/drive/v3/files', params={'fields': 'id'},
               json={'name': 'Meeting Scribe', 'mimeType': 'application/vnd.google-apps.folder'}, timeout=30)
    r.raise_for_status()
    return r.json()['id']


def upload_recording(cfg: Config, path, name: str, folder_id: str | None) -> str:
    """Stream a FLAC file through a Drive resumable upload session."""
    s = session(cfg, max_refresh_attempts=0)
    metadata = {'name': name}
    if folder_id:
        metadata['parents'] = [folder_id]
    r = s.post('https://www.googleapis.com/upload/drive/v3/files',
               params={'uploadType': 'resumable', 'fields': 'id,webViewLink'}, json=metadata,
               headers={'X-Upload-Content-Type': 'audio/flac',
                        'X-Upload-Content-Length': str(path.stat().st_size)}, timeout=30)
    r.raise_for_status()
    location = r.headers.get('Location', '')
    from urllib.parse import urlparse
    parsed = urlparse(location)
    if parsed.scheme != 'https' or parsed.hostname != 'www.googleapis.com':
        raise GoogleAuthError('Drive returned an invalid upload URL')
    for attempt in range(2):
        with path.open('rb') as stream:
            r = s.put(location, data=stream, headers={'Content-Type': 'audio/flac'}, timeout=600)
        if r.status_code != 401 or attempt:
            break
        _refresh(cfg, s.credentials)
    r.raise_for_status()
    data = r.json()
    return data.get('webViewLink') or f"https://drive.google.com/file/d/{data['id']}"
