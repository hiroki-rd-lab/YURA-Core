# Separation Design: YURA Core vs. YURA Personal

| Dimension | YURA Personal (Maintained Privately) | YURA Core (OSS Foundation) |
| --- | --- | --- |
| Bundle Identifier | `local.yura.desktop` | `org.yuracore.desktop` |
| App Name / Executable | `YURA` / `YURA.app` | `YURA Core` / `YURA-Core.app` |
| Data Directory | `~/Library/Application Support/YURA` | `~/Library/Application Support/YURA-Core` (or `YURA_CORE_DATA_DIR`) |
| Personal Data Guard | Active user data | Explicitly blocks `.../Application Support/YURA` |
| Build Cache | `~/Library/Caches/local.yura.desktop` | `~/Library/Caches/org.yuracore.desktop` |
| Ollama Port & Agent | `11435` / `local.yura.ollama` | `11436` (configurable) / `org.yuracore.ollama` |
| OpenCode Temp Prefix | `YURA-OpenCode-*` | `YURACore-OpenCode-*` |
| Persona / Tone / Research | Private user memory & preferences | Externalized via `CoreConfig` (`config/core.json`) |
