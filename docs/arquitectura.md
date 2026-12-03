# Arquitectura: de dónde sale cada dato

El dato pasa por 4 capas:

1. **Planillas manuales** (AMs, Care, Ingeniería, site): se copian en solapas del *sheet de carga*.
2. **BigQuery:** esas solapas son tablas externas en `peya-data-origins-pro.raw_digital_account` y conviven con las tablas productivas.
3. **Sheet fuente:** 3 queries guardadas como tablas conectadas (`bq_tablero`, `bq_site`, `bq_totales`) + solapas de planes.
4. **Apps Script:** el Code.gs lee el sheet fuente, aplica las reglas y sirve la página (Index.html) y el Slack.

## Planillas manuales cargadas a BigQuery

Todo lo que se carga a mano entra a BigQuery por el mismo camino: se copia en una solapa del **sheet de carga**
([1fwb10YgbZ8i0QnU9oNI_Jzvf74JSdYe8Aip2yzS_8v0](https://docs.google.com/spreadsheets/d/1fwb10YgbZ8i0QnU9oNI_Jzvf74JSdYe8Aip2yzS_8v0/edit)),
que está compartido con una **cuenta de servicio**. En BigQuery cada solapa es una tabla externa sobre Google Sheets:
la tabla muestra lo que tenga la solapa en el momento de consultarla.

| Tabla en BigQuery (`raw_digital_account`) | Planilla de origen | Qué tiene | La usa |
| --- | --- | --- | --- |
| `sales_contacts` | Sheet de AMs, solapa Base_waveX (en el sheet de carga: solapa contact, A:BI) | Estado de contacto por partner, comentarios, AM y equipo | bq_tablero (parte 5c) |
| `status_pending` | Solapa Casos a revisar (Ingeniería, 9:30) | Cuentas en PENDING: error de Wibond, fecha de envío y de carga, por CUIT | bq_tablero (parte 5b) |
| `contact_care_pending` | Planilla de Care | Si Care mandó el mail de reintento, por CUIT | bq_tablero (parte 5b) |
| `pj_care_site` | Sheet de análisis de Care del site | Un análisis por fila. Congelado: lo vivo sale de Hero Care | bq_tablero (parte 2d) |
| `pj_sesiones_raw` | Sheet del site, sesiones | Sesiones del formulario web | bq_site, bq_tablero (parte 2c) |
| `pj_events_raw` | Sheet del site, eventos | Eventos del front | bq_site, bq_tablero (parte 2c) |
| `pj_tablero_raw` | Sheet del site, tablero | Solicitudes enviadas desde el site | bq_site, bq_tablero (parte 2c) |

Las queries leen el site desde `cl_digital_account.pj_sesiones`, `pj_events` y `pj_tablero`, que salen de las `_raw`
(**a confirmar** si es vista directa o carga programada).

> **Cuidado con los encabezados.** Si se agrega o renombra una columna de una planilla, la tabla externa puede fallar
> ("Could not convert value to integer"). Mantener columnas y tipos como están definidos en BigQuery.

## Fuentes de BigQuery, paso por paso

| Grupo | Tabla | Qué aporta | Llega a |
| --- | --- | --- | --- |
| Universo Waves | `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj` | Base inicial de cada wave (incluye inactivos) | bq_tablero (parte 1), bq_totales |
| Universo Waves | `peya-datamarts-pro.dm_digital_accounts.dim_accounts` | Wave vigente, enforcement, CVU | bq_tablero (parte 1, 4b, 5a) |
| Universo Waves | `peya-data-origins-pro.cl_digital_account.digital_account` | Flow de cada cuenta: grand total y wallets de todos los flows | bq_totales, bq_tablero (parte 5a) |
| Datos del partner | `peya-data-origins-pro.cl_billing_2.account` | Billing ↔ CUIT, email de facturación | las 3 |
| Datos del partner | `peya-bi-tools-pro.il_core.dim_partner` | Local, CUIT, razón social, GRID de Salesforce | bq_tablero, bq_site |
| Datos del partner | `peya-data-origins-pro.cl_salesforce.account` | Razón social, ciudad, email y teléfono de SF | bq_tablero (parte 4a, 4c) |
| Datos del partner | `peya-bi-tools-pro.il_core.dim_billing_info` | Email de facturación si falta en SF | bq_tablero (parte 4d) |
| Datos del partner | `peya-bi-tools-pro.il_core.dim_city` | Provincia | bq_tablero (parte 4a) |
| Datos del partner | `peya-bi-tools-pro.il_core.fact_orders` | Órdenes del mes cerrado (segmento) | bq_tablero (parte 4a) |
| Datos del partner | `peya-argentina.automated_tables_reports.partners_peya_arg` | Zona y equipo comercial | bq_tablero (parte 4a) |
| Datos del partner | `peya-datamarts-pro.dm_fintech.fintech_priority_contacts` | Teléfono verificado | bq_tablero (parte 4a) |
| AM asignado | `peya-datamarts-pro.dm_digital_accounts.tracker_pj_AM_competencia` | AM de cada billing | bq_tablero (parte 4c) |
| AMs: contacto y equipo | `peya-data-origins-pro.raw_digital_account.sales_contacts` | Contacto por partner y equipo | bq_tablero (parte 5c) |
| MKT (01-02) | `peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email` | Mails (Braze) | bq_tablero (parte 2a, 5a), bq_site |
| MKT (01-02) | `peya-data-origins-pro.cl_sales_revenue.appcues_flow_started` + `cl_vendor_portal.vp_users` | Banner del Vendor Portal | bq_tablero (parte 2a, 5a), bq_site |
| MKT (01-02) | `peya-data-origins-pro.cl_food.twilio_messages` + `peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra` | WhatsApp (Twilio y Medra) | bq_tablero (parte 2a), bq_site |
| Site (03-06) | `peya-data-origins-pro.cl_digital_account.pj_sesiones` / `pj_tablero` / `pj_events` | Sesiones, solicitudes, eventos | bq_site, bq_tablero (parte 2c) |
| Formulario viejo | `peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero` + `tracker_pj_customer_care` | Estado del form viejo y derivación a Care | bq_tablero (parte 2b) |
| Care (07-12) | `peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions` + `ops_contacts` + `wallet_existing_pj` | Hero Care: hitos, CR4, last_status | bq_tablero (parte 5d) |
| Care (07-12) | `peya-data-origins-pro.raw_digital_account.pj_care_site` | Análisis de Care del site (congelado) | bq_tablero (parte 2d) |
| Care (07-12) | `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail` | CareTrack (respaldo) e invitaciones al site | bq_tablero (parte 2b, 5d) |
| Care | `peya-data-origins-pro.raw_digital_account.contact_care_pending` | Mail de reintento de Care | bq_tablero (parte 5b) |
| Magic link (14) | `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account` (+ `_journal_activity`) | Estado de la cuenta y envío del ML | bq_tablero (parte 2b, 5a) |
| PENDING | `peya-data-origins-pro.raw_digital_account.status_pending` | Error de Wibond | bq_tablero (parte 5b) |
| KYC (15-17) | `peya-data-origins-pro.cl_digital_account.journal_activity` | Onboarding completed y motivo del KYC | bq_tablero (parte 5a) |
| Representante legal | `peya-data-origins-pro.cl_billing_2.legal_member` | Qué falta del RL, DNI, CUIT | bq_tablero (parte 5a) |
| Wallet creada (18) | `peya-datamarts-pro.dm_digital_accounts.onboarding_live` | Wallet creada (`account_status = 'OK'`) | bq_tablero (parte 2b, 5a), bq_totales |

La parte entre paréntesis es la de `queries/bq_tablero/partes/`.

## Sheet fuente

[1ws0XdAIfZwegEJ0yqu09Jmp-Wlo2w3kMSFxS4LV7DQI](https://docs.google.com/spreadsheets/d/1ws0XdAIfZwegEJ0yqu09Jmp-Wlo2w3kMSFxS4LV7DQI/edit)

| Solapa | Una fila por | Para qué | Quién la escribe |
| --- | --- | --- | --- |
| `bq_tablero` | billing | Todo el funnel | Tabla conectada (Connected Sheets, extract) |
| `bq_site` | sesión o solicitud | Solapa Site web | Tabla conectada |
| `bq_totales` | flow, wave o grupo de billings | Totales fuera del tablero, base inicial | Tabla conectada |
| `target_semanal` (oculta) | semana | Target de wallets por equipo (Wave X) | A mano; el tablero la crea una vez |
| `bot_diario` / `bot_semanal` / `plan_vs_real` | día / semana | Plan vs. real | Plan a mano; el Real lo escribe el Code.gs |
| `diccionario`, `LEEME` | — | Documentación dentro del sheet | El Code.gs en cada actualización |

### Crear una tabla conectada desde cero

1. Datos → Conectores de datos → Conectar a BigQuery.
2. Proyecto de facturación (peya-fraud-and-fintech) → Escribir consulta personalizada → pegar el SQL.
3. Conectar → **Extraer** (no tabla dinámica).
4. Renombrar la solapa con el nombre exacto (`bq_tablero`, `bq_site`, `bq_totales`).
5. Subir el límite de filas del extract para que entren todas.

### Límites

- 50.000 caracteres por celda: afecta a las columnas JSON (`sp_partners`, `hc_casos`) y a los `ids` de bq_totales (por eso van de a 3.000).
- El Code.gs lee por encabezado: se pueden agregar columnas, no renombrar ni sacar las que usa.
- Columnas nuevas: un extract solo trae las columnas elegidas. El Code.gs corre `syncAllColumns` al refrescar para sumarlas; a mano: clic en la tabla → Columnas → agregar.
