# Contributing to YURA Core

Thank you for your interest in contributing to YURA Core!

## Principles

1. **No Personal Data or Secrets**: Never commit API keys, tokens, personal memories, private research data, or machine-specific `/Users/<name>` paths.
2. **Provider Neutrality**: Keep core interfaces (`EngineAdapter`, `CoreConfig`) free from vendor lock-in.
3. **Explicit Approval Boundaries**: Any feature that accesses files, runs commands, or sends data off-device must preserve explicit user review and approval.
4. **Permissive Dependencies Only**: Only introduce dependencies compatible with the MIT License and document them in `THIRD-PARTY-NOTICES.md`.

## Development Workflow

1. Fork and create a feature branch from `main`.
2. Keep changes focused and add or update unit/smoke tests under `tests/` or `web/test/`.
3. Verify no secrets or local user paths are present before opening a pull request.
