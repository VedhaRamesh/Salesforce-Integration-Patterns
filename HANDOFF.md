# Handoff: Salesforce Integration Patterns learning project

Context for Claude (or anyone) picking this up on another machine/account.

## Goal
Learn the 6 Salesforce integration patterns hands-on, ~2-3 days each, then a capstone.
For every pattern:
1. Code in `patterns/NN-name/` (its own package dir), deployed + tested in the **intdev** Developer Edition org (`mydev` is Base Edition and cannot run Apex).
2. An interactive explainer page: real-life (restaurant-style) analogy, overview, chapters, clickable stations, failure-mode cards above the video, quiz, cheat sheet, transcript, live demo with real intdev screenshots/data.
3. An end-to-end cinematic MP4 (~2.5 min, all scenarios; dark teal, kinetic text, real screens, caption pills, soft generated pad). Pipeline: `video/<pattern>/scene.html` exposes a deterministic `window.render(t)` -> frames captured via browser CDP screenshots -> `video/tools/encode.swift` (AVFoundation).

## Status (as of 2026-12-09)
| # | Pattern | Status |
|---|---|---|
| 1 | Request and Reply | Done. Explainer `docs/request-reply-explainer.html` (the original template), video |
| 2 | Remote Call-In | Done. Explainer `docs/remote-call-in/`; external system shown as a realistic OMS screen: local web app `patterns/02-remote-call-in/oms-app` (`python3 server.py` -> 127.0.0.1:8080); video |
| 3 | Fire and Forget | Done (pending final confirmation). `CustomerOrderTrigger` publishes `Shipment_Request__e` when an order becomes Paid; receiver `patterns/03-fire-and-forget/warehouse-app` = CometD subscriber on 127.0.0.1:8081 with replay/dedupe. Explainer `docs/fire-and-forget/` (kitchen ticket-rail design), video |
| 4 | Event-driven / UI update (Platform Events, CDC) | **Next** |
| 5 | Batch Data Sync | - |
| 6 | Data Virtualization | - |
| - | Capstone | - |

## Preferences / decisions
- **Fresh design per explainer** (from Pattern 3 on): same friendly teaching style, but a new look each time. Interview first (look, layout, analogy, hands-on piece, live-demo form, dark mode, video match), then build. P3 = kitchen ticket rail: cream paper, receipt type, perforated ticket cards, dark steel rail stage, scroll story with sticky stage, kitchen simulator, auto dark mode ("night kitchen").
- **Voiceover deferred**: build captions only. At the very end, voice ALL explainers + videos together with ElevenLabs (Indian English voice). API key goes in `~/.elevenlabs_key`, never pasted in chat. Browser speech and macOS Aman/Tara/Rishi voices were rejected. Pattern 1's player already supports per-caption clips (`voice/c{i}`, `voice/{mode}-{start}`); switch to .mp3. Each video has `video/<pattern>/narration.json` (per-line start + max_seconds): mix voice over the pad (duck it), re-encode with `encode.swift`.

## Not in git
- `*.mp4` rendered videos (over GitHub 100 MB limit): copy them into `video/<pattern>/` separately, or re-render from `scene.html`.
- `~/.intdev_oms.json`: OAuth client_id/secret used by the OMS and warehouse apps (chmod 600). Recreate on the new machine.
- Salesforce CLI auth for `intdev`: run `sf org login web -a intdev` on the new machine.
