-- BLOQUE 14 · HERO CARE (fuente principal de Care hoy)
--
-- QUÉ RESUELVE
--   Los casos de Care de cada billing, con los hitos de cada instancia, el CR4 y el last_status. Va como JSON en hc_casos.
--   Es la misma lógica que la query de Care (Hero), resumida.
--
-- DE DÓNDE LEE
--   - peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions → interacciones del caso (cola, inicio, duración).
--   - peya-delivery-and-support.automated_tables_reports.ops_contacts           → el caso: last_status, CR4, partner.
--   - peya-delivery-and-support.automated_tables_reports.wallet_existing_pj     → Resultado_Global y motivos de rechazo.
--   - peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail + peya-bi-tools-pro.il_core.dim_partner → partner → billing / CUIT.
--
-- INSTANCIAS (por cola)
--   Análisis / PDF   : VS-email-spa-AR-wallet-pj                       → ini_analisis, fin_pdf
--   Screening        : VS-case-inbox-spa-AR-screening-pj               → ini_scr, fin_scr
--   Carga de docs    : VS-case-inbox-spa-ALL-wallet-pj-carga-documentos,
--                      VS-internal-spa-AR-wallet-pj-carga-documentos   → ini_docs, fin_docs
--   Inicio = primera interacción en la cola. Fin = fin de la última interacción en la cola.
--
-- REGLAS CLAVE
--   - Caso en gestión (last_status distinto de CLOSED / RESOLVED): la instancia en la que está ahora
--     (la cola de su última interacción, por orden_secuencia) NO tiene fecha de fin.
--   - Se cruza dos veces y se une: por CUIT (tab_cuit) y por billing_id (tablero).
--   - Se excluyen la cola proactiva y los CR4 de test. Casos desde el 18/11/2026.
--   - El Code.gs decide el estado con CR4 + last_status (ver docs/reglas.md).
--
-- CTEs QUE DEJA
--   l_hero → hc_casos (JSON, un elemento por caso).
-- --------------------------------------------------------------------------------------
-- >>> SQL
-- hero (columna hc_casos: JSON, un elemento por fila; por billing o por CUIT)
l_hero AS (
  SELECT billing_id, TO_JSON_STRING(ARRAY_AGG(h)) AS j FROM (
    SELECT tc.billing_id, h FROM (WITH partners AS (
      SELECT DISTINCT pw.*, dp.partner_id
      FROM (
        SELECT DISTINCT da.day_date AS update_date, da.billing_id, dpi.rut AS CUIT, CAST(dpi.contract_number AS STRING) AS contrato
        FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail` AS da
        LEFT JOIN (SELECT DISTINCT billingInfo.rut AS rut, billingInfo.contract_number, billingInfo.billing_info_id FROM `peya-bi-tools-pro.il_core.dim_partner`) AS dpi
          ON dpi.billing_info_id = da.billing_id
        WHERE da.day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
      ) AS pw
      LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dp ON CAST(pw.contrato AS STRING) = CAST(dp.billingInfo.contract_number AS STRING)
    ),
    partners_dedup AS (
      SELECT partner_id, CUIT, billing_id FROM partners WHERE partner_id IS NOT NULL
      QUALIFY ROW_NUMBER() OVER (PARTITION BY partner_id ORDER BY update_date DESC) = 1
    ),
    contactos AS (
      SELECT DISTINCT i.case_id, i.case_created_at_mvd, oc.l_resol_at_Mvd, oc.closed_at_Mvd, i.queue_name, oc.case_status AS last_status, oc.CR4,
        i.int_created_at_mvd, i.orden_secuencia,
        DATETIME_ADD(i.int_created_at_mvd, INTERVAL CAST(COALESCE(i.tiempo_en_seg, 0) AS INT64) SECOND) AS int_ended_at_mvd,
        oc.visitor_id, oc.billing_id, oc.CUIT
      FROM `peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions` AS i
      INNER JOIN (
        SELECT o.contact_id, o.l_resol_at_Mvd, o.closed_at_Mvd, o.case_status, o.visitor_id, o.CR4,
          COALESCE(p.billing_id, dm.billingInfo.billing_info_id) AS billing_id, COALESCE(p.CUIT, dm.billingInfo.rut) AS CUIT
        FROM `peya-delivery-and-support.automated_tables_reports.ops_contacts` AS o
        LEFT JOIN partners_dedup AS p ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(p.partner_id AS STRING)
        LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dm ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(dm.partner_id AS STRING)
        WHERE o.created_date_Mvd >= "2026-11-18" AND o.lob = "PI30-PI Wallet PJ" AND COALESCE(o.CR4, '') NOT LIKE "%test%"
      ) AS oc ON oc.contact_id = i.case_id
      WHERE i.lob = 'PI30-PI Wallet PJ' AND i.case_created_date_mvd >= "2026-11-18" AND i.queue_name != 'VS-internal-spa-AR-wallet-pj-proactivo'
    ),
    casos AS (
      SELECT c.case_id,
        MIN(c.case_created_at_mvd) AS creado,
        MAX(COALESCE(c.l_resol_at_Mvd, c.closed_at_Mvd)) AS resuelto,
        MIN(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_created_at_mvd, NULL)) AS ini_analisis,
        -- caso en gestión: la instancia en la que está todavía no tiene fin
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-email-spa-AR-wallet-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_ended_at_mvd, NULL)) END AS fin_pdf,
        MIN(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_created_at_mvd, NULL)) AS ini_scr,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-case-inbox-spa-AR-screening-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_ended_at_mvd, NULL)) END AS fin_scr,
        MIN(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_created_at_mvd, NULL)) AS ini_docs,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos') THEN NULL
          ELSE MAX(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_ended_at_mvd, NULL)) END AS fin_docs,
        ANY_VALUE(c.last_status) AS last_status, ANY_VALUE(c.CR4) AS cr4, ANY_VALUE(c.billing_id) AS billing_id,
        ANY_VALUE(COALESCE(c.CUIT, SAFE_CAST(e.CUIT_Validado AS STRING))) AS cuit,
        ANY_VALUE(e.Resultado_Global) AS resultado, ANY_VALUE(e.Motivos_de_Rechazo) AS motivos
      FROM contactos AS c
      LEFT JOIN (
        SELECT DISTINCT TRIM(ticket_id) AS ticket_id, Fecha_y_Hora, CUIT_Validado, Resultado_Global, Motivos_de_Rechazo
        FROM `peya-delivery-and-support.automated_tables_reports.wallet_existing_pj`
        QUALIFY ROW_NUMBER() OVER (PARTITION BY TRIM(ticket_id) ORDER BY Fecha_y_Hora ASC) = 1
      ) AS e ON c.case_id = e.ticket_id
      GROUP BY c.case_id
    )
    SELECT CAST(case_id AS STRING) AS ticket, CAST(billing_id AS STRING) AS billing_id, REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS cuit,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', creado) AS creado, FORMAT_DATETIME('%Y-%m-%d %H:%M', resuelto) AS resuelto,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_analisis) AS ini_analisis, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_pdf) AS fin_pdf,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_scr) AS ini_scr, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_scr) AS fin_scr,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_docs) AS ini_docs, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_docs) AS fin_docs,
      last_status, cr4, resultado, motivos
    FROM casos
    ) h JOIN tab_cuit tc ON tc.cuit = REGEXP_REPLACE(CAST(h.cuit AS STRING), r'[^0-9]', '')
    UNION ALL
    SELECT tb.billing_id, h FROM (WITH partners AS (
      SELECT DISTINCT pw.*, dp.partner_id
      FROM (
        SELECT DISTINCT da.day_date AS update_date, da.billing_id, dpi.rut AS CUIT, CAST(dpi.contract_number AS STRING) AS contrato
        FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail` AS da
        LEFT JOIN (SELECT DISTINCT billingInfo.rut AS rut, billingInfo.contract_number, billingInfo.billing_info_id FROM `peya-bi-tools-pro.il_core.dim_partner`) AS dpi
          ON dpi.billing_info_id = da.billing_id
        WHERE da.day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
      ) AS pw
      LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dp ON CAST(pw.contrato AS STRING) = CAST(dp.billingInfo.contract_number AS STRING)
    ),
    partners_dedup AS (
      SELECT partner_id, CUIT, billing_id FROM partners WHERE partner_id IS NOT NULL
      QUALIFY ROW_NUMBER() OVER (PARTITION BY partner_id ORDER BY update_date DESC) = 1
    ),
    contactos AS (
      SELECT DISTINCT i.case_id, i.case_created_at_mvd, oc.l_resol_at_Mvd, oc.closed_at_Mvd, i.queue_name, oc.case_status AS last_status, oc.CR4,
        i.int_created_at_mvd, i.orden_secuencia,
        DATETIME_ADD(i.int_created_at_mvd, INTERVAL CAST(COALESCE(i.tiempo_en_seg, 0) AS INT64) SECOND) AS int_ended_at_mvd,
        oc.visitor_id, oc.billing_id, oc.CUIT
      FROM `peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions` AS i
      INNER JOIN (
        SELECT o.contact_id, o.l_resol_at_Mvd, o.closed_at_Mvd, o.case_status, o.visitor_id, o.CR4,
          COALESCE(p.billing_id, dm.billingInfo.billing_info_id) AS billing_id, COALESCE(p.CUIT, dm.billingInfo.rut) AS CUIT
        FROM `peya-delivery-and-support.automated_tables_reports.ops_contacts` AS o
        LEFT JOIN partners_dedup AS p ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(p.partner_id AS STRING)
        LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dm ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(dm.partner_id AS STRING)
        WHERE o.created_date_Mvd >= "2026-11-18" AND o.lob = "PI30-PI Wallet PJ" AND COALESCE(o.CR4, '') NOT LIKE "%test%"
      ) AS oc ON oc.contact_id = i.case_id
      WHERE i.lob = 'PI30-PI Wallet PJ' AND i.case_created_date_mvd >= "2026-11-18" AND i.queue_name != 'VS-internal-spa-AR-wallet-pj-proactivo'
    ),
    casos AS (
      SELECT c.case_id,
        MIN(c.case_created_at_mvd) AS creado,
        MAX(COALESCE(c.l_resol_at_Mvd, c.closed_at_Mvd)) AS resuelto,
        MIN(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_created_at_mvd, NULL)) AS ini_analisis,
        -- caso en gestión: la instancia en la que está todavía no tiene fin
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-email-spa-AR-wallet-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_ended_at_mvd, NULL)) END AS fin_pdf,
        MIN(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_created_at_mvd, NULL)) AS ini_scr,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-case-inbox-spa-AR-screening-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_ended_at_mvd, NULL)) END AS fin_scr,
        MIN(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_created_at_mvd, NULL)) AS ini_docs,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos') THEN NULL
          ELSE MAX(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_ended_at_mvd, NULL)) END AS fin_docs,
        ANY_VALUE(c.last_status) AS last_status, ANY_VALUE(c.CR4) AS cr4, ANY_VALUE(c.billing_id) AS billing_id,
        ANY_VALUE(COALESCE(c.CUIT, SAFE_CAST(e.CUIT_Validado AS STRING))) AS cuit,
        ANY_VALUE(e.Resultado_Global) AS resultado, ANY_VALUE(e.Motivos_de_Rechazo) AS motivos
      FROM contactos AS c
      LEFT JOIN (
        SELECT DISTINCT TRIM(ticket_id) AS ticket_id, Fecha_y_Hora, CUIT_Validado, Resultado_Global, Motivos_de_Rechazo
        FROM `peya-delivery-and-support.automated_tables_reports.wallet_existing_pj`
        QUALIFY ROW_NUMBER() OVER (PARTITION BY TRIM(ticket_id) ORDER BY Fecha_y_Hora ASC) = 1
      ) AS e ON c.case_id = e.ticket_id
      GROUP BY c.case_id
    )
    SELECT CAST(case_id AS STRING) AS ticket, CAST(billing_id AS STRING) AS billing_id, REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS cuit,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', creado) AS creado, FORMAT_DATETIME('%Y-%m-%d %H:%M', resuelto) AS resuelto,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_analisis) AS ini_analisis, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_pdf) AS fin_pdf,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_scr) AS ini_scr, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_scr) AS fin_scr,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_docs) AS ini_docs, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_docs) AS fin_docs,
      last_status, cr4, resultado, motivos
    FROM casos
    ) h JOIN tablero tb ON tb.billing_id = TRIM(CAST(h.billing_id AS STRING))
  ) GROUP BY 1
)
