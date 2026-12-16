# Internet Archive (FLAC)

Complemento de Plavia que busca y reproduce FLAC público de Internet Archive. No pide credenciales y no transcodifica. Solo usa las colecciones que se pueden escuchar con libertad: Live Music Archive (`etree`), `netlabels` y `opensource_audio`.

Plavia habla con este proceso por HTTP. La app de Android no se modifica: se añade con la URL del manifiesto.

## Qué expone

| Método | Ruta | Qué hace |
| --- | --- | --- |
| `GET` | `/health` | `200` y `{ "ok": true }`. Es el health check de Render. `/healthz` responde igual. |
| `GET` | `/manifest.json` | Manifiesto: `id`, `name`, `version`, `resources: [search, stream]`. Caché de 60 segundos. |
| `GET` | `/search?q=` | Busca en Internet Archive. También lee `title` y `artist`. Caché de 60 segundos. |
| `GET` | `/stream/{id}?quality=` | URL directa del FLAC y, si se puede leer, `sampleRate` y `bitDepth`. Sin caché. |

La URL para añadir el complemento en Plavia es:

```text
{base}/manifest.json
```

`{base}` es el origen del servicio, por ejemplo `https://<tu-servicio>.onrender.com`. En local, `http://localhost:8080/manifest.json`.

La build de lanzamiento de Plavia rechaza un complemento en `http://`. Hace falta la URL `https://`.

`quality` se acepta y no cambia el archivo: esta versión solo devuelve FLAC. Un archivo `24bit Flac` sale como `HI_RES_LOSSLESS`; un `Flac` sale como `LOSSLESS`. No se devuelve MP3.

La consulta es la de Internet Archive, con dos ajustes que hacen falta para que devuelva música. Los conciertos de Live Music Archive están indexados como `mediatype:etree`, no como `audio`, así que el filtro es `(mediatype:audio OR mediatype:etree)`. Si llegan `title` y `artist`, se buscan por separado (`creator` para el artista, `title` y `description` para la canción): en etree el título del ítem es el concierto y el nombre de la canción está en el setlist. Después, las pistas cuyo título coincide van primero y detrás queda el resto del álbum.

El id de cada pista es `base64url("{identifier}/{archivo}")`. `/stream` lo decodifica y arma `https://archive.org/download/{identifier}/{archivo}`, con cada segmento del nombre codificado. Esa URL responde 302 hacia un servidor `*.archive.org`. ExoPlayer la sigue: el audio sale por OkHttp, que sigue redirecciones HTTPS entre hosts. No hace falta resolverla en el servidor.

El proceso escucha en `process.env.PORT` (8080 si no viene definida). Los logs solo nombran la ruta (`GET /manifest.json`, `GET /search`, `GET /stream`).

La búsqueda y los metadatos llevan `User-Agent: PlaviaAddon/1.0 (+https://perezsystems.com)`. Los metadatos de cada ítem se guardan 10 minutos en memoria. La búsqueda, 60 segundos.

## Probar en local

Hace falta Node 20 o superior.

```bash
cd backend/addons/internet-archive
npm test
npm start
```

## Desplegar en Render (plan gratis)

Los valores de abajo son los de `render.yaml`: runtime Node, `npm install`, `npm start`, health check `/health`, plan free. No hay `CONFIG_SECRET`. Render inyecta `PORT`; no lo definas tú.

1. Entra en [https://render.com](https://render.com) y crea la cuenta con **Sign up with GitHub**. Autoriza a Render a ver tus repositorios.
2. En el dashboard, pulsa **New** y luego **Web Service**.
3. En **Connect a repository**, elige el repo de GitHub de Plavia.
4. Rellena el servicio con estos valores, que son los del `render.yaml`:
   - **Name:** `plavia-internet-archive`
   - **Root Directory:** `backend/addons/internet-archive`
   - **Language / Runtime:** `Node`
   - **Build Command:** `npm install`
   - **Start Command:** `npm start`
   - **Instance type:** `Free`
5. En **Advanced**, pon **Health Check Path** en `/health`.
6. Pulsa **Create Web Service** y espera a que el deploy pase a **Live**.
7. En Plavia: **Añadir un complemento**, pega `https://<tu-servicio>.onrender.com/manifest.json` y pulsa **Probar**. Tiene que responder conectado, con el nombre `Internet Archive` y la versión `1.0.0`.

Si el servicio gratuito se ha dormido, la primera petición tarda unos segundos de más mientras la máquina despierta.
