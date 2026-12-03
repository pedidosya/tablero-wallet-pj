# Tablero Seguimiento Wallet PJ

Tablero que junta en un solo lugar, **billing por billing**, en qué paso del onboarding de la Wallet PJ está cada cuenta:
MKT → site → Care → magic link → KYC → wallet creada. También manda un resumen diario a Slack.

Todo sale de **3 tablas conectadas a BigQuery** dentro de un Google Sheet (el *sheet fuente*). Un Apps Script las lee,
aplica las reglas de negocio y sirve la página.

## Esquema

```mermaid
flowchart LR
  subgraph Fuentes
    P["Tablas productivas de BigQuery<br/>dim_accounts · onboarding_live · Hero Care<br/>Braze · Appcues · WhatsApp · stream de cuentas"]
    M["Planillas manuales<br/>AMs · Casos a revisar · Contacto Care<br/>Care site · Site (sesiones, eventos, solicitudes)"]
  end
  M --> C["Sheet de carga<br/>una solapa por planilla<br/>cuenta de servicio"]
  C --> R["BigQuery<br/>raw_digital_account (7 tablas)"]
  P --> Q
  R --> Q["3 queries<br/>queries/"]
  Q --> S["Sheet fuente<br/>bq_tablero · bq_site · bq_totales<br/>+ planes a mano"]
  S --> G["Code.gs (la cocina)<br/>lee las tablas cada hora<br/>calcula paso, Care, alertas"]
  G --> H["Index.html (el salón)<br/>tablero web"]
  G --> K["Slack L a V 9 h"]
  G --> S
```

- **Billing:** cuenta de facturación de un partner (`billing_id`). Es la unidad del tablero: una fila por billing.
- **Wave:** grupo de billings al que se le ofrece la wallet (Wave X, Wave 5, Bulk Setup...).
- **Paso:** en qué punto del funnel está el billing, del 00 (no contactado) al 18 (wallet creada).
- **Activo / inactivo:** activo = hoy sigue en una wave PJ; inactivo = estuvo en la base inicial y hoy no.

## Qué hay en este repo

```
README.md                  ← este archivo
docs/
  arquitectura.md          ← de dónde sale cada dato: fuentes, planillas manuales, sheet de carga, sheet fuente
  queries.md               ← cómo se arman las 3 queries
  reglas.md                ← reglas de negocio: pasos, Care (Hero, CR4), alertas, Slack
  apps-script.md           ← qué hace el Code.gs y el Index.html, activadores, configuración
  operacion.md             ← operación diaria, cómo hacer un cambio, qué hacer si algo falla
CHANGELOG.md               ← últimos cambios
queries/
  bq_tablero/
    README.md              ← cómo editar las partes y volver a armar la query
    partes/                ← la query del tablero en 5 partes, cada una explicada
      1_lista_de_billings.sql
      2_fechas_de_cada_paso.sql
      3_paso_actual.sql
      4_fila_por_billing.sql
      5_datos_de_contexto.sql
    probar/parte_1..4.sql  ← queries que se pueden correr para ver qué deja cada parte (GENERADAS)
    build.py               ← junta las partes en bq_tablero.sql y genera probar/
    bq_tablero.sql         ← la query completa (GENERADA: es la que se pega en el sheet)
  bq_site.sql              ← query de la solapa bq_site
  bq_totales.sql           ← query de la solapa bq_totales
  consultas/               ← queries sueltas para revisar datos (no alimentan el tablero)
    elegibilidad_detalle.sql   ← cada billing PJ con sus locales, el estado de cada uno y si es elegible
    elegibilidad_resumen.sql   ← cuántos billings elegibles / no elegibles por wave y con qué estados
apps-script/
  README.md                ← cómo se publica
  Code.gs                  ← la cocina
  Index.html               ← el salón
```

## Links

| Qué | Dónde |
| --- | --- |
| Sheet fuente (3 tablas + planes) | https://docs.google.com/spreadsheets/d/1ws0XdAIfZwegEJ0yqu09Jmp-Wlo2w3kMSFxS4LV7DQI/edit |
| Sheet de carga (planillas manuales → BigQuery) | https://docs.google.com/spreadsheets/d/1fwb10YgbZ8i0QnU9oNI_Jzvf74JSdYe8Aip2yzS_8v0/edit |
| Sheet de AMs | `1-YplvtR0BBG5LWTk2Busbf2KOhDvDfq9cIgUSUS5_lw` |
| Tablero (app web) | ver `CONFIG.SLACK.TABLERO_URL` en `apps-script/Code.gs` |

## Cómo hacer un cambio (resumen)

| Qué cambia | Dónde se toca | Cómo se aplica |
| --- | --- | --- |
| Un dato o cómo se calcula | `queries/` (en bq_tablero, la parte que corresponda + `python3 build.py`) | Pegar la query en la tabla del sheet fuente: clic en la tabla → Editar la conexión |
| Una regla (paso, alerta, umbral) | `apps-script/Code.gs` | Pegar en el editor de Apps Script y correr `actualizarBillings` |
| Algo visual | `apps-script/Index.html` | Pegar y publicar una nueva versión |
| Una planilla manual | La planilla y su solapa en el sheet de carga | Sin cambiar encabezados ni tipos de dato |

Detalle en [docs/operacion.md](docs/operacion.md).
