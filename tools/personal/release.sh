#!/bin/bash
# 구름 완성본을 빌드하고 서명해 GitHub Release에 올린다. 각 맥은 update.sh로 받는다.
#   bash tools/personal/release.sh --dry-run   빌드와 확인만
#   bash tools/personal/release.sh             확인을 받고 올리기
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/tools/personal"
# 완성본을 올릴 저장소와 소스가 있는 저장소. 완성본만 다른 저장소에 둘 수 있다.
RELEASE_REPO="${RELEASE_REPO:-daeha76/gureum}"
SOURCE_REPO="${SOURCE_REPO:-daeha76/gureum}"
# 개인정보가 없는 자체 서명 인증서가 든 전용 키체인과 그 비밀번호 파일
SIGN_DIR="${SIGN_DIR:-$HOME/Library/Application Support/gureum-signing}"
KEYCHAIN="$SIGN_DIR/signing.keychain-db"
# update.sh가 받아들이는 인증서로만 서명한다.
SIGN_IDENTITY="$(sed -n 's/.*GUREUM_SIGNER_SHA1:-\([0-9A-F]*\)}.*/\1/p' "$HERE/update.sh")"
# 이 경로는 실행 파일에 남을 수 있어 사용자 이름이 없는 곳을 쓴다.
BUILD_DIR="${BUILD_DIR:-/private/tmp/gureum-release}"
MINIMUM_MACOS="12.0"
DRY_RUN=0

fail() {
  echo "오류: $*" >&2
  exit 1
}

case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  *) fail "사용법: $0 [--dry-run]" ;;
esac

[[ "$SIGN_IDENTITY" =~ ^[0-9A-F]{40}$ ]] || fail "update.sh에서 인증서 값을 읽지 못했습니다."
[ -f "$KEYCHAIN" ] || fail "서명용 키체인이 없습니다: $KEYCHAIN"

cd "$ROOT"
[ -z "$(git status --porcelain)" ] || fail "커밋하지 않은 변경이 있습니다."
COMMIT="$(git rev-parse HEAD)"
# 배포 태그(personal-…)가 앱 버전에 섞이지 않도록 숫자로 시작하는 원본 태그만 본다.
VERSION="$(git describe --tags --match '[0-9]*')"
TAG="personal-$VERSION"

APP="$BUILD_DIR/package/gureum/Gureum.app"
DIST="$BUILD_DIR/dist"
ZIP="Gureum-$VERSION.zip"

build() {
  local derived="$BUILD_DIR/derived" packages="$BUILD_DIR/packages" stub
  local common=(-project Gureum.xcodeproj -scheme OSX -derivedDataPath "$derived"
    -clonedSourcePackagesDirPath "$packages")
  mkdir -p "$BUILD_DIR"
  [ -O "$BUILD_DIR" ] || fail "다른 사용자의 폴더입니다: $BUILD_DIR"
  chmod 700 "$BUILD_DIR"
  # 빌드가 Version.xcconfig를 바꾼다. 위에서 변경이 없는 것을 확인했으므로 원래대로 되돌린다.
  trap 'git -C "$ROOT" restore OSX/Version.xcconfig' EXIT

  # 빌드 끝에 실행되는 Crashlytics 업로드를 빈 스크립트로 대신한다. 받아 둔 패키지는 바꾸지 않는다.
  stub="$derived/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run"
  mkdir -p "$(dirname "$stub")"
  printf '#!/bin/sh\nexit 0\n' >"$stub"
  chmod +x "$stub"

  echo "빌드하는 중: $VERSION (기록: $BUILD_DIR/build.log)"
  xcodebuild build "${common[@]}" -configuration Release -destination "generic/platform=macOS" \
    ONLY_ACTIVE_ARCH=NO "ARCHS=arm64 x86_64" "MACOSX_DEPLOYMENT_TARGET=$MINIMUM_MACOS" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= "VERSION=$VERSION" \
    >"$BUILD_DIR/build.log" 2>&1 || fail "빌드하지 못했습니다: $BUILD_DIR/build.log"

  rm -rf "$BUILD_DIR/package"
  mkdir -p "$(dirname "$APP")"
  ditto "$derived/Build/Products/Release/Gureum.app" "$APP"
  cp "$HERE/install.sh" "$HERE/restore.sh" "$BUILD_DIR/package/gureum/"
}

sign() {
  codesign --force --sign "$SIGN_IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp=none "$@"
}

sign_app() {
  local entitlements="$BUILD_DIR/entitlements.plist" binary framework
  # 비밀번호가 프로세스 목록에 나오지 않게 표준 입력으로 넘긴다.
  printf 'unlock-keychain -p "%s" "%s"\n' "$(cat "$SIGN_DIR/password")" "$KEYCHAIN" | security -i >/dev/null \
    || fail "서명용 키체인을 열지 못했습니다."

  # 자체 서명은 팀 ID가 없어, 이 예외가 없으면 hardened runtime이 내장 프레임워크를 막는다.
  cp "$ROOT/OSX/Gureum.entitlements" "$entitlements"
  plutil -insert 'com\.apple\.security\.cs\.disable-library-validation' -bool true "$entitlements"

  # 디버그 정보에 남는 빌드 경로를 지운다.
  while IFS= read -r -d '' binary; do
    if file -b "$binary" | grep -q '^Mach-O'; then strip -S "$binary" 2>/dev/null; fi
  done < <(find "$APP" -type f -perm -100 -print0)

  for framework in "$APP/Contents/Frameworks"/*.framework; do sign "$framework"; done
  sign --entitlements "$entitlements" "$APP/Contents/Resources/Preferences.prefPane"
  sign --entitlements "$entitlements" "$APP"
}

check_app() {
  local binary="$APP/Contents/MacOS/Gureum"
  codesign --verify --deep --strict -R="certificate leaf = H\"$SIGN_IDENTITY\"" "$APP" \
    || fail "서명을 확인하지 못했습니다."
  [[ " $(lipo -archs "$binary") " == *" arm64 "* && " $(lipo -archs "$binary") " == *" x86_64 "* ]] \
    || fail "arm64와 x86_64가 모두 들어 있지 않습니다."
  [ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" = "$VERSION" ] \
    || fail "앱 버전이 $VERSION 이 아닙니다."
  [ "$(plutil -extract LSMinimumSystemVersion raw "$APP/Contents/Info.plist")" = "$MINIMUM_MACOS" ] \
    || fail "최소 macOS 버전이 $MINIMUM_MACOS 이 아닙니다."
}

package() {
  local sha256
  rm -rf "$DIST"
  mkdir -p "$DIST"
  ditto -c -k --norsrc --noextattr --keepParent "$BUILD_DIR/package/gureum" "$DIST/$ZIP"
  # 실제로 올릴 파일을 풀어서 검사한다.
  rm -rf "$BUILD_DIR/check"
  ditto -x -k "$DIST/$ZIP" "$BUILD_DIR/check"
  bash "$HERE/check_privacy.sh" "$BUILD_DIR/check"
  sha256="$(shasum -a 256 "$DIST/$ZIP" | cut -d' ' -f1)"
  printf 'version=%s\ntag=%s\nfile=%s\nsha256=%s\n' "$VERSION" "$TAG" "$ZIP" "$sha256" \
    >"$DIST/gureum-release.txt"
}

# 올릴 수 없는 이유. --dry-run에서는 알리기만 하고, 실제로 올릴 때는 멈춘다.
problem() {
  if [ "$DRY_RUN" = 1 ]; then echo "올리기 전에 해결할 것: $*"; else fail "$*"; fi
}

check_upload() {
  gh api "repos/$SOURCE_REPO/commits/$COMMIT" --silent 2>/dev/null \
    || problem "이 커밋이 $SOURCE_REPO 에 없습니다. 먼저 push해 주세요."
  if gh release view "$TAG" --repo "$RELEASE_REPO" >/dev/null 2>&1; then
    problem "이미 올린 버전입니다: $TAG"
  fi
}

upload() {
  local answer="" target=()
  printf '올릴까요? 확인하려면 태그 이름을 그대로 입력해 주세요: '
  read -r answer || true
  [ "$answer" = "$TAG" ] || fail "취소했습니다. 올리지 않았습니다."
  if [ "$RELEASE_REPO" = "$SOURCE_REPO" ]; then target=(--target "$COMMIT"); fi
  gh release create "$TAG" "$DIST/$ZIP" "$DIST/gureum-release.txt" --repo "$RELEASE_REPO" \
    ${target[@]+"${target[@]}"} --latest --title "$VERSION" --notes "개인용 구름 빌드 $VERSION"
}

build
sign_app
check_app
package
check_upload

echo
echo "저장소: $RELEASE_REPO"
echo "태그:   $TAG"
echo "커밋:   $COMMIT"
echo "파일:   $DIST/$ZIP"
cat "$DIST/gureum-release.txt"
if [ "$DRY_RUN" = 1 ]; then
  echo "--dry-run이라 올리지 않았습니다."
else
  upload
fi
