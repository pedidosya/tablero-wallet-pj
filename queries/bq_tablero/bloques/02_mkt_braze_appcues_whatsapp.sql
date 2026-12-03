-- BLOQUE 02 · MKT: BRAZE, APPCUES, WHATSAPP (pasos 01 y 02)
--
-- QUÉ RESUELVE
--   Para cada billing: cuándo le llegó la primera comunicación de MKT (paso 01 · contactado) y cuándo la abrió (paso 02).
--   También el mail de MKT del nuevo site (canvas 121126_PY_AR_PW_pj_newforms), que cuenta como contacto del site.
--
-- DE DÓNDE LEE
--   - peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email           → mails: envío, apertura, clic (Braze).
--   - peya-data-origins-pro.cl_sales_revenue.appcues_flow_started                 → banner del Vendor Portal (Appcues).
--   - peya-data-origins-pro.cl_vendor_portal.vp_users                             → a qué partner corresponde el usuario de Appcues.
--   - peya-data-origins-pro.cl_food.twilio_messages                               → WhatsApp (Twilio).
--   - peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra → WhatsApp (bot Medra).
--   - peya-bi-tools-pro.il_core.dim_partner                                       → partner → billing.
--
-- CTEs QUE DEJA
--   partner_info, vp, base_partners → cruce partner / usuario / billing.
--   templates_email, templates_wab, templates_medra, templates_appcues → qué campañas son de Wallet PJ.
--   touchpoints  → todos los toques de MKT, uno por fila (canal, fecha, si abrió).
--   detalle      → resumen por partner.
--   comms        → por billing: primer envío y primera apertura (pasos 01 y 02).
--   site_mkt     → por billing: mail del nuevo site, envío y apertura.
--
-- REGLAS CLAVE
--   - Cuenta cualquier evento de las campañas PJ, menos rebotes y bajas.
--   - El mail del site cuenta como 01 (contactado) y, si lo abrió, como 02.
-- --------------------------------------------------------------------------------------
-- >>> SQL
-- =====================================================================================
-- 2. COMUNICACIONES DE MARKETING
-- =====================================================================================
partner_info AS (
  SELECT
    dp.partner_id,
    CAST(dp.billingInfo.billing_info_id AS STRING) AS billing_id
  FROM `peya-bi-tools-pro.il_core.dim_partner` AS dp
  WHERE dp.billingInfo.billing_info_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY dp.partner_id ORDER BY dp.is_active DESC) = 1
),

vp AS (
  SELECT v.vendor_id, user_id
  FROM `peya-data-origins-pro.cl_vendor_portal.vp_users`,
  UNNEST(vendors) v
  WHERE v.role IN ('ADMIN', 'FINANCE')
),

base_partners AS (
  SELECT DISTINCT b.billing_id, pi.partner_id
  FROM base b
  INNER JOIN partner_info pi ON pi.billing_id = b.billing_id
),

templates_email AS (
  SELECT DISTINCT CONCAT(canvas_name, '-', canvas_step_name) AS template_name
  FROM `peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email` t
  INNER JOIN base b
    ON REGEXP_REPLACE(t.external_user_id, r'^(DA-|BI-|PJ-)', '') = b.billing_id
  WHERE canvas_name LIKE '%PJ%'
    AND event_type IN ('email_delivered', 'email_open', 'email_click')
    AND DATE(event_received) >= '2026-08-01'
),

templates_wab AS (
  SELECT DISTINCT tw.tag_template AS template_name
  FROM `peya-data-origins-pro.cl_food.twilio_messages` tw
  INNER JOIN base_partners bp ON tw.partner_id = bp.partner_id
  WHERE tw.messageStatus IN ('DELIVERED', 'READ')
    AND tw.tag_template LIKE '%PJ%'
    AND DATE(messageTimestamp) >= '2026-08-01'
),

templates_medra AS (
  SELECT DISTINCT
    CAST(fecha_de_la_campana AS DATE) AS fecha_campana,
    tratamiento
  FROM `peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra` m
  INNER JOIN base_partners bp
    ON CAST(m.Partner_ID AS STRING) = CAST(bp.partner_id AS STRING)
  WHERE method = 'outbound'
    AND conversacion NOT LIKE '%[supervisor]%'
    AND UPPER(tratamiento) LIKE '%WALLET%'
    AND status_mensaje NOT IN ('failed')
    AND CAST(fecha_de_la_campana AS DATE) >= '2026-08-01'
),

templates_appcues AS (
  SELECT DISTINCT fs.attributes.flowName AS template_name
  FROM `peya-data-origins-pro.cl_sales_revenue.appcues_flow_started` fs
  INNER JOIN vp ON fs.user_id = vp.user_id
  INNER JOIN base_partners bp ON CAST(vp.vendor_id AS INT64) = bp.partner_id
  WHERE fs.attributes.flowName LIKE '%PJ%'
    AND DATE(timestamp) >= '2026-08-01'
),

touchpoints AS (
  SELECT
    REGEXP_REPLACE(t.external_user_id, r'^(DA-|BI-|PJ-)', '') AS billing_id,
    'EMAIL' AS canal,
    CONCAT(t.canvas_name, '-', t.canvas_step_name) AS pieza,
    CASE t.event_type
      WHEN 'email_delivered' THEN 'RECIBIDA'
      WHEN 'email_open'      THEN 'ABIERTA'
      WHEN 'email_click'     THEN 'CLICKEADA'
    END AS accion,
    DATE(t.event_received) AS dia,
    MIN(t.event_received) AS ts
  FROM `peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email` t
  INNER JOIN templates_email te
    ON CONCAT(t.canvas_name, '-', t.canvas_step_name) = te.template_name
  WHERE t.event_type IN ('email_delivered', 'email_open', 'email_click')
    AND DATE(t.event_received) >= '2026-08-01'
  GROUP BY 1, 2, 3, 4, 5

  UNION ALL

  SELECT
    pi.billing_id,
    'WAB_FINTECH',
    tw.tag_template,
    IF(tw.messageStatus = 'READ', 'ABIERTA', 'RECIBIDA'),
    DATE(tw.messageTimestamp),
    MIN(tw.messageTimestamp)
  FROM `peya-data-origins-pro.cl_food.twilio_messages` tw
  INNER JOIN templates_wab tt ON tw.tag_template = tt.template_name
  INNER JOIN partner_info pi ON tw.partner_id = pi.partner_id
  WHERE tw.messageStatus IN ('DELIVERED', 'READ')
    AND DATE(tw.messageTimestamp) >= '2026-08-01'
  GROUP BY 1, 2, 3, 4, 5

  UNION ALL

  SELECT
    pi.billing_id,
    'WAB_MEDRA',
    CONCAT('Medra - ', m.tratamiento),
    'RECIBIDA',
    CAST(m.fecha_de_la_campana AS DATE),
    COALESCE(
      MIN(SAFE_CAST(REGEXP_EXTRACT(m.conversacion,
          r'(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) - \[user\]') AS TIMESTAMP)),
      MIN(TIMESTAMP(CAST(m.fecha_de_la_campana AS DATE)))
    )
  FROM `peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra` m
  INNER JOIN templates_medra tm
    ON CAST(m.fecha_de_la_campana AS DATE) = tm.fecha_campana
    AND m.tratamiento = tm.tratamiento
  INNER JOIN partner_info pi
    ON CAST(m.Partner_ID AS STRING) = CAST(pi.partner_id AS STRING)
  WHERE m.method = 'outbound'
    AND m.conversacion NOT LIKE '%[supervisor]%'
    AND m.status_mensaje NOT IN ('failed')
  GROUP BY 1, 2, 3, 4, 5

  UNION ALL

  SELECT
    pi.billing_id,
    'APPCUES',
    fs.attributes.flowName,
    'RECIBIDA',
    DATE(fs.timestamp),
    MIN(fs.timestamp)
  FROM `peya-data-origins-pro.cl_sales_revenue.appcues_flow_started` fs
  INNER JOIN templates_appcues ta ON fs.attributes.flowName = ta.template_name
  INNER JOIN vp ON fs.user_id = vp.user_id
  INNER JOIN partner_info pi ON CAST(vp.vendor_id AS INT64) = pi.partner_id
  WHERE DATE(fs.timestamp) >= '2026-08-01'
  GROUP BY 1, 2, 3, 4, 5
),

detalle AS (
  SELECT
    tp.billing_id,
    tp.canal,
    tp.pieza,
    MIN(tp.ts) AS primer_envio,
    MAX(tp.ts) AS ultimo_envio,
    MIN(IF(tp.accion = 'ABIERTA',   tp.ts, NULL)) AS primera_apertura,
    MIN(IF(tp.accion = 'CLICKEADA', tp.ts, NULL)) AS primer_click,
    MAX(IF(tp.accion IN ('ABIERTA', 'CLICKEADA'), tp.ts, NULL)) AS ultima_interaccion
  FROM touchpoints tp
  INNER JOIN base b ON b.billing_id = tp.billing_id
  GROUP BY 1, 2, 3
),

comms AS (
  SELECT
    billing_id,
    MIN(primer_envio) AS primer_contacto,
    MAX(ultimo_envio) AS ultimo_contacto,
    MAX(ultima_interaccion) AS ultima_interaccion,

    DATE(MIN(IF(canal = 'EMAIL',         primer_envio,     NULL))) AS email_fecha_envio,
    DATE(MIN(IF(canal = 'EMAIL',         primera_apertura, NULL))) AS email_fecha_apertura,
    DATE(MIN(IF(canal = 'EMAIL',         primer_click,     NULL))) AS email_fecha_click,
    DATE(MIN(IF(canal = 'WAB_FINTECH',   primer_envio,     NULL))) AS wab_fecha_envio,
    DATE(MIN(IF(canal = 'WAB_FINTECH',   primera_apertura, NULL))) AS wab_fecha_lectura,
    DATE(MIN(IF(canal = 'WAB_MEDRA',     primer_envio,     NULL))) AS medra_fecha_envio,
    DATE(MIN(IF(canal = 'APPCUES',       primer_envio,     NULL))) AS appcues_fecha_vista
  FROM detalle
  GROUP BY billing_id
),

-- Campaña de MKT del site (mails a los que tenían que hacer el site, ej.: form con errores)
-- Mail de MKT del nuevo site (canvas 121126_PY_AR_PW_pj_newforms): a quién se le comunicó el site y si lo abrió.
-- Es el contacto de MKT del site: cuenta como 01 (contactado) y, si lo abrió, como 02 (abrió comunicación).
site_mkt AS (
  -- Comunicaciones de MKT del nuevo site desde el 12/11 (misma lógica que la query de MKT):
  -- mails de Braze (canvas con newform / wave_x / pj) y flows de Appcues en el Vendor Portal (wave_x / newform / wallet_pj / wave_pj).
  -- envio = primer contacto (mail entregado o flow visto) · apertura = primera vez que la vio (abrió el mail, clic o flow visto)
  WITH vp_users_mapped AS (
    SELECT DISTINCT SAFE_CAST(v.vendor_id AS INT64) AS partner_id, vp.user_id
    FROM `peya-data-origins-pro.cl_vendor_portal.vp_users` vp, UNNEST(vendors) v
    WHERE SAFE_CAST(v.vendor_id AS INT64) IS NOT NULL
  ),
  partner_info AS (
    SELECT SAFE_CAST(billingInfo.billing_info_id AS INT64) AS billing_id, partner_id
    FROM `peya-bi-tools-pro.il_core.dim_partner`
    WHERE country.country_id = 3
    GROUP BY 1, 2
  ),
  mkt_comms AS (
    SELECT CAST(dp.billing_id AS STRING) AS billing_id, fs.timestamp AS ts, 'flow_seen' AS tipo
    FROM `peya-data-origins-pro.cl_sales_revenue.appcues_flow_started` fs
    INNER JOIN vp_users_mapped vp ON fs.user_id = vp.user_id
    INNER JOIN partner_info dp ON vp.partner_id = dp.partner_id
    WHERE DATE(fs.timestamp) >= '2026-11-12'
      AND (LOWER(fs.attributes.flowName) LIKE '%wave_x%' OR LOWER(fs.attributes.flowName) LIKE '%newform%'
        OR LOWER(fs.attributes.flowName) LIKE '%wallet_pj%' OR LOWER(fs.attributes.flowName) LIKE '%wave_pj%')
    UNION ALL
    SELECT REGEXP_REPLACE(t.external_user_id, r'^(DA-|BI-|PJ-)', ''), t.event_received, t.event_type
    FROM `peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email` t
    WHERE DATE(t.event_received) >= '2026-11-12'
      AND (LOWER(t.canvas_name) LIKE '%newform%' OR LOWER(t.canvas_name) LIKE '%wave_x%' OR LOWER(t.canvas_name) LIKE '%pj%')
  )
  SELECT
    billing_id,
    MIN(IF(tipo IN ('email_delivery', 'email_delivered', 'email_send', 'email_open', 'email_click', 'flow_seen'), ts, NULL)) AS site_mkt_envio_ts,
    MIN(IF(tipo IN ('email_open', 'email_click', 'flow_seen'), ts, NULL)) AS site_mkt_apertura_ts,
    MAX(IF(tipo IN ('email_open', 'email_click', 'flow_seen'), ts, NULL)) AS site_mkt_ultima_apertura_ts
  FROM mkt_comms
  WHERE billing_id IS NOT NULL AND billing_id != ''
  GROUP BY 1
),
