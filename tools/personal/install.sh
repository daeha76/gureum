#!/bin/bash
# 같은 폴더의 Gureum.app을 설치하거나, 처음 설치하기 전 상태로 되돌린다(--restore).
# 보통은 직접 실행하지 않고 update.sh가 확인을 마친 뒤 실행한다.
#
# 시험: TARGET_DIR을 임시 폴더로 주면 sudo, 소유자 변경, 구름 종료 없이 동작한다.
# 이때 STATE_DIR, USER_DIR, PREFS도 함께 바꾼다.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REAL_DIR="/Library/Input Methods"
TARGET_DIR="${TARGET_DIR:-$REAL_DIR}"
STATE_DIR="${STATE_DIR:-$HOME/gureum-install}"
USER_DIR="${USER_DIR:-$HOME/Library/Input Methods}"
PREFS="${PREFS:--g}"
SIGNER_SHA1="${GUREUM_SIGNER_SHA1:-}"
SOURCE="$HERE/Gureum.app"
APP="$TARGET_DIR/Gureum.app"
STAGED="$TARGET_DIR/.Gureum.new"
OLD="$TARGET_DIR/.Gureum.old"
BUNDLE_ID="org.youknowone.inputmethod.Gureum"
# 원작자가 배포한 구름의 팀
OFFICIAL_TEAM="9384JEL3M9"
CAPS_KEY="TISRomanSwitchState"
# 설치 전 상태의 기록. original은 백업 앱의 이름이거나, 구름이 없었으면 none이다.
ORIGINAL_FILE="$STATE_DIR/original"
CAPS_FILE="$STATE_DIR/caps-lock-original"
# 내려받은 임시 폴더가 지워진 뒤에도 되돌릴 수 있게 스크립트를 남겨 두는 곳
MANAGE_DIR="$STATE_DIR/manage"
MODE="${1:-install}"

is_real() { [ "$TARGET_DIR" = "$REAL_DIR" ]; }
as_root() { if is_real; then sudo "$@"; else "$@"; fi; }
fail() {
  echo "오류: $*" >&2
  exit 1
}
info() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
version() { info "$1" CFBundleShortVersionString; }
team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true; }
is_gureum() { [ "$(info "$1" CFBundleIdentifier)" = "$BUNDLE_ID" ]; }
is_official() { is_gureum "$1" && [ "$(team "$1")" = "$OFFICIAL_TEAM" ]; }
# 입력이 없으면(파이프 등) 아니요로 본다.
ask() {
  local answer=""
  printf '%s [y/n] ' "$1"
  read -r answer || true
  case "$answer" in y | Y) return 0 ;; *) return 1 ;; esac
}
# 파일 내용과 심볼릭 링크를 합친 지문. 두 앱이 같은지 비교할 때 쓴다.
fingerprint() {
  (
    cd "$1"
    find . -type f -print0 | sort -z | xargs -0 shasum -a 256
    find . -type l -print0 | sort -z | xargs -0 stat -f '%N -> %Y'
  ) | shasum -a 256
}

# 모든 사용자가 읽을 수 있는지 확인한다. 심볼릭 링크는 가리키는 파일에서 확인된다.
readable_by_all() {
  [ -z "$(find "$1" ! -type l \( ! -perm -444 -o -type d ! -perm -555 \) -print)" ]
}

verify_source() {
  [ -d "$SOURCE" ] || fail "Gureum.app이 이 스크립트와 같은 폴더에 있어야 합니다."
  [ -n "$SIGNER_SHA1" ] || fail "서명 인증서가 정해지지 않았습니다. update.sh로 설치해 주세요."
  is_gureum "$SOURCE" || fail "구름 앱이 아닙니다: $SOURCE"
  codesign --verify --deep --strict -R="certificate leaf = H\"$SIGNER_SHA1\"" "$SOURCE" \
    || fail "서명이 올바르지 않거나 다른 인증서로 서명되었습니다."
}

check_mac() {
  local chip os minimum
  # 로제타로 실행한 터미널에서도 실제 칩을 확인한다.
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then chip=arm64; else chip=x86_64; fi
  chip="${TEST_CHIP:-$chip}"
  os="${TEST_OS:-$(sw_vers -productVersion)}"
  minimum="$(info "$SOURCE" LSMinimumSystemVersion)"
  echo "이 Mac: $chip, macOS $os"
  # lipo는 개발 도구가 있어야 하므로 항상 있는 file을 쓴다.
  file "$SOURCE/Contents/MacOS/Gureum" | grep -q "$chip" || fail "이 앱은 $chip 칩을 지원하지 않습니다."
  [ "$(printf '%s\n%s\n' "$minimum" "$os" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$minimum" ] \
    || fail "macOS $minimum 이상이 필요합니다."
}

check_duplicates() {
  local other
  for other in "$USER_DIR"/*.app "$TARGET_DIR"/*.app; do
    [ -d "$other" ] || continue
    [ "$other" != "$APP" ] || continue
    if is_gureum "$other"; then
      fail "다른 구름이 이미 있어 중복됩니다. 먼저 정리해 주세요: $other"
    fi
  done
}

HAD_APP=0
SWAPPING=0
PLACED=0
finish() {
  local code=$?
  trap - EXIT
  if [ "$SWAPPING" = 1 ]; then
    if [ -e "$OLD" ]; then
      echo "교체 중 실패해서 기존 앱을 되돌립니다." >&2
      if [ -e "$APP" ]; then as_root rm -rf "$APP" || true; fi
      if as_root mv "$OLD" "$APP"; then
        echo "기존 앱을 되돌렸습니다." >&2
      else
        echo "되돌리지 못했습니다. 기존 앱 위치: $OLD" >&2
      fi
    elif [ "$HAD_APP" = 0 ] && [ "$PLACED" = 1 ] && [ -e "$APP" ]; then
      echo "설치 중 실패해서 새 앱을 지웁니다." >&2
      as_root rm -rf "$APP" || true
    fi
  fi
  if [ -e "$STAGED" ]; then as_root rm -rf "$STAGED" || true; fi
  exit "$code"
}
trap finish EXIT
trap 'exit 130' INT TERM

# 옆에 먼저 복사해 확인한 뒤, 이름만 바꿔 교체한다.
replace_with() {
  local expected
  expected="$(fingerprint "$1")"
  as_root mkdir -p "$TARGET_DIR"
  as_root rm -rf "$STAGED"
  as_root ditto "$1" "$STAGED"
  if is_real; then sudo chown -R root:wheel "$STAGED"; fi
  # 압축을 푸는 방법에 따라 주인만 읽는 파일이 생길 수 있다. 관리자 소유가 되어도 구름이 읽게 맞춘다.
  as_root chmod -R a+rX "$STAGED"
  readable_by_all "$STAGED" || fail "읽기 권한을 맞추지 못했습니다: $STAGED"
  [ "$(fingerprint "$STAGED")" = "$expected" ] || fail "복사한 내용이 원본과 다릅니다."

  if [ -e "$APP" ]; then HAD_APP=1; fi
  SWAPPING=1
  if [ "$HAD_APP" = 1 ]; then as_root mv "$APP" "$OLD"; fi
  [ "${FAIL_AT:-}" != before ] || fail "시험용 실패"
  PLACED=1
  as_root mv "$STAGED" "$APP"
  [ "${FAIL_AT:-}" != after ] || fail "시험용 실패"
  [ "$(fingerprint "$APP")" = "$expected" ] || fail "설치한 내용이 원본과 다릅니다."
  SWAPPING=0
  if [ -e "$OLD" ]; then as_root rm -rf "$OLD"; fi
}

restart_gureum() {
  # 이 경로에서 실행 중인 구름만 종료한다. 다음 입력 때 macOS가 새 앱을 띄운다.
  if is_real; then
    pkill -f "^/Library/Input Methods/Gureum\.app/Contents/MacOS/Gureum" || true
  fi
}

# 기존 앱을 백업하고 백업 이름을 BACKUP_NAME에 넣는다.
backup_existing() {
  local backup partial
  BACKUP_NAME="Gureum-$(version "$APP" | tr -c 'A-Za-z0-9._\n-' '_').app"
  backup="$STATE_DIR/backup/$BACKUP_NAME"
  partial="$backup.partial"
  if [ -e "$backup" ]; then
    [ "$(fingerprint "$backup")" = "$(fingerprint "$APP")" ] \
      || fail "같은 버전의 백업이 있지만 내용이 다릅니다. 확인하고 옮겨 주세요: $backup"
    echo "백업이 이미 있어 그대로 둡니다: $backup"
    return
  fi
  [ ! -e "$partial" ] || fail "끝나지 않은 백업이 있습니다. 확인하고 옮겨 주세요: $partial"
  mkdir -p "$STATE_DIR/backup"
  ditto "$APP" "$partial"
  [ "$(fingerprint "$partial")" = "$(fingerprint "$APP")" ] || fail "백업 내용이 기존 앱과 다릅니다."
  mv "$partial" "$backup"
  echo "기존 구름을 백업했습니다: $backup"
}

# 이미 있는 원작자 구름 백업의 이름. 기록 파일이 없던 때에 만든 백업을 찾는다.
find_official_backup() {
  local backup
  for backup in "$STATE_DIR/backup"/*.app; do
    if [ -d "$backup" ] && is_official "$backup"; then
      basename "$backup"
      return
    fi
  done
}

# 되돌릴 구름을 정해 ORIGINAL에 넣는다. 이미 기록이 있고 바뀔 일이 없으면 비워 둔다.
prepare_original() {
  ORIGINAL=""
  if [ ! -e "$APP" ]; then
    if [ ! -e "$ORIGINAL_FILE" ]; then ORIGINAL=none; fi
    return
  fi
  is_gureum "$APP" || fail "구름이 아닌 앱이 있습니다: $APP"
  if is_official "$APP"; then
    backup_existing
    ORIGINAL="$BACKUP_NAME"
  elif [ ! -e "$ORIGINAL_FILE" ]; then
    ORIGINAL="$(find_official_backup)"
    if [ -z "$ORIGINAL" ]; then
      backup_existing
      ORIGINAL="$BACKUP_NAME"
    fi
  fi
}

offer_caps_lock_off() {
  local value
  value="$(defaults read "$PREFS" "$CAPS_KEY" 2>/dev/null || echo 없음)"
  [ "$value" = 1 ] || return 0
  echo
  echo "Caps Lock으로 입력 소스 전환($CAPS_KEY)이 켜져 있습니다."
  echo "켜져 있으면 Caps Lock이 대문자 대신 ABC와 구름을 오갑니다."
  if ask "끌까요?"; then
    if [ ! -e "$CAPS_FILE" ]; then echo "$value" >"$CAPS_FILE"; fi
    defaults write "$PREFS" "$CAPS_KEY" -int 0
    echo "껐습니다. 로그아웃한 뒤 적용됩니다."
  else
    echo "그대로 두었습니다."
  fi
}

# macOS는 기존 앱의 지정 요구 사항을 새 앱이 만족할 때 입력 모니터링 허용을 이어 간다.
keeps_permission() {
  local requirement
  requirement="$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^designated => //p')"
  [ -n "$requirement" ] && codesign --verify -R="$requirement" "$SOURCE" 2>/dev/null
}

print_next_steps() {
  echo
  if [ "$1" = keep ]; then
    echo "입력 모니터링은 다시 허용하지 않아도 됩니다. 한영 전환이 안 되면 로그아웃했다가 다시 로그인해 주세요."
  else
    echo "남은 할 일"
    echo "1. 로그아웃했다가 다시 로그인합니다."
    if [ "$1" = fresh ]; then
      echo "2. 시스템 설정 > 키보드 > 입력 소스 편집에서 + 를 눌러 구름의 자판을 추가합니다."
    else
      echo "2. 입력 소스에 구름이 그대로 있는지 확인합니다."
    fi
    echo "3. 시스템 설정 > 개인정보 보호 및 보안 > 입력 모니터링에서 구름을 허용합니다."
    echo "   예전 구름이 목록에 있으면 지우고 $APP 을 다시 추가합니다."
    echo "   그다음 터미널에서 killall Gureum 을 실행합니다."
  fi
  echo "처음 상태로 되돌리려면: bash \"$MANAGE_DIR/restore.sh\""
}

save_manage_scripts() {
  mkdir -p "$MANAGE_DIR"
  [ "$HERE" != "$(cd "$MANAGE_DIR" && pwd)" ] || return 0
  cp "$HERE/install.sh" "$HERE/restore.sh" "$MANAGE_DIR/"
}

install_app() {
  local permission first=0
  check_mac
  verify_source
  check_duplicates

  # 서명을 확인한 이 앱에서만 내려받은 파일 표시를 지운다.
  xattr -dr com.apple.quarantine "$SOURCE"

  mkdir -p "$STATE_DIR"
  if [ ! -e "$ORIGINAL_FILE" ]; then first=1; fi
  if [ ! -e "$APP" ]; then
    permission=fresh
  elif keeps_permission; then
    permission=keep
  else
    permission=again
  fi
  prepare_original
  save_manage_scripts

  replace_with "$SOURCE"
  if [ -n "$ORIGINAL" ]; then echo "$ORIGINAL" >"$ORIGINAL_FILE"; fi
  restart_gureum
  echo "설치했습니다: $APP (버전 $(version "$APP"))"
  if [ "$first" = 1 ]; then offer_caps_lock_off; fi
  print_next_steps "$permission"
}

restore_caps_lock() {
  [ -e "$CAPS_FILE" ] || return 0
  defaults write "$PREFS" "$CAPS_KEY" -int "$(cat "$CAPS_FILE")"
  rm "$CAPS_FILE"
  echo "Caps Lock 입력 소스 전환 설정을 원래대로 되돌렸습니다. 로그아웃한 뒤 적용됩니다."
}

restore_app() {
  local original backup
  [ -e "$ORIGINAL_FILE" ] || fail "되돌릴 기록이 없어 그대로 둡니다: $ORIGINAL_FILE"
  original="$(cat "$ORIGINAL_FILE")"
  if [ "$original" = none ]; then
    if [ -e "$APP" ]; then
      is_gureum "$APP" || fail "구름이 아닌 앱이 있습니다: $APP"
      echo "설치하기 전에는 구름이 없었습니다."
      ask "새 구름을 지울까요? $APP" || fail "취소했습니다. 아무것도 바꾸지 않았습니다."
      as_root rm -rf "$APP"
      echo "새 구름을 지웠습니다. 입력 소스 목록에서도 구름을 빼 주세요."
    fi
  else
    backup="$STATE_DIR/backup/$original"
    if [ ! -d "$backup" ] || ! is_gureum "$backup"; then fail "백업을 찾을 수 없습니다: $backup"; fi
    codesign --verify --deep --strict "$backup" || fail "백업의 서명이 올바르지 않습니다: $backup"
    replace_with "$backup"
    echo "되돌렸습니다: $APP (버전 $(version "$APP"))"
    echo "입력 모니터링에서 구름을 지우고 다시 추가해야 할 수 있습니다."
  fi
  rm "$ORIGINAL_FILE"
  restart_gureum
  restore_caps_lock
}

[ "$(id -u)" != 0 ] || fail "sudo 없이 실행해 주세요. 필요할 때 암호를 묻습니다."
[ ! -e "$OLD" ] || fail "이전 작업의 흔적이 있습니다. 먼저 확인하세요: $OLD"
case "$MODE" in
  install) install_app ;;
  --restore) restore_app ;;
  *) fail "사용법: bash install.sh 또는 bash restore.sh" ;;
esac
