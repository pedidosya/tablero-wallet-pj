# Cómo se arman las queries

Hay 3 queries, una por tabla del sheet fuente. Las tres están en [`queries/`](../queries).

| Query | Una fila por | Archivo |
| --- | --- | --- |
| `bq_tablero` | billing | [`queries/bq_tablero/bq_tablero.sql`](../queries/bq_tablero/bq_tablero.sql) (generada desde 15 bloques) |
| `bq_site` | sesión o solicitud del site | [`queries/bq_site.sql`](../queries/bq_site.sql) |
| `bq_totales` | flow, wave o grupo de billings | [`queries/bq_totales.sql`](../queries/bq_totales.sql) |

## bq_tablero, bloque por bloque

Es la más larga (~1.900 líneas). Es **una sola query** con muchos `WITH` (CTEs): cada bloque resuelve un tema,
lo lleva a una fila por billing y al final todo se une por `billing_id`.

Para que se pueda leer, está partida en [`queries/bq_tablero/bloques/`](../queries/bq_tablero/bloques).
Cada archivo tiene arriba la explicación del bloque (qué resuelve, de qué tablas lee, qué CTEs deja, reglas)
y abajo su parte del SQL. `build.py` los junta en `bq_tablero.sql`.

> Los bloques **no se pueden correr sueltos**: cada uno usa CTEs de los anteriores. Para probar uno, se corre la query
> completa con un `SELECT * FROM <cte>` al final en vez del bloque 15.

| # | Bloque | Qué resuelve | Deja |
| --- | --- | --- | --- |
| 01 | [Base: Universo Waves](../queries/bq_tablero/bloques/01_base_universo_waves.sql) | Quién entra: activos hoy + base inicial de cada wave, activo / inactivo | `base`, `estado_target` |
| 02 | [MKT: Braze, Appcues, WhatsApp](../queries/bq_tablero/bloques/02_mkt_braze_appcues_whatsapp.sql) | Pasos 01 (contactado) y 02 (abrió), mail del site | `comms`, `site_mkt` |
| 03 | [Hitos: formulario, CareTrack, cuenta, ML](../queries/bq_tablero/bloques/03_hitos_formulario_caretrack_cuenta_ml.sql) | Formulario viejo, estado de la cuenta, magic link, KYC, onboarding | `tracker_*`, `onboarding`, `caretrack` |
| 04 | [Site: sesiones, solicitudes, eventos](../queries/bq_tablero/bloques/04_site_sesiones_solicitudes_eventos.sql) | Pasos 03, 05, 06 desde el site | `site_por_billing`, `site_tablero_billing` |
| 05 | [Care site](../queries/bq_tablero/bloques/05_care_site.sql) | Análisis de Care del site (congelado) en un texto | `care_site_billing` |
| 06 | [Paso actual](../queries/bq_tablero/bloques/06_paso_actual.sql) | Decide en qué paso está cada billing | `funnel` |
| 07 | [Datos del partner](../queries/bq_tablero/bloques/07_datos_del_partner.sql) | Razón social, zona, equipo, órdenes, contacto | `contratos` |
| 08 | [Info adicional](../queries/bq_tablero/bloques/08_info_adicional.sql) | dim_accounts, emails duplicados | `wallet_dim`, `duplicated_emails` |
| 09 | [Menú y AM asignado](../queries/bq_tablero/bloques/09_menu_y_am_asignado.sql) | Menú compartido, AM de cada billing | `menu_billing`, `am_competencia` |
| 10 | [Tabla por billing](../queries/bq_tablero/bloques/10_tabla_por_billing.sql) | Une 01-09 en una fila por billing | `tablero`, `tab_cuit` |
| 11 | [Cuenta, wallet, RL, MKT, KYC](../queries/bq_tablero/bloques/11_cuenta_wallet_rl_mkt_kyc.sql) | Columnas `ec_`, `wda_`, `dg_`, `ms_`, `dw_`, `ok_` | `l_*` |
| 12 | [PENDING y contacto de Care](../queries/bq_tablero/bloques/12_pending_y_contacto_care.sql) | Columnas `cp_`, `cc_` | `l_casos`, `l_contacto_care` |
| 13 | [AMs: contacto y equipo](../queries/bq_tablero/bloques/13_ams_contacto_y_equipo.sql) | `sp_estado`, `sp_equipo`, `sp_partners` | `l_sales`, `l_sales_estado` |
| 14 | [Hero Care](../queries/bq_tablero/bloques/14_hero_care.sql) | Casos de Care con sus instancias, CR4 y last_status → `hc_casos` | `l_hero` |
| 15 | [Select final](../queries/bq_tablero/bloques/15_select_final.sql) | `tablero` + columnas con prefijo, por billing | — |

### Prefijos de columnas

El Code.gs separa las columnas por prefijo (`TABLA_COLS` y `TABLA_JSON` en Code.gs). Se pueden agregar columnas; no renombrar estas.

| Prefijo | Tema | Bloque |
| --- | --- | --- |
| `ec_` | Estado de la cuenta y magic link | 11 |
| `wda_` | Wallet creada | 11 |
| `dg_` | Diagnóstico del representante legal | 11 |
| `ms_` | Mail de MKT del site | 11 |
| `dw_` | Wave en digital_account | 11 |
| `ok_` | Onboarding y KYC | 11 |
| `cp_` | Casos PENDING de Wibond | 12 |
| `cc_` | Contacto de Care | 12 |
| `sp_estado`, `sp_equipo`, `sp_cant_partners`, `sp_partners` (JSON) | Contacto de AMs | 13 |
| `hc_casos` (JSON) | Casos de Hero Care | 14 |

## bq_site

Mezcla dos tipos de fila (columna `tipo`): `sesion` y `solicitud`. Pasos: eventos sin repetidos → última versión de cada
sesión y solicitud → origen (canal de MKT previo al inicio) → resumen por sesión (paso máximo, días entre pasos, errores en JSON,
abandono). Explicación completa arriba del archivo.

## bq_totales

Tres consultas unidas con `UNION ALL` (columna `tipo`): `flow` (wallets PJ por flow, también NEWBIE / WINBACK),
`wave` (grand total por wave) y `waves_target` (base inicial: ids de a 3.000 por fila). Explicación arriba del archivo.
