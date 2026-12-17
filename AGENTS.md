# AGENTS.md — this fork

This repository is a personal fork of `walidboulanouar/freefall` (`upstream`).
Everything below is **deliberate**: either a fork-only fix or a conscious
decision taken while merging upstream. Keep it in sync when touching these
areas, and never commit keys or secrets.

## Fork baseline

- `origin` = `hholk/freefall` (public).
- `upstream/main` is merged in full (last merged: 0.3.0, `8fc22dd`, including
  `4ddb9ab`: 48 kHz mic / silent-mic reporting, capture stall on our own
  window, planner stops on an empty reply, Windows/Linux fixes).
- Fork-only changes are the residual diff against `upstream/main`. Before
  changing one of them, read the reason here first.

## Fork-only fixes (vs upstream)

### Planner and provider: Venice.ai
- `src/freefall/providers/__init__.py`, `src/freefall/config.py`: vendor
  `venice` (OpenAI-compatible, `https://api.venice.ai/api/v1`,
  `VENICE_API_KEY`), default planner `venice:deepseek-v4-1-flash-1214`.
- `src/freefall/providers/openai_compatible.py`: `warm()` opens the pooled
  connection with `GET /models` at session start; `session.py` `WARM_VENDORS`
  includes `venice` (first real request no longer pays TLS setup).
- `src/freefall/cli.py`: `venice` in `KEY_ENV_FOR`, `APP_PROVIDERS`,
  `_key_vendor`, doctor provider list; `fluidaudio` in `_key_vendor`.
- App: `BrainLaunch.swift`, `Disclosure.swift`, `KeyCheck.swift`,
  `SettingsView.swift`, onboarding — Venice as a provider, disclosure names it.
- Defaults are fork defaults in `config.py`, not just local config. Tests
  that assert the upstream defaults were adjusted (`tests/test_first_model.py`).

### Safety decider: Venice Jev
- `src/freefall/decide/venice_jev.py` (`venice-jev[:model]`, `jev-latest`,
  `POST /api/v1/decisions`, `text_only = True`); registered in
  `decide/__init__.py`, key vendor `venice` in `cli.py`.
- `src/freefall/server/session.py`: safety gate uses `decider` (`venice-jev`),
  but vision questions (`step_done`, `needs_replan`, `target`) are routed to
  `structured:<provider>` so the blind Jev is never asked about a frame.
- `src/freefall/brain/loop.py`: when the decider is `text_only`, skip
  `_replan_watch` and `_early_done` and finish after the settle/ack check
  instead of calling `_verify_done`.

### Local speech-to-text: FluidAudio
- `src/freefall/audio/stt.py`: `FluidAudioTranscription` over the shared
  Unix socket `~/.local/state/fluidaudio/asr.sock` (one JSON line with a temp
  WAV path, audio never leaves the machine); `stt = "fluidaudio:ultra"`
  default; `voice_stays_local()` includes `fluidaudio`; `safety/egress.py`
  `OFFLINE_STT` includes `fluidaudio` (a local planner keeps local speech
  instead of turning push-to-talk off); `cli.py` `voice_check` reports the
  socket state.
- Upstream's `OffSTT` / `SpeechOff` was kept alongside it.

### Spoken replies: Phonon (temporary per hotkey)
- `app/Sources/FreefallClient/Speech.swift`: `PhononSpeech` engine (Unix
  socket `~/.local/state/phonon/tts.sock`, Ogg Opus), `SpeechSettings.language`.
- `Companion.swift`: shortcut `speak` default ⌃⌥S; `AppState.swift`
  `temporaryVoice` toggles spoken replies for the current run only (off on
  launch); Settings/Onboarding disclose Phonon.

### Keychain file fallback
- `app/Sources/FreefallClient/KeychainWrite.swift`: when
  `FREEFALL_KEYCHAIN_SERVICE` is unset, the file
  `~/Library/Application Support/Freefall/<ACCOUNT>.key` (mode 0600) wins over
  the login keychain. Reason: the keychain ACL re-prompted for the Venice key
  on every rebuild even after "allow any application", blocking brain start.
  The file stays local, is never committed, and tests still use a throwaway
  keychain service. Never print or commit the key.

### Turn-loop speed fixes (`src/freefall/brain/loop.py`)
- Interrupt/stop ends the planner stream immediately: a `stop_watch` task
  cancels the turn task while it waits for the next SSE chunk (seconds while
  the model thinks). The stream loop itself stays upstream's `async for`, so
  chunk/dispatch ordering (and its tests) is unchanged.
- `_retry_stale`: a coordinate line rejected as `stale_target` is retried once
  on the newest frame when the patch around the target looks the same
  (`_patches_look_same`, grayscale histogram); the retry gets a **new**
  `cmd_id` (a repeated id is dropped by the client and the brain hangs 30 s).
- Answer-only turns (`answer`/`say` with no action) end as done at once; the
  overlay they appear on is never captured, so waiting for a visual change
  only fails.
- `_opened_verified`: after `open "App"` the turn is done as soon as the
  client reports that app in front (short poll). `open` now activates the app
  in Background mode too (`_opened_kind`, `Executor.swift`,
  `ClientSession.swift` `publishState(force:)`); `_app_check` only applies to
  `open` kind `app` (not URLs/folders). Local executors/tests report no
  `observed` kind, where the fallback keeps upstream's rule (checked when not
  Background). `tests/test_background_recovery.py` reflects that.
- AX focus feedback: when a click reports a text role (`res.observed.role` in
  `TEXT_ROLES`), the focus is known and `type` is not sent to confirmation for
  "focused element is unknown".
- `server/dispatch.py`: `stale()` fast path uses `latest.meta["changed_rect"]`
  (empty = heartbeat, disjoint = not stale) to skip decoding two JPEGs;
  `WireSink` copies `observed` from the client reply onto `ExecResult`.

### Swift client performance
- `FrameGate.swift`: SIMD16 luma grid/diff (~4× faster; `FrameGatePerfTests`).
- `AX.swift`: `elementOrDeepest(at:deadline:)` with a 350 ms deadline
  (Electron/WhatsApp trees stall AX IPC otherwise); callers fall back to events.
- `ClientSession.swift`: capture display follows the pointer and falls back to
  the main display on unplug; `publishState(force: true)` after a command.
- `Executor.swift`: `open` brings the app forward (even in Background).

### Config knobs added
- `Config.replan_check: bool | None = None` (None = upstream rule: on in live
  mode). The local `~/.config/freefall/config.toml` sets `replan_check = false`
  (mid-turn ~2 s vision checks mostly said "fine" and their interrupts aborted
  good turns), plus `reasoning_effort = "none"` and `decider = "venice-jev"`.

## Conscious update decisions

- **Merge, don't cherry-pick**: `upstream/main` is merged in full so fixes and
  tests stay aligned; fork choices live on top and are re-checked on conflict.
- **Conflicts in `config.py`** — kept fork defaults (`provider =
  venice:deepseek-v4-1-flash-1214`, `decider = venice-jev`, `stt =
  fluidaudio:ultra`); kept both `venice` and upstream's new `ollama` entry in
  `DEFAULT_KEY_ENVS`. Reason: this fork runs on Venice with local audio, not on
  upstream's OpenRouter Haiku + OpenAI transcription.
- **Conflict in `audio/stt.py`** — kept `FluidAudioTranscription` and added
  upstream's `SpeechOff`/`OffSTT`; both are useful.
- **`replan_check` kept configurable** instead of a hard `False` in
  `session.py`: upstream syncs remain clean, the fork's fast behavior comes
  from the user config.
- **Tests adapted to fork defaults**: `test_first_model.py` and
  `test_firstrun.py` (Config default Venice/Jev and `VENICE_API_KEY`;
  hosted-STT fallback tests pass an explicit hosted `stt`),
  `test_hosted_services_disclosed_1250.py` and
  `test_local_planner_keeps_jobs_local_1220.py` (default decider is hosted
  Venice Jev, default STT is local FluidAudio; named/unnamed hosted rules
  still tested), `test_audio_cli.py` (explicit `stt`), `test_app_status.py`
  (sets `VENICE_API_KEY` too), `test_background_recovery.py` (Background
  `open` reports the opened app as front), `test_live.py` (hosted `stt` for
  the live retry test), `test_voice_local.py` (`fluidaudio` stays local),
  `test_bench_speed.py` (the missing-replan test ignores the user's config
  file, so a local `replan_check = false` does not hide it).
- **Rejected**: a native Rust/C/C++ port (Swift SIMD `FrameGate` measured
  faster: 33 µs vs 45 µs/frame in the C prototype); extra planner models
  (qwen-4/minimax/GLM/Gemma/Mistral/Xiaomi dropped on latency, empty replies or
  token cost). DeepSeek 1214 stays the planner; Haiku is only a documented
  fallback.

## Working here

- Commands: `make app-stable` (builds `app/build/Freefall.app` signed with the
  local identity so macOS permissions survive rebuilds), `make doctor`.
- Tests: targeted only — e.g.
  `.venv/bin/python -m pytest -q tests/test_brain.py tests/test_server.py`,
  `app/scripts/test.sh --filter "FrameGate|InstantClient|Onboarding|Speech"`.
- Never commit the Venice key or any other secret. Local key lives outside the
  repo (see Keychain file fallback).
