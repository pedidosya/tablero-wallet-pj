# Últimos cambios

| Fecha | Qué cambió |
| --- | --- |
| 03/12 | Repo armado: README, docs, queries (bq_tablero partida en 15 bloques explicados + build.py) y apps-script |
| 03/12 | Hero Care en bq_tablero (bloque 14): si el caso sigue en gestión, la instancia en la que está no tiene fecha de fin. Solo query |
| 03/12 | Code.gs liviano (2026-12-03v, de 4.464 a 2.054 líneas): solo lee las 3 tablas; si falta una, corta con error claro |
| 03/12 | Care por CR4 + last_status: CLOSED / RESOLVED = cerrado (satisfactorio aprobado, el resto fallido); escalados solo en ON HOLD; escalado-screening no es escalado; duplicado usa el caso anterior |
| 03/12 | Sale la alerta de cerrados en Care con error (quedan 3) |
| 03/12 | Aprobados por Care sin magic link: alerta a las 24 h (antes 48) |
| 03/12 | Botón de abiertos en Care, con nota de conciliación contra los ON HOLD de Hero |
| 03/12 | Pasos de Care según Hero, con inicio y fin de carga de docs; Funnel por día los suma |
| 03/12 | El tablero se alimenta de 3 tablas del sheet fuente (bq_tablero, bq_site, bq_totales) |
| 03/12 | Slack: alertas de hoy; el resto es el cierre de ayer |
| 02/12 | Equipo y contacto del AM desde sales_contacts; PENDING desde status_pending; contactado por Care desde contact_care_pending |
| 02/12 | Alerta de Care sin inicio de análisis a las 48 h; etiqueta Care en alertas, Lista y Slack |
| 02/12 | Horas en el estado para todos los pasos menos Wallet creada |
