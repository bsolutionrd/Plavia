# Plavia — Servidor de oyentes en vivo

Cuenta cuántos dispositivos Plavia están sonando **ahora mismo** y sirve el
badge `LISTENING NOW` del README, igual que el de BitChord.

## Qué guarda

Solo latidos anónimos de reproducción:

```json
{"id": "<UUID aleatorio generado por la app>", "platform": "android", "version": "1.12", "t": 1795713228}
```

- **No** guarda IPs, cuentas, correos ni canciones.
- Cada entrada caduca a los **90 s** del último latido: el número es
  "sonando ahora", no una lista de usuarios.
- La app manda el latido cada 30 s **solo mientras suena** y solo si el
  interruptor «Contar mis escuchas en vivo» está encendido (Ajustes →
  Privacidad, activado por defecto).

## Archivos

| Archivo | Qué hace |
|---|---|
| `heartbeat.php` | `POST` con `{"id","platform","version"}` → registra el latido. Responde `{"ok":true,"online":N,...}` |
| `live.php` | `GET` → `{"online":N,"android":N,"pc":0,"browser":0,"updatedAt":<ms>}` (misma forma que el `/api/stats/live` de BitChord) |
| `badge.php` | `GET` → SVG del badge estilo `for-the-badge` (`LISTENING NOW | N`), caché 60 s |
| `common.php` | Almacenamiento (JSON + `flock`, escritura atómica) y limpieza de caducados |
| `data/` | Se crea solo. `heartbeats.json` vive aquí; `.htaccess` + `index.php` niegan el acceso web |

## Instalación (Namecheap)

1. Subir la carpeta completa `plavia-stats/` a `public_html/` del hosting de
   `perezsystems.com` (la misma cuenta donde está el portafolio PHP).
2. La carpeta `data/` debe poder escribirla PHP (normalmente ya puede; si
   `live.php` da error 500, poner `data/` en 755 o 775).
3. Probar:
   - `curl https://perezsystems.com/plavia-stats/live.php` → `{"online":0,...}`
   - `curl -X POST https://perezsystems.com/plavia-stats/heartbeat.php -H 'Content-Type: application/json' -d '{"id":"prueba-1234","platform":"android","version":"1.12"}'` → `{"ok":true,"online":1,...}`
   - Volver a pedir `live.php` → `online: 1`. A los ~90 s sin latidos vuelve a 0.
   - Abrir `https://perezsystems.com/plavia-stats/badge.php` en el navegador → badge `LISTENING NOW | 1`.
4. La app (Prompt 15) manda el latido real; el README lleva esta línea tras
   el badge de Downloads:

```markdown
[![Listening now](https://perezsystems.com/plavia-stats/badge.php)](https://perezsystems.com/plavia-stats/live.php)
```

## Notas

- Sin base de datos: un JSON con bloqueo de archivo basta para este volumen.
  Si Plavia crece mucho, migrar `heartbeats.json` a MySQL/Redis.
- Cloudflare (perezsystems.com) no guarda en caché estas respuestas: `live.php`
  y `heartbeat.php` mandan `Cache-Control: no-store`; `badge.php` manda
  `max-age=60` (el proxy de imágenes de GitHub lo respeta y el badge se
  actualiza cada minuto).
