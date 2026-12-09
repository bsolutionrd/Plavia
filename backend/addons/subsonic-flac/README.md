# Subsonic FLAC

Complemento de Plavia que reproduce el archivo original de un servidor con API Subsonic: Navidrome, Gonic o Airsonic. No transcodifica. `stream.view` se pide con `format=raw`, y cada canción se etiqueta con el formato que el servidor declara (`flac`, `mp3`, `m4a`, …).

Plavia habla con este proceso por HTTP. La app no se modifica.

## Qué expone

| Método | Ruta | Qué hace |
| --- | --- | --- |
| `GET` | `/configure` | Formulario. Al enviarlo, el servidor cifra la configuración y devuelve la URL. |
| `POST` | `/configure` | Recibe `{ server, username, password }` y responde `{ manifestUrl }`. El cuerpo no se escribe en el log. |
| `GET` | `/health` | `200` y `{ "ok": true }`. Es el health check de Render. `/healthz` responde igual. |
| `GET` | `/{config}/manifest.json` | Manifiesto: `id`, `name`, `version`, `resources: [search, stream]`. Caché de 60 segundos. |
| `GET` | `/{config}/search?q=` | `search3`. También lee `title` y `artist`. Caché de 60 segundos. |
| `GET` | `/{config}/stream/{id}` | `getSong` y `getAlbum`, y la URL de `stream.view?format=raw`. Sin caché. |

`{config}` es solo el texto cifrado con AES-256-GCM: `base64url(iv de 12 bytes + ciphertext + tag de 16 bytes)`. La clave es `SHA-256(CONFIG_SECRET)` y no sale del servidor. La URL no contiene la contraseña, ni en claro ni en base64. Quien tenga la URL puede usar la biblioteca mientras este servicio conozca la misma `CONFIG_SECRET`.

Las carátulas y el audio no llevan esa contraseña. Van directos al servidor Subsonic con `u`, `t` (`md5(contraseña + sal)`) y `s` (sal). No se usa el parámetro `p`.

Plavia añade `quality=LOSSLESS`, `HIGH` o `LOW` a cada petición. Este complemento lo acepta y aun así devuelve el archivo original. Si no es FLAC, la respuesta dice el formato real y Plavia no lo cuenta como sin pérdida.

La build de lanzamiento de Plavia rechaza un complemento en `http://`. Hace falta la URL `https://` de Render.

El proceso escucha en `process.env.PORT` (8080 si no viene definida). Sin `CONFIG_SECRET`, o con un valor vacío, el proceso termina al arrancar y no abre el puerto. Si `PUBLIC_BASE_URL` es una URL `http`/`https` válida, `/configure` la usa como origen público de la URL generada; si falta o es inválida, usa el host y protocolo reenviados por el proxy.

Los logs solo nombran la ruta (`POST /configure`, `GET /manifest.json`, `GET /search`, `GET /stream`). No incluyen la URL completa ni la configuración.

## Probar en local

Hace falta Node 20 o superior.

```bash
cd backend/addons/subsonic-flac
npm test
CONFIG_SECRET="$(openssl rand -hex 32)" npm start
```

Abre `http://localhost:8080/configure`.

La prueba contra el Navidrome público:

```bash
SUBSONIC_LIVE=1 npm test
```

## Desplegar en Render (plan gratis)

Los valores de abajo son los de `render.yaml` en esta carpeta: runtime Node, `npm install`, `npm start`, health check `/health`, plan free, y `CONFIG_SECRET` con `generateValue: true`. Render inyecta `PORT`; no lo definas tú.

1. Entra en [https://render.com](https://render.com) y crea la cuenta con **Sign up with GitHub**. Autoriza a Render a ver tus repositorios.
2. En el dashboard, pulsa **New** y luego **Web Service**.
3. En **Connect a repository**, elige el repo de GitHub de Plavia. Si no aparece, pulsa **Configure account** y dale acceso a ese repo.
4. Rellena el servicio con estos valores, que son los del `render.yaml`:
   - **Name:** `plavia-subsonic-flac`
   - **Root Directory:** `backend/addons/subsonic-flac`
   - **Language / Runtime:** `Node`
   - **Build Command:** `npm install`
   - **Start Command:** `npm start`
   - **Instance type:** `Free`
5. En **Advanced**, pon **Health Check Path** en `/health`.
6. En **Environment Variables**, añade `CONFIG_SECRET`. En el blueprint esa variable tiene `generateValue: true`, así que Render crea el valor solo. En este formulario pulsa **Generate** junto al campo y no copies el secreto al repo.
7. Pulsa **Create Web Service** y espera a que el deploy pase a **Live**. El primer arranque del plan gratuito puede tardar un par de minutos. Si `CONFIG_SECRET` falta, el proceso sale al momento y el health check no llega a responder.
8. Abre `https://<tu-servicio>.onrender.com/configure`.

## Probar el deploy con el Navidrome de demostración

El servidor público es [https://demo.navidrome.org](https://demo.navidrome.org), usuario `demo`, contraseña `demo`. La biblioteca es sobre todo MP3. Una canción FLAC para la prueba es **Jag Off**, de **The New Deal** (FLAC 16-bit / 44.1 kHz).

1. En la página `/configure` del servicio de Render escribe:
   - URL del servidor: `https://demo.navidrome.org`
   - Usuario: `demo`
   - Contraseña: `demo`
2. Pulsa **Generar URL del complemento** y copia la URL. El tramo entre el host y `/manifest.json` es texto cifrado. No es la contraseña en base64: decodificarlo no muestra `demo`.
3. En Plavia: **Añadir un complemento**, pega esa URL y pulsa **Probar**. Tiene que responder conectado, con el nombre `Subsonic FLAC · demo.navidrome.org` y la versión `1.0.0`. **Probar** solo lee el manifiesto.
4. Busca `Jag Off`. La fila tiene que salir como FLAC sin pérdida.
5. Reprodúcela. El audio es el FLAC original (`Content-Type: audio/flac`, cabecera `fLaC`).

Si el servicio gratuito se ha dormido, la primera petición tarda unos segundos de más mientras la máquina despierta.
