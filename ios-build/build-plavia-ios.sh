#!/bin/bash
# Plavia iOS — genera IPA sin firmar (device arm64 / iphoneos) + zip WhatsApp.
# Uso:
#   bash ios-build/build-plavia-ios.sh
#   bash ios-build/build-plavia-ios.sh unsigned   # mismo (default)
#   bash ios-build/build-plavia-ios.sh development|ad-hoc|app-store  # export firmado (si hay perfiles)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
IOS_APP="$PROJECT_ROOT/iosApp"
METHOD="${1:-unsigned}"

cd "$IOS_APP"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Falta xcodegen. Instala con: brew install xcodegen"
  exit 1
fi

echo "=== xcodegen ==="
xcodegen generate

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Plavia/Info.plist 2>/dev/null || echo "0")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Plavia/Info.plist 2>/dev/null || echo "0")
echo "Version $VERSION ($BUILD)"

DERIVED="$IOS_APP/build/DerivedData"
APP_OUT="$DERIVED/Build/Products/Release-iphoneos/Plavia.app"
IPA_NAME="Plavia-${VERSION}-unsigned.ipa"
ZIP_NAME="Plavia-${VERSION}-unsigned-whatsapp.zip"
IPA_PATH="$IOS_APP/$IPA_NAME"
ZIP_PATH="$IOS_APP/$ZIP_NAME"

if [ "$METHOD" = "unsigned" ] || [ "$METHOD" = "development" ] || [ "$METHOD" = "ad-hoc" ] || [ "$METHOD" = "app-store" ] || [ "$METHOD" = "adhoc" ]; then
  if [ "$METHOD" != "unsigned" ]; then
    echo "Nota: firmado con perfiles no está cableado aquí; se genera IPA sin firmar (útil para resign)."
  fi

  echo "=== build Release iphoneos (sin firmar) ==="
  rm -rf "$DERIVED"
  xcodebuild \
    -project Plavia.xcodeproj \
    -scheme Plavia \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    build

  if [ ! -d "$APP_OUT" ]; then
    echo "ERROR: no se generó $APP_OUT"
    exit 1
  fi

  echo "=== empaquetar IPA ==="
  STAGE="$IOS_APP/build/ipa-stage"
  rm -rf "$STAGE"
  mkdir -p "$STAGE/Payload"
  cp -R "$APP_OUT" "$STAGE/Payload/"
  rm -f "$IPA_PATH" "$ZIP_PATH"
  (
    cd "$STAGE"
    zip -qr "$IPA_PATH" Payload
  )
  # WhatsApp: el .zip debe contener el .ipa por dentro.
  (
    cd "$IOS_APP"
    zip -qr "$ZIP_NAME" "$IPA_NAME"
  )

  echo "=== verificación ==="
  echo "a) ls -lh IPA"
  ls -lh "$IPA_PATH"
  echo "b) unzip -l IPA (estructura)"
  unzip -l "$IPA_PATH"
  BIN="$STAGE/Payload/Plavia.app/Plavia"
  echo "c) lipo -info + CFBundleSupportedPlatforms"
  lipo -info "$BIN"
  /usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms' "$STAGE/Payload/Plavia.app/Info.plist"
  echo "d) version / build"
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGE/Payload/Plavia.app/Info.plist"
  /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$STAGE/Payload/Plavia.app/Info.plist"
  echo "e) unzip -l WhatsApp zip"
  unzip -l "$ZIP_PATH"

  # Gates (sin pipes rotos por head)
  test -f "$IPA_PATH"
  unzip -l "$IPA_PATH" | grep -q 'Payload/Plavia.app/Plavia$'
  unzip -l "$IPA_PATH" | grep -q 'Payload/Plavia.app/Info.plist'
  LIPO_OUT=$(lipo -info "$BIN")
  echo "$LIPO_OUT" | grep -q 'arm64'
  ! echo "$LIPO_OUT" | grep -qi 'x86_64'
  PLATFORMS=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms' "$STAGE/Payload/Plavia.app/Info.plist")
  echo "$PLATFORMS" | grep -q 'iPhoneOS'
  ! echo "$PLATFORMS" | grep -qi 'iphonesimulator'
  VER_CHECK=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGE/Payload/Plavia.app/Info.plist")
  BUILD_CHECK=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$STAGE/Payload/Plavia.app/Info.plist")
  test "$VER_CHECK" = "$VERSION"
  test "$BUILD_CHECK" = "$BUILD"
  unzip -l "$ZIP_PATH" | grep -q "$IPA_NAME"

  echo ""
  echo "OK: las 5 verificaciones pasaron."
  echo "IPA lista: $IPA_PATH"
  echo "WhatsApp:  $ZIP_PATH"
  date
else
  echo "Método no válido: $METHOD (usa unsigned)"
  exit 1
fi
