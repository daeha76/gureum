#!/bin/bash
# 최신 구름 완성본을 내려받아 확인하고 설치한다. 같은 버전이면 아무것도 하지 않는다.
#   curl -fsSL https://raw.githubusercontent.com/daeha76/gureum/personal/custom/tools/personal/update.sh | bash
# 묻지 않고 설치하려면 끝을 `| bash -s -- --yes`로 바꾼다. 관리자 암호는 그래도 묻는다.
#
# 전체를 함수로 감싸고 마지막 줄에서 부른다. 중간까지만 내려받아지면 아무것도 실행되지 않는다.
set -euo pipefail

main() {
  # 완성본을 서명한 인증서의 SHA-1. 다른 인증서로 서명된 앱은 설치하지 않는다.
  SIGNER_SHA1="${GUREUM_SIGNER_SHA1:-2D35B8EC3CCDEDF12FA2C9BB22C2BF2EC120177C}"
  RELEASE_REPO="${GUREUM_RELEASE_REPO:-daeha76/gureum}"
  RELEASE_URL="${GUREUM_RELEASE_URL:-https://github.com/$RELEASE_REPO/releases}"
  TARGET_DIR="${TARGET_DIR:-/Library/Input Methods}"
  APP="$TARGET_DIR/Gureum.app"
  export GUREUM_SIGNER_SHA1="$SIGNER_SHA1"

  local yes=0
  case "${1:-}" in
    "") ;;
    --yes) yes=1 ;;
    *) fail "사용법: update.sh [--yes]" ;;
  esac
  [ "$(id -u)" != 0 ] || fail "sudo 없이 실행해 주세요. 필요할 때 암호를 묻습니다."

  WORK="$(mktemp -d "${TMPDIR:-/tmp}/gureum-update.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  trap 'exit 130' INT TERM

  read_manifest
  local installed
  installed="$(app_version "$APP")"
  echo "설치된 버전: ${installed:-없음}"
  echo "최신 버전:   $VERSION"
  if [ "$installed" = "$VERSION" ] && signed_by_us "$APP"; then
    echo "이미 최신 버전입니다."
    return
  fi
  if [ "$yes" = 0 ]; then confirm "설치할까요?" || fail "취소했습니다. 아무것도 바꾸지 않았습니다."; fi

  download_and_check
  # 표준 입력은 curl이 쓰고 있으므로 질문의 답은 터미널에서 받는다.
  if has_tty; then
    bash "$PACKAGE/install.sh" </dev/tty
  else
    bash "$PACKAGE/install.sh" </dev/null
  fi
}

fail() {
  echo "오류: $*" >&2
  exit 1
}
has_tty() { (: </dev/tty) 2>/dev/null; }
confirm() {
  local answer=""
  has_tty || fail "터미널에서 실행하거나 --yes를 붙여 주세요."
  printf '%s [y/n] ' "$1" >/dev/tty
  read -r answer </dev/tty || true
  case "$answer" in y | Y) return 0 ;; *) return 1 ;; esac
}
app_version() {
  # 파일이 없으면 PlistBuddy가 안내문을 표준 출력에 낸다.
  [ -f "$1/Contents/Info.plist" ] || return 0
  /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist" 2>/dev/null || true
}
signed_by_us() {
  codesign --verify --deep --strict -R="certificate leaf = H\"$SIGNER_SHA1\"" "$1" 2>/dev/null
}

# fetch <태그, 비우면 최신> <파일 이름>
fetch() {
  local tag="$1" name="$2" path
  if [ -n "$tag" ]; then path="download/$tag"; else path="latest/download"; fi
  curl -fsSL --proto '=https,file' --proto-redir '=https' --retry 2 --connect-timeout 20 \
    -o "$WORK/$name" "$RELEASE_URL/$path/$name" || return 1
  # --retry를 쓰면 curl이 실패하고도 0을 돌려주는 경우가 있어 파일도 확인한다.
  [ -s "$WORK/$name" ]
}

field() { sed -n "s/^$1=//p" "$WORK/gureum-release.txt" | head -1; }

read_manifest() {
  fetch "" gureum-release.txt || fail "최신 버전 정보를 받지 못했습니다. 아무것도 바꾸지 않았습니다."
  VERSION="$(field version)"
  TAG="$(field tag)"
  ZIP="$(field file)"
  SHA256="$(field sha256)"
  local name='^[A-Za-z0-9][A-Za-z0-9._-]*$'
  if ! [[ "$VERSION" =~ $name && "$TAG" =~ $name && "$ZIP" =~ $name && "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
    fail "최신 버전 정보의 형식이 올바르지 않습니다. 아무것도 바꾸지 않았습니다."
  fi
}

download_and_check() {
  echo "내려받는 중: $ZIP"
  fetch "$TAG" "$ZIP" || fail "내려받지 못했습니다. 아무것도 바꾸지 않았습니다."
  echo "$SHA256  $WORK/$ZIP" | shasum -a 256 -c - >/dev/null 2>&1 \
    || fail "내려받은 파일의 SHA-256이 다릅니다. 아무것도 바꾸지 않았습니다."
  ditto -x -k "$WORK/$ZIP" "$WORK/unpacked" || fail "압축을 풀지 못했습니다. 아무것도 바꾸지 않았습니다."
  PACKAGE="$WORK/unpacked/gureum"
  signed_by_us "$PACKAGE/Gureum.app" \
    || fail "서명이 올바르지 않거나 다른 인증서로 서명되었습니다. 아무것도 바꾸지 않았습니다."
  [ "$(app_version "$PACKAGE/Gureum.app")" = "$VERSION" ] \
    || fail "앱 버전이 안내된 버전과 다릅니다. 아무것도 바꾸지 않았습니다."
  echo "SHA-256과 서명을 확인했습니다."
}

main "$@"
