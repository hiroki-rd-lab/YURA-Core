#!/bin/bash
set -euo pipefail

runtime="$HOME/Library/Application Support/YURA-Core/Ollama"
profile="$runtime/loopback.sb"
if [[ ! -f "$profile" ]]; then
    printf 'YURA Core用のOllamaが未セットアップです。\n' >&2
    exit 1
fi

exec /usr/bin/sandbox-exec -f "$profile" /usr/bin/python3 - "$runtime" <<'PY'
import errno
import json
import os
import pathlib
import re
import socket
import subprocess
import sys
import time
import urllib.request

port = os.environ.get('YURA_CORE_OLLAMA_PORT', '11436')
base = f'http://127.0.0.1:{port}'
model = 'qwen3.5:4b'
runtime = pathlib.Path(sys.argv[1])
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def request(path, body=None):
    data = json.dumps(body, ensure_ascii=False).encode() if body is not None else None
    return opener.open(urllib.request.Request(
        base + path, data=data, headers={'Content-Type': 'application/json'},
    ), timeout=180)


def response(path, body=None):
    with request(path, body) as stream:
        return json.load(stream)


def system_snapshot(label):
    pressure = subprocess.check_output(['/usr/bin/memory_pressure', '-Q'], text=True)
    swap = subprocess.check_output(['/usr/sbin/sysctl', 'vm.swapusage'], text=True).strip()
    memory = pressure.strip().splitlines()[-1]
    print(f'{label}: {memory}; {swap}')


def process_snapshot():
    service = subprocess.check_output([
        '/bin/launchctl', 'print', f'gui/{os.getuid()}/org.yuracore.ollama',
    ], text=True)
    pid_match = re.search(r'^\s*pid = (\d+)\s*$', service, re.MULTILINE)
    if not pid_match:
        raise RuntimeError('The YURA Core Ollama launch agent is unavailable.')
    server = int(pid_match.group(1))
    try:
        processes = subprocess.check_output(['/bin/ps', '-axo', 'pid=,ppid=,rss='], text=True)
    except PermissionError:
        print(f'PID {server}: RSS is unavailable inside this network sandbox.')
        return
    for row in processes.splitlines():
        pid, ppid, rss = map(int, row.split())
        if pid == server or ppid == server:
            print(f'PID {pid} ({"server" if pid == server else "child"}): RSS {rss / 1024:.1f} MiB')


def chat(label, prompt, tokens):
    payload = {
        'model': model, 'messages': [{'role': 'user', 'content': prompt}],
        'stream': True, 'think': False, 'keep_alive': '30s',
        'options': {'temperature': 0, 'num_ctx': 4096, 'num_predict': tokens},
    }
    started = time.perf_counter()
    first_token = None
    words = []
    final = None
    with request('/api/chat', payload) as stream:
        for line in stream:
            message = json.loads(line)
            if message.get('error'):
                raise RuntimeError(message['error'])
            text = message.get('message', {}).get('content', '')
            if text:
                if first_token is None:
                    first_token = time.perf_counter() - started
                words.append(text)
            if message.get('done'):
                final = message
    if not words or not final:
        raise RuntimeError('Ollama did not finish a nonempty response.')
    total = time.perf_counter() - started
    decoded = final.get('eval_count', 0)
    evaluation = final.get('eval_duration', 0) / 1e9
    speed = decoded / evaluation if evaluation else 0
    load = final.get('load_duration', 0) / 1e9
    print(f'{label}: first {first_token:.2f}s, total {total:.2f}s, model load {load:.2f}s, {decoded} tok ({speed:.1f} tok/s)')
    print(''.join(words).strip().replace('\n', ' ')[:240])


with socket.socket() as external:
    external.settimeout(2)
    denied = external.connect_ex(('1.1.1.1', 443))
if denied not in (errno.EPERM, errno.EACCES):
    raise RuntimeError(f'Expected a network permission error, got {denied}.')
print(f'Non-loopback connection: {errno.errorcode[denied]}')
print(f'Ollama {response("/api/version")["version"]}, model {model}')
record = next(item for item in response('/api/tags')['models'] if item['name'] == model)
store = sum(path.stat().st_size for path in (runtime / 'models').rglob('*') if path.is_file())
print(f'Download: {record["size"]:,} bytes, model store: {store:,} bytes, digest: {record["digest"]}')

if response('/api/ps')['models']:
    raise RuntimeError('Wait until the loaded model goes idle before benchmarking a cold start.')
system_snapshot('Cold baseline')
process_snapshot()
chat('Cold Japanese chat', '「接続できました」とだけ、日本語で返してください。', 32)
chat('Warm summary', '次のメモを日本語の一文にまとめて。雨のため屋外撮影を中止。午後は素材整理。明日朝に再判断。', 96)
chat('Warm task planning', '作業を始めるまでに10分あります。机の片付けと資料の準備をする順序と目安時間を、箇条書き2つで提案してください。', 128)

resident = next(item for item in response('/api/ps')['models'] if item['name'] == model)
print(f'Loaded model: {resident["size"]:,} bytes, GPU allocation: {resident["size_vram"]:,} bytes, context: {resident["context_length"]}')
system_snapshot('Loaded')
process_snapshot()

unload_started = time.perf_counter()
while time.perf_counter() - unload_started < 45:
    if not response('/api/ps')['models']:
        print(f'Idle model unload confirmed after {time.perf_counter() - unload_started:.1f}s.')
        system_snapshot('After unload')
        process_snapshot()
        break
    time.sleep(1)
else:
    raise RuntimeError('The model did not unload after the expected keep-alive period.')
PY
