"""Unit tests for CORVUS PR voice-loop trigger wiring (PTT + wakeword race)."""
import asyncio

import pytest

from src.core.telemetry.cache import TelemetryCache
from src.core.telemetry.client import TelemetryClient


def test_telemetry_client_on_registers_handler_for_arbitrary_event():
    """TelemetryClient.on() must be a passthrough to the underlying socketio AsyncClient
    so PR mode can subscribe to TTTDTT-broadcast events like 'corvus-ptt'."""
    cache = TelemetryCache(stale_after_s=5.0)
    client = TelemetryClient("http://localhost:0", cache)

    captured = []

    async def handler(*args):
        captured.append(args)

    client.on("corvus-ptt", handler)

    # python-socketio AsyncClient stores handlers under the default namespace '/'.
    registered = client._sio.handlers.get("/", {}).get("corvus-ptt")
    assert registered is handler


class _FakeSioClient:
    """Captures (event, handler) registrations for assertion."""

    def __init__(self):
        self.handlers: dict[str, object] = {}

    def on(self, event: str, handler, namespace=None) -> None:
        self.handlers[event] = handler


def test_register_ptt_subscribes_corvus_ptt_handler():
    """_register_ptt must subscribe a handler for 'corvus-ptt'."""
    from src.modes.pr.main import _register_ptt

    sio = _FakeSioClient()
    wake_triggered = asyncio.Event()

    _register_ptt(sio, wake_triggered)

    assert "corvus-ptt" in sio.handlers


def test_register_ptt_handler_sets_wake_triggered_event():
    """The registered handler must set wake_triggered when invoked.

    The handler is async because python-socketio's AsyncClient awaits handlers;
    asyncio.run lets us drive it from a sync test."""
    from src.modes.pr.main import _register_ptt

    sio = _FakeSioClient()
    wake_triggered = asyncio.Event()
    _register_ptt(sio, wake_triggered)

    handler = sio.handlers["corvus-ptt"]
    assert asyncio.iscoroutinefunction(handler)

    asyncio.run(handler())
    assert wake_triggered.is_set()


def test_register_ptt_handler_is_idempotent_when_event_already_set():
    """Setting an already-set asyncio.Event is a no-op; the handler must not
    raise in that case (two PTT clicks during one utterance — captured here
    as a regression anchor for future handler logic)."""
    from src.modes.pr.main import _register_ptt

    sio = _FakeSioClient()
    wake_triggered = asyncio.Event()
    wake_triggered.set()
    _register_ptt(sio, wake_triggered)

    handler = sio.handlers["corvus-ptt"]
    asyncio.run(handler())  # must not raise
    assert wake_triggered.is_set()
