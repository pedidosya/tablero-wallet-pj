# Apps Script: Code.gs (la cocina) e Index.html (el salón)

Dos archivos de un mismo proyecto de Apps Script, en [`apps-script/`](../apps-script).

## Code.gs

Versión 2026-12-03z (~2.050 líneas). **Solo lee las 3 tablas del sheet fuente**: no tiene SQL ni consulta BigQuery por su cuenta.

### Qué hace en cada corrida (`actualizarBillings`)

1. Refresca `bq_tablero`, `bq_site` y `bq_totales` a la vez y espera (hasta 5 min) a que terminen.
2. Las lee y separa las columnas por prefijo (`TABLA_COLS`) y las JSON (`TABLA_JSON`).
3. Aplica las reglas ([reglas.md](reglas.md)): paso, Care, alertas, horas en el estado, equipo y AM.
4. Guarda el resultado en un archivo de Drive (cache) y arma la respuesta de la página comprimida.
5. Escribe `diccionario` y `LEEME` y completa el Real de `bot_diario`, `bot_semanal` y `plan_vs_real`.

Si falta una de las 3 solapas o `bq_tablero` no trae las columnas básicas, **corta con un error claro** y el tablero
sigue mostrando la última actualización buena.

### Funciones que se corren a mano

| Función | Cuándo |
| --- | --- |
| `actualizarBillings` | Para forzar una actualización, o la primera vez (pide permisos de Sheets, BigQuery y Drive) |
| `crearActivadorDiario` | Una sola vez, o si cambia la hora / días del Slack. Borra y recrea los activadores |
| `enviarResumenSlack` | Para probar el mensaje (a mano sale cualquier día) |
| `diagnosticoBilling` | Revisar un billing (cambiar `BILLING_A_REVISAR`): si el sheet trae `no_elegible`, su valor y cómo quedó en el tablero |

### Activadores

| Activador | Cuándo corre | Qué hace |
| --- | --- | --- |
| `actualizarBillingsHorario` | Cada hora; trabaja a las 7 y de 9 a 18 (Argentina) | Corre `actualizarBillings` |
| `refrescarPayload` | Cada 10 minutos | Rearma la respuesta de la página |
| `enviarResumenSlack` | Lunes a viernes a las 9 | Manda el resumen a Slack |

### Configuración (`CONFIG`)

- `FUENTE_SHEET_ID`: ID del sheet fuente.
- `TARGET_SEMANAL`: wave, equipos y target por semana de Wave X.
- `SLACK`: `PREVIEW` (true = el mensaje solo se ve en el registro), `TABLERO_URL`, días y hora.
- **Webhooks de Slack:** no van en el código. Propiedades del script → clave `SLACK_WEBHOOKS` (lista JSON de URLs).

## Index.html

Corre en el navegador de quien abre el tablero y no consulta ninguna base: recibe el paquete del Code.gs y lo dibuja.
El filtro de wave de arriba aplica a todas las solapas.

| Solapa | Qué muestra |
| --- | --- |
| Estado del contrato | Prioritarias, alertas, total de wallets de todos los flows, funnels, cajas por paso, botón de abiertos en Care |
| Site web | Funnel del site, dónde se quedaron, errores por paso, canal de origen |
| Wallets por día | Real vs. plan semanal y wallets creadas por día |
| Lista de seguimiento | Una fila por billing: paso, diagnóstico, horas en el estado, etiqueta Care, contactado por Care, DNI del RL, Excel. Búsqueda por billing, razón social o CUIT (sin puntos). CUIT en rojo = en money retention; columna y filtro de Elegibilidad |
| Funnel por día | Billings que llegaron a cada paso por día y cuánto tardaron (incluye carga de docs) |
| AMs | Contacto y conversión por AM |
| Diccionario | Cómo se arma cada paso y de qué tabla sale |

Casi todo es clickeable: una caja, un paso o una alerta lleva a la Lista filtrada con esos billings.

## Publicar

Cada cambio se ve recién al publicar: Implementar → Gestionar implementaciones → editar → **Nueva versión**.
Si cambia `VERSION_CODIGO` en Code.gs, la respuesta guardada se descarta y se rearma sola.
