# apps-script

- `Code.gs`: la cocina. Lee las 3 tablas del sheet fuente, aplica las reglas, guarda el cache, manda el Slack.
- `Index.html`: el salón. La página del tablero.

Detalle en [docs/apps-script.md](../docs/apps-script.md).

## Publicar un cambio

1. Copiar el archivo cambiado al editor de Apps Script (mismo nombre).
2. Si cambió Code.gs: correr `actualizarBillings` una vez.
3. Implementar → Gestionar implementaciones → editar → Nueva versión.

La primera vez: correr `actualizarBillings` (permisos), después `crearActivadorDiario`, e implementar como app web
(ejecutar como "Yo", acceso solo usuarios del dominio). Los webhooks de Slack van en Propiedades del script (`SLACK_WEBHOOKS`).
