# Plavia iOS (v1.14)

App nativa de iOS en **SwiftUI**, hecha a mano porque el módulo compartido
de Kotlin (`:shared`) es solo JVM: su lógica de YouTube (Ktor + OkHttp +
innertubex + NewPipeExtractor) no compila para iOS. Esta app reimplementa el
cliente en Swift y usa `AVPlayer` para el audio.

## Qué trae la v1.1 (paridad con Android)

- **Inicio**: estantes de YouTube Music (`FEmusic_home`) con canciones,
  álbumes, artistas y listas; «Ver todo» por estante; estados de ánimo
  (`FEmusic_moods_and_genres`) como fichas que abren su página.
- **Buscar**: resultados con tipo (Canciones / Álbumes / Artistas / Listas),
  filtros y búsquedas recientes.
- **Páginas de detalle**: álbum, artista y lista — cabecera con carátula,
  Reproducir, Mezclar, Descargar todo, guardar álbum/artista, canciones y
  estantes relacionados.
- **Reproductor**: cola, aleatorio, repetir (todo/una), deslizador de
  progreso y volumen, reproducción en segundo plano (audio) y controles en
  la pantalla de bloqueo / Centro de control. Además: **video musical**
  (mp4 itag 22 o 18), **letras sincronizadas** (YouTube Music con el cliente
  ANDROID_MUSIC, si no LRCLIB), **radio** desde una canción (mix RDAMVM),
  **temporizador de apagado** (15/30/45/60 min o al terminar la canción),
  compartir (enlace music.youtube.com) y **AirPlay**.
- **Biblioteca**: favoritos, listas propias, álbumes y artistas guardados,
  descargas (en `Documents/Downloads`, suenan sin internet) con espacio
  usado, e **historial** de las últimas 200 canciones.
- **Ajustes**: las 11 categorías de Android adaptadas a iOS — Descargas
  (calidad, solo Wi-Fi), Reproducción (calidad con Wi-Fi / con datos,
  contar escuchas), Contenido (botón de video, letras), Apariencia (tema
  Sistema/Claro/Oscuro/Darkify #151515), Rendimiento (calidad de
  carátulas), Música local (nota: iOS no escanea carpetas), Almacenamiento
  (espacio usado, borrar descargas/caché), Privacidad, Tus datos
  (exportar JSON, borrar historial y todo) y Miscelánea, Idioma (idioma
  del contenido de YouTube Music).
- Bundle `com.music.plavia`, versión 1.14 (build 46), igual que Android.

## Cómo se compila

### En la Mac (Xcode 26.6)

```bash
brew install xcodegen
cd iosApp
xcodegen generate
# Simulador:
xcodebuild -project Plavia.xcodeproj -scheme Plavia -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
# .ipa SIN FIRMAR:
xcodebuild -project Plavia.xcodeproj -scheme Plavia -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath build/Plavia.xcarchive CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" archive
APP=$(find build/Plavia.xcarchive/Products/Applications -name '*.app' -maxdepth 1)
mkdir -p Payload && cp -r "$APP" Payload/ && zip -qr Plavia-1.14-unsigned.ipa Payload
```

El `.xcodeproj` se genera con xcodegen y **no** se sube al repo.
Usar `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` en cada
comando en vez de cambiar `xcode-select` (eso pide sudo).

### En la nube (GitHub Actions)

El workflow `.github/workflows/ios.yml` hace lo mismo en un runner macOS:
compila para el simulador y archiva la `.ipa` sin firmar, que queda como
artefacto descargable (`Plavia-1.14-unsigned.ipa`). Se dispara con cada push
que toque `iosApp/` o manualmente.

## Cómo se firma la .ipa

Con el kit que ya está en `ios-build/` (misma carpeta del repo):

```bash
./ios-build/firmar-ipa.sh Plavia-1.14-unsigned.ipa
```

Pide el perfil de desarrollo y el certificado; deja `*-firmada.ipa` lista
para instalar con Xcode o Apple Configurator (solo en los UDID del perfil).

## Notas técnicas

- **InnerTube** (`InnerTube.swift`): cliente `WEB_REMIX` contra
  `music.youtube.com/youtubei/v1` (search / browse / player / next).
  La URL de audio se resuelve del `streamingData` (formatos de solo
  audio); la del video, de `formats` (itag 22 o 18). Cuando YouTube cifra
  la firma (`signatureCipher`) o el parámetro `n`, `Decipher` extrae la
  función de transformación del `base.js` y la aplica. Es best-effort: si el
  descifrado falla, se intenta la URL tal cual viene.
- **Letras** (`InnerTube.lyrics`): `/next` → pestaña Lyrics →
  `browseMobile` (cliente ANDROID_MUSIC 7.29.52) → `timedLyricsData`;
  si no, la estantería `musicDescriptionShelfRenderer` (sin tiempo);
  si no, el browse web; si no, LRCLIB (`lrclib.net/api/get`).
- **Radio**: `/next` con `playlistId` `RDAMVM<videoId>`; al acabarse la
  cola, la radio pide más con el mismo endpoint.
- **Logo**: el icono de la app ya está en 1024×1024 exacto, recortado del
  disco de `Logo.png` con fondo negro opaco (`/tmp/make-icon.swift`).
  Es el logo real, no una recreación.

## No disponible en iOS (y por qué)

- **Ecualizador**: iOS no ofrece API de EQ para AVPlayer.
- **Escuchar juntos (Listen Together)**: necesita el servidor y la cuenta
  de Google de Android; esta app no tiene cuenta.
- **Copia en Google Drive**: necesita la cuenta de Google y su API; en iOS
  los datos se exportan como JSON (Ajustes → Tus datos).
- **Wear OS / Apple Watch**: la app de reloj de Android no tiene
  equivalente en este proyecto.
- **Música local por carpetas**: iOS no permite escanear carpetas; la
  biblioteca local son favoritos, listas, descargas e historial.
- **Sincronización con Android**: la biblioteca de iOS es local e
  independiente; no hay servidor que la sincronice.
