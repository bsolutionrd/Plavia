#!/bin/bash
# Re-firmar una .ipa que ya existe, con tu certificado y tu perfil.
# NO se ejecuta ahora: no hay ninguna .ipa de Plavia para iOS que firmar.
# Uso:
#   bash ios-build/firmar-ipa.sh app.ipa "iPhone Distribution: Tu Nombre (TEAMID)" perfil.mobileprovision [entitlements.plist]
# El certificado se ve con: security find-identity -v -p codesigning
set -e

IPA="${1:-}"
IDENTITY="${2:-}"
PROFILE="${3:-}"
ENTITLEMENTS="${4:-}"

if [ -z "$IPA" ] || [ -z "$IDENTITY" ] || [ -z "$PROFILE" ]; then
  echo "Uso: $0 app.ipa \"Nombre del certificado\" perfil.mobileprovision [entitlements.plist]"
  exit 1
fi
[ -f "$IPA" ] || { echo "No existe la .ipa: $IPA"; exit 1; }
[ -f "$PROFILE" ] || { echo "No existe el perfil: $PROFILE"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unzip -q "$IPA" -d "$WORK"
APP="$(ls -d "$WORK"/Payload/*.app | head -n 1)"
[ -n "$APP" ] || { echo "La .ipa no trae ninguna .app en Payload"; exit 1; }

# Perfil nuevo dentro de la app
cp "$PROFILE" "$APP/embedded.mobileprovision"

# Entitlements: los que se pasen, o los que ya trae la app
ENT_FILE=""
if [ -n "$ENTITLEMENTS" ]; then
  ENT_FILE="$ENTITLEMENTS"
else
  ENT_FILE="$WORK/entitlements.plist"
  /usr/bin/codesign -d --entitlements :- "$APP" > "$ENT_FILE" 2>/dev/null || ENT_FILE=""
fi

# Firmar frameworks primero (si los hay), luego la app
for FW in "$APP"/Frameworks/*; do
  [ -e "$FW" ] || continue
  if [ -n "$ENT_FILE" ]; then
    /usr/bin/codesign -f -s "$IDENTITY" --entitlements "$ENT_FILE" "$FW"
  else
    /usr/bin/codesign -f -s "$IDENTITY" "$FW"
  fi
done
if [ -n "$ENT_FILE" ]; then
  /usr/bin/codesign -f -s "$IDENTITY" --entitlements "$ENT_FILE" "$APP"
else
  /usr/bin/codesign -f -s "$IDENTITY" "$APP"
fi

OUT="${IPA%.ipa}-firmada.ipa"
(cd "$WORK" && zip -qr "$OUT" Payload)
echo "Firmada: $OUT"
/usr/bin/codesign -dv --verbose=2 "$APP" 2>&1 | grep -E "Authority|Identifier|TeamIdentifier" || true
