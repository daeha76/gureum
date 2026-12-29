#!/bin/bash
# update.sh와 install.sh를 임시 폴더와 가짜 배포처로 시험한다. 실제 구름과 설정은 건드리지 않는다.
#   bash tools/personal/test_update.sh <release.sh가 만든 dist 폴더> <원작자 구름.app> <다른 인증서로 서명한 개인 빌드.app>
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DIST="${1:?dist 폴더}"
OFFICIAL="${2:?원작자 구름}"
OTHER="${3:?다른 인증서 빌드}"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gureum test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
VERSION="$(sed -n 's/^version=//p' "$DIST/gureum-release.txt")"
TAG="$(sed -n 's/^tag=//p' "$DIST/gureum-release.txt")"
ZIP="$(sed -n 's/^file=//p' "$DIST/gureum-release.txt")"
FAILED=0
CASE=0

version() {
  if [ ! -d "$1" ]; then echo none; else
    /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist"
  fi
}
OFFICIAL_VERSION="$(version "$OFFICIAL")"
OTHER_VERSION="$(version "$OTHER")"

# 새 시험: 빈 설치 위치와 정상 배포처를 만든다. $2가 있으면 그 앱을 미리 설치해 둔다.
new_case() {
  CASE=$((CASE + 1))
  WORK="$ROOT/case$CASE"
  mkdir -p "$WORK/IM" "$WORK/user" "$WORK/server/latest/download" "$WORK/server/download/$TAG"
  cp "$DIST/gureum-release.txt" "$WORK/server/latest/download/"
  cp "$DIST/$ZIP" "$WORK/server/download/$TAG/"
  export TARGET_DIR="$WORK/IM" STATE_DIR="$WORK/state" USER_DIR="$WORK/user" PREFS="$WORK/prefs.plist"
  # 공백이 든 경로도 file 주소로 쓸 수 있게 바꾼다.
  export GUREUM_RELEASE_URL="file://${WORK// /%20}/server"
  defaults write "$PREFS" TISRomanSwitchState -int 1
  if [ -n "${2:-}" ]; then ditto "$2" "$TARGET_DIR/Gureum.app"; fi
  echo "[$CASE] $1"
}
manifest() { sed -i '' "$1" "$WORK/server/latest/download/gureum-release.txt"; }
# 배포처의 압축 파일을 폴더 $1로 다시 만들고 SHA-256도 맞춘다.
repack() {
  ditto -c -k --norsrc --noextattr --keepParent "$1" "$WORK/server/download/$TAG/$ZIP"
  manifest "s/^sha256=.*/sha256=$(shasum -a 256 "$WORK/server/download/$TAG/$ZIP" | cut -d' ' -f1)/"
}
update() {
  bash -s -- --yes <"$HERE/update.sh" >"$WORK/out" 2>&1
  CODE=$?
}
restore() {
  bash "$STATE_DIR/manage/restore.sh" >"$WORK/out" 2>&1 </dev/null
  CODE=$?
}
# expect <종료 코드: 0 또는 1> <설치된 버전> <출력에 있어야 할 말>
expect() {
  local actual ok=1
  actual="$(version "$TARGET_DIR/Gureum.app")"
  if [ "$1" = 0 ]; then [ "$CODE" = 0 ] || ok=0; else [ "$CODE" != 0 ] || ok=0; fi
  [ "$actual" = "$2" ] || ok=0
  grep -qF -- "$3" "$WORK/out" || ok=0
  [ -z "$(find "$TARGET_DIR" -mindepth 1 -maxdepth 1 ! -name Gureum.app)" ] || ok=0
  if [ "$ok" = 1 ]; then
    echo "    통과"
  else
    FAILED=$((FAILED + 1))
    echo "    실패: 종료 코드 $CODE, 설치된 버전 $actual"
    sed 's/^/    | /' "$WORK/out"
  fi
}
check() {
  if "${@:2}"; then echo "    통과: $1"; else
    echo "    실패: $1"
    FAILED=$((FAILED + 1))
  fi
}
same_app() { diff -r --no-dereference "$1" "$2" >/dev/null; }
no_state() { [ ! -e "$STATE_DIR" ]; }
original_is() { [ "$(cat "$STATE_DIR/original")" = "$1" ]; }

OFFICIAL_BACKUP="Gureum-$OFFICIAL_VERSION.app"

new_case "원작자 구름에서 처음 업데이트" "$OFFICIAL"
update && expect 0 "$VERSION" "다시 추가합니다"
check "원작자 구름을 그대로 백업" same_app "$OFFICIAL" "$STATE_DIR/backup/$OFFICIAL_BACKUP"
check "되돌릴 대상 기록" original_is "$OFFICIAL_BACKUP"
echo "    같은 버전이면 내려받지 않고 끝낸다"
rm -r "$WORK/server/download"
update && expect 0 "$VERSION" "이미 최신 버전입니다"
echo "    되돌리기"
restore && expect 0 "$OFFICIAL_VERSION" "되돌렸습니다"
check "되돌린 앱이 원본과 같음" same_app "$OFFICIAL" "$TARGET_DIR/Gureum.app"

new_case "다른 인증서로 서명한 개인 빌드에서 업데이트(원작자 백업만 있고 기록은 없음)" "$OTHER"
mkdir -p "$STATE_DIR/backup"
ditto "$OFFICIAL" "$STATE_DIR/backup/$OFFICIAL_BACKUP"
update && expect 0 "$VERSION" "다시 추가합니다"
check "원작자 백업을 되돌릴 대상으로 기록" original_is "$OFFICIAL_BACKUP"
check "원작자 백업이 그대로" same_app "$OFFICIAL" "$STATE_DIR/backup/$OFFICIAL_BACKUP"
restore && expect 0 "$OFFICIAL_VERSION" "되돌렸습니다"

new_case "같은 인증서의 이전 버전에서 업데이트"
mkdir "$WORK/previous"
ditto -x -k "$DIST/$ZIP" "$WORK/previous"
ditto "$WORK/previous/gureum/Gureum.app" "$TARGET_DIR/Gureum.app"
mkdir -p "$STATE_DIR"
echo none >"$STATE_DIR/original"
# 같은 버전이라 update.sh는 멈추므로, 권한이 이어지는지는 install.sh로 확인한다.
GUREUM_SIGNER_SHA1="$(sed -n 's/.*GUREUM_SIGNER_SHA1:-\([0-9A-F]*\)}.*/\1/p' "$HERE/update.sh")" \
  bash "$WORK/previous/gureum/install.sh" >"$WORK/out" 2>&1 </dev/null
CODE=$?
expect 0 "$VERSION" "다시 허용하지 않아도 됩니다"

new_case "구름이 없는 맥"
update && expect 0 "$VERSION" "자판을 추가합니다"
check "설치된 버전을 없음으로 표시" grep -q "설치된 버전: 없음" "$WORK/out"

new_case "SHA-256 불일치" "$OFFICIAL"
printf 'x' >>"$WORK/server/download/$TAG/$ZIP"
update
expect 1 "$OFFICIAL_VERSION" "SHA-256이 다릅니다"
check "아무 기록도 만들지 않음" no_state

new_case "다른 인증서로 서명한 앱" "$OFFICIAL"
mkdir -p "$WORK/fake/gureum"
ditto "$OTHER" "$WORK/fake/gureum/Gureum.app"
cp "$HERE/install.sh" "$HERE/restore.sh" "$WORK/fake/gureum/"
repack "$WORK/fake/gureum"
manifest "s/^version=.*/version=$OTHER_VERSION/"
update
expect 1 "$OFFICIAL_VERSION" "다른 인증서로 서명"
check "아무 기록도 만들지 않음" no_state

new_case "서명 뒤에 바뀐 앱" "$OFFICIAL"
mkdir "$WORK/fake"
ditto -x -k "$DIST/$ZIP" "$WORK/fake"
echo x >>"$WORK/fake/gureum/Gureum.app/Contents/Resources/Hangul.strings"
repack "$WORK/fake/gureum"
update
expect 1 "$OFFICIAL_VERSION" "서명이 올바르지 않거나"

new_case "앱 버전이 안내와 다름" "$OFFICIAL"
manifest "s/^version=.*/version=9.9.9/"
update
expect 1 "$OFFICIAL_VERSION" "안내된 버전과 다릅니다"

new_case "버전 정보를 받지 못함" "$OFFICIAL"
rm "$WORK/server/latest/download/gureum-release.txt"
update
expect 1 "$OFFICIAL_VERSION" "버전 정보를 받지 못했습니다"

new_case "완성본을 받지 못함" "$OFFICIAL"
rm "$WORK/server/download/$TAG/$ZIP"
update
expect 1 "$OFFICIAL_VERSION" "내려받지 못했습니다"

new_case "버전 정보 형식 오류" "$OFFICIAL"
manifest 's|^file=.*|file=../../x.zip|'
update
expect 1 "$OFFICIAL_VERSION" "형식이 올바르지 않습니다"

for point in before after; do
  new_case "설치 중 실패($point)" "$OFFICIAL"
  export FAIL_AT="$point"
  update
  unset FAIL_AT
  expect 1 "$OFFICIAL_VERSION" "기존 앱을 되돌렸습니다"
  check "기존 앱이 그대로" same_app "$OFFICIAL" "$TARGET_DIR/Gureum.app"
done

new_case "새로 설치하다 실패"
export FAIL_AT=after
update
unset FAIL_AT
expect 1 none "새 앱을 지웁니다"

new_case "중간까지만 받은 스크립트" "$OFFICIAL"
PASSED=1
SIZE="$(wc -c <"$HERE/update.sh")"
for ((bytes = 200; bytes < SIZE - 10; bytes += 211)); do
  head -c "$bytes" "$HERE/update.sh" | bash -s -- --yes >"$WORK/out" 2>&1
  if [ -e "$STATE_DIR" ] || grep -q '버전' "$WORK/out"; then PASSED=0; fi
done
check "어디서 잘려도 실행되지 않음" [ "$PASSED" = 1 ]

if [ "$FAILED" = 0 ]; then echo "모두 통과했습니다."; else
  echo "실패 $FAILED개"
  exit 1
fi
