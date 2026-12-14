#!/bin/bash
set -euo pipefail
umask 077

if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    printf 'このセットアップはApple Silicon搭載のMac用です。\n' >&2
    exit 1
fi

runtime="$HOME/Library/Application Support/YURA-Core/Ollama"
version=0.40.19
checksum=c335802128e9ac33fc0599fa9da661c3d44fbe0dc0176bb6a2f4134386205942
model="${1:-qwen3.5:4b}"
if [[ $# -gt 1 || ( "$model" != qwen3.5:4b && "$model" != qwen3.5:9b ) ]]; then
    printf '使い方: %s [qwen3.5:4b | qwen3.5:9b]\n' "$0" >&2
    exit 2
fi
binary="$runtime/bin/ollama"
label=org.yuracore.ollama
domain="gui/$(id -u)"
launch_agents="$HOME/Library/LaunchAgents"
agent="$launch_agents/$label.plist"
port="${YURA_CORE_OLLAMA_PORT:-11436}"
endpoint="http://127.0.0.1:$port"
mkdir -p "$runtime"

if [[ "${YURA_OLLAMA_SETUP_LOCKED:-}" != 1 ]]; then
    script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/setup-ollama.sh"
    exec /usr/bin/lockf -k "$runtime/setup.lock" \
        /usr/bin/env YURA_OLLAMA_SETUP_LOCKED=1 /bin/bash "$script" "$@"
fi

mkdir -p "$runtime/models" "$runtime/runtime-home" "$runtime/downloads" "$runtime/logs"
temporary="$(mktemp -d "$runtime/.setup.XXXXXX")"
provisioner=''

stop_provisioner() {
    if [[ -n "$provisioner" ]]; then
        kill "$provisioner" 2>/dev/null || true
        wait "$provisioner" 2>/dev/null || true
        provisioner=''
    fi
}

cleanup() {
    stop_provisioner
    if [[ -d "$temporary/previous-bin" && ! -d "$runtime/bin" ]]; then
        if ! mv "$temporary/previous-bin" "$runtime/bin"; then
            printf '直前のOllamaは %s に保存されています。\n' "$temporary/previous-bin" >&2
            return 1
        fi
    fi
    rm -rf "$temporary"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ! -x "$binary" || ! -x "$runtime/bin/llama-server" ||
      ! -f "$runtime/bin/mlx_metal_v3/libmlx.dylib" || ! -f "$runtime/bin/mlx_metal_v4/libmlx.dylib" ]]; then
    archive="$runtime/downloads/ollama-v$version-darwin.tgz"
    if [[ ! -f "$archive" ]]; then
        printf '公式のOllama %sを取得します。\n' "$version"
        /usr/bin/curl --disable --fail --silent --show-error --location --retry 2 \
            --connect-timeout 15 --output "$temporary/ollama.tgz" \
            "https://github.com/ollama/ollama/releases/download/v$version/ollama-darwin.tgz"
        printf '%s  %s\n' "$checksum" "$temporary/ollama.tgz" | /usr/bin/shasum -a 256 -c -
        mv "$temporary/ollama.tgz" "$archive"
    fi
    printf '%s  %s\n' "$checksum" "$archive" | /usr/bin/shasum -a 256 -c -
    mkdir "$temporary/bin"
    /usr/bin/tar -xzf "$archive" -C "$temporary/bin"
    /usr/bin/codesign --verify --strict "$temporary/bin/ollama"
    if [[ -d "$runtime/bin" ]]; then
        mv "$runtime/bin" "$temporary/previous-bin"
    fi
    mv "$temporary/bin" "$runtime/bin"
fi
/usr/bin/codesign --verify --strict "$binary"

server_environment=(
    "HOME=$runtime/runtime-home"
    'PATH=/usr/bin:/bin:/usr/sbin:/sbin'
    "OLLAMA_MODELS=$runtime/models"
    OLLAMA_NO_CLOUD=1
    OLLAMA_NOHISTORY=1
    OLLAMA_DEBUG_LOG_REQUESTS=0
    OLLAMA_NOPRUNE=1
    OLLAMA_CONTEXT_LENGTH=4096
    OLLAMA_KEEP_ALIVE=30s
    OLLAMA_NUM_PARALLEL=1
    OLLAMA_MAX_LOADED_MODELS=1
)
local_curl=(/usr/bin/curl --disable --noproxy '*' --silent --show-error --connect-timeout 2)
model_request="{\"model\":\"$model\",\"stream\":false}"

has_model() {
    "${local_curl[@]}" --fail --max-time 7 -H 'Content-Type: application/json' \
        --data "$model_request" "$1/api/show" >/dev/null 2>&1
}

if ! /bin/launchctl print "$domain/$label" >/dev/null 2>&1 || ! has_model "$endpoint"; then
    provisioning=http://127.0.0.1:11437
    if /usr/sbin/lsof -nP -iTCP:11437 -sTCP:LISTEN >/dev/null 2>&1; then
        printf 'モデルセットアップ用のローカルポート11437が使用中です。\n' >&2
        exit 1
    fi
    /usr/bin/env -i "${server_environment[@]}" OLLAMA_HOST=127.0.0.1:11437 \
        "$binary" serve >> "$runtime/logs/pull.log" 2>&1 &
    provisioner=$!
    for attempt in {1..30}; do
        if "${local_curl[@]}" --fail --max-time 3 "$provisioning/api/version" >/dev/null 2>&1; then break; fi
        if ! kill -0 "$provisioner" 2>/dev/null; then
            printf 'モデルセットアップ用のOllamaが起動できませんでした。%s\n' "$runtime/logs/pull.log" >&2
            exit 1
        fi
        sleep 1
    done
    if ! has_model "$provisioning"; then
        printf '公式レジストリから %s のモデルファイルを取得します。\n' "$model"
        "${local_curl[@]}" --fail-with-body --max-time 3600 -H 'Content-Type: application/json' \
            --data "$model_request" "$provisioning/api/pull"
        printf '\n'
        has_model "$provisioning"
    fi
    stop_provisioner
fi

profile="$runtime/loopback.sb"
cat > "$temporary/loopback.sb" <<'PROFILE'
(version 1)
(allow default)
(deny network*)
(allow network-bind (local ip "localhost:*"))
(allow network-inbound (local ip "localhost:*"))
(allow network-outbound (remote ip "localhost:*"))
PROFILE
mv "$temporary/loopback.sb" "$profile"

mkdir -p "$launch_agents"
/usr/bin/python3 - "$temporary/$label.plist" "$label" "$runtime" "$profile" "$binary" "$port" "${server_environment[@]}" <<'PY'
import pathlib
import plistlib
import sys

destination, label, runtime, profile, binary, port, *environment = sys.argv[1:]
logs = pathlib.Path(runtime) / 'logs'
properties = {
    'Label': label,
    'ProgramArguments': [
        '/usr/bin/sandbox-exec', '-f', profile, '/usr/bin/env', '-i',
        *environment, f'OLLAMA_HOST=127.0.0.1:{port}', binary, 'serve',
    ],
    'RunAtLoad': True,
    'KeepAlive': {'SuccessfulExit': False},
    'ThrottleInterval': 10,
    'Umask': 0o077,
    'WorkingDirectory': runtime,
    'StandardOutPath': str(logs / 'server.log'),
    'StandardErrorPath': str(logs / 'server.log'),
}
with open(destination, 'wb') as output:
    plistlib.dump(properties, output)
PY
/usr/bin/plutil -lint "$temporary/$label.plist"

if ! /usr/bin/cmp -s "$temporary/$label.plist" "$agent"; then
    if /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
        /bin/launchctl bootout "$domain/$label"
    fi
    mv "$temporary/$label.plist" "$agent"
fi
if ! /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
    if /usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
        printf 'YURA Core用のローカルポート%sが使用中です。\n' "$port" >&2
        exit 1
    fi
    /bin/launchctl bootstrap "$domain" "$agent"
fi

for attempt in {1..30}; do
    if has_model "$endpoint"; then
        printf 'YURA Core用のOllamaが %s で稼働中です。モデルは %s です。\n' "$endpoint" "$model"
        exit 0
    fi
    sleep 1
done
printf 'YURA Core用のOllamaに接続できません。%s\n' "$runtime/logs/server.log" >&2
exit 1
