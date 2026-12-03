# Operación

En un día normal no hay que hacer nada: los activadores refrescan las tablas cada hora y el Slack sale a las 9.

## Cuándo se actualiza cada cosa

| Qué | Cuándo | Lo dispara |
| --- | --- | --- |
| Las 3 tablas y el tablero | 7 am y cada hora de 9 a 18 | `actualizarBillingsHorario` |
| Paquete de la página | Cada 10 minutos | `refrescarPayload` |
| Slack | Lunes a viernes, 9 am | `enviarResumenSlack` |
| Real de los planes | Con cada actualización | `actualizarBillings` |
| Planillas manuales en BigQuery | Al consultarlas (tablas externas) | Quien actualiza la planilla |

Tiempos de las fuentes: onboarding_live se rearma cada hora de 9 a 18; Braze y Appcues traen el día anterior completo
desde las 10; Care carga entre las 11 y las 12 (día vencido); Casos a revisar a las 9:30; site y Salesforce casi en tiempo real.

## Cómo hacer un cambio

| Qué cambia | Dónde | Pasos |
| --- | --- | --- |
| Un dato o cómo se calcula | `queries/` | 1. Editar la parte en `queries/bq_tablero/partes/` (o `bq_site.sql` / `bq_totales.sql`). 2. `python3 queries/bq_tablero/build.py`. 3. Probar en BigQuery (`probar/parte_N.sql` para ver una parte, `bq_tablero.sql` completa). 4. En el sheet fuente: clic en la tabla → Editar la conexión → pegar `bq_tablero.sql`. 5. Correr `actualizarBillings` o esperar la próxima hora |
| Una regla (paso, alerta, umbral) | `apps-script/Code.gs` | Pegar en el editor, subir `VERSION_CODIGO` si cambia la respuesta, correr `actualizarBillings` |
| Algo visual | `apps-script/Index.html` | Pegar y publicar una nueva versión |
| Una planilla manual | La planilla y su solapa en el sheet de carga | Sin cambiar encabezados ni tipos |

**Ejemplo:** Care pidió que un caso en gestión no tenga fecha de fin en la instancia en la que está.
Fue solo un cambio en el parte 5d (Hero Care) de bq_tablero; el Code.gs no se tocó.

> Lo que está en el repo tiene que ser igual a lo que está en el sheet y en Apps Script. Cambiar primero acá
> (con un commit que diga qué y por qué) y después pegarlo.

## Si algo falla

| Síntoma | Dónde mirar | Qué hacer |
| --- | --- | --- |
| El tablero muestra datos viejos | Apps Script → Ejecuciones, última `actualizarBillings` | Leer el error; si una tabla falló al refrescar, dice cuál |
| "Could not convert value to integer" u otro error de lectura | La tabla de `raw_digital_account` que nombra y su solapa en el sheet de carga | Dejar encabezados y tipos como estaban |
| "Las tablas del sheet no traen ..." | Solapas `bq_*` del sheet fuente | Que existan las 3 con su nombre exacto y la query no haya perdido columnas |
| "celdas JSON inválidas" | `sp_partners` o `hc_casos` | Algún billing pasó los 50.000 caracteres por celda |
| Un CUIT no aparece en la Lista | El buscador | Buscar sin puntos |
| No se ven los cambios del Index.html | Implementaciones | Publicar una nueva versión |
| El Slack no sale al canal | `CONFIG.SLACK.PREVIEW` y Propiedades del script | `PREVIEW` en false y `SLACK_WEBHOOKS` cargada |
| Faltan activadores | Apps Script → Activadores | Correr `crearActivadorDiario` |

## Pendiente de confirmar

- Si `cl_digital_account.pj_sesiones`, `pj_events` y `pj_tablero` son vistas de las `_raw` o una carga programada.
- Frecuencia de carga de `contact_care_pending` y de `tracker_pj_AM_competencia`.
