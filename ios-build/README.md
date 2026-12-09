# Plavia iOS — kit de build por terminal

Todo listo para cuando la app de iOS exista. Hoy Plavia solo tiene app de
Android, así que **nada de esto se ejecutó ni se firmó nada**: son los
archivos preparados para ese momento.

## Archivos

- `ExportOptions-development.plist` — exportar para tus equipos (perfil de desarrollo).
- `ExportOptions-adhoc.plist` — exportar para repartir la .ipa a equipos por UDID.
- `ExportOptions-appstore.plist` — exportar para subir a App Store Connect.
- `build-plavia-ios.sh` — compila (`xcodebuild archive`) y exporta la .ipa.
- `firmar-ipa.sh` — vuelve a firmar una .ipa que ya existe, con tu certificado y perfil.

## Pasos cuando la app de iOS exista

1. Crear el target de iOS en Xcode con el bundle id `com.music.plavia`.
2. Ajustar arriba de `build-plavia-ios.sh` los nombres reales de `PROJECT` y
   `SCHEME` (ahora dicen `Plavia.xcodeproj` y `Plavia`).
3. Para ad-hoc: crear el perfil en App Store Connect y poner su nombre exacto
   en `ExportOptions-adhoc.plist` (ahora dice `Plavia Ad Hoc`).
4. Correr (no hace falta `chmod`, se corre con `bash`):
   `bash ios-build/build-plavia-ios.sh ad-hoc`
   o `development` o `app-store`.
5. Para re-firmar una .ipa suelta:
   `bash ios-build/firmar-ipa.sh app.ipa "iPhone Distribution: Tu Nombre (TEAMID)" perfil.mobileprovision`
   Los certificados que tienes se ven con:
   `security find-identity -v -p codesigning`

## Datos que ya vienen puestos

- Team ID `VSSY7MP32X` (el de tu cuenta, el mismo del perfil de Smartcon).
  Si al exportar dice que el equipo no coincide, verifícalo en
  App Store Connect → Cuenta.
- Bundle id `com.music.plavia` (el mismo de Android).

## La firma: lo que dura no cambia por usar la terminal

- Cuenta gratis: 7 días.
- Tu cuenta de pago: hasta 1 año (perfil de desarrollo o ad-hoc).
- App Store: la app instalada se queda, aunque la membresía caduque.
- La .ipa firmada por ti solo instala en los iPhones de tu perfil (por UDID);
  otra persona tiene que firmarla con su propio certificado (AltStore,
  Sideloadly o ESign).
