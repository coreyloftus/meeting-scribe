import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from meeting_scribe.config import Config
from meeting_scribe.daemon import server
from meeting_scribe.daemon.db import Database
from meeting_scribe.integrations import google_auth

OLD_ERROR = ("Uploaded 0 file(s). Failed: a.md: Google token refresh failed (('invalid_grant: Bad Request', {})). "
             "Reconnect with: scribe google connect")


class GoogleReconnect(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.token = self.dir / "token.json"
        self.token.write_text(json.dumps({"refresh_token": "old"}))
        self.cfg = Config({"google": {"token_path": str(self.token)},
                           "outputs": {"gdrive": {"enabled": True}}}, None)

    def refresh(self, error, token="old"):
        creds = Mock(refresh_token=token)
        creds.refresh.side_effect = Exception(error)
        with self.assertRaises(google_auth.GoogleAuthError):
            google_auth._refresh(self.cfg, creds)

    def test_rejected_sign_in_stops_further_google_calls(self):
        self.refresh("invalid_grant: Bad Request")
        self.assertFalse(google_auth.is_connected(self.cfg))
        with patch.object(google_auth, "_refresh") as refresh, self.assertRaises(google_auth.GoogleAuthError):
            google_auth.load_credentials(self.cfg)
        refresh.assert_not_called()

    def test_connecting_again_clears_it(self):
        self.refresh("invalid_grant")
        google_auth._save_token(self.cfg, Mock(to_json=lambda: '{"refresh_token": "new"}'))
        self.assertTrue(google_auth.is_connected(self.cfg))

    def test_network_error_does_not_expire_sign_in(self):
        self.refresh("connection reset")
        self.assertTrue(google_auth.is_connected(self.cfg))

    def test_late_rejection_does_not_expire_newer_sign_in(self):
        self.refresh("invalid_grant", token="older")
        self.assertTrue(google_auth.is_connected(self.cfg))

    def test_retry_queues_only_uploads_that_failed_on_sign_in(self):
        db = Database(self.dir / "m.db")
        self.addCleanup(db.close)
        for mid in ("auth", "auth-then-ok", "partial", "other", "no-summary"):
            db.upsert_meeting(mid, status="done", summary_md=None if mid == "no-summary" else "Summary")
        db.add_output("auth", "gdrive", False, None, OLD_ERROR)
        db.add_output("auth", "gdrive", False, None, OLD_ERROR)
        db.add_output("auth-then-ok", "gdrive", False, None, OLD_ERROR)
        db.add_output("auth-then-ok", "gdrive", True, "https://drive/x")
        db.add_output("partial", "gdrive", False, None, OLD_ERROR.replace("Uploaded 0", "Uploaded 1"))
        db.add_output("other", "gdrive", False, None, "Uploaded 0 file(s). Failed: a.md: quota exceeded")
        db.add_output("no-summary", "gdrive", False, None, OLD_ERROR)
        with patch.object(server, "DB", db), patch.object(server, "cfg", return_value=self.cfg), \
             patch.object(server.JOBS, "submit") as submit:
            self.assertEqual(server._retry_google_uploads(), 1)
        submit.assert_called_once_with("push", "auth", {"target": "gdrive"})


if __name__ == "__main__":
    unittest.main()
