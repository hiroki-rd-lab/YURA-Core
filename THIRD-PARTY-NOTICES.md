# Third-Party Notices

YURA Core incorporates or depends on the following open-source software and specifications.

## Adapted Code

### OpenDots
- **Source**: https://github.com/CopilotKit/OpenDots
- **License**: MIT License (`Copyright (c) Atai Barkai`)
- **Files**: `web/src/chat-composer.js`, `web/src/transcript.jsx`, `web/LICENSE.OpenDots`

## Architectural References

### OpenBot
- **Source**: https://github.com/CopilotKit/OpenBot
- **License**: MIT License (`Copyright (c) 2026 CopilotKit`)
- **Note**: Referenced during early design for desktop tray/agent-swapping architecture.

## Bundled Web Dependencies (`web/package.json`)

The compiled web UI bundles npm packages under permissive licenses (verified via `web/package-lock.json` during Phase 0):
- `react` / `react-dom` (MIT License)
- `react-markdown` / `remark-gfm` and unified/micromark ecosystem (MIT License)
- `@ungap/structured-clone` (ISC License)
- `esbuild` (devDependency, MIT License)

When building `web/dist`, `web/build.mjs` emits `web/dist/LICENSE.OpenDots` and `web/dist/THIRD-PARTY-LICENSES.txt`.

## External Optional Runtimes (Not Bundled)

- **Ollama**: Invoked over local loopback HTTP (`127.0.0.1`). Not redistributed in source form.
- **OpenCode CLI**: Optional external process integration via ACP (`opencode acp`). License terms of any separately installed OpenCode binary must be reviewed independently by the user.
- **Codex CLI / App Server**: Optional external CLI integration. Not redistributed in source form.
