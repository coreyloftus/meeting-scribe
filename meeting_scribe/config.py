"""Load and validate meeting-scribe configuration from config.json.

Resolution order for the config file:
  1. $MEETING_SCRIBE_CONFIG (if set)
  2. ./config.json (next to the repo)
  3. ~/.config/meeting-scribe/config.json

Secrets may live in the file or in the environment; env always wins:
  ANTHROPIC_API_KEY  ->  anthropic.api_key
  NOTION_TOKEN       ->  outputs.notion.token
  MEETING_SCRIBE_BROKER_URL -> notion.broker_url
"""
from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_USER_CONFIG = Path.home() / ".config" / "meeting-scribe" / "config.json"
EXAMPLE_CONFIG = REPO_ROOT / "config.example.json"
# Hosted Notion OAuth broker (broker/).
DEFAULT_BROKER_URL = "https://notion-broker.vercel.app"


# Secret config keys, as (path...) tuples: redacted when shown, preserved on PUT.
SECRET_PATHS = (
    ("anthropic", "api_key"),
    ("outputs", "notion", "token"),
    ("outputs", "notion", "refresh_token"),
    ("google", "client_secret"),
)
REDACTED = "•••"


class ConfigError(Exception):
    pass


def redacted(data: dict) -> dict:
    """Deep copy of `data` with every set secret replaced by REDACTED."""
    out = json.loads(json.dumps(data))
    for path in SECRET_PATHS:
        node = out
        for k in path[:-1]:
            node = node.get(k) if isinstance(node, dict) else None
        if isinstance(node, dict) and node.get(path[-1]):
            node[path[-1]] = REDACTED
    return out


def expand(path: str | None) -> Path | None:
    if not path:
        return None
    return Path(os.path.expanduser(os.path.expandvars(path)))


def find_config_path() -> Path | None:
    env = os.environ.get("MEETING_SCRIBE_CONFIG")
    if env:
        return Path(env).expanduser()
    candidates = [REPO_ROOT / "config.json", DEFAULT_USER_CONFIG]
    for c in candidates:
        if c.is_file():
            return c
    return None


def _deep_merge(base: dict, override: dict) -> dict:
    out = dict(base)
    for k, v in override.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = _deep_merge(out[k], v)
        else:
            out[k] = v
    return out


class Config:
    """Thin typed-ish accessor over the merged config dict."""

    def __init__(self, data: dict[str, Any], source: Path | None):
        self.data = data
        self.source = source

    # --- generic access -----------------------------------------------------
    def get(self, *keys: str, default: Any = None) -> Any:
        node: Any = self.data
        for k in keys:
            if not isinstance(node, dict) or k not in node:
                return default
            node = node[k]
        return node

    # --- anthropic ----------------------------------------------------------
    @property
    def llm_backend(self) -> str:
        """'api' (Anthropic API key, pay-as-you-go) or 'claude_cli' (local
        `claude` CLI / Claude Code — uses whatever it's logged in with, e.g. a
        Pro/Max subscription)."""
        return self.get("anthropic", "backend", default="api")

    @property
    def claude_cli(self) -> str:
        return self.get("anthropic", "claude_cli", default="claude")

    @property
    def anthropic_key(self) -> str:
        return os.environ.get("ANTHROPIC_API_KEY") or self.get("anthropic", "api_key", default="") or ""

    @property
    def model(self) -> str:
        return self.get("anthropic", "model", default="claude-haiku-4-5-20251001")

    @property
    def max_tokens(self) -> int:
        return int(self.get("anthropic", "max_tokens", default=4096))

    # --- recording ----------------------------------------------------------
    @property
    def recordings_dir(self) -> Path:
        return expand(self.get("recording", "dir", default="~/Recordings/meetings"))

    @property
    def capture_system_audio(self) -> bool:
        return bool(self.get("recording", "capture_system_audio", default=True))

    @property
    def capture_mic(self) -> bool:
        return bool(self.get("recording", "capture_mic", default=True))

    @property
    def mic_device(self) -> str | None:
        return self.get("recording", "mic_device", default=None)

    @property
    def compress_audio(self) -> bool:
        return bool(self.get("recording", "compress_after_processing", default=True))

    # --- transcription ------------------------------------------------------
    @property
    def engine(self) -> str:
        return self.get("transcription", "engine", default="parakeet")

    @property
    def parakeet_model(self) -> str:
        return self.get("transcription", "parakeet_model",
                        default="mlx-community/parakeet-tdt-0.6b-v2")

    @property
    def whisper_cli(self) -> str:
        return self.get("transcription", "whisper_cli", default="whisper-cli")

    @property
    def whisper_model(self) -> Path | None:
        return expand(self.get("transcription", "whisper_model", default=None))

    @property
    def vad_model(self) -> Path | None:
        """Silero VAD model for whisper.cpp (--vad). Optional; skipped if the
        file doesn't exist."""
        return expand(self.get("transcription", "vad_model", default=None))

    @property
    def whisper_threads(self) -> int:
        return int(self.get("transcription", "threads", default=8))

    @property
    def language(self) -> str:
        return self.get("transcription", "language", default="auto")

    @property
    def speaker_labels(self) -> bool:
        return bool(self.get("transcription", "speaker_labels", default=True))

    @property
    def me_label(self) -> str:
        return self.get("transcription", "me_label", default="Me")

    @property
    def them_label(self) -> str:
        return self.get("transcription", "them_label", default="Them")

    # --- prompts ------------------------------------------------------------
    @property
    def slug_prompt(self) -> str:
        return self.get("prompts", "slug", default="").strip()

    @property
    def summary_prompt(self) -> str:
        return self.get("prompts", "summary", default="").strip()

    # --- outputs ------------------------------------------------------------
    @property
    def notion_token(self) -> str:
        return os.environ.get("NOTION_TOKEN") or self.get("outputs", "notion", "token", default="") or ""

    @property
    def notion_broker_url(self) -> str:
        url = (os.environ.get("MEETING_SCRIBE_BROKER_URL")
               or self.get("notion", "broker_url", default="") or DEFAULT_BROKER_URL)
        return url.rstrip("/")

    OUTPUT_KEYS = ("markdown", "notion", "gdocs", "gdrive")

    def enabled_outputs(self) -> list[str]:
        return [k for k in self.OUTPUT_KEYS
                if self.get("outputs", k, "enabled", default=(k == "markdown"))]

    # --- google -------------------------------------------------------------
    def _google_client(self) -> dict:
        client_id = os.environ.get("GOOGLE_CLIENT_ID") or self.get("google", "client_id", default="")
        client_secret = os.environ.get("GOOGLE_CLIENT_SECRET") or self.get("google", "client_secret", default="")
        client_id = client_id.strip() if isinstance(client_id, str) else ""
        client_secret = client_secret.strip() if isinstance(client_secret, str) else ""
        if client_id and client_secret:
            return {"client_id": client_id, "client_secret": client_secret}
        path = Path(__file__).with_name("google_oauth_client.json")
        try:
            data = json.loads(path.read_text())
        except (OSError, ValueError):
            return {}
        client = data.get("installed") if isinstance(data, dict) else None
        if not isinstance(client, dict):
            return {}
        if not all(isinstance(client.get(k), str) and client[k] for k in ("client_id", "client_secret")):
            return {}
        return client

    @property
    def google_client_id(self) -> str:
        return self._google_client().get("client_id") or ""

    @property
    def google_client_secret(self) -> str:
        return self._google_client().get("client_secret") or ""

    @property
    def google_token_path(self) -> Path:
        return expand(self.get("google", "token_path",
                               default="~/.config/meeting-scribe/google_token.json"))

    # --- calendars ----------------------------------------------------------
    @property
    def calendars_storage_dir(self) -> Path:
        return expand(self.get("calendars", "storage_dir",
                               default="~/.config/meeting-scribe/calendars"))

    @property
    def spark_calendar_enabled(self) -> bool:
        return bool(self.get("calendars", "spark", "enabled", default=True))

    @property
    def spark_calendar_db_path(self) -> Path | None:
        return expand(self.get("calendars", "spark", "db_path", default=""))

    @property
    def microsoft_client_id(self) -> str:
        val = os.environ.get("MICROSOFT_CLIENT_ID") or self.get("calendars", "microsoft", "client_id", default="") or ""
        return val.strip()

    @property
    def microsoft_tenant(self) -> str:
        return (self.get("calendars", "microsoft", "tenant", default="common") or "common").strip()

    # --- t3code -------------------------------------------------------------
    @property
    def t3code_cli(self) -> str:
        return (self.get("t3code", "cli", default="~/.t3/bin/t3") or "~/.t3/bin/t3").strip()

    @property
    def t3code_default_project(self) -> str:
        return (self.get("t3code", "default_project", default="~/.t3/scratch") or "~/.t3/scratch").strip()

    @property
    def t3code_prompt(self) -> str:
        return (self.get("t3code", "prompt", default="") or "").strip()


def write_patch(patch: dict) -> Path:
    """Deep-merge `patch` into the user's config file on disk (not the example defaults)."""
    source = find_config_path() or DEFAULT_USER_CONFIG
    current: dict = {}
    if source.is_file():
        try:
            current = json.loads(source.read_text())
        except json.JSONDecodeError as e:
            raise ConfigError(f"{source} is not valid JSON") from e
    source.parent.mkdir(parents=True, exist_ok=True)
    # The file holds OAuth tokens: write 0600 to a temp file, then swap it in atomically.
    target = source.resolve()
    tmp = target.with_name(f".{target.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w") as f:
            f.write(json.dumps(_deep_merge(current, patch), indent=2) + "\n")
        os.replace(tmp, target)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    return source


def load(path: str | Path | None = None) -> Config:
    if path is not None:
        cfg_path = Path(path).expanduser()
    else:
        cfg_path = find_config_path()

    # Start from the example so missing keys always have sane defaults.
    base: dict[str, Any] = {}
    if EXAMPLE_CONFIG.is_file():
        base = json.loads(EXAMPLE_CONFIG.read_text())

    if cfg_path is None or not cfg_path.is_file():
        return Config(base, None)

    try:
        user = json.loads(cfg_path.read_text())
    except json.JSONDecodeError as e:
        raise ConfigError(f"{cfg_path} is not valid JSON: {e}") from e

    return Config(_deep_merge(base, user), cfg_path)
