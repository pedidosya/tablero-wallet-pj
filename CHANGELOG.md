# Últimos cambios

| Fecha | Qué cambió |
| --- | --- |
| 03/12 | Code.gs 2026-12-03z: función diagnosticoBilling para revisar un billing (columna no_elegible en el sheet y en el tablero) |
| 03/12 | queries/consultas: elegibilidad_detalle.sql y elegibilidad_resumen.sql para revisar locales y elegibilidad de los billings PJ |
| 03/12 | Code.gs 2026-12-03y: al refrescar, las tablas del sheet suman las columnas nuevas de la query (syncAllColumns); aviso en el registro si bq_tablero no trae no_elegible |
| 03/12 | Lista de seguimiento: filtro de Elegibilidad (Todos / Elegibles / No elegibles), también en la vista por partner. Solo Index.html |
| 03/12 | Care (Code.gs 2026-12-03x): un caso abierto en Hero manda sobre análisis viejos cerrados (ej.: CUIT 30715074113, ON HOLD escalado partner, se veía cerrado fallido) |
| 03/12 | Elegibilidad: columna nueva en la Lista y el Excel (Elegible / No elegible = ningún local en ON_LINE ni RETENTION). Solo informativa, siguen contando. Columna no_elegible en bq_tablero (parte 4) |
| 03/12 | Lista de seguimiento (por billing y por partner): CUIT en rojo si el billing está en money retention. Solo Index.html |
| 03/12 | bq_tablero en 5 partes explicadas (lista, fechas, paso actual, fila por billing, contexto) + queries de prueba por parte |
| 03/12 | Repo armado: README, docs, queries y apps-script |
| 03/12 | Hero Care en bq_tablero (parte 5d): si el caso sigue en gestión, la instancia en la que está no tiene fecha de fin. Solo query |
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
