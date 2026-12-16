# Jellyfin FLAC

Complemento de Plavia que reproduce el archivo original de un servidor Jellyfin. No transcodifica. El audio se pide a `/Audio/{id}/stream?static=true`, y cada canción se etiqueta con el contenedor que Jellyfin declara (`flac`, `alac`, `m4a`, `mp3`, …).

Plavia habla con este proceso por HTTP. La app no se modifica: se añade desde **Añadir un complemento**.

## Qué expone

| Método | Ruta | Qué hace |
| --- | --- | --- |
| `GET` | `/configure` | Formulario. Al enviarlo, prueba la conexión y, si entra, cifra la configuración y devuelve la URL. |
| `POST` | `/configure` | Recibe `{ server, username, password, apiKey }`. Hace falta usuario o clave de API. Responde `{ manifestUrl }`. El cuerpo no se escribe en el log. |
| `GET` | `/health` | `200` y `{ "ok": true }`. Es el health check de Render. `/healthz` responde igual. |
| `GET` | `/{config}/manifest.json` | Manifiesto: `id` `org.jellyfin.flac`, `name` `Jellyfin FLAC`, `version` `1.0.0`, `resources: [search, stream]`. Caché de 60 segundos. |
| `GET` | `/{config}/search?q=` | Busca audio en la biblioteca. También lee `title` y `artist`. Caché de 60 segundos. |
| `GET` | `/{config}/stream/{id}` | Lee el ítem y devuelve la URL del archivo original. Sin caché. |

`{config}` es solo el texto cifrado con AES-256-GCM: `base64url(iv de 12 bytes + ciphertext + tag de 16 bytes)`. La clave es `SHA-256(CONFIG_SECRET)` y no sale del servidor. La URL no contiene la contraseña, ni en claro ni en base64. Quien tenga la URL puede usar la biblioteca mientras este servicio conozca la misma `CONFIG_SECRET`.

Hay dos formas de entrar:

- Usuario y contraseña. `POST /Users/AuthenticateByName` con `{ Username, Pw }`. El `AccessToken` y el `User.Id` se guardan en memoria hasta que una petición responde 401; entonces se autentica una vez más y se reintenta. La contraseña puede estar vacía.
- Clave de API. La clave va en el header como `Token`. El usuario, si se indica, se busca en `GET /Users`; si no, se usa el primer administrador. En este modo la contraseña no se cifra ni se guarda.

Todas las peticiones a Jellyfin llevan:

```text
Authorization: MediaBrowser Client="Plavia", Device="PlaviaAddon", DeviceId="<id estable>", Version="1.0.0", Token="<token>"
```

`DeviceId` sale de la URL del servidor y del usuario (o de la clave). No sale de la contraseña.

La URL del audio que recibe Plavia es `{servidor}/Audio/{id}/stream?static=true&api_key=<token>`. `static=true` pide el archivo original, sin transcodificar. La contraseña no va en esa URL. Con clave de API, la clave es el token y por eso sí va en la URL del audio: el reproductor no envía el header `MediaBrowser`.

`quality=LOSSLESS`, `HIGH` o `LOW` se acepta y no cambia el archivo. La respuesta dice el formato real. Una pista sin pérdida a más de 16 bits o más de 48 kHz sale como `HI_RES_LOSSLESS`; sin pérdida a 16 bits y hasta 48 kHz sale como `LOSSLESS`; con pérdida sale como `HIGH`.

Si llega `artist`, las pistas cuyo `Artists` o `AlbumArtist` coincide (sin mirar mayúsculas ni acentos) van primero. Dentro de cada grupo van primero las coincidencias exactas del título y, dentro de esas, la mejor calidad.

La carátula, cuando Jellyfin dice que hay una (`AlbumPrimaryImageTag` o `ImageTags.Primary`), va directa al servidor y no pasa por este proceso: `{servidor}/Items/{AlbumId o Id}/Images/Primary?maxWidth=600&api_key=<token>`.

La build de lanzamiento de Plavia rechaza un complemento en `http://`. Hace falta la URL `https://` de Render.

El proceso escucha en `process.env.PORT` (8080 si no viene definida). Sin `CONFIG_SECRET`, o con un valor vacío, el proceso termina al arrancar y no abre el puerto. Si `PUBLIC_BASE_URL` es una URL `http`/`https` válida, `/configure` la usa como origen público de la URL generada; si falta o es inválida, usa el host y protocolo reenviados por el proxy.

Los tiempos de espera hacia Jellyfin son de 8 segundos. Un fallo responde JSON `{ "error": "..." }` con el código HTTP que le toca: 400 si falta un dato o no hay biblioteca de música, 401 si el usuario, la contraseña o la clave no valen, 404 si la canción no está, 502 si el servidor no responde.

Los logs solo nombran la ruta (`POST /configure`, `GET /manifest.json`, `GET /search`, `GET /stream`). No incluyen la URL completa, la contraseña, la clave ni el token.

La URL del servidor acepta barra final o no, y una subruta (`https://dominio.com/jellyfin`).

## Clave de API en Jellyfin

1. Entra en el servidor como administrador.
2. Abre **Panel de control** y luego **Claves de API** (en inglés: Dashboard → API Keys).
3. Pulsa **+**, ponle un nombre (por ejemplo `Plavia`) y crea la clave.
4. Cópiala en ese momento. Jellyfin no la vuelve a mostrar.
5. En `/configure`, pega la URL del servidor y la clave. El usuario es opcional: vacío usa el primer administrador.

## Probar en local

Hace falta Node 20 o superior.

```bash
cd backend/addons/jellyfin-flac
npm test
CONFIG_SECRET="$(openssl rand -hex 32)" npm start
```

Abre `http://localhost:8080/configure`.

La prueba contra el Jellyfin público de demostración (usuario `demo`, sin contraseña; tiene una biblioteca de música):

```bash
JELLYFIN_LIVE=1 npm test
```

## Desplegar en Render (plan gratis)

Los valores de abajo son los de `render.yaml` en esta carpeta: runtime Node, `npm install`, `npm start`, health check `/health`, plan free, y `CONFIG_SECRET` con `generateValue: true`. Render inyecta `PORT`; no lo definas tú. `PUBLIC_BASE_URL` es el origen con el que `/configure` arma la URL del manifiesto. En el blueprint es `https://addons.perezsystems.com`, la misma variable que usa Subsonic FLAC. Cámbiala si este servicio se publica en otro host.

1. Entra en [https://render.com](https://render.com) y crea la cuenta con **Sign up with GitHub**. Autoriza a Render a ver tus repositorios.
2. En el dashboard, pulsa **New** y luego **Web Service**.
3. En **Connect a repository**, elige el repo de GitHub de Plavia. Si no aparece, pulsa **Configure account** y dale acceso a ese repo.
4. Rellena el servicio con estos valores, que son los del `render.yaml`:
   - **Name:** `plavia-jellyfin-flac`
   - **Root Directory:** `backend/addons/jellyfin-flac`
   - **Language / Runtime:** `Node`
   - **Build Command:** `npm install`
   - **Start Command:** `npm start`
   - **Instance type:** `Free`
5. En **Advanced**, pon **Health Check Path** en `/health`.
6. En **Environment Variables**, añade `CONFIG_SECRET`. En el blueprint esa variable tiene `generateValue: true`, así que Render crea el valor solo. En este formulario pulsa **Generate** junto al campo y no copies el secreto al repo.
7. Añade `PUBLIC_BASE_URL` con el origen HTTPS donde se vaya a ver este servicio.
8. Pulsa **Create Web Service** y espera a que el deploy pase a **Live**. El primer arranque del plan gratuito puede tardar un par de minutos. Si `CONFIG_SECRET` falta, el proceso sale al momento y el health check no llega a responder.
9. Abre `https://<tu-servicio>.onrender.com/configure`.

## Añadirlo en Plavia

1. En `/configure` escribe la URL del servidor Jellyfin (con subruta si la tiene, por ejemplo `https://demo.jellyfin.org/stable`) y el usuario y la contraseña, o la clave de API.
2. Pulsa **Generar URL del complemento**. Si el servidor no responde, el usuario o la contraseña no valen, o no hay una biblioteca de música, la página lo dice y no devuelve URL.
3. Copia la URL. El tramo entre el host y `/manifest.json` es texto cifrado.
4. En Plavia: **Añadir un complemento**, pega esa URL y pulsa **Probar**. Tiene que responder conectado, con el nombre `Jellyfin FLAC` y la versión `1.0.0`. **Probar** solo lee el manifiesto. No hace falta cambiar la app de Android ni la de iOS.

Si el servicio gratuito se ha dormido, la primera petición tarda unos segundos de más mientras la máquina despierta.
