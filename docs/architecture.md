# YURA Core Architecture

## High-Level Layers

1. **Desktop Shell (`Sources/YURACore/`)**
   - `EntryPoint.swift`: Resolves isolated data paths (`YURA_CORE_DATA_DIR` or `~/Library/Application Support/YURA-Core`), loads `CoreConfig`, and wires `EngineRouter`.
   - `Application.swift`: Menu bar item, floating `CompanionPanel`, `WKWebView` panel host, and `yura` JS bridge.
   - `Companion.swift`: Non-activating `NSPanel` and `PetState`-driven custom drawing.
2. **Engine Routing (`Engine.swift`, `OllamaEngine.swift`, `OpenCodeEngine.swift`, `CodexClient.swift`)**
   - Unified `EngineAdapter` and `StructuredEngineAdapter` protocols.
   - `OllamaEngine`: Direct local HTTP streaming on configurable loopback port (`11436` default).
   - `OpenCodeEngine`: Spawns external `opencode acp` inside a Seatbelt (`sandbox-exec`) profile limited to localhost.
   - `CodexEngine`: Optional opt-in external App Server integration with explicit payload approval.
3. **Memory & Verification (`MemoryContext.swift`, `MemorySearch.swift`, `MemoryGrounding.swift`, `ResponseReflection.swift`, `IdentityTransfer.swift`)**
   - Distinguishes evidence types (`userStatement`, `savedNote`, `unverifiedAssistantOutput`, etc.).
   - Ranks relevant notes, enforces `[M1]` citations, and performs bounded local reflection.
4. **Bounded Autonomy & Safety (`ActionCore.swift`, `ResearchLab.swift`, `CollectiveRuntime.swift`, `EvolutionGate.swift`)**
   - Approval-gated workspace actions, Europe PMC literature lookups, multi-role local workflows, and `LocalAuthentication` capability gates.
5. **Web UI (`web/src/`)**
   - React 19 UI bundled with `esbuild` into `WKWebView`, with JA/EN UI language switching (`web/src/i18n.js`).

## Pending Phase 2 Modules

- `LocalData.swift` and `SelfModel.swift` were intentionally excluded during Phase 1 separation for independent privacy auditing and clean-room completion before full binary builds.
