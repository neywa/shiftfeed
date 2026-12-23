"""
Tests what FCMSender.send_to_token reports for each kind of outcome.
No network: the credentials and httpx.post are fakes.
"""

import httpx
import pytest

from scraper import fcm as fcm_mod
from scraper.fcm import FCMSender, TokenSendResult


class FakeCredentials:
    token = "fake-access"

    def refresh(self, request):
        pass


class BrokenCredentials(FakeCredentials):
    def refresh(self, request):
        raise RuntimeError("refresh failed")


@pytest.fixture
def sender(monkeypatch, tmp_path):
    """A sender that found no service account, with fake credentials."""
    monkeypatch.delenv("FIREBASE_SERVICE_ACCOUNT_JSON", raising=False)
    monkeypatch.setenv(
        "FIREBASE_SERVICE_ACCOUNT_FILE", str(tmp_path / "missing.json")
    )
    sender = FCMSender()
    assert sender.credentials is None
    sender.credentials = FakeCredentials()
    return sender


def _no_post(*_, **__):
    raise AssertionError("httpx.post must not be called")


def _send(sender) -> TokenSendResult:
    return sender.send_to_token(token="fake-device", title="T", body="B")


@pytest.mark.parametrize(
    "status, expected",
    [
        (200, TokenSendResult.SENT),
        (404, TokenSendResult.TOKEN_GONE),
        (410, TokenSendResult.TOKEN_GONE),
        (400, TokenSendResult.FAILED),
        (401, TokenSendResult.FAILED),
        (500, TokenSendResult.FAILED),
        (503, TokenSendResult.FAILED),
    ],
)
def test_status_codes(sender, monkeypatch, capsys, status, expected):
    monkeypatch.setattr(
        fcm_mod.httpx, "post", lambda *a, **k: httpx.Response(status, text="x")
    )
    assert _send(sender) is expected
    out = capsys.readouterr().out
    assert (f"FCM token-send error {status}" in out) is (
        expected is TokenSendResult.FAILED
    )
    assert "fake-device" not in out


def test_transport_error_is_failed(sender, monkeypatch, capsys):
    def post(*_, **__):
        raise httpx.ConnectTimeout("timed out")

    monkeypatch.setattr(fcm_mod.httpx, "post", post)
    assert _send(sender) is TokenSendResult.FAILED
    assert "FCM token-send exception: timed out" in capsys.readouterr().out


def test_failed_credential_refresh_is_failed(sender, monkeypatch, capsys):
    monkeypatch.setattr(fcm_mod.httpx, "post", _no_post)
    sender.credentials = BrokenCredentials()
    assert _send(sender) is TokenSendResult.FAILED
    assert "refresh failed" in capsys.readouterr().out


def test_missing_credentials_is_failed(sender, monkeypatch, capsys):
    monkeypatch.setattr(fcm_mod.httpx, "post", _no_post)
    sender.credentials = None
    assert _send(sender) is TokenSendResult.FAILED
    assert "no Firebase credentials" in capsys.readouterr().out


@pytest.mark.parametrize("result", list(TokenSendResult))
def test_a_result_cannot_be_tested_for_truth(result):
    with pytest.raises(TypeError):
        bool(result)
