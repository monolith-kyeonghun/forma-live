#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
url="http://127.0.0.1:8765"

running() {
  curl -fsS --max-time 1 "$url/api/health" 2>/dev/null | grep -q '"forma-gnm"'
}

if running; then
  echo "Forma가 실행 중입니다. $url"
  if [[ "${1:-}" == --open ]]; then open "$url"; fi
  exit 0
fi

if [[ ! -x .venv/bin/python || requirements.txt -nt .local/ready ]]; then
  if ! command -v uv >/dev/null; then
    echo "Python 환경을 설치하려면 uv가 필요합니다. README.md의 설치 안내를 확인하세요."
    exit 1
  fi
  if [[ ! -x .venv/bin/python ]]; then uv venv --python 3.13; fi
  uv pip install --python .venv/bin/python -r requirements.txt
fi
if [[ ! -f .local/ready || ! -f .local/GNM/gnm/shape/gnm_numpy.py ||
      ! -s .local/models/gnm_head.npz || ! -s .local/models/glr/model.tflite ||
      ! -s .local/models/gmr/model.tflite || ! -s .local/models/gmr/metadata.json ||
      ! -s .local/models/glr/metadata.json || scripts/setup.py -nt .local/ready ||
      requirements.txt -nt .local/ready ]]; then
  .venv/bin/python scripts/setup.py
fi

# The Mac release contains a built dist directory and no Node.js project.
if [[ ! -f package.json ]]; then
  if [[ ! -s dist/index.html ]]; then
    echo "편집기 파일이 없습니다. Forma-Mac ZIP 파일을 다시 풀어 주세요."
    exit 1
  fi
elif [[ ! -e dist/index.html || index.html -nt dist/index.html || package-lock.json -nt dist/index.html ||
      -n "$(find src public -type f -newer dist/index.html -print -quit 2>/dev/null)" ]]; then
  if [[ ! -d node_modules || package-lock.json -nt node_modules/.package-lock.json ]]; then npm ci; fi
  npm run build
fi
echo "Forma를 시작합니다. $url"
echo "이 창을 열어 두세요. 종료하려면 Control+C를 누르세요."
if [[ "${1:-}" == --open ]]; then
  (for n in {1..80}; do
    if running; then open "$url"; break; fi
    sleep 0.25
  done) &
fi
exec .venv/bin/python -m uvicorn server:app --host 127.0.0.1 --port 8765 --no-access-log
