#!/bin/bash
# update.sh로 처음 설치하기 전 상태로 되돌린다.
set -euo pipefail
exec bash "$(cd "$(dirname "$0")" && pwd)/install.sh" --restore
