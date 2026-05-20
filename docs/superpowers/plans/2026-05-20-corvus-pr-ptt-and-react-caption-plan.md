# CORVUS PR — Push-to-Talk Trigger and React Caption — Implementation Plan (REDO for CLAWS/corvus)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a `corvus-ptt` Socket.IO trigger to `CLAWS/corvus`'s PR mode (racing the wakeword) and have PR emit `voiceString` after `dispatch.respond` and before `tts.synthesize` so the React UI can caption the response.

**Architecture:** Same `wake_triggered` `asyncio.Event` is set by either wakeword (existing) or by a new async handler on the TTTDTT Socket.IO client subscribed to `corvus-ptt`. PR also emits `voiceString` mid-pipeline (after `dispatch.respond`, before `tts.synthesize`), reusing the existing `TelemetryClient.emit`. Mirrors the EVA pattern in `src/modes/eva/session.py:228-232`, including the `EMIT_VOICESTRING` gate from `src/config.py`.

**Tech Stack:** Python 3.13 + python-socketio AsyncClient (CORVUS), pytest (CORVUS tests), Piper TTS (PR machine only).

**Spec:** `/home/asunaron/Clubs/CLAWS-FULL/CORVUS_PythonServer/docs/superpowers/specs/2026-05-20-corvus-pr-ptt-and-react-caption-design.md` (lives in the other repo; same design applies here).

---

## Context: why this is a redo

The original plan was executed against `/home/asunaron/Clubs/CLAWS-FULL/CORVUS_PythonServer/` — an older, unused copy of the CORVUS server. `uv run corvus-pr` loads from `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/` (branch `Corvus-Main-Server`), so the edits never reached the running process. This plan re-applies the four PR-side changes to the correct codebase, adapted to its different `voice_loop` shape.

**Already done in TTTDTT — DO NOT redo:**
- `TTTDTT/backend/app.py` — `corvus-ptt` relay handler + verbose toggle.
- `TTTDTT/frontend/src/context/SocketContext.tsx` — `voiceCaption` state, `voiceString` listener, `sendCorvusPtt` emitter.
- `TTTDTT/frontend/src/pages/Rover.tsx` — PTT button + 6 s caption + 10 s `isBusy` fallback.

The TTTDTT side wires `corvus-ptt` and `voiceString` end-to-end on the browser/backend; only the CORVUS-side glue is missing.

**Orphaned edits in `CORVUS_PythonServer/` are out of scope for this plan.** They don't affect the running `CLAWS/corvus/` process. The user can decide separately whether to revert them.

---

## Key differences from the old plan (so reviewers don't get tripped up)

| Aspect | Old (CORVUS_PythonServer) | New (CLAWS/corvus) |
|---|---|---|
| Logging | Custom `log_info`/`log_success`/`log_warning` helpers from `eva.websocket_handler` | Standard `log = logging.getLogger(__name__)` with `extra={"event": "..."}` tags |
| Registry | `REGISTRY_PR` | `REGISTRY_PR_FULL` |
| voice_loop architecture | Single mic stream, fresh `sd.rec()` per VAD frame | Shared input stream with a state machine (`wake` / `capture` / `playback`), mic muted during playback |
| Wake API | `wake.process(chunk) -> bool` | `wake.process_with_score(chunk) -> (bool, float)` |
| Text fallback name | `stdin_loop` | `text_loop` |
| EVA `voiceString` emit gate | `EMIT_VOICESTRING and self.sio_client is not None` | `EMIT_VOICESTRING and self.sio_client is not None` (same — and PR should mirror) |
| `EMIT_VOICESTRING` source | `src/config.py` | `src/config.py:31` (defaults to True via `os.getenv("EMIT_VOICESTRING", "1")`) |

The state machine matters for one thing: PTT that arrives during `state["mode"] == "capture"` or `"playback"` still sets `wake_triggered`, which produces either a no-op (already cleared after `wait()`) or a ghost trigger on the next iteration. This is exactly the behavior the design spec documents under failure modes.

---

## File Structure

| File | Role | Action |
|------|------|--------|
| `src/core/telemetry/client.py` | Async TTTDTT SIO client. Owns event registration today only for telemetry channels. | Modify — add `on(event, handler)` passthrough (byte-identical to the EVA-side telemetry client; no PR-specific code here). |
| `src/modes/pr/main.py` | PR mode entry point and main voice loop. | Modify — (a) introduce `_register_ptt` helper, (b) accept `sio_client` in `voice_loop`, (c) register the PTT handler before opening the audio stream, (d) emit `voiceString` between the `reply` log line and `tts.synthesize`, (e) pass `sio_client` through from `start_agent`. |
| `tests/test_pr_voice_loop.py` | New unit tests for the PR trigger wiring. Flat layout per project convention. | Create. |

All paths are under `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/`.

**Commit policy:** the user has asked that code changes be committed only on explicit request. Each task below stops before commit. A single "commit on request" step appears at the very end.

**Test infrastructure note:** `CLAWS/corvus/` already uses pytest (`tests/test_*.py` flat layout). The TTTDTT-side, frontend-side, and React-side tests from the design spec's § Testing remain skipped for the same reasons documented in the original plan (no pytest in `TTTDTT/backend/requirements.txt`; no vitest/testing-library in `TTTDTT/frontend/package.json`). The handler smoke is covered by the manual end-to-end in Task 5.

---

## Task 1: Add `TelemetryClient.on()` passthrough

**Files:**
- Modify: `src/core/telemetry/client.py:18-45`
- Create: `tests/test_pr_voice_loop.py`

- [ ] **Step 1: Write the failing test**

Create `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/tests/test_pr_voice_loop.py` with this exact content:

```python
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
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/test_pr_voice_loop.py::test_telemetry_client_on_registers_handler_for_arbitrary_event -v
```

Expected: FAIL with `AttributeError: 'TelemetryClient' object has no attribute 'on'`.

- [ ] **Step 3: Add the passthrough**

Edit `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/src/core/telemetry/client.py`. Insert this method **between** the `connected` property (lines 43-45) and `async def emit` (line 47):

```python
    def on(self, event: str, handler) -> None:
        """Register a handler for a TTTDTT-broadcast event on the default namespace.

        Used by PR mode to subscribe to 'corvus-ptt' alongside the internal
        telemetry handlers wired in __init__. The python-socketio AsyncClient
        dispatches the handler on the same event loop as the SIO client, so
        async handlers can `set()` an asyncio.Event directly.
        """
        self._sio.on(event, handler)
```

- [ ] **Step 4: Run the test to verify it passes**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/test_pr_voice_loop.py::test_telemetry_client_on_registers_handler_for_arbitrary_event -v
```

Expected: PASS.

- [ ] **Step 5: Sanity-check the surrounding test module**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/test_telemetry_cache.py -v
```

Expected: PASS for all telemetry-cache tests — confirms the addition didn't disturb the telemetry surface.

---

## Task 2: Extract `_register_ptt` helper in PR mode

**Files:**
- Modify: `src/modes/pr/main.py` (add helper above `async def capture_utterance`)
- Modify: `tests/test_pr_voice_loop.py` (append three tests)

Extraction makes the registration step testable without an audio stream. The helper records one `on()` registration on the SIO client whose async handler sets the shared `wake_triggered` event.

- [ ] **Step 1: Append three failing tests to `tests/test_pr_voice_loop.py`**

Append to `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/tests/test_pr_voice_loop.py`:

```python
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
```

- [ ] **Step 2: Run the tests to verify they fail**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/test_pr_voice_loop.py -v -k register_ptt
```

Expected: 3 FAILS, all with `ImportError: cannot import name '_register_ptt' from 'src.modes.pr.main'`.

- [ ] **Step 3: Add the helper to `pr/main.py`**

Edit `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/src/modes/pr/main.py`. The constants block currently ends at line 38 (`WAKE_MODEL_PATH = ...`) and is followed by `log = logging.getLogger(__name__)` (line 38) and the `PR_EVENT_TAGS` / `PR_EVENT_COLORS` dicts. Insert the helper **between the `PR_EVENT_COLORS` closing brace and the `async def capture_utterance` definition** (i.e., after line 55, before line 58):

```python


def _register_ptt(sio_client, wake_triggered: asyncio.Event) -> None:
    """Subscribe to 'corvus-ptt' so a browser click races the wakeword.

    The python-socketio AsyncClient dispatches the handler on the same asyncio
    loop as voice_loop, so the handler can `set()` the event directly — no
    call_soon_threadsafe needed (that pattern is only required by the
    sounddevice audio thread that runs wake.process_with_score()).
    """
    async def _on_ptt(*_args):
        wake_triggered.set()

    sio_client.on("corvus-ptt", _on_ptt)
```

The two leading blank lines preserve PEP-8 separation between top-level definitions.

- [ ] **Step 4: Run the tests to verify they pass**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/test_pr_voice_loop.py -v
```

Expected: 4 PASSED (Task 1's test + the 3 new ones).

---

## Task 3: Thread `sio_client` through `voice_loop` and call `_register_ptt`

**Files:**
- Modify: `src/modes/pr/main.py` (three small edits)

Plumbing. No new test — the registration logic itself is already covered by Task 2; the wiring is verified end-to-end by Task 5's manual smoke.

- [ ] **Step 1: Change `voice_loop`'s signature**

In `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/src/modes/pr/main.py`, change the line that reads:

```python
async def voice_loop(classifier, cache, stt, tts, vad, wake) -> None:
```

to:

```python
async def voice_loop(classifier, cache, stt, tts, vad, wake, sio_client) -> None:
```

- [ ] **Step 2: Call `_register_ptt` before opening the input stream**

Inside `voice_loop`, the opening sequence currently reads:

```python
    log.info("Wake word listener active. Say 'hey corvus' to interact.")
    wake_triggered = asyncio.Event()
    main_loop = asyncio.get_event_loop()
    capture_queue: asyncio.Queue = asyncio.Queue()
    state = {"mode": "wake"}                # 'wake' | 'capture' | 'playback'
    wake_cooldown_until = {"deadline": 0.0}  # mutable holder so the callback can read it
    last_wake_score = {"value": 0.0}         # ditto, surfaces score to the [WAKE] log line
```

Insert **one new line** immediately after `main_loop = asyncio.get_event_loop()` and before the `capture_queue` declaration, so the block reads:

```python
    log.info("Wake word listener active. Say 'hey corvus' to interact.")
    wake_triggered = asyncio.Event()
    main_loop = asyncio.get_event_loop()
    _register_ptt(sio_client, wake_triggered)
    capture_queue: asyncio.Queue = asyncio.Queue()
    state = {"mode": "wake"}                # 'wake' | 'capture' | 'playback'
    wake_cooldown_until = {"deadline": 0.0}  # mutable holder so the callback can read it
    last_wake_score = {"value": 0.0}         # ditto, surfaces score to the [WAKE] log line
```

Rationale for placement: `wake_triggered` must exist (it does — declared one line above). The SIO loop must be the running loop when `sio_client.on(...)` is called (it is — `voice_loop` is awaited from `start_agent` on the same loop that owns the SIO task). No `await` runs between this line and the `await wake_triggered.wait()` inside the `with` block, so a PTT cannot fire-and-be-dropped in the registration window.

- [ ] **Step 3: Update the call site in `start_agent`**

In the same file, find the line in `start_agent`:

```python
            await voice_loop(classifier, cache, stt, tts, vad, wake)
```

Change it to:

```python
            await voice_loop(classifier, cache, stt, tts, vad, wake, sio_client)
```

`sio_client` is already in scope — it's constructed earlier in `start_agent` (`sio_client = TelemetryClient(TTTDTT_URL, cache)`).

- [ ] **Step 4: Verify the file still imports cleanly**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run python -c "from src.modes.pr import main; print('ok:', main.voice_loop.__name__, main._register_ptt.__name__)"
```

Expected output: `ok: voice_loop _register_ptt`

- [ ] **Step 5: Rerun the PR test module**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/test_pr_voice_loop.py -v
```

Expected: 4 PASSED.

- [ ] **Step 6: Broader regression check**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/ -v --ignore=tests/test_eva_handler_e2e.py
```

Expected: all PASS (the e2e test is excluded because it spins up live services).

---

## Task 4: Emit `voiceString` after `dispatch.respond`, before `tts.synthesize`

**Files:**
- Modify: `src/modes/pr/main.py` (one import addition + one insertion in `voice_loop`)

Mirrors `src/modes/eva/session.py:228-232` including the `EMIT_VOICESTRING` gate. No new unit test — order is enforced by the sequential `await` chain and verified by Task 5 manual smoke.

- [ ] **Step 1: Add `EMIT_VOICESTRING` to the existing config import**

In `/home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus/src/modes/pr/main.py`, the current imports include:

```python
from src.config import (
    CONFIDENCE_THRESH_HIGH,
    STALE_TELEMETRY_S,
    TTTDTT_URL,
)
```

Change to:

```python
from src.config import (
    CONFIDENCE_THRESH_HIGH,
    EMIT_VOICESTRING,
    STALE_TELEMETRY_S,
    TTTDTT_URL,
)
```

(Keep alphabetical order, matching the codebase convention.)

- [ ] **Step 2: Insert the emit between the reply log and `tts.synthesize`**

The current block in `voice_loop` reads:

```python
            classification = classifier.classify(command)
            response_text = dispatch.respond(command, classification, cache, REGISTRY_PR_FULL)
            log.info(
                "%s (conf %.2f)",
                classification["intent"],
                classification["confidence"],
                extra={"event": "intent"},
            )
            log.info("%s", response_text, extra={"event": "reply"})

            audio_out = await main_loop.run_in_executor(None, lambda: tts.synthesize(response_text))
```

Change it to:

```python
            classification = classifier.classify(command)
            response_text = dispatch.respond(command, classification, cache, REGISTRY_PR_FULL)
            log.info(
                "%s (conf %.2f)",
                classification["intent"],
                classification["confidence"],
                extra={"event": "intent"},
            )
            log.info("%s", response_text, extra={"event": "reply"})

            if EMIT_VOICESTRING:
                try:
                    await sio_client.emit("voiceString", response_text)
                except Exception:
                    log.warning("pr: voiceString emit failed; continuing")

            audio_out = await main_loop.run_in_executor(None, lambda: tts.synthesize(response_text))
```

Notes:
- We follow EVA's gating pattern (`EMIT_VOICESTRING`) and EVA's message phrasing (`"<mode>: voiceString emit failed; continuing"`).
- We drop the `self.sio_client is not None` half of EVA's guard because `voice_loop`'s `sio_client` is a required positional parameter (Task 3), so it's never `None`.
- `TelemetryClient.emit` already short-circuits with `if not self._sio.connected: return` (`src/core/telemetry/client.py:48-49`), so a disconnected client is a silent no-op — no warning, no Piper delay. The outer try/except catches unexpected raises (belt-and-suspenders, matches EVA).
- The emit fires **before** `tts.synthesize` so the caption arrives in the browser as Piper begins synthesizing/playing on the PR machine. Piper synth is CPU-bound and offloaded to an executor (hundreds of ms); the SIO emit is sub-ms when connected.

- [ ] **Step 3: Re-import-check and re-run tests**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run python -c "from src.modes.pr import main; print('ok')"
uv run pytest tests/test_pr_voice_loop.py -v
```

Expected: `ok` then 4 PASSED.

- [ ] **Step 4: Confirm source order**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
grep -n 'dispatch.respond\|sio_client.emit("voiceString"\|tts.synthesize' src/modes/pr/main.py
```

Expected output (line numbers may shift slightly): inside `voice_loop`, `dispatch.respond` appears first, then `sio_client.emit("voiceString"`, then `tts.synthesize` — in source-line order.

- [ ] **Step 5: Broader regression check**

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run pytest tests/ -v --ignore=tests/test_eva_handler_e2e.py
```

Expected: all PASS.

---

## Task 5: End-to-end manual smoke (acceptance)

**Prerequisites:** TTTDTT backend reachable from the PR machine (default `:5001`), Piper TTS available on PR, a working microphone on the PR machine, and the TTTDTT React dev server running. The TTTDTT-side wiring (Tasks 5-7 of the original plan, plus the verbose log toggle) is already done in `/home/asunaron/Clubs/CLAWS-FULL/TTTDTT/`.

- [ ] **Step 1: Start all three services**

Three terminals:

```bash
# T1: TTTDTT backend (quiet mode — added in the prior verbose-toggle change)
cd /home/asunaron/Clubs/CLAWS-FULL/TTTDTT/backend
python app.py
```

```bash
# T2: CORVUS PR (now patched in the correct repo)
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
uv run corvus-pr
```

```bash
# T3: React dev server
cd /home/asunaron/Clubs/CLAWS-FULL/TTTDTT/frontend
npm run dev
```

Expected logs:
- T1: `Starting Flask + SocketIO on 0.0.0.0:5001 — log mode: quiet (...)`. After PR starts, a `Client connected: <sid>` for PR's session.
- T2: `INFO src.core.telemetry.client: TTTDTT connected: http://localhost:5001` and `INFO src.modes.pr.main: Wake word listener active. Say 'hey corvus' to interact.`.
- T3: Vite dev URL.

- [ ] **Step 2: Acceptance #1 — PTT path**

In a browser, open the Rover page (from the dev URL). Click `🎙 PTT`, then say "set throttle 50".

Expected:
- Button switches to `● LISTENING`.
- T2 logs `[WAKE]   detected (score 0.00)` (PTT path; score is 0 because no wake-word audio scored — the trigger came via SIO), then `[VAD] capturing…`, `[STT] 'set throttle 50'`, `[INTENT] set_throttle (conf …)`, `[REPLY] Setting throttle to 50…` (or whatever the responder returns).
- T1 logs `Voice string received: <response_text>`.
- Caption appears in the browser; fades after ~6 s.
- Piper speaks on PR.
- TSS (or its mock) sees the `set_throttle` UDP command.

If you do NOT see `Voice string received:` in T1, the emit didn't reach TTTDTT. Most likely causes: PR's `_sio` is silently disconnected (then `TelemetryClient.emit` short-circuits at `client.py:48-49`); or `EMIT_VOICESTRING=0` is set in PR's environment.

- [ ] **Step 3: Acceptance #2 — Wakeword path**

Without clicking the button, say "hey corvus, set throttle 50".

Expected: same outcome as Step 2 except T2's `[WAKE]` line shows a real score (>= the wake-word threshold). Proves the wakeword path is unbroken.

- [ ] **Step 4: Acceptance #3 — Double-click suppression**

Click `🎙 PTT`, then click it again before PR finishes.

Expected: second click is a no-op — the button is `disabled` while `● LISTENING`, and the React handler short-circuits with `if (isBusy) return`. T2 should NOT show a second pipeline run.

- [ ] **Step 5: Acceptance #4 — PR-offline fallback**

Stop PR (Ctrl-C in T2). In the browser, click `🎙 PTT`.

Expected: button shows `● LISTENING` for ~10 s, then re-enables. No caption appears. No errors in the browser console beyond the existing Socket.IO disconnect log if any.

---

## Final: Commit (only on explicit user request)

This repo's user has asked that code commits happen only when requested.

- [ ] **CLAWS/corvus:** stage and commit the Python changes

```bash
cd /home/asunaron/Clubs/CLAWS-FULL/CLAWS/corvus
git status
git add src/core/telemetry/client.py src/modes/pr/main.py tests/test_pr_voice_loop.py
git commit -m "feat(pr): add corvus-ptt trigger + voiceString caption emit"
```

(The pre-existing modifications in the working tree — `.gitignore`, `.python-version`, `.vscode/settings.json`, `README.md`, `claude.md`, model files, prior plans — are unrelated to this task. Stage them separately or not at all.)

The TTTDTT-side commits remain pending from the prior plan execution; coordinate with the user before bundling.

---

## Self-review checklist (already run by the author)

- **Spec coverage:** The four spec-mandated CORVUS-side behaviors map to tasks: (1) `TelemetryClient.on()` → Task 1; (2) PTT handler registration → Tasks 2-3; (3) `voiceString` emit between `dispatch.respond` and `tts.synthesize` → Task 4; (4) wakeword path unchanged → verified by Task 3 step 2 placement + Task 5 step 3 manual smoke. The seven failure modes from the spec are unchanged from the original plan's coverage (PTT during capture = dropped; PTT during playback = ghost trigger next iteration; emit raises = caught and logged; disconnect = silent no-op; etc.).
- **Placeholder scan:** No "TBD", no "add appropriate", no "similar to". All code shown verbatim.
- **Type consistency:** `_register_ptt(sio_client, wake_triggered)` consistent across Task 2 and Task 3. `sio_client` parameter name consistent across `voice_loop`, `start_agent`, `_register_ptt`. `EMIT_VOICESTRING` import named consistently with `src/config.py:31`.
