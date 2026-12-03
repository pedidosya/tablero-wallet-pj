# Cómo se arman las queries

Hay 3 queries, una por tabla del sheet fuente. Las tres están en [`queries/`](../queries).

| Query | Una fila por | Archivo |
| --- | --- | --- |
| `bq_tablero` | billing | [`queries/bq_tablero/bq_tablero.sql`](../queries/bq_tablero/bq_tablero.sql) (generada desde 5 partes) |
| `bq_site` | sesión o solicitud del site | [`queries/bq_site.sql`](../queries/bq_site.sql) |
| `bq_totales` | flow, wave o grupo de billings | [`queries/bq_totales.sql`](../queries/bq_totales.sql) |

## bq_tablero, parte por parte

Es la más larga (~1.900 líneas de SQL). Es **una sola query** con muchos `WITH` (CTEs): cada parte resuelve un tema
y deja resultados que usan las siguientes. Al final todo queda en una fila por billing.

Está partida en 5 archivos en [`queries/bq_tablero/partes/`](../queries/bq_tablero/partes). Cada uno tiene arriba
la explicación de la parte y, dentro, una explicación por sección (qué resuelve, de qué tablas lee, qué CTEs deja, reglas).
`build.py` las junta en `bq_tablero.sql` y además genera [`probar/`](../queries/bq_tablero/probar): una query por parte
que **sí se puede correr** en BigQuery para ver qué deja esa parte.

| Parte | Qué hace | Secciones | Deja | Probar |
| --- | --- | --- | --- | --- |
| [1 · La lista de billings](../queries/bq_tablero/partes/1_lista_de_billings.sql) | Define quién entra: activos hoy + base inicial de cada wave, activo / inactivo | — | `base` | `probar/parte_1.sql` |
| [2 · Las fechas de cada paso](../queries/bq_tablero/partes/2_fechas_de_cada_paso.sql) | Busca cuándo pasó cada billing por cada etapa, una fuente por etapa | 2a MKT · 2b formulario, cuenta, ML, KYC, CareTrack · 2c site · 2d Care site | `comms`, `onboarding`, `site_por_billing`, `care_site_billing`... | `probar/parte_2.sql` |
| [3 · El paso actual](../queries/bq_tablero/partes/3_paso_actual.sql) | Decide en qué paso está cada billing y desde cuándo | — | `funnel` | `probar/parte_3.sql` |
| [4 · La fila por billing](../queries/bq_tablero/partes/4_fila_por_billing.sql) | Suma los datos del partner (incluye `no_elegible`) y une todo en una fila por billing | 4a datos del partner · 4b info adicional · 4c menú y AM · 4d unión | `tablero`, `tab_cuit` | `probar/parte_4.sql` |
| [5 · Datos de contexto y resultado](../queries/bq_tablero/partes/5_datos_de_contexto.sql) | Agrega las columnas con prefijo y arma el resultado final | 5a cuenta, wallet, RL, MKT, KYC · 5b PENDING y contacto Care · 5c AMs · 5d Hero Care · 5e select final | bq_tablero completa | `bq_tablero.sql` |

### Prefijos de columnas

El Code.gs separa las columnas por prefijo (`TABLA_COLS` y `TABLA_JSON` en Code.gs). Se pueden agregar columnas; no renombrar estas.

| Prefijo | Tema | Parte |
| --- | --- | --- |
| `ec_` | Estado de la cuenta y magic link | 5a |
| `wda_` | Wallet creada | 5a |
| `dg_` | Diagnóstico del representante legal | 5a |
| `ms_` | Mail de MKT del site | 5a |
| `dw_` | Wave en digital_account | 5a |
| `ok_` | Onboarding y KYC | 5a |
| `cp_` | Casos PENDING de Wibond | 5b |
| `cc_` | Contacto de Care | 5b |
| `sp_estado`, `sp_equipo`, `sp_cant_partners`, `sp_partners` (JSON) | Contacto de AMs | 5c |
| `hc_casos` (JSON) | Casos de Hero Care | 5d |

## bq_site

Mezcla dos tipos de fila (columna `tipo`): `sesion` y `solicitud`. Pasos: eventos sin repetidos → última versión de cada
sesión y solicitud → origen (canal de MKT previo al inicio) → resumen por sesión (paso máximo, días entre pasos, errores en JSON,
abandono). Explicación completa arriba del archivo.

## bq_totales

Tres consultas unidas con `UNION ALL` (columna `tipo`): `flow` (wallets PJ por flow, también NEWBIE / WINBACK),
`wave` (grand total por wave) y `waves_target` (base inicial: ids de a 3.000 por fila). Explicación arriba del archivo.
