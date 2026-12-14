# YURA Core

[Japanese README](README.ja.md)

An experimental local-first desktop AI agent framework for macOS.

## Features

- Native desktop companion
- Ollama local LLM integration
- Optional OpenCode and Codex integration
- Persistent memory and source citations
- Configurable personality and Self Model
- Context inspection
- Approval-based task execution
- Experimental research, collective intelligence and evolution modules

## Development Status

Early experimental release.

Verified manually:
- macOS application build and launch
- Web tests: 4 passed
- Local inference with Qwen3.5 9B
- Persistent memory after restart
- Memory retrieval and citations
- Basic Self Model responses

Known limitations:
- English localization and UI are incomplete.
- External engines and autonomous workflows are not fully tested.
- The memory-intent fix covers Japanese local inference.
- Security and runtime isolation are not independently audited.

## Build

Requires macOS 14+, Swift, Node.js 24+ and npm.

    ./scripts/build-app.sh

Optional isolated Ollama setup:

    ./scripts/setup-ollama.sh

Default Ollama port: 11436.

See config/, examples/ and docs/ for configuration.

## License

MIT License.

See LICENSE and THIRD-PARTY-NOTICES.md.
