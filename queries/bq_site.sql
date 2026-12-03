-- bq_site · alimenta la solapa Site web del tablero
--
-- UNA FILA POR: sesión del site (tipo = 'sesion') o solicitud enviada (tipo = 'solicitud').
--
-- DE DÓNDE LEE
--   cl_digital_account.pj_events, pj_sesiones, pj_tablero (salen de las planillas pj_*_raw)
--   cl_billing_2.account, il_core.dim_partner (CUIT → billing / partner)
--   Braze, Appcues (+ vp_users) y WhatsApp (twilio_messages): canal de MKT por el que llegó (origen)
--
-- PASOS
--   ev      → eventos del front sin repetidos (la tabla se recarga): paso, evento, regla, resultado. Solo producción.
--   tb      → última versión de cada solicitud.
--   se      → última versión de cada sesión (id de sesión, CUIT, paso, solicitud).
--   origen  → comunicación de MKT anterior al inicio de la sesión: por qué canal llegó.
--   resumen → por sesión: inicio, paso máximo, si se envió a Care, días entre pasos (d_1 a d_6) y errores (JSON).
--   abandono = la sesión tiene el evento SESSION_ABANDONED y no llegó al paso 6; abandono_paso = su último paso.
--
-- COLUMNAS: tipo, session_id, environment, inicio, paso_max, case_id, enviada_care, cuit, origen, origen_regla,
--           abandono, abandono_paso, d_1..d_6, errores, razon_social, estado, paso
-- Las sesiones que no pasaron el paso 1 no tienen CUIT: cuentan en el site pero no se asignan a un billing.
WITH
ev AS (
  SELECT * FROM (SELECT timestamp, session_id, case_id, step, event, result, rule_code, extra, environment FROM `peya-data-origins-pro.cl_digital_account.pj_events` WHERE UPPER(IFNULL(environment, '')) NOT IN ('TEST', 'DEV', 'QA', 'STAGING')
  )
  -- la tabla se recarga: sin repetidos
  WHERE TRUE
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(timestamp AS STRING), session_id, event, step, rule_code) = 1
),
tb AS (SELECT n_solicitud, estado, paso, cuit, razon_social_source FROM `peya-data-origins-pro.cl_digital_account.pj_tablero` WHERE n_solicitud IS NOT NULL QUALIFY ROW_NUMBER() OVER (PARTITION BY n_solicitud ORDER BY _ingested_at DESC) = 1
),
se AS (SELECT COALESCE(JSON_VALUE(borrador, '$.id'), CAST(codigo_hash AS STRING)) AS sesion, cuit, paso, n_solicitud FROM `peya-data-origins-pro.cl_digital_account.pj_sesiones` WHERE codigo_hash IS NOT NULL AND NULLIF(JSON_VALUE(borrador, '$.testCase'), '') IS NULL QUALIFY ROW_NUMBER() OVER (PARTITION BY codigo_hash ORDER BY _ingested_at DESC) = 1
),
origen AS (WITH ses AS (
      SELECT COALESCE(JSON_VALUE(borrador, '$.id'), CAST(codigo_hash AS STRING)) AS sid,   -- id de la sesión (columna Sesión)
        REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS cuit,
        COALESCE(SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(creada AS STRING)), 'America/Argentina/Buenos_Aires'),
                 SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(creada AS STRING)), 'America/Argentina/Buenos_Aires'),
                 SAFE_CAST(creada AS TIMESTAMP)) AS ts   -- creada viene en hora de Argentina
      FROM `peya-data-origins-pro.cl_digital_account.pj_sesiones`
      WHERE codigo_hash IS NOT NULL AND NULLIF(JSON_VALUE(borrador, '$.testCase'), '') IS NULL
      QUALIFY ROW_NUMBER() OVER (PARTITION BY codigo_hash ORDER BY _ingested_at DESC) = 1
    ),
    cb AS (
      SELECT DISTINCT REGEXP_REPLACE(CAST(company_number AS STRING), r'[^0-9]', '') AS cuit, CAST(billing_info_id AS STRING) AS billing_id
      FROM `peya-data-origins-pro.cl_billing_2.account`
      WHERE is_test = FALSE AND company_number IS NOT NULL
    ),
    pb AS (
      SELECT DISTINCT CAST(partner_id AS STRING) AS partner_id, CAST(billingInfo.billing_info_id AS STRING) AS billing_id
      FROM `peya-bi-tools-pro.il_core.dim_partner`
      WHERE country.country_id = 3 AND billingInfo.billing_info_id IS NOT NULL
    ),
    vp_map AS (   -- usuario del Vendor Portal -> partner (mismo armado que la query de MKT)
      SELECT DISTINCT CAST(v.vendor_id AS STRING) AS partner_id, vp.user_id
      FROM `peya-data-origins-pro.cl_vendor_portal.vp_users` vp, UNNEST(vp.vendors) v
      WHERE v.vendor_id IS NOT NULL
    ),
    toques AS (
      SELECT REGEXP_REPLACE(external_user_id, r'^(DA-|BI-|PJ-)', '') AS billing_id, event_received AS ts, 'Mail' AS canal
      FROM `peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email`
      WHERE DATE(event_received) >= '2026-11-12'
        AND (LOWER(canvas_name) LIKE '%newform%' OR LOWER(canvas_name) LIKE '%wave_x%' OR LOWER(canvas_name) LIKE '%pj%')
        AND event_type IN ('email_delivered', 'email_open', 'email_click')
      UNION ALL
      SELECT pb.billing_id, tw.messageTimestamp, 'WhatsApp'
      FROM `peya-data-origins-pro.cl_food.twilio_messages` tw
      JOIN pb ON pb.partner_id = CAST(tw.partner_id AS STRING)
      WHERE DATE(tw.messageTimestamp) >= '2026-11-12' AND tw.messageStatus IN ('DELIVERED', 'READ') AND tw.tag_template LIKE '%PJ%'
      UNION ALL
      SELECT pb.billing_id, fs.timestamp, 'Banner Appcues'
      FROM `peya-data-origins-pro.cl_sales_revenue.appcues_flow_started` fs
      JOIN vp_map vm ON vm.user_id = fs.user_id
      JOIN pb ON pb.partner_id = vm.partner_id
      WHERE DATE(fs.timestamp) >= '2026-11-12'
        AND REGEXP_CONTAINS(LOWER(fs.attributes.flowName), r'wave_x|newform|wallet_pj|wave_pj')
    ),
    ultimo AS (
      SELECT s.sid, ARRAY_AGG(t.canal ORDER BY t.ts DESC LIMIT 1)[SAFE_OFFSET(0)] AS canal
      FROM ses s
      JOIN cb ON cb.cuit = s.cuit
      JOIN toques t ON t.billing_id = cb.billing_id AND t.ts <= s.ts
      WHERE s.cuit != ''
      GROUP BY 1
    )
    SELECT s.sid,
      CASE
        WHEN u.canal IS NOT NULL THEN u.canal
        WHEN s.cuit = '' THEN 'Sin dato (sin CUIT)'
        ELSE 'Sin contacto de MKT antes'
      END AS canal,
      IF(u.canal IS NOT NULL, 'último contacto', '') AS regla
    FROM ses s
    LEFT JOIN ultimo u ON u.sid = s.sid
),
en_care AS (SELECT DISTINCT CAST(n_solicitud AS STRING) AS case_id FROM tb WHERE estado = 'Enviada a Care'),
ses_cuit AS (  -- CUIT de cada sesión (id completo y sus 16 primeros caracteres)
  SELECT k AS sid, ANY_VALUE(z.c) AS cuit FROM (SELECT REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS c, CAST(sesion AS STRING) AS s FROM se) z, UNNEST([z.s, SUBSTR(z.s, 1, 16)]) k
  WHERE z.c != '' GROUP BY 1
),
case_cuit AS (  -- CUIT de cada solicitud (primero pj_sesiones, después pj_tablero)
  SELECT case_id, ARRAY_AGG(c ORDER BY o LIMIT 1)[OFFSET(0)] AS cuit FROM (
    SELECT CAST(n_solicitud AS STRING) AS case_id, REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS c, 1 AS o FROM se
    UNION ALL SELECT CAST(n_solicitud AS STRING), REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', ''), 2 FROM tb
  ) WHERE c != '' AND case_id IS NOT NULL GROUP BY 1
),
org AS (SELECT k AS sid, ANY_VALUE(canal) AS canal, ANY_VALUE(regla) AS regla FROM origen o, UNNEST([CAST(o.sid AS STRING), SUBSTR(CAST(o.sid AS STRING), 1, 16)]) k GROUP BY 1),
e AS (
  SELECT CAST(session_id AS STRING) AS sid, SAFE_CAST(timestamp AS TIMESTAMP) AS ts, NULLIF(CAST(case_id AS STRING), '') AS case_id, step, event, rule_code, extra, environment,
    CASE WHEN event = 'CASE_SUBMITTED' THEN 6 ELSE CASE step WHEN 'COMPANY' THEN 1 WHEN 'PERSON' THEN 2 WHEN 'DOCUMENTS' THEN 3 WHEN 'BENEFICIARIES' THEN 4 WHEN 'REVIEW' THEN 5 WHEN 'SUBMITTED' THEN 6 ELSE 0 END END AS lv
  FROM ev WHERE session_id IS NOT NULL
),
err AS (  -- errores que mostró el site en cada sesión: JSON con paso, regla y veces
  SELECT sid, TO_JSON_STRING(ARRAY_AGG(STRUCT(paso, rule_code, veces))) AS errores FROM (
    SELECT sid, CASE step WHEN 'COMPANY' THEN 'Empresa (CUIT)' WHEN 'PERSON' THEN 'Representante' WHEN 'DOCUMENTS' THEN 'Documentos' WHEN 'BENEFICIARIES' THEN 'Beneficiarios' WHEN 'REVIEW' THEN 'Revisión' WHEN 'SUBMITTED' THEN 'Enviada' ELSE 'Inicio' END AS paso, rule_code, COUNT(*) AS veces
    FROM e WHERE event = 'ERROR_SHOWN' AND IFNULL(rule_code, '') != '' GROUP BY 1, 2, 3
  ) GROUP BY 1
),
s AS (
  SELECT sid,
    MIN(ts) AS inicio,
    ARRAY_AGG(environment IGNORE NULLS ORDER BY ts LIMIT 1)[SAFE_OFFSET(0)] AS environment,
    ARRAY_AGG(case_id IGNORE NULLS ORDER BY ts DESC LIMIT 1)[SAFE_OFFSET(0)] AS case_id,
    MAX(lv) AS paso_max,
    MIN(IF(lv = 0, ts, NULL)) AS f0,
    MIN(IF(lv = 1, ts, NULL)) AS f1,
    MIN(IF(lv = 2, ts, NULL)) AS f2,
    MIN(IF(lv = 3, ts, NULL)) AS f3,
    MIN(IF(lv = 4, ts, NULL)) AS f4,
    MIN(IF(lv = 5, ts, NULL)) AS f5,
    MIN(IF(lv = 6, ts, NULL)) AS f6,
    LOGICAL_OR(event = 'SESSION_ABANDONED') AS aband,
    ARRAY_AGG(IF(event = 'SESSION_ABANDONED', COALESCE(JSON_VALUE(extra, '$.last_step'), step, ''), NULL) IGNORE NULLS ORDER BY ts DESC LIMIT 1)[SAFE_OFFSET(0)] AS last_step
  FROM e GROUP BY 1
),
a AS (
  SELECT s.*,
    IF(0 <= paso_max, (SELECT MIN(v) FROM UNNEST([f0, f1, f2, f3, f4, f5, f6]) v), NULL) AS at0,
    IF(1 <= paso_max, (SELECT MIN(v) FROM UNNEST([f1, f2, f3, f4, f5, f6]) v), NULL) AS at1,
    IF(2 <= paso_max, (SELECT MIN(v) FROM UNNEST([f2, f3, f4, f5, f6]) v), NULL) AS at2,
    IF(3 <= paso_max, (SELECT MIN(v) FROM UNNEST([f3, f4, f5, f6]) v), NULL) AS at3,
    IF(4 <= paso_max, (SELECT MIN(v) FROM UNNEST([f4, f5, f6]) v), NULL) AS at4,
    IF(5 <= paso_max, (SELECT MIN(v) FROM UNNEST([f5, f6]) v), NULL) AS at5,
    IF(6 <= paso_max, (SELECT MIN(v) FROM UNNEST([f6]) v), NULL) AS at6
  FROM s
)
-- una fila por sesión
SELECT
  'sesion' AS tipo,
  a.sid AS session_id,
  IFNULL(a.environment, '') AS environment,
  FORMAT_TIMESTAMP('%Y-%m-%d %H:%M:%S', a.inicio, 'America/Argentina/Buenos_Aires') AS inicio,
  a.paso_max,
  IFNULL(a.case_id, '') AS case_id,
  IF(ec.case_id IS NOT NULL, 1, 0) AS enviada_care,
  COALESCE(s1.cuit, s2.cuit, cc.cuit, '') AS cuit,
  COALESCE(o1.canal, o2.canal, 'Sin dato') AS origen,
  COALESCE(o1.regla, o2.regla, '') AS origen_regla,
  IF(a.aband AND a.paso_max < 6, 1, 0) AS abandono,
  IF(a.aband AND a.paso_max < 6, IF(IFNULL(a.last_step, '') = '', '—', CASE a.last_step WHEN 'COMPANY' THEN 'Empresa (CUIT)' WHEN 'PERSON' THEN 'Representante' WHEN 'DOCUMENTS' THEN 'Documentos' WHEN 'BENEFICIARIES' THEN 'Beneficiarios' WHEN 'REVIEW' THEN 'Revisión' WHEN 'SUBMITTED' THEN 'Enviada' ELSE 'Inicio' END), '') AS abandono_paso,
  IF(at1 IS NOT NULL AND at0 IS NOT NULL AND at1 >= at0, ROUND(TIMESTAMP_DIFF(at1, at0, MILLISECOND) / 864e5, 4), NULL) AS d_1,
  IF(at2 IS NOT NULL AND at1 IS NOT NULL AND at2 >= at1, ROUND(TIMESTAMP_DIFF(at2, at1, MILLISECOND) / 864e5, 4), NULL) AS d_2,
  IF(at3 IS NOT NULL AND at2 IS NOT NULL AND at3 >= at2, ROUND(TIMESTAMP_DIFF(at3, at2, MILLISECOND) / 864e5, 4), NULL) AS d_3,
  IF(at4 IS NOT NULL AND at3 IS NOT NULL AND at4 >= at3, ROUND(TIMESTAMP_DIFF(at4, at3, MILLISECOND) / 864e5, 4), NULL) AS d_4,
  IF(at5 IS NOT NULL AND at4 IS NOT NULL AND at5 >= at4, ROUND(TIMESTAMP_DIFF(at5, at4, MILLISECOND) / 864e5, 4), NULL) AS d_5,
  IF(at6 IS NOT NULL AND at5 IS NOT NULL AND at6 >= at5, ROUND(TIMESTAMP_DIFF(at6, at5, MILLISECOND) / 864e5, 4), NULL) AS d_6,
  err.errores,
  CAST(NULL AS STRING) AS razon_social,
  CAST(NULL AS STRING) AS estado,
  CAST(NULL AS STRING) AS paso
FROM a
LEFT JOIN en_care ec ON ec.case_id = a.case_id
LEFT JOIN ses_cuit s1 ON s1.sid = a.sid
LEFT JOIN ses_cuit s2 ON s2.sid = SUBSTR(a.sid, 1, 16)
LEFT JOIN case_cuit cc ON cc.case_id = a.case_id
LEFT JOIN org o1 ON o1.sid = a.sid
LEFT JOIN org o2 ON o2.sid = SUBSTR(a.sid, 1, 16)
LEFT JOIN err ON err.sid = a.sid
UNION ALL
-- una fila por solicitud
SELECT 'solicitud', CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS INT64), CAST(n_solicitud AS STRING), CAST(NULL AS INT64), REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', ''), CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS INT64), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64), CAST(NULL AS STRING), IFNULL(razon_social_source, ''), estado, paso
FROM tb
