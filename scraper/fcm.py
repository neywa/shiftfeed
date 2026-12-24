import json
import os
import re
from enum import Enum

import google.auth.transport.requests
import httpx
from google.oauth2 import service_account

FCM_SCOPES = ["https://www.googleapis.com/auth/firebase.messaging"]
FCM_URL = "https://fcm.googleapis.com/v1/projects/shiftfeed-98680/messages:send"


class TokenSendResult(Enum):
    """Outcome of a push to one device token.

    Compare with ``is``. Testing a result for truth raises, because every
    plain Enum member is truthy and ``if result:`` would read a failure as
    a success.
    """

    SENT = "sent"
    TOKEN_GONE = "token_gone"  # Firebase answered 404 or 410
    FAILED = "failed"  # anything else; the token may still be good

    def __bool__(self) -> bool:
        raise TypeError("Compare a TokenSendResult with `is`, not for truth")


def _error_code(response: httpx.Response) -> str:
    """Firebase's error code, such as INVALID_ARGUMENT, for the public logs.

    Never the message, which can quote the token or the notification. A value
    that doesn't look like a code is not returned either.
    """
    try:
        error = response.json()["error"]
        codes = [d.get("errorCode") for d in error.get("details") or []]
        for code in [*codes, error.get("status")]:
            if isinstance(code, str) and re.fullmatch(r"[A-Z_]{1,50}", code):
                return code
    except Exception:
        pass
    return "no error code"


class FCMSender:
    def __init__(self) -> None:
        sa_file = os.getenv(
            "FIREBASE_SERVICE_ACCOUNT_FILE", "firebase-service-account.json"
        )
        sa_json = os.getenv("FIREBASE_SERVICE_ACCOUNT_JSON")

        if sa_json:
            sa_info = json.loads(sa_json)
            self.credentials = service_account.Credentials.from_service_account_info(
                sa_info, scopes=FCM_SCOPES
            )
        elif os.path.exists(sa_file):
            self.credentials = service_account.Credentials.from_service_account_file(
                sa_file, scopes=FCM_SCOPES
            )
        else:
            print("WARNING: No Firebase service account found. FCM disabled.")
            self.credentials = None

    def _get_access_token(self) -> str:
        request = google.auth.transport.requests.Request()
        self.credentials.refresh(request)
        return self.credentials.token

    def send_to_topic(
        self,
        topic: str,
        title: str,
        body: str,
        data: dict | None = None,
    ) -> bool:
        if not self.credentials:
            return False
        try:
            token = self._get_access_token()
            message = {
                "message": {
                    "topic": topic,
                    "notification": {
                        "title": title,
                        "body": body,
                    },
                    "data": {k: str(v) for k, v in (data or {}).items()},
                    "android": {
                        "priority": "high",
                        "notification": {
                            "channel_id": "shiftfeed_alerts",
                            "color": "#EE0000",
                        },
                    },
                }
            }
            response = httpx.post(
                FCM_URL,
                json=message,
                headers={
                    "Authorization": f"Bearer {token}",
                    "Content-Type": "application/json",
                },
                timeout=10,
            )
            if response.status_code == 200:
                print(f"FCM sent to topic '{topic}': {title}")
                return True
            print(f"FCM error {response.status_code}: {response.text}")
            return False
        except Exception as e:
            print(f"FCM exception: {e}")
            return False

    def send_to_token(
        self,
        token: str,
        title: str,
        body: str,
        data: dict | None = None,
    ) -> TokenSendResult:
        """
        Sends a targeted FCM push to a single device token.

        Only ``TOKEN_GONE`` (404/410) means the caller should prune the
        token from ``user_device_tokens``. Every other failure is logged
        here and returned as ``FAILED``: the token must be kept.
        """
        if not self.credentials:
            print("FCM token-send failed: no Firebase credentials")
            return TokenSendResult.FAILED
        try:
            access_token = self._get_access_token()
            message = {
                "message": {
                    "token": token,
                    "notification": {
                        "title": title,
                        "body": body,
                    },
                    "data": {k: str(v) for k, v in (data or {}).items()},
                    "android": {
                        "priority": "high",
                        "notification": {
                            "channel_id": "shiftfeed_alerts",
                            "color": "#EE0000",
                        },
                    },
                }
            }
            response = httpx.post(
                FCM_URL,
                json=message,
                headers={
                    "Authorization": f"Bearer {access_token}",
                    "Content-Type": "application/json",
                },
                timeout=10,
            )
            if response.status_code == 200:
                # No title: it can hold a user's rule name and a private
                # article's title, and the logs are public.
                print("FCM sent to token")
                return TokenSendResult.SENT
            if response.status_code in (404, 410):
                # UNREGISTERED / NOT_FOUND — caller should prune.
                return TokenSendResult.TOKEN_GONE
            print(
                f"FCM token-send error {response.status_code}: "
                f"{_error_code(response)}"
            )
            return TokenSendResult.FAILED
        except Exception as e:
            # Only the type: the error can quote the token.
            print(f"FCM token-send exception: {type(e).__name__}")
            return TokenSendResult.FAILED

    def prune_stale_token(self, supabase, token: str) -> None:
        """Removes a stale/invalid FCM token from user_device_tokens."""
        try:
            supabase.table("user_device_tokens").delete().eq(
                "fcm_token", token
            ).execute()
        except Exception as e:
            # Only the type: the error can quote the token, and the logs are
            # public.
            print(
                f"[FCM] Failed to prune stale token: {type(e).__name__}"
            )

    def send_cve_alert(
        self, topic: str, cve_id: str, title: str, severity: str, url: str
    ) -> None:
        """Sends one CVE alert to a per-severity topic.

        ``topic`` is required and comes from ``cve_severity.topic_for_article``
        — it used to be hardcoded to the single ``security`` topic, which is
        now retired in favour of cve_critical/high/medium/low.
        """
        severity_upper = severity.upper() if severity else "UNKNOWN"
        self.send_to_topic(
            topic=topic,
            title=f"🔴 {severity_upper}: {cve_id}",
            body=title[:100],
            data={"url": url, "cve_id": cve_id, "type": "cve"},
        )

    def send_release_alert(self, title: str, url: str) -> None:
        self.send_to_topic(
            topic="releases",
            title="🚀 New Release",
            body=title[:100],
            data={"url": url, "type": "release"},
        )
