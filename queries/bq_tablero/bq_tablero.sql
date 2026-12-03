-- bq_tablero · una fila por billing. ARCHIVO GENERADO por build.py: no editar acá, editar partes/.
-- ======== PARTE 1 · LA LISTA DE BILLINGS (quién entra al tablero)  (partes/1_lista_de_billings.sql)
-- DETALLE · BASE: UNIVERSO WAVES (quién entra al tablero)
--
-- QUÉ RESUELVE
--   Arma la lista de billings del tablero: una fila por billing_id, con su wave y si hoy está activo o inactivo.
--   Es el "de quién hablamos" de toda la query: todo lo demás se pega a esta lista.
--
-- DE DÓNDE LEE
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts          → foto de HOY: qué billings están en una wave PJ (_PJ).
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj → historia de cargas del target: la BASE INICIAL de cada wave.
--   - peya-data-origins-pro.cl_digital_account.digital_account      → flow de cada cuenta (para completar la wave).
--
-- CTEs QUE DEJA
--   dim_ult, dim_pj        → último registro de dim_accounts por billing y solo los PJ.
--   target_hoy             → activos hoy en una wave PJ que no es de salida.
--   target_hist            → para cada wave, sus billings iniciales (carga del target + la wave de hoy).
--   target_ultimo          → última carga de cada billing en el target.
--   estado_target          → activo / inactivo por billing.
--   target_inactivos       → estuvieron en el target (o tienen wave de salida) y hoy no están activos.
--   base                   → la lista final (activos + inactivos). La usa la parte 3 y la parte 4d.
--
-- REGLAS CLAVE
--   - Activo = hoy está en dim_accounts con una wave PJ que no es de salida.
--   - Inactivo = estuvo en la base inicial de la wave y hoy no (así Wave X mantiene a los que se fueron).
--   - Waves de salida: "Partners Inactivos" y "excluidos_sale".
--
-- COLUMNAS EN EL RESULTADO
--   billing_id, wave_seguimiento, estado (activo / inactivo).
-- --------------------------------------------------------------------------------------
WITH
-- =====================================================================================
-- 1. BASE
--    Fuente de verdad de HOY: dim_accounts, waves PJ (las que terminan en _PJ).
--    Base inicial de cada wave: historia de dim_accounts_target_pj (así Wave X mantiene
--    a los que después pasaron a inactivo).
--    1 fila por billing_id
-- =====================================================================================
dim_ult AS (
  -- última foto de cada billing en dim_accounts (si hay varias cargas, manda la más reciente)
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave,                                               -- tal cual viene en la tabla
    DATE(enforcement_date) AS enforcement_date          -- en dim_accounts es TIMESTAMP; en el target es DATE
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
  WHERE billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY CAST(billing_id AS STRING)
    ORDER BY _ingestedAt DESC,
             IF(ENDS_WITH(UPPER(TRIM(wave)), '_PJ'), 0, 1),   -- si el billing tiene cuenta PJ y otra, se queda con la PJ
             creation_timestamp DESC NULLS LAST
  ) = 1
),

dim_pj AS (
  SELECT
    billing_id,
    wave AS wave_dim,                                           -- valor crudo (ej.: WAVE_X_PJ)
    -- mismo formato que el target: WAVE_X_PJ -> wave x · bulk_setup_PJ -> bulk_setup · Partners Inactivos_PJ -> partners inactivos
    CASE
      WHEN REGEXP_CONTAINS(UPPER(REGEXP_REPLACE(wave, r'_PJ$', '')), r'^WAVE_')
        THEN LOWER(REPLACE(REGEXP_REPLACE(wave, r'_PJ$', ''), '_', ' '))
      ELSE LOWER(REGEXP_REPLACE(wave, r'_PJ$', ''))
    END AS wave,
    enforcement_date
  FROM (SELECT billing_id, TRIM(wave) AS wave, enforcement_date FROM dim_ult)
  WHERE ENDS_WITH(UPPER(wave), '_PJ')                       -- solo waves PJ (WAVE_4, WAVE_1, NEWBIE… son PF)
),

-- Activos hoy: en dim_accounts con una wave PJ que no es de salida
target_hoy AS (
  SELECT
    billing_id,
    wave,
    enforcement_date,
    CAST(NULL AS STRING) AS original_wave
  FROM dim_pj
  WHERE wave NOT IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales')
),

-- Historia de waves: cargas del target PJ + la wave de hoy en dim_accounts para los activos.
-- Para cada wave: sus billings iniciales y si hoy siguen activos ('activo') o no ('inactivo').
target_hist AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave,
    enforcement_date,
    original_wave,
    _ingestedAt,
    CAST(billing_id AS STRING) IN (SELECT billing_id FROM target_hoy) AS es_hoy
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`
  WHERE billing_id IS NOT NULL

  UNION ALL

  SELECT billing_id, wave, enforcement_date, original_wave, CURRENT_DATETIME('America/Argentina/Buenos_Aires') AS _ingestedAt, TRUE AS es_hoy   -- _ingestedAt del target es DATETIME
  FROM target_hoy
  -- solo billings que nunca estuvieron en el target: los que sí estuvieron mantienen su wave inicial
  -- (así Wave X sigue con sus 1107 aunque hoy en dim_accounts figuren en otra wave)
  WHERE billing_id NOT IN (
    SELECT CAST(billing_id AS STRING) FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj` WHERE billing_id IS NOT NULL
  )
),

-- Último registro de cada billing en el target (para el estado activo / inactivo)
target_ultimo AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave AS wave_ultimo_registro,
    DATE(_ingestedAt) = (SELECT MAX(DATE(_ingestedAt)) FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`) AS en_ultima_carga
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`
  WHERE billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_id AS STRING) ORDER BY _ingestedAt DESC, enforcement_date DESC) = 1
),

estado_target AS (
  SELECT
    billing_id,
    wave AS wave_original,
    CASE WHEN COUNTIF(es_hoy) > 0 THEN 'activo' ELSE 'inactivo' END AS estado,
    MIN(_ingestedAt) AS primera_carga_en_wave,
    MAX(_ingestedAt) AS ultima_carga_en_wave
  FROM target_hist
  WHERE wave IS NOT NULL
  GROUP BY 1, 2
),

-- Inactivos: estuvieron en el target (o están en dim_accounts con wave de salida) y hoy no están activos
target_inactivos AS (
  SELECT billing_id, wave, enforcement_date, original_wave
  FROM (
    SELECT billing_id, wave, enforcement_date, original_wave, _ingestedAt
    FROM target_hist
    WHERE NOT es_hoy
    UNION ALL
    SELECT billing_id, wave, enforcement_date, CAST(NULL AS STRING), DATETIME '1900-01-01 00:00:00'
    FROM dim_pj
    WHERE billing_id NOT IN (SELECT billing_id FROM target_hoy)
  )
  QUALIFY ROW_NUMBER() OVER (PARTITION BY billing_id ORDER BY _ingestedAt DESC, enforcement_date DESC) = 1
),

base AS (
  -- Solo billings que están en dim_accounts (si no está en dim_accounts, no va en el tablero;
  -- la base inicial del target se cuenta aparte en el Code.gs)
  SELECT * FROM (
    -- Activos hoy (dim_accounts)
    SELECT billing_id, wave, enforcement_date, original_wave
    FROM target_hoy

    UNION ALL

    -- + inactivos (base inicial de cada wave)
    SELECT w.billing_id, w.wave, w.enforcement_date, w.original_wave
    FROM target_inactivos w
  )
  WHERE billing_id IN (
    SELECT DISTINCT CAST(account_id AS STRING) FROM `peya-data-origins-pro.cl_digital_account.digital_account` WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
  )
),

-- ======== PARTE 2 · LAS FECHAS DE CADA PASO  (partes/2_fechas_de_cada_paso.sql)
-- ######################################################################################
-- 2a · 02 · MKT: BRAZE, APPCUES, WHATSAPP (pasos 01 y 02)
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
-- ######################################################################################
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

-- ######################################################################################
-- 2b · 03 · HITOS: FORMULARIO VIEJO, CARETRACK, CUENTA Y MAGIC LINK
--
-- QUÉ RESUELVE
--   Trae las fechas de los hitos que no son del site:
--   formulario viejo (04 / 05 / 06), CareTrack (respaldo de Care), estado de la cuenta hoy, magic link de onboarding,
--   KYC y onboarding completed (onboarding_live).
--
-- DE DÓNDE LEE
--   - peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero        → formulario viejo: error de datos (04), para revisión (05), derivado a Care (06).
--   - peya-datamarts-pro.dm_digital_accounts.tracker_pj_customer_care  → carga documental del proceso tradicional de Care.
--   - peya-data-origins-pro.raw_digital_account.stream_rr_digital_account (+ _journal_activity) → estado de la cuenta AL MOMENTO y envío del ML.
--   - peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail     → foto diaria: invitaciones al site y CareTrack.
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts              → respaldo del estado si no hay stream.
--   - peya-datamarts-pro.dm_digital_accounts.onboarding_live           → ML, KYC started / completed, onboarding completed, wallet.
--
-- CTEs QUE DEJA
--   tracker_pj, tracker_pc   → formulario viejo.
--   estado_cuenta_stream, estado_cuenta_hoy → estado de la cuenta hoy (INCOMPLETE, PENDING, IN_PROCESS, OK).
--   ml_stream                → fecha del ML de onboarding según el stream (si onboarding_live todavía no lo tiene).
--   ml_invitacion            → ML de invitación al site (se manda con la cuenta INCOMPLETE): se descarta.
--   onboarding               → hitos 14 a 18 (ML, KYC, onboarding completed, wallet creada).
--   caretrack                → hitos de Care de accounts_daily_detail (respaldo de Hero Care).
--   compliance_estado        → casos que el screening escaló a Compliance.
--
-- REGLAS CLAVE
--   - Desde el 16/11/2026 hay 2 magic links: invitación al site y onboarding. Solo cuenta el de onboarding.
--   - Si la cuenta hoy está IN_PROCESS / OK en el stream, ya tiene ML aunque onboarding_live no lo muestre.
-- ######################################################################################
-- =====================================================================================
-- 3. HITOS DEL FUNNEL (CARETRACK + TRACKER + ONBOARDING)
-- =====================================================================================
tracker_pj AS (
  SELECT
    CAST(billing_info_id AS STRING) AS billing_id,
    estado,
    fecha AS fecha_tablero,
    fecha_enviado_care AS fecha_enviado_care_tablero,
    Enviado_a_Care AS enviado_a_care_tablero
  FROM `peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero`
  WHERE billing_info_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_info_id AS STRING) ORDER BY iteracion DESC, fecha DESC) = 1
),

tracker_pc AS (
  SELECT
    CAST(billing_info_id AS STRING) AS billing_id,
    MAX(timestamp) AS form_care_completed_ts
  FROM `peya-datamarts-pro.dm_digital_accounts.tracker_pj_customer_care`
  WHERE billing_info_id IS NOT NULL
  GROUP BY 1
),

-- Desde el 16/11/2026 hay 2 magic links: el de invitación al site (se manda con la cuenta en INCOMPLETE) y el de onboarding.
-- Acá juntamos los de invitación (por día de accounts_daily_detail, con la cuenta en INCOMPLETE) para sacarlos del ML de onboarding.
-- estado actual de la cuenta: si hoy está INCOMPLETE, el ML (desde el 16/11) es la invitación al site, venga de la tabla que venga
-- Estado de la cuenta HOY (INCOMPLETE, PENDING, IN_PROCESS, OK...): sale del stream de digital accounts,
-- que se actualiza al momento (accounts_daily_detail / dim_accounts tardan). Último estado de cada cuenta.
estado_cuenta_stream AS (
  SELECT
    data.id AS digital_account_id,
    CAST(data.account_id AS STRING) AS billing_id,
    data.status AS account_status,
    data.last_updated
  FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
  WHERE (_PARTITIONDATE >= CURRENT_DATE() - 30 OR _PARTITIONDATE IS NULL)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY data.id ORDER BY data.last_updated DESC) = 1
),

estado_cuenta_hoy AS (
  SELECT billing_id, LOGICAL_OR(est = 'INCOMPLETE') AS incomplete_hoy,
    LOGICAL_OR(est IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')) AS ml_hecho_hoy,   -- en proceso u OK = ya tiene el ML de onboarding
    STRING_AGG(DISTINCT est, ', ') AS account_status_hoy
  FROM (
    SELECT billing_id, account_status AS est
    FROM estado_cuenta_stream
    WHERE billing_id IS NOT NULL AND account_status != 'DISABLED'
    UNION ALL
    -- solo si el billing no tiene ninguna cuenta en el stream (sin movimiento en 30 días): como antes
    SELECT x.billing_id, x.est
    FROM (
      SELECT CAST(billing_id AS STRING) AS billing_id, account_status AS est
      FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
      WHERE day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`) AND billing_id IS NOT NULL
      UNION ALL
      SELECT CAST(billing_id AS STRING), account_status
      FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
      WHERE billing_id IS NOT NULL AND account_status != 'DISABLED'
    ) x
    WHERE x.billing_id NOT IN (SELECT billing_id FROM estado_cuenta_stream WHERE billing_id IS NOT NULL)
  )
  WHERE est IS NOT NULL
  GROUP BY 1
),

-- Cuándo salió el ML de onboarding según el stream: la primera vez que la cuenta pasó a IN_PROCESS / OK
-- (con el ML la cuenta pasa de PENDING a en proceso). Se usa si onboarding_live todavía no tiene el ML.
ml_stream AS (
  -- fecha del ML de onboarding: último USER_SEND_MAGIC_LINK del journal (data.external_created_date) de la cuenta en proceso / OK;
  -- si no hay, la primera vez que pasó a IN_PROCESS / OK
  WITH ev AS (
    SELECT
      data.id AS digital_account_id,
      CAST(data.account_id AS STRING) AS billing_id,
      UPPER(CAST(data.status AS STRING)) AS st,
      data.last_updated,
      COALESCE(SAFE_CAST(CAST(data.last_updated AS STRING) AS TIMESTAMP),
               TIMESTAMP_MILLIS(SAFE_CAST(CAST(data.last_updated AS STRING) AS INT64))) AS ts
    FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
    WHERE (_PARTITIONDATE >= CURRENT_DATE() - 30 OR _PARTITIONDATE IS NULL)
      AND data.account_id IS NOT NULL
  ),
  ult AS (
    SELECT * FROM ev
    QUALIFY ROW_NUMBER() OVER (PARTITION BY digital_account_id ORDER BY last_updated DESC) = 1
  ),
  jml AS (
    SELECT u.billing_id, MAX(j.data.external_created_date) AS j_ts
    FROM ult u
    JOIN `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account_journal_activity` j
      ON j.data.digital_account_id = u.digital_account_id
    WHERE (j._PARTITIONDATE IS NULL OR j._PARTITIONDATE IS NOT NULL)
      AND j.data.sub_type = 'USER_SEND_MAGIC_LINK'
      AND u.st IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')
    GROUP BY 1
  )
  SELECT x.billing_id, COALESCE(MAX(jml.j_ts), MIN(x.primera)) AS ml_stream_ts
  FROM (
    SELECT billing_id, ts AS primera FROM ev WHERE st IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')
  ) x
  LEFT JOIN jml ON jml.billing_id = x.billing_id
  GROUP BY 1
  HAVING ml_stream_ts IS NOT NULL
),

ml_invitacion AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    MAX(magic_link_sent) AS ml_invitacion_site
  FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
  WHERE billing_id IS NOT NULL
    AND account_status = 'INCOMPLETE'
    AND magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires')
  GROUP BY 1
),

onboarding AS (
  SELECT
    CAST(src.billing_id AS STRING) AS billing_id,
    MAX(src.creation_ts) AS creation_ts,
    MAX(src.onboarding_completed) AS onboarding_completed,
    MAX(src.kyc_completed) AS kyc_completed,
    MAX(src.kyc_started) AS kyc_started,
    MAX(src.onboarding_started) AS onboarding_started,
    -- solo el magic link de onboarding (no el de invitación al site)
    COALESCE(
      MAX(IF(src.es_onboarding
           AND NOT (IFNULL(ech.incomplete_hoy, FALSE) AND IFNULL(src.magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), FALSE))
           AND (src.magic_link_sent < TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires') OR inv.ml_invitacion_site IS NULL OR src.magic_link_sent > inv.ml_invitacion_site), src.magic_link_sent, NULL)),
      -- la cuenta hoy está en proceso / OK en el stream = ya tiene ML de onboarding, aunque onboarding_live no lo tenga todavía
      IF(LOGICAL_OR(IFNULL(ech.ml_hecho_hoy, FALSE)),
         COALESCE(ANY_VALUE(ms.ml_stream_ts),
                  MAX(IF(src.magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), src.magic_link_sent, NULL))),
         NULL)
    ) AS magic_link_sent,
    ANY_VALUE(inv.ml_invitacion_site) AS ml_invitacion_site,
    ANY_VALUE(ech.account_status_hoy) AS account_status_hoy
  FROM (
    SELECT billing_id, account_created AS creation_ts, CAST(NULL AS TIMESTAMP) AS onboarding_completed,
           kyc_completed, kyc_started, onboarding_started, magic_link_sent, TRUE AS es_onboarding
    FROM `peya-datamarts-pro.dm_digital_accounts.onboarding_live`
    WHERE billing_id IS NOT NULL
    UNION ALL
    SELECT billing_id, creation_timestamp, onboarding_completed,
           kyc_completed, kyc_started, onboarding_started, magic_link_sent,
           -- con la cuenta en INCOMPLETE, el ML (desde el 16/11) es la invitación al site
           NOT (IFNULL(account_status, '') = 'INCOMPLETE' AND IFNULL(magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), FALSE)) AS es_onboarding
    FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
    WHERE day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
      AND billing_id IS NOT NULL
  ) src
  LEFT JOIN ml_invitacion inv ON inv.billing_id = CAST(src.billing_id AS STRING)
  LEFT JOIN estado_cuenta_hoy ech ON ech.billing_id = CAST(src.billing_id AS STRING)
  LEFT JOIN ml_stream ms ON ms.billing_id = CAST(src.billing_id AS STRING)
  GROUP BY 1
),

caretrack AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    MAX(error_datos_timestamp) AS error_datos_ts,
    MAX(form_revision_timestamp) AS form_revision_ts,
    MAX(fecha_enviado_care) AS fecha_enviado_care,
    MAX(CAST(caretrack_created_at_mvd AS TIMESTAMP)) AS caso_creado,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_inicio_analisis)) AS inicio_analisis,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_fin_pdf)) AS fin_pdf,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_inicio_screening)) AS inicio_screening,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_fin_screening)) AS fin_screening,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_escalado_screening)) AS escalado_screening,  -- escalado a Compliance (solo si interviene)
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_inicio_carga_docs)) AS inicio_carga_docs,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_fin_carga_docs)) AS fin_carga_docs,
    MAX(form_care_completed_timestamp) AS form_care_completed_ts,
    MAX(caretrack_resultado_analis_doc) AS caretrack_resultado_analis_doc,
    MAX(caretrack_case_status) AS caretrack_case_status,
    MAX(caretrack_motivos_de_rechazo) AS caretrack_motivos_de_rechazo
  FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
  WHERE day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
    AND billing_id IS NOT NULL
  GROUP BY 1
),

-- Compliance: solo los casos que el screening escala (caretrack_escalado_screening con fecha).
--   Abierto       = escalado y todavía sin fin de screening
--   Cerrado OK    = escalado, screening finalizado y resultado APROBADO / APROBADO_CON_OBS
--   Cerrado No OK = escalado, screening finalizado y otro resultado (RECHAZADO, Match positivo, ...)
--   NULL          = no pasó por Compliance
compliance_estado AS (
  SELECT
    billing_id,
    escalado_screening AS compliance_ts,
    CASE
      WHEN escalado_screening IS NULL THEN NULL
      WHEN fin_screening IS NULL THEN 'Abierto'
      WHEN caretrack_resultado_analis_doc IN ('APROBADO', 'APROBADO_CON_OBS') THEN 'Cerrado OK'
      WHEN caretrack_resultado_analis_doc IS NULL THEN 'Cerrado sin resultado'
      ELSE 'Cerrado No OK'
    END AS compliance_estado
  FROM caretrack
),

-- ######################################################################################
-- 2c · 04 · SITE WEB: SESIONES, SOLICITUDES, EVENTOS (pasos 03, 05 y 06)
--
-- QUÉ RESUELVE
--   Lleva el formulario web nuevo (el site) a una fila por billing: si lo empezó, en qué paso quedó y si lo envió a Care.
--
-- DE DÓNDE LEE
--   - peya-data-origins-pro.cl_digital_account.pj_sesiones → sesiones (sale de raw_digital_account.pj_sesiones_raw, planilla).
--   - peya-data-origins-pro.cl_digital_account.pj_tablero  → solicitudes enviadas (sale de pj_tablero_raw).
--   - peya-data-origins-pro.cl_digital_account.pj_events   → eventos del front (sale de pj_events_raw).
--   - peya-data-origins-pro.cl_billing_2.account, peya-bi-tools-pro.il_core.dim_partner → CUIT → billing.
--
-- CTEs QUE DEJA
--   site_sesiones_src, site_tablero_src → última versión de cada sesión / solicitud (las tablas se recargan).
--   cuit_billing          → CUIT → billing (un CUIT con varios billings se asigna a todos).
--   site_eventos_sesion   → eventos resumidos por sesión.
--   site_por_billing      → estado del site por billing (la sesión más reciente manda).
--   site_tablero_billing  → solicitudes por billing.
--
-- REGLAS CLAVE
--   - Site iniciado y no enviado → 03. Solicitud enviada → 05. Enviada a Care → 06.
--   - El site no deja avanzar con errores: el 04 (con errores) es solo del formulario viejo.
--   - Sesiones que no pasaron el paso 1 no tienen CUIT: no se pueden asignar a un billing.
-- ######################################################################################
-- =====================================================================================
-- 3b. SITE WEB PJ (BigQuery: pj_sesiones, pj_events, pj_tablero)
--     Convive con el formulario viejo:
--       * site iniciado y no enviado           -> 03 (inició el site, sin enviar)
--       * el site NO deja avanzar con errores -> el 04 (con errores) sigue siendo solo del form
--       * solicitud enviada desde el site      -> 05 (completado OK)
--       * solicitud del site enviada a Care    -> 06
--     Las sesiones que no pasaron el paso 1 no tienen CUIT y no se pueden asignar a un billing.
-- =====================================================================================

-- Sesiones del site: última versión de cada sesión (las tablas se cargan con _ingested_at)
site_sesiones_src AS (
  SELECT
    CAST(s.codigo_hash AS STRING)                         AS session_hash,   -- código para retomar la sesión (no es el id de la sesión)
    COALESCE(JSON_VALUE(s.borrador, '$.id'), CAST(s.codigo_hash AS STRING)) AS session_id,   -- id de la sesión (columna Sesión): con este se cruzan los eventos
    REGEXP_REPLACE(CAST(s.cuit AS STRING), r'[^0-9]', '') AS cuit,           -- vacío si no pasó el paso 1
    CAST(s.paso AS STRING)                                AS paso,           -- COMPANY / PERSON / DOCUMENTS / BENEFICIARIES / REVIEW / SUBMITTED
    CAST(s.estado AS STRING)                              AS estado,
    CAST(s.n_solicitud AS STRING)                         AS case_id,
    COALESCE(SAFE_CAST(s.creada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(s.creada AS STRING)))) AS creada_ts,
    COALESCE(SAFE_CAST(s.ultima_actividad AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING)))) AS ultima_actividad_ts
  FROM `peya-data-origins-pro.cl_digital_account.pj_sesiones` s
  WHERE s.codigo_hash IS NOT NULL
    AND NULLIF(JSON_VALUE(s.borrador, '$.testCase'), '') IS NULL               -- saca las sesiones de prueba
  QUALIFY ROW_NUMBER() OVER (PARTITION BY s.codigo_hash ORDER BY s._ingested_at DESC) = 1
),

-- Tablero del site: última versión de cada solicitud
site_tablero_src AS (
  SELECT
    CAST(t.n_solicitud AS STRING)                         AS case_id,
    REGEXP_REPLACE(CAST(t.cuit AS STRING), r'[^0-9]', '') AS cuit,
    CAST(t.estado AS STRING)                              AS estado,         -- ej.: 'Enviada a Care'
    CAST(t.paso AS STRING)                                AS paso,           -- Documentos / Revisión / Enviada ...
    COALESCE(SAFE_CAST(t.creada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(t.creada AS STRING)))) AS creada_ts,
    COALESCE(SAFE_CAST(t.actualizada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(t.actualizada AS STRING)))) AS actualizada_ts,
    COALESCE(SAFE_CAST(t.enviada_a_care AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING)))) AS enviada_care_ts,
    -- por si enviada_a_care viene como SI/NO o texto en vez de fecha
    COALESCE(UPPER(TRIM(CAST(t.enviada_a_care AS STRING))) NOT IN ('', 'NO', 'FALSE', '0'), FALSE) AS enviada_care_flag
  FROM `peya-data-origins-pro.cl_digital_account.pj_tablero` t
  WHERE t.n_solicitud IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY t.n_solicitud ORDER BY t._ingested_at DESC) = 1
),

-- CUIT -> billing (un CUIT puede tener más de un billing: se asigna a todos)
cuit_billing AS (
  SELECT DISTINCT cuit, billing_id
  FROM (
    SELECT
      REGEXP_REPLACE(CAST(a.company_number AS STRING), r'[^0-9]', '') AS cuit,
      CAST(a.billing_info_id AS STRING) AS billing_id
    FROM `peya-data-origins-pro.cl_billing_2.account` a
    WHERE a.country_id = 3
      AND a.is_test = FALSE
      AND a.company_number IS NOT NULL
    UNION ALL
    SELECT
      REGEXP_REPLACE(CAST(dp.billingInfo.rut AS STRING), r'[^0-9]', '') AS cuit,
      CAST(dp.billingInfo.billing_info_id AS STRING) AS billing_id
    FROM `peya-bi-tools-pro.il_core.dim_partner` dp
    WHERE dp.billingInfo.billing_info_id IS NOT NULL
      AND dp.billingInfo.rut IS NOT NULL
  )
  WHERE LENGTH(cuit) = 11
),

-- Eventos de FE resumidos por sesión (session_id = primeros 16 caracteres del hash de la sesión)
site_eventos_sesion AS (
  SELECT
    CAST(e.session_id AS STRING) AS session_id_corto,
    MIN(IF(e.event = 'SESSION_STARTED', SAFE_CAST(e.timestamp AS TIMESTAMP), NULL)) AS inicio_ts,
    MAX(IF(e.event = 'CASE_SUBMITTED',  SAFE_CAST(e.timestamp AS TIMESTAMP), NULL)) AS enviado_ts,
    COUNT(DISTINCT IF(e.event = 'ERROR_SHOWN', CONCAT(CAST(e.timestamp AS STRING), '|', IFNULL(e.rule_code, '')), NULL)) AS cant_errores,  -- distinct: la tabla se recarga
    ARRAY_AGG(IF(e.event = 'ERROR_SHOWN', CONCAT(e.step, ': ', e.rule_code), NULL)
              IGNORE NULLS ORDER BY e.timestamp DESC LIMIT 1)[SAFE_OFFSET(0)] AS ultimo_error
  FROM `peya-data-origins-pro.cl_digital_account.pj_events` e
  WHERE UPPER(IFNULL(e.environment, '')) NOT IN ('TEST', 'DEV', 'QA', 'STAGING')   -- producción (el valor exacto puede ser PROD / PRD / production)
  GROUP BY 1
),

-- Resumen del site por billing (la sesión con actividad más reciente manda el paso actual)
site_por_billing AS (
  SELECT
    cb.billing_id,
    COUNT(DISTINCT s.session_hash)                                   AS site_sesiones,
    MIN(COALESCE(se.inicio_ts, s.creada_ts))                         AS site_inicio_ts,
    MAX(COALESCE(se.enviado_ts, IF(UPPER(s.paso) IN ('SUBMITTED', 'ENVIADA'), s.ultima_actividad_ts, NULL))) AS site_enviado_ts,
    MAX(s.ultima_actividad_ts)                                       AS site_ultima_actividad_ts,
    LOGICAL_OR(UPPER(IFNULL(s.estado, '')) NOT IN ('ABANDONADA', 'ABANDONED', 'VENCIDA', 'EXPIRED', 'ENVIADA', 'SUBMITTED')
               AND UPPER(IFNULL(s.paso, '')) NOT IN ('SUBMITTED', 'ENVIADA')) AS site_en_curso,
    SUM(COALESCE(se.cant_errores, 0))                                AS site_cant_errores,
    ARRAY_AGG(se.ultimo_error IGNORE NULLS ORDER BY s.ultima_actividad_ts DESC LIMIT 1)[SAFE_OFFSET(0)] AS site_ultimo_error,
    ARRAY_AGG(s.paso IGNORE NULLS ORDER BY s.ultima_actividad_ts DESC LIMIT 1)[SAFE_OFFSET(0)]       AS site_paso_actual,
    ARRAY_AGG(s.case_id IGNORE NULLS ORDER BY s.ultima_actividad_ts DESC LIMIT 1)[SAFE_OFFSET(0)]    AS site_case_id
  FROM site_sesiones_src s
  INNER JOIN cuit_billing cb ON cb.cuit = s.cuit
  LEFT JOIN site_eventos_sesion se ON se.session_id_corto IN (SUBSTR(s.session_id, 1, 16), s.session_id)
  GROUP BY 1
),

-- Solicitudes del site (tablero) por billing
site_tablero_billing AS (
  SELECT
    cb.billing_id,
    MIN(t.creada_ts) AS site_solicitud_ts,                                  -- solicitud creada (En curso, Abandonada o Enviada)
    LOGICAL_OR(t.estado = 'En curso') AS site_en_curso,                       -- FALSE = Abandonada
    LOGICAL_OR(t.estado = 'Enviada a Care' OR UPPER(t.paso) IN ('ENVIADA', 'SUBMITTED') OR t.enviada_care_ts IS NOT NULL) AS site_enviada,
    MAX(COALESCE(t.enviada_care_ts,
                 IF(t.estado = 'Enviada a Care' OR UPPER(t.paso) IN ('ENVIADA', 'SUBMITTED'),
                    COALESCE(t.actualizada_ts, t.creada_ts), NULL))) AS site_enviada_care_ts,
    ARRAY_AGG(t.estado IGNORE NULLS ORDER BY t.actualizada_ts DESC LIMIT 1)[SAFE_OFFSET(0)]          AS site_estado_solicitud,
    ARRAY_AGG(t.case_id IGNORE NULLS ORDER BY t.actualizada_ts DESC LIMIT 1)[SAFE_OFFSET(0)]         AS site_case_id_tablero
  FROM site_tablero_src t
  INNER JOIN cuit_billing cb ON cb.cuit = t.cuit
  GROUP BY 1
),

-- ######################################################################################
-- 2d · 05 · CARE SITE (pj_care_site, planilla de Care del site)
--
-- QUÉ RESUELVE
--   Todos los análisis de Care del site de cada billing, en un solo texto (care_hist). El Code.gs elige cuál vale.
--   Hoy la planilla está CONGELADA: el seguimiento vivo de Care sale de Hero Care (parte 5d), que manda sobre esto.
--
-- DE DÓNDE LEE
--   - peya-data-origins-pro.raw_digital_account.pj_care_site → una fila por análisis (planilla cargada a BigQuery).
--
-- CTEs QUE DEJA
--   care_site_raw     → la tabla leída como JSON (así no importa si las columnas cambian de mayúscula / minúscula).
--   care_site_filas   → una fila por análisis con sus fechas y estado.
--   care_site_billing → por billing: care_hist = análisis separados por '|', campos separados por '~':
--                       estado~fecha~cierre~ini_analisis~ini_screening~fin_screening~escalado~escalado_tipo~ticket~resultado~fin_pdf~escalado_screening~fin_carga_docs
--
-- REGLAS CLAVE
--   - Duplicados (CR4 '%duplicad%') se ignoran.
--   - Estado por CR4: satisfactorio = aprobado; fallido / doc adulterado / otro CR4 = fallido; escalado (no screening) = abierto escalado.
--   - Fechas en 'dd/mm/aaaa, hh:mm:ss' (hora local). Fecha_y_Hora a veces viene m/d y a veces d/m:
--     se usa la lectura más cercana al inicio del análisis.
-- ######################################################################################
-- =====================================================================================
-- 3c. ANÁLISIS DE CARE DEL SITE (raw_digital_account.pj_care_site), desde el 13/11/2026 (arranque del site)
--     Una fila por análisis. Inicio_An__lisis = Care empieza a analizar. Resultado_Global = APROBADO / RECHAZADO / escalado.
--     Fechas de análisis en 'dd/mm/aaaa, hh:mm:ss' (hora local); Fecha_y_Hora a veces m/d y a veces d/m:
--     se usa la lectura que queda más cerca del inicio del análisis.
--     Fin de Care = Fin_Carga_Docs (si no viene, la hora más tarde de la fila). APROBADO* = satisfactorio; cualquier otro resultado
--     (RECHAZADO, Match positivo, Escalado a TDV / Compliance / Canal...) = fallido; vacío = abierto.
-- =====================================================================================
care_site_raw AS (
  SELECT
    REGEXP_REPLACE(COALESCE(JSON_VALUE(c.j, '$.cuit_validado_arca'), JSON_VALUE(c.j, '$.CUIT_Validado__ARCA_')), r'[^0-9]', '') AS cuit,
    REGEXP_REPLACE(COALESCE(JSON_VALUE(c.j, '$.ticket_id'), JSON_VALUE(c.j, '$.Ticket_ID')), r'[~|]', '') AS ticket,
    UPPER(TRIM(REGEXP_REPLACE(COALESCE(JSON_VALUE(c.j, '$.resultado_global'), JSON_VALUE(c.j, '$.Resultado_Global')), r'[~|]', ''))) AS resultado,
    LOWER(REGEXP_REPLACE(IFNULL(COALESCE(JSON_VALUE(c.j, '$.cr4'), JSON_VALUE(c.j, '$.CR4')), ''), r'\s', '')) AS cr4,   -- CR4: si está, manda sobre el Resultado Global
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%m/%d/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))))) AS fecha_md,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))))) AS fecha_dm,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis'))))) AS ini_analisis,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF'))))) AS fin_pdf,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening'))))) AS ini_scr,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening'))))) AS fin_scr,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs'))))) AS ini_docs,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs'))))) AS fin_docs,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening'))))) AS esc_scr,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance'))))) AS esc_comp,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV'))))) AS esc_tdv,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner'))))) AS esc_partner
  -- cada fila como JSON: si el sheet cambia o le falta una columna, queda vacía en vez de romper la query
  FROM (SELECT TO_JSON_STRING(t) AS j FROM `peya-data-origins-pro.raw_digital_account.pj_care_site` t) c
),

care_site_filas AS (
  SELECT
    r.*,
    (SELECT MAX(x) FROM UNNEST([r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.fin_docs, r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x) AS ultima,
    (SELECT MIN(x) FROM UNNEST([r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x) AS escalado,
    ARRAY_TO_STRING([IF(r.esc_scr IS NOT NULL, 'Screening', NULL), IF(r.esc_comp IS NOT NULL, 'Compliance', NULL),
                     IF(r.esc_tdv IS NOT NULL, 'TDV', NULL), IF(r.esc_partner IS NOT NULL, 'Partner', NULL),
                     -- CR4: pj---escalado-compliance = Compliance · pj---escalado / -partner = Partner (pj---escalado-screening no es un escalado)
                     IF(r.cr4 LIKE '%escalado-compliance%', 'Compliance', NULL),
                     IF(r.cr4 LIKE '%escalado%' AND r.cr4 NOT LIKE '%escalado-compliance%' AND r.cr4 NOT LIKE '%escalado-screening%', 'Partner', NULL)], ', ') AS escalado_tipo,
    -- fin de Care = Fin carga docs (si no viene, la hora más tarde de la fila)
    COALESCE(r.fin_docs, (SELECT MAX(x) FROM UNNEST([r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x)) AS cierre,
    CASE
      -- pj_care_site está congelado (ya no se actualiza): un caso con resultado se toma cerrado aunque no tenga Fin Carga Docs
      WHEN r.cr4 LIKE '%satisfactorio%' THEN 'A'                       -- CR4 pj---satisfactorio
      WHEN r.cr4 LIKE '%fallido%' THEN 'F'                            -- CR4 pj---fallido / ---mandate / pj-fallido-dni
      WHEN r.cr4 LIKE '%escalado%' AND r.cr4 NOT LIKE '%escalado-screening%' THEN 'O'   -- CR4 pj---escalado / -compliance / -partner: ON HOLD, sigue en Care
      WHEN r.cr4 != '' THEN 'F'                                       -- cualquier otro CR4 (doc adulterado, escalado-screening, issue-hc, screening-ok): cerrado, no aprobado
      WHEN STARTS_WITH(r.resultado, 'APROB') THEN 'A'                  -- APROBADO / APROBADO_CON_OBS = satisfactorio
      WHEN IFNULL(r.resultado, '') != '' THEN 'F'                     -- RECHAZADO, Match positivo, Escalado a TDV / Compliance / Canal... = fallido
      ELSE 'O'                                                        -- vacío = todavía abierto
    END AS estado
  FROM (
    SELECT
      x.* EXCEPT (fecha_md, fecha_dm),
      CASE
        WHEN x.fecha_md IS NULL THEN x.fecha_dm
        WHEN x.fecha_dm IS NULL THEN x.fecha_md
        WHEN x.ini_analisis IS NOT NULL THEN
          IF(ABS(DATETIME_DIFF(x.fecha_md, x.ini_analisis, MINUTE)) <= ABS(DATETIME_DIFF(x.fecha_dm, x.ini_analisis, MINUTE)), x.fecha_md, x.fecha_dm)
        WHEN x.fecha_md > CURRENT_DATETIME('America/Argentina/Buenos_Aires') THEN x.fecha_dm
        ELSE x.fecha_md
      END AS fecha
    FROM care_site_raw x
    WHERE x.cuit IS NOT NULL AND x.cuit != ''
  ) r
  WHERE (COALESCE(r.ini_analisis, r.fecha) >= DATETIME '2026-11-12 00:00:00' OR r.cr4 != '')   -- desde que arrancó el site (o con CR4 cargado)
    AND r.cr4 NOT LIKE '%duplicad%'   -- pj-duplicado: el billing ya tiene otro caso (si no, el duplicado lo dejaba como abierto en inicio)
),

-- Por billing: todos los análisis en un texto (el tablero elige el que vale y cuenta cada cierre en su día)
--   estado~fecha~cierre~ini_analisis~ini_screening~fin_screening~escalado~escalado_tipo~ticket~resultado~fin_pdf~escalado_screening~fin_carga_docs  (separados por |)
care_site_billing AS (
  SELECT
    cb.billing_id,
    COUNT(*) AS care_site_analisis,
    STRING_AGG(CONCAT(
      f.estado, '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fecha), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.cierre), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.ini_analisis), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.ini_scr), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_scr), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.escalado), ''), '~',
      IFNULL(f.escalado_tipo, ''), '~',
      IFNULL(f.ticket, ''), '~',
      IFNULL(f.resultado, ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_pdf), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.esc_scr), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_docs), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.ini_docs), '')), '|' ORDER BY f.cierre) AS care_hist,
    MIN(f.ini_analisis) AS care_primer_inicio_analisis,
    ARRAY_AGG(f.resultado IGNORE NULLS ORDER BY f.cierre DESC LIMIT 1)[SAFE_OFFSET(0)] AS care_ultimo_resultado,
    MAX(f.cierre) AS care_ultimo_cierre
  FROM care_site_filas f
  INNER JOIN cuit_billing cb ON cb.cuit = f.cuit
  GROUP BY 1
),

-- ======== PARTE 3 · EL PASO ACTUAL  (partes/3_paso_actual.sql)
-- DETALLE · PASO ACTUAL (el corazón del funnel)
--
-- QUÉ RESUELVE
--   Junta las fechas de los partes 1 a 2d y decide, para cada billing, en qué paso está (00 a 18) y desde cuándo.
--
-- DE DÓNDE LEE
--   Solo CTEs anteriores: base, comms, site_mkt, tracker_pj, tracker_pc, site_por_billing, site_tablero_billing,
--   caretrack, compliance_estado, onboarding, estado_cuenta_hoy, ml_stream.
--
-- CTEs QUE DEJA
--   pasos        → una columna de fecha por paso (01 contactado ... 18 wallet creada) + datos de Care y canal.
--   funnel_flags → marcas auxiliares (caso cerrado fallido sin inicio de análisis, etc.).
--   funnel_base  → paso máximo alcanzado y paso para el estado actual.
--   funnel       → paso final (columna paso) y su fecha. La usa la parte 4d.
--
-- REGLAS CLAVE
--   - Entre 04 y 05 manda el ÚLTIMO movimiento: si lo último fue el error, queda en 04 (empate → 05).
--   - Si pasó al site DESPUÉS del formulario viejo y todavía no tiene caso en Care, manda el site:
--     En curso / Abandonada = 03, Enviada a Care = 06.
--   - Desde 07 (Care) en adelante, el paso más avanzado.
--   - Cerrado fallido SIN inicio de análisis = nunca pasó por Care: queda en el paso anterior.
--
-- OJO
--   La página puede mostrar los pasos renumerados; el Code.gs además reemplaza los pasos de Care con Hero Care (parte 5d).
-- --------------------------------------------------------------------------------------
pasos AS (
  SELECT
    b.billing_id,
    -- 01: contactado por MKT (comms PJ o el mail del nuevo site: el más reciente)
    sm.site_mkt_envio_ts AS f01,   -- contacto MKT = solo comunicaciones del site desde el 12/11
    -- 02: abrió una comm de MKT (o el mail del nuevo site)
    sm.site_mkt_ultima_apertura_ts AS f02,   -- la vio (abrió el mail, clic o flow de Appcues)
    -- 03: inició el site web y todavía no envió la solicitud
    -- inició el site y no envió: En curso o Abandonada (site_estado dice cuál)
    COALESCE(sp.site_inicio_ts, st.site_solicitud_ts) AS f03,
    -- 04: solo formulario (el site no deja avanzar con errores)
    COALESCE(ct.error_datos_ts,   IF(t.estado = 'Error de datos', CAST(t.fecha_tablero AS TIMESTAMP), NULL)) AS f04,
    -- 05: formulario "Para revisión" (todavía NO enviado a Care)
    COALESCE(ct.form_revision_ts, IF(t.estado = 'Para revisión', CAST(t.fecha_tablero AS TIMESTAMP), NULL)) AS f05,
    -- 06: enviado a Care (formulario derivado o solicitud del site 'Enviada a Care')
    (SELECT MAX(x) FROM UNNEST([
       CAST(COALESCE(ct.fecha_enviado_care, SAFE.PARSE_DATE('%m/%d/%Y', t.fecha_enviado_care_tablero)) AS TIMESTAMP),
       COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts)]) AS x) AS f06,
    -- ---------- CARE TRACK ----------
    COALESCE(ct.caso_creado, ct.inicio_analisis) AS f07,          -- Caso creado (incluye análisis iniciado)
    ct.fin_pdf AS f08,                                            -- Validación de documentación finalizada (antes: legajo PDF)
    ct.inicio_screening AS f09,                                   -- Screening iniciado
    co.compliance_ts AS f10,                                      -- Escalado a Compliance (solo si interviene)
    co.compliance_estado,
    ct.fin_screening AS f11,                                      -- Screening finalizado
    -- Fecha de cierre del caso = último hito de CareTrack con dato
    IF(ct.caretrack_case_status IN ('CLOSED', 'RESOLVED'),
       (SELECT MAX(x) FROM UNNEST([ct.caso_creado, ct.inicio_analisis, ct.fin_pdf, ct.inicio_screening,
                                   ct.escalado_screening, ct.fin_screening, ct.inicio_carga_docs, ct.fin_carga_docs]) AS x),
       NULL) AS f_cierre,
    -- Datos que ya no son paso del funnel (quedan como información)
    ct.inicio_analisis AS fx_inicio_analisis,
    ct.inicio_carga_docs AS fx_inicio_carga_docs,
    ct.fin_carga_docs AS fx_fin_carga_docs,
    COALESCE(ct.form_care_completed_ts, pc.form_care_completed_ts) AS fx_validacion_pc,
    -- ---------- FUNNEL ----------
    -- ML de onboarding: onboarding_live; si no está y la cuenta hoy está en proceso / OK en el stream, ya lo tiene
    COALESCE(ob.magic_link_sent,
             IF(IFNULL(ech.ml_hecho_hoy, FALSE), COALESCE(ms.ml_stream_ts, ob.ml_invitacion_site, CURRENT_TIMESTAMP()), NULL)) AS f14,
    ob.ml_invitacion_site AS f_ml_inv,
    COALESCE(ech.account_status_hoy, ob.account_status_hoy) AS account_status_hoy,   -- del stream
    ob.onboarding_started AS f15,
    ob.kyc_started AS f16,
    ob.kyc_completed AS f17,
    ob.onboarding_completed AS f18,
    ob.creation_ts AS f19,
    COALESCE(t.estado = 'Error de datos', FALSE) AS es_04,
    (sp.billing_id IS NOT NULL OR st.billing_id IS NOT NULL) AS sp_flag,   -- tiene sesión o solicitud en el site (en curso o abandonada)
    -- Para comparar el site con el formulario viejo (antes de CareTrack)
    (SELECT MAX(x) FROM UNNEST([sp.site_inicio_ts, sp.site_ultima_actividad_ts, st.site_solicitud_ts, st.site_enviada_care_ts]) AS x) AS site_ult_ts,
    COALESCE(st.site_enviada, FALSE) OR sp.site_enviado_ts IS NOT NULL AS site_enviada_flag,
    (SELECT MAX(x) FROM UNNEST([
       COALESCE(ct.error_datos_ts,   IF(t.estado = 'Error de datos', CAST(t.fecha_tablero AS TIMESTAMP), NULL)),
       COALESCE(ct.form_revision_ts, IF(t.estado = 'Para revisión',  CAST(t.fecha_tablero AS TIMESTAMP), NULL)),
       CAST(COALESCE(ct.fecha_enviado_care, SAFE.PARSE_DATE('%m/%d/%Y', t.fecha_enviado_care_tablero)) AS TIMESTAMP)]) AS x) AS form_ult_ts,
    COALESCE(t.estado = 'Para revisión', FALSE) AS es_05,
    COALESCE(t.enviado_a_care_tablero = 'SI', FALSE) OR COALESCE(st.site_enviada, FALSE) OR sp.site_enviado_ts IS NOT NULL AS es_06,
    -- Canal por el que completó (o está completando) el formulario
    CASE
      WHEN t.billing_id IS NOT NULL AND (sp.billing_id IS NOT NULL OR st.billing_id IS NOT NULL) THEN 'AMBOS'
      WHEN sp.billing_id IS NOT NULL OR st.billing_id IS NOT NULL THEN 'SITE'
      WHEN t.billing_id IS NOT NULL OR ct.error_datos_ts IS NOT NULL OR ct.form_revision_ts IS NOT NULL THEN 'FORM'
      ELSE 'NINGUNO'
    END AS canal_formulario,
    -- Compliance: pasó por Compliance (abierto o cerrado) y el caso todavía no se cerró
    COALESCE(co.compliance_estado = 'Abierto'
             AND COALESCE(ct.caretrack_case_status, '') NOT IN ('CLOSED', 'RESOLVED'), FALSE) AS es_10,
    -- Caso cerrado satisfactorio: cerrado y aprobado (con o sin observaciones)
    COALESCE(ct.caretrack_case_status IN ('CLOSED', 'RESOLVED') AND ct.fin_carga_docs IS NOT NULL   -- sin Fin Carga Docs sigue en Care
             AND ct.caretrack_resultado_analis_doc IN ('APROBADO', 'APROBADO_CON_OBS'), FALSE) AS es_13,
    -- Caso cerrado fallido: cerrado y no aprobado (RECHAZADO, Match positivo, etc.)
    COALESCE(ct.caretrack_case_status IN ('CLOSED', 'RESOLVED') AND ct.fin_carga_docs IS NOT NULL   -- sin Fin Carga Docs sigue en Care
             AND COALESCE(ct.caretrack_resultado_analis_doc, '') NOT IN ('APROBADO', 'APROBADO_CON_OBS'), FALSE) AS es_12
  FROM base b
  LEFT JOIN comms cm      ON cm.billing_id = b.billing_id
  LEFT JOIN site_mkt sm   ON sm.billing_id = b.billing_id
  LEFT JOIN tracker_pj t  ON t.billing_id  = b.billing_id
  LEFT JOIN tracker_pc pc ON pc.billing_id = b.billing_id
  LEFT JOIN caretrack ct  ON ct.billing_id = b.billing_id
  LEFT JOIN onboarding ob ON ob.billing_id = b.billing_id
  LEFT JOIN estado_cuenta_hoy ech ON ech.billing_id = CAST(b.billing_id AS STRING)
  LEFT JOIN ml_stream ms ON ms.billing_id = CAST(b.billing_id AS STRING)
  LEFT JOIN compliance_estado co ON co.billing_id = b.billing_id
  LEFT JOIN site_por_billing sp  ON sp.billing_id = b.billing_id
  LEFT JOIN site_tablero_billing st ON st.billing_id = b.billing_id
),

-- Paso actual:
--   * Solo entre 04 y 05 manda la última fecha/hora: si el último movimiento del
--     formulario fue el error (04), queda en 04 aunque antes haya pasado por 05.
--     Ej.: 04 el día 10 y 05 el día 9 -> 04.  Empate -> 05.
--   * Si el partner pasó al site DESPUÉS del formulario viejo y todavía no tiene caso en CareTrack (03 a 06),
--     manda el site: En curso / Abandonada = 03, Enviada a Care = 06.
--   * Desde 07 (CareTrack) en adelante: se toma el paso más avanzado.
--   * Caso cerrado fallido SIN caretrack_inicio_analisis = nunca pasó realmente a Care:
--     no cuenta ningún paso de CareTrack (07 a 13) y queda en el paso anterior (06, 05, 04...).
funnel_flags AS (
  SELECT
    p.*,
    (p.es_12 AND p.fx_inicio_analisis IS NULL) AS care_sin_analisis
  FROM pasos p
),

funnel_base AS (
  SELECT
    p.*,
    -- Máximo paso alcanzado: todo lo que tiene registrado (incluye CareTrack aunque no tenga inicio de análisis)
    CASE
      WHEN f19 IS NOT NULL THEN 19
      WHEN f18 IS NOT NULL THEN 18
      WHEN f17 IS NOT NULL THEN 17
      WHEN f16 IS NOT NULL THEN 16
      WHEN f15 IS NOT NULL THEN 15
      WHEN f14 IS NOT NULL THEN 14
      WHEN es_13 THEN 13                       -- cerrado satisfactorio (gana si hay ambigüedad)
      WHEN es_12 THEN 12                       -- cerrado fallido
      WHEN f11 IS NOT NULL THEN 11             -- screening finalizado
      WHEN f10 IS NOT NULL OR es_10 THEN 10     -- escalado a Compliance
      WHEN f09 IS NOT NULL THEN 9
      WHEN f08 IS NOT NULL THEN 8
      WHEN f07 IS NOT NULL THEN 7
      WHEN f06 IS NOT NULL OR es_06 THEN 6
      WHEN f05 IS NOT NULL OR es_05 THEN 5
      WHEN f04 IS NOT NULL OR es_04 THEN 4
      WHEN f03 IS NOT NULL OR sp_flag THEN 3   -- inició el site y no envió
      WHEN f02 IS NOT NULL THEN 2
      WHEN f01 IS NOT NULL THEN 1
      ELSE 0
    END AS paso_mas_avanzado,
    -- Paso para el estado actual: CareTrack (07 a 13) no cuenta si es cerrado fallido sin inicio de análisis
    CASE
      WHEN f19 IS NOT NULL THEN 19
      WHEN f18 IS NOT NULL THEN 18
      WHEN f17 IS NOT NULL THEN 17
      WHEN f16 IS NOT NULL THEN 16
      WHEN f15 IS NOT NULL THEN 15
      WHEN f14 IS NOT NULL THEN 14
      WHEN NOT care_sin_analisis AND es_13 THEN 13
      WHEN NOT care_sin_analisis AND es_12 THEN 12
      WHEN NOT care_sin_analisis AND f11 IS NOT NULL THEN 11
      WHEN NOT care_sin_analisis AND (f10 IS NOT NULL OR es_10) THEN 10
      WHEN NOT care_sin_analisis AND f09 IS NOT NULL THEN 9
      WHEN NOT care_sin_analisis AND f08 IS NOT NULL THEN 8
      WHEN NOT care_sin_analisis AND f07 IS NOT NULL THEN 7
      WHEN f06 IS NOT NULL OR es_06 THEN 6
      WHEN f05 IS NOT NULL OR es_05 THEN 5
      WHEN f04 IS NOT NULL OR es_04 THEN 4
      WHEN f03 IS NOT NULL OR sp_flag THEN 3   -- inició el site y no envió
      WHEN f02 IS NOT NULL THEN 2
      WHEN f01 IS NOT NULL THEN 1
      ELSE 0
    END AS paso_base
  FROM funnel_flags p
),

funnel AS (
  SELECT
    fb.*,
    CASE
      -- Site más nuevo que el formulario viejo y todavía sin CareTrack (03 a 06):
      -- manda el site -> En curso / Abandonada = 03, Enviada a Care = 06
      WHEN fb.paso_base BETWEEN 3 AND 6 AND fb.sp_flag AND fb.site_ult_ts IS NOT NULL
           AND (fb.form_ult_ts IS NULL OR fb.site_ult_ts > fb.form_ult_ts)
        THEN IF(fb.site_enviada_flag, 6, 3)
      -- Formulario (04 con errores / 05 OK): gana el de fecha más reciente
      WHEN fb.paso_base = 5 AND fb.f04 IS NOT NULL AND fb.f05 IS NOT NULL AND fb.f04 > fb.f05 THEN 4
      ELSE fb.paso_base
    END AS paso
  FROM funnel_base fb
),

-- ======== PARTE 4 · LA FILA POR BILLING  (partes/4_fila_por_billing.sql)
-- ######################################################################################
-- 4a · 07 · DATOS DEL PARTNER (comerciales)
--
-- QUÉ RESUELVE
--   Razón social, CUIT, provincia, zona, equipo comercial, GMV / órdenes, contacto y teléfono de cada billing.
--
-- DE DÓNDE LEE
--   - peya-bi-tools-pro.il_core.fact_orders                          → órdenes del mes cerrado (segmento HO / LO / Z).
--   - peya-bi-tools-pro.il_core.dim_partner                          → locales, CUIT, razón social, GRID de Salesforce.
--   - peya-argentina.automated_tables_reports.partners_peya_arg      → zona y equipo comercial (tipo_account).
--   - peya-data-origins-pro.cl_salesforce.account                    → razón social, ciudad, email y teléfono de SF.
--   - peya-bi-tools-pro.il_core.dim_city                             → provincia.
--   - peya-datamarts-pro.dm_fintech.fintech_priority_contacts        → teléfono principal verificado.
--
-- CTEs QUE DEJA
--   ordenes_lm         → órdenes del mes pasado por local.
--   partners_base      → una fila por (billing, partner) con sus datos y ajustes comerciales.
--   contratos          → una fila por billing (lo usa la parte 4d como tabla principal de datos).
--   zonas_contrato     → zonas del billing, primero la de mayor GMV.
--   contacts_by_billing → teléfono verificado.
-- ######################################################################################
-- =====================================================================================
-- 4. DATOS COMERCIALES Y ENTIDADES
-- =====================================================================================
ordenes_lm AS (
  SELECT
    o.restaurant.id AS partner_id,
    COUNT(DISTINCT o.order_id) AS orders_lm,
    COALESCE(SUM(o.total_amount + o.shipping_amount + IFNULL(o.serviceFee.service_fee_amount, 0)), 0) AS gmv_lm
  FROM `peya-bi-tools-pro.il_core.fact_orders` o
  WHERE o.order_status = 'CONFIRMED'
    AND o.registered_date >= DATE_TRUNC(CURRENT_DATE(), MONTH) - INTERVAL 1 MONTH
    AND o.registered_date < DATE_TRUNC(CURRENT_DATE(), MONTH)
    AND o.country_id = 3
  GROUP BY 1
),

partners_base AS (
  SELECT
    p.partner_id,
    p.partner_name,
    p.salesforce_id AS grid,
    b.billing_id,
    b.wave,
    b.enforcement_date,
    b.original_wave,
    p.billingInfo.rut AS rut,
    p.account_owner,
    a.Legal_Name AS razon_social,
    a.Account_Email AS mail_sf,
    a.Phone AS phone_sf,
    a.BillingAddress.City AS city,                           -- ciudad de facturación del account de Salesforce
    -- AJUSTES COMERCIALES:
    ppa.zona_account AS partner_zona_account,                -- Zona del partner (alimenta 'equipos' agrupado)
    ppa.tipo_account AS partner_equipo,                      -- Tipo de account de Salesforce (TB AMBA, TB INT, GD, etc.)
    ppa.zona_city,
    ci.state.state_name AS provincia,
    p.is_darkstore,
    p.is_active,
    p.partner_status,
    CASE WHEN ppa.zona_account LIKE 'AI Agent' THEN 0 ELSE 1 END AS has_am,
    COALESCE(ol.orders_lm, 0) AS orders_lm,
    COALESCE(ol.gmv_lm, 0) AS gmv_lm
  FROM base b
  LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` p
    ON b.billing_id = CAST(p.billingInfo.billing_info_id AS STRING)
  LEFT JOIN `peya-data-origins-pro.cl_salesforce.account` AS a
    ON a.GRID = p.salesforce_id
  LEFT JOIN (
    SELECT partner_id, tipo_account, zona_account, city_id, zona_city
    FROM `peya-argentina.automated_tables_reports.partners_peya_arg`
    QUALIFY ROW_NUMBER() OVER (PARTITION BY partner_id) = 1
  ) ppa
    ON p.partner_id = ppa.partner_id
  LEFT JOIN `peya-bi-tools-pro.il_core.dim_city` ci
    ON ppa.city_id = ci.city_id
  LEFT JOIN ordenes_lm ol
    ON ol.partner_id = p.partner_id
  -- 1 fila por (billing_id, partner_id); los contratos sin partner quedan con partner_id NULL
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY b.billing_id, p.partner_id
    ORDER BY p.is_active DESC
  ) = 1
),

contratos AS (
  SELECT
    billing_id,
    ANY_VALUE(wave) AS wave,
    ANY_VALUE(enforcement_date) AS enforcement_date,
    ANY_VALUE(original_wave) AS original_wave,
    ANY_VALUE(rut) AS rut,
    ANY_VALUE(razon_social) AS razon_social,
    COUNT(DISTINCT partner_id) AS qty_locales,
    COUNT(DISTINCT IF(is_darkstore, partner_id, NULL)) AS qty_locales_dark,
    COUNT(DISTINCT IF(is_active, partner_id, NULL)) AS qty_locales_activos,
    COUNT(DISTINCT IF(partner_status IN ('ON_LINE', 'RETENTION'), partner_id, NULL)) AS qty_locales_elegibles,   -- locales en ON_LINE o RETENTION
    SUM(orders_lm) AS orders_lm,
    SUM(gmv_lm) AS gmv_lm,
    MAX(has_am) AS has_am,
    STRING_AGG(DISTINCT CAST(partner_id AS STRING), ', ') AS partner_ids,
    MAX(CASE WHEN partner_equipo LIKE '%TOP BRANDS%' THEN 1 ELSE 0 END) AS ranking_equipo,
    -- TRUE solo si TODOS los locales del billing son TOP BRANDS INTERIOR (un equipo NULL cuenta como "no")
    LOGICAL_AND(COALESCE(UPPER(TRIM(partner_equipo)), '') = 'TOP BRANDS INTERIOR') AS todos_top_brands_interior,
    ARRAY_AGG(
      STRUCT(
        partner_id, 
        partner_name, 
        grid, 
        account_owner, 
        partner_equipo, 
        partner_zona_account, 
        zona_city, 
        provincia, 
        phone_sf, 
        mail_sf,
        city
      )
      ORDER BY gmv_lm DESC
      LIMIT 1
    )[OFFSET(0)] AS principal
  FROM partners_base
  GROUP BY 1
),

-- Zonas de los locales de cada billing, primero la de mayor GMV del mes pasado
zonas_contrato AS (
  SELECT
    billing_id,
    STRING_AGG(zona, ', ' ORDER BY gmv DESC, zona) AS equipos
  FROM (
    SELECT billing_id, partner_zona_account AS zona, SUM(gmv_lm) AS gmv
    FROM partners_base
    WHERE partner_zona_account IS NOT NULL
    GROUP BY 1, 2
  )
  GROUP BY 1
),

contacts_by_billing AS (
  SELECT
    CAST(contract_id AS STRING) AS contract_id,
    ANY_VALUE(main_phone) AS main_phone
  FROM `peya-datamarts-pro.dm_fintech.fintech_priority_contacts`
  GROUP BY 1
),

-- ######################################################################################
-- 4b · 08 · INFO ADICIONAL (wallet en dim_accounts, emails)
--
-- QUÉ RESUELVE
--   Datos de apoyo para la Lista de seguimiento: estado en dim_accounts (enforcement, CVU) y emails de facturación,
--   marcando los emails que se repiten en más de un billing.
--
-- DE DÓNDE LEE
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts → enforcement, CVU.
--   - peya-data-origins-pro.cl_billing_2.account          → email del contrato.
--
-- CTEs QUE DEJA
--   wallet_dim, billing_account, duplicated_emails.
-- ######################################################################################
-- =====================================================================================
-- 6. INFO ADICIONAL (traída de la query de seguimiento PJ)
-- =====================================================================================
wallet_dim AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    LOGICAL_OR(creation_timestamp IS NOT NULL AND account_status = 'OK') AS has_wallet,
    MAX(CASE WHEN account_status = 'OK' THEN creation_timestamp END) AS wallet_creation_timestamp,
    ARRAY_AGG(account_status IGNORE NULLS ORDER BY creation_timestamp DESC LIMIT 1)[SAFE_OFFSET(0)] AS account_status,
    ARRAY_AGG(enforcement_step IGNORE NULLS ORDER BY creation_timestamp DESC LIMIT 1)[SAFE_OFFSET(0)] AS enforcement_step,
    MIN(DATE(enforcement_date)) AS enforcement_date
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
  WHERE is_employee IS FALSE
    AND billing_id IS NOT NULL
  GROUP BY 1
),

-- Email del contrato en billing y emails que se repiten en más de un billing
billing_account AS (
  SELECT
    CAST(a.billing_info_id AS STRING) AS billing_id,
    a.email
  FROM `peya-data-origins-pro.cl_billing_2.account` a
  WHERE a.country_id = 3
    AND a.is_test = FALSE
  QUALIFY ROW_NUMBER() OVER (PARTITION BY a.billing_info_id ORDER BY a.last_updated DESC) = 1
),

duplicated_emails AS (
  SELECT email
  FROM `peya-data-origins-pro.cl_billing_2.account`
  WHERE country_id = 3
    AND is_test = FALSE
    AND email NOT IN ('pw-winback@pedidosya.com')
  GROUP BY email
  HAVING COUNT(DISTINCT billing_info_id) > 1
),

-- ######################################################################################
-- 4c · 09 · MENÚ COMPARTIDO Y AM ASIGNADO
--
-- QUÉ RESUELVE
--   - Si el billing tiene locales con menú compartido (target, BackOffice o Salesforce).
--   - Qué AM tiene asignado cada billing (Wave X).
--
-- DE DÓNDE LEE
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj       → flag de menú del target.
--   - peya-bi-tools-pro.il_core.dim_partner, peya-data-origins-pro.cl_salesforce.account → menú en BO / SF.
--   - peya-datamarts-pro.dm_digital_accounts.tracker_pj_AM_competencia    → AM asignado (sheet de AMs cargado a BigQuery).
--
-- CTEs QUE DEJA
--   menu_target, menus_compartidos_ar, menu_billing, am_competencia (última carga con AM por billing).
-- ######################################################################################
-- =====================================================================================
-- 7. MENÚ COMPARTIDO (target, BackOffice y Salesforce)
-- =====================================================================================
-- Flag del target PJ: se toma la última carga de cada billing (sirve también para los inactivos)
menu_target AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    ARRAY_AGG(tiene_menu_compartido IGNORE NULLS ORDER BY _ingestedAt DESC LIMIT 1)[SAFE_OFFSET(0)] AS flag_menu_compartido_target
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`
  WHERE billing_id IS NOT NULL
  GROUP BY 1
),

-- Menús usados por más de un local vigente en AR
menus_compartidos_ar AS (
  SELECT
    menu_id,
    COUNT(DISTINCT partner_id) AS qty_locales_compartiendo
  FROM `peya-bi-tools-pro.il_core.dim_partner`
  WHERE country_id = 3
    AND menu_id IS NOT NULL
    AND partner_status IN ('ON_LINE', 'RETENTION', 'PENDING', 'UPDATING')
  GROUP BY menu_id
  HAVING COUNT(DISTINCT partner_id) > 1
),

-- Por billing: si algún local vigente tiene menú compartido en BO o en Salesforce
menu_billing AS (
  SELECT
    CAST(p.billingInfo.billing_info_id AS STRING) AS billing_id,
    COUNT(DISTINCT p.partner_id) AS total_locales_en_filtro,
    STRING_AGG(DISTINCT p.partner_status, ', ' ORDER BY p.partner_status) AS estados_locales,
    LOGICAL_OR(mc.menu_id IS NOT NULL) AS menu_compartido_bo,
    LOGICAL_OR(sf.Shared_Menu IS NOT NULL) AS menu_compartido_sf,
    COUNT(DISTINCT IF(mc.menu_id IS NOT NULL OR sf.Shared_Menu IS NOT NULL, p.partner_id, NULL)) AS qty_locales_menu_compartido,
    STRING_AGG(DISTINCT IF(mc.menu_id IS NOT NULL, CAST(p.menu_id AS STRING), NULL), ', ') AS menu_ids_compartidos
  FROM `peya-bi-tools-pro.il_core.dim_partner` p
  LEFT JOIN `peya-data-origins-pro.cl_salesforce.account` sf
    ON sf.GRID = p.salesforce_id
  LEFT JOIN menus_compartidos_ar mc
    ON p.menu_id = mc.menu_id
  WHERE p.country_id = 3
    AND p.billingInfo.billing_info_id IS NOT NULL
    AND p.partner_status IN ('ON_LINE', 'RETENTION', 'PENDING', 'UPDATING')
  GROUP BY 1
),

-- Asignación de AM (Wave X, tracker_pj_AM_competencia): última carga con AM por billing
am_competencia AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    partner_account_owner AS am_asignado_owner,
    account_competencia,
    am_email,
    _ingestedAt AS am_asignacion_ts
  FROM `peya-datamarts-pro.dm_digital_accounts.tracker_pj_AM_competencia`
  WHERE billing_id IS NOT NULL
    AND NULLIF(TRIM(partner_account_owner), '') IS NOT NULL   -- una carga posterior vacía no pisa la asignación
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_id AS STRING) ORDER BY _ingestedAt DESC) = 1
),

-- ######################################################################################
-- 4d · 10 · TABLA POR BILLING (la fila base de bq_tablero)
--
-- QUÉ RESUELVE
--   Une todo lo anterior en UNA FILA POR BILLING: paso, fechas de cada paso, datos comerciales, site, Care, AM.
--   Es lo que antes era "la query mínima" del tablero.
--
-- DE DÓNDE LEE
--   CTEs de los partes 1 a 4c (base, contratos, funnel, caretrack, site_*, care_site_billing, site_mkt, am_competencia...)
--   y peya-bi-tools-pro.il_core.dim_billing_info (email de facturación si falta en SF).
--
-- CTEs QUE DEJA
--   tablero  → una fila por billing. Si un billing aparece en varias waves, se queda con su ÚLTIMA wave real
--              (las waves de salida van al final).
--   tab_cuit → billing → CUIT limpio (solo números). Lo usan los partes 5a a 5d para cruzar por CUIT.
--
-- REGLAS CLAVE
--   - estado (activo / inactivo) sale de estado_target (parte 1).
--   - La columna "estado" del paso se escribe como '06 - Enviado a Care', etc.
-- ######################################################################################
-- ===== tabla del tablero (una fila por billing) =====
tablero AS (
SELECT
  c.billing_id AS billing_id,
  c.rut,
  c.razon_social,
  CONCAT(FORMAT('%02d', f.paso), ' - ', [
    'No contactado por MKT',
    'Contactado por MKT',
    'Formulario no completado por el partner',
    'Inició el site web (sin enviar)',
    'Formulario completado por el partner con errores',
    'Formulario completado por partner OK (Para revisión)',
    'En cola / Derivado a Partner Care',
    'CareTrack: Caso Creado',
    'CareTrack: Validación de Documentación Finalizada',
    'CareTrack: Screening Iniciado',
    'CareTrack: Escalado a Compliance',
    'CareTrack: Screening Finalizado',
    'CareTrack: Caso Cerrado Fallido',
    'CareTrack: Caso Cerrado Satisfactorio',
    'Magic Link enviado',
    'Onboarding Started',
    'KYC Started',
    'KYC Completed',
    'Onboarding Completed',
    'Wallet Creada'
  ][OFFSET(f.paso)],
    IF(f.paso = 10 AND f.compliance_estado IS NOT NULL, CONCAT(' (', f.compliance_estado, ')'), '')) AS wallet_status,
  f.paso_mas_avanzado,
  f.care_sin_analisis,                                  -- TRUE = cerrado fallido sin inicio de análisis: no cuenta como paso por Care

  -- Formulario: canal y detalle del site
  f.canal_formulario,                                   -- FORM / SITE / AMBOS / NINGUNO
  CASE
    WHEN COALESCE(st.site_enviada, FALSE) OR sp.site_enviado_ts IS NOT NULL THEN 'Enviada a Care'
    WHEN COALESCE(st.site_en_curso, sp.site_en_curso, FALSE) THEN 'En curso (sin enviar)'
    WHEN st.billing_id IS NOT NULL OR sp.billing_id IS NOT NULL THEN 'Abandonada'
  END AS site_estado,
  sp.site_paso_actual,                                  -- último paso del site (COMPANY, PERSON, DOCUMENTS...)
  COALESCE(st.site_case_id_tablero, sp.site_case_id) AS site_case_id,
  IF(TIME(sp.site_inicio_ts) = TIME '00:00:00', DATETIME(sp.site_inicio_ts), DATETIME(sp.site_inicio_ts, 'America/Argentina/Buenos_Aires')) AS site_fecha_inicio,   -- fechas sin hora (00:00) no se pasan a hora AR, igual que fecha_03
  IF(TIME(COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts)) = TIME '00:00:00', DATETIME(COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts)), DATETIME(COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts), 'America/Argentina/Buenos_Aires')) AS site_fecha_envio,   -- cuando envió (NULL si todavía no envió)
  IF(TIME(st.site_enviada_care_ts) = TIME '00:00:00', DATETIME(st.site_enviada_care_ts), DATETIME(st.site_enviada_care_ts, 'America/Argentina/Buenos_Aires')) AS site_fecha_enviada_care,
  DATETIME(sm.site_mkt_envio_ts, 'America/Argentina/Buenos_Aires')     AS site_mkt_fecha_envio,      -- comunicación de MKT del site desde el 12/11 (Braze + Appcues)
  DATETIME(sm.site_mkt_apertura_ts, 'America/Argentina/Buenos_Aires')  AS site_mkt_fecha_apertura,   -- lo abrió (o hizo clic)

  c.qty_locales,
  c.partner_ids,                                             -- todos los locales del billing (para la vista por partner)
  COALESCE(c.qty_locales_activos, 0) >= 2 AS es_multipartner,      -- 2 o más locales activos en el billing
  COALESCE(c.qty_locales_elegibles, 0) = 0 AS no_elegible,          -- NO ELEGIBLE: ningún local en ON_LINE ni RETENTION
  c.gmv_lm,
  c.principal.account_owner AS account_owner,
  zc.equipos AS partner_zona_account,                         -- zonas de todos los locales del billing (AI Agent, CAPINOR...)
  c.principal.partner_equipo AS partner_equipo,              -- equipo del account de Salesforce (TOP BRANDS AMBA, GROWTH & DEVELOPMENT...)
  c.principal.city AS city,                                  -- BillingAddress.City de Salesforce (local principal)
  COALESCE(bi.email, c.principal.mail_sf) AS email_billing,
  de.email IS NOT NULL AS email_duplicado,                         -- el email del billing está en otro billing

  -- Menú compartido
  COALESCE(mt.flag_menu_compartido_target, FALSE)
    OR COALESCE(mb.menu_compartido_bo, FALSE)
    OR COALESCE(mb.menu_compartido_sf, FALSE) AS tiene_menu_compartido,   -- TRUE si lo marca cualquiera de las 3 fuentes
  cb.main_phone AS priority_main_phone,
  c.principal.partner_id AS partner_id,
  c.principal.partner_name AS partner_name,
  du.wave AS Wave,                                    -- wave tal cual viene en dim_accounts (última carga; NULL = no está en dim_accounts)
  c.enforcement_date AS Fecha_Enforcement,

  -- Wave original y estado (lista inicial de cada wave)
  et.wave_original AS wave_seguimiento,               -- última wave real del billing (lista inicial de esa wave); usar con 'estado'
  -- estado del billing en su wave de seguimiento (sale del target):
  --   inactivo = su último registro en el target es Partners Inactivos / excluidos_sale,
  --              o ya no aparece en la última carga del target
  --   activo   = su último registro sigue en una wave real
  --   billings que nunca estuvieron en el target: inactivo si en dim_accounts están en una wave de salida
  --   (Wave X: 1107 iniciales = 1098 activos + 7 Partners Inactivos + 2 excluidos_sale)
  CASE
    WHEN tu.billing_id IS NOT NULL THEN
      IF(LOWER(TRIM(tu.wave_ultimo_registro)) IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales')
         OR NOT tu.en_ultima_carga, 'inactivo', 'activo')
    WHEN LOWER(TRIM(REGEXP_REPLACE(du.wave, r'(?i)_PJ$', ''))) IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales')
      THEN 'inactivo'
    ELSE 'activo'
  END AS estado,
  ct.caretrack_resultado_analis_doc,
  ct.caretrack_case_status,
  f.compliance_estado,                                 -- Abierto / Cerrado OK / Cerrado No OK (NULL = no pasó por Compliance)

  -- Ventas del último mes cerrado y clasificación
  c.orders_lm AS ordenes_ultimo_mes_cerrado,
  CASE
    WHEN COALESCE(c.orders_lm, 0) >= 30 THEN 'HO'   -- 30 o más órdenes
    WHEN COALESCE(c.orders_lm, 0) >= 1  THEN 'LO'   -- 1 a 29
    ELSE 'Z'                                        -- sin órdenes
  END AS ho_lo_z,

  -- Money retention (booleano)
  CASE
    WHEN COALESCE(wd.has_wallet, FALSE) OR wd.account_status = 'OK' THEN FALSE
    WHEN wd.enforcement_step = 'RETENTION'
         OR COALESCE(wd.enforcement_date, DATE(c.enforcement_date)) <= CURRENT_DATE() THEN TRUE
    ELSE FALSE
  END AS en_money_retention,

  -- Fechas por paso del funnel, con hora (hora Argentina)
  IF(TIME(f.f01) = TIME '00:00:00', DATETIME(f.f01), DATETIME(f.f01, 'America/Argentina/Buenos_Aires')) AS fecha_01_contactado_mkt,
  IF(TIME(f.f02) = TIME '00:00:00', DATETIME(f.f02), DATETIME(f.f02, 'America/Argentina/Buenos_Aires')) AS fecha_02_interactuo_sin_formulario,
  IF(TIME(f.f03) = TIME '00:00:00', DATETIME(f.f03), DATETIME(f.f03, 'America/Argentina/Buenos_Aires')) AS fecha_03_site_iniciado,
  IF(TIME(f.f04) = TIME '00:00:00', DATETIME(f.f04), DATETIME(f.f04, 'America/Argentina/Buenos_Aires')) AS fecha_04_formulario_con_errores,
  IF(TIME(f.f05) = TIME '00:00:00', DATETIME(f.f05), DATETIME(f.f05, 'America/Argentina/Buenos_Aires')) AS fecha_05_formulario_ok,
  IF(TIME(f.f06) = TIME '00:00:00', DATETIME(f.f06), DATETIME(f.f06, 'America/Argentina/Buenos_Aires')) AS fecha_06_derivado_partner_care,
  DATETIME(f.f07) AS fecha_07_caretrack_caso_creado,
  DATETIME(f.f08) AS fecha_08_caretrack_validacion_documentacion,
  DATETIME(f.f09) AS fecha_09_caretrack_inicio_screening,
  DATETIME(f.f10) AS fecha_10_caretrack_escalado_compliance,
  DATETIME(f.f11) AS fecha_11_caretrack_fin_screening,
  IF(f.es_12 AND NOT f.care_sin_analisis, DATETIME(f.f_cierre), NULL) AS fecha_12_caso_cerrado_fallido,
  IF(f.es_13, DATETIME(f.f_cierre), NULL) AS fecha_13_caso_cerrado_satisfactorio,
  IF(TIME(f.f14) = TIME '00:00:00', DATETIME(f.f14), DATETIME(f.f14, 'America/Argentina/Buenos_Aires')) AS fecha_14_magic_link,
  DATETIME(f.f_ml_inv, 'America/Argentina/Buenos_Aires') AS fecha_ml_invitacion_site,   -- ML de invitación al site (no cuenta como paso 14)
  f.account_status_hoy,   -- estado de la cuenta hoy (INCOMPLETE = todavía no completó el site)
  csb.care_hist,
  IF(TIME(f.f15) = TIME '00:00:00', DATETIME(f.f15), DATETIME(f.f15, 'America/Argentina/Buenos_Aires')) AS fecha_15_onboarding_started,
  IF(TIME(f.f16) = TIME '00:00:00', DATETIME(f.f16), DATETIME(f.f16, 'America/Argentina/Buenos_Aires')) AS fecha_16_kyc_started,
  IF(TIME(f.f17) = TIME '00:00:00', DATETIME(f.f17), DATETIME(f.f17, 'America/Argentina/Buenos_Aires')) AS fecha_17_kyc_completed,
  IF(TIME(f.f18) = TIME '00:00:00', DATETIME(f.f18), DATETIME(f.f18, 'America/Argentina/Buenos_Aires')) AS fecha_18_onboarding_completed,
  IF(TIME(f.f19) = TIME '00:00:00', DATETIME(f.f19), DATETIME(f.f19, 'America/Argentina/Buenos_Aires')) AS fecha_19_wallet_creada,

  -- Fechas de CareTrack que ya no son paso del funnel (solo información)
  DATETIME(f.fx_inicio_analisis) AS fecha_caretrack_inicio_analisis,
  -- AM asignado (Wave X, tracker_pj_AM_competencia); NULL si el billing no está asignado
  amc.am_asignado_owner,
  amc.account_competencia,
  amc.am_email,
  DATETIME(amc.am_asignacion_ts, 'America/Argentina/Buenos_Aires') AS am_asignacion_fecha
FROM base b
INNER JOIN contratos c           ON c.billing_id  = b.billing_id
JOIN funnel f                    ON f.billing_id  = b.billing_id
LEFT JOIN `peya-bi-tools-pro.il_core.dim_billing_info` bi
  ON CAST(bi.billing_info_id AS STRING) = c.billing_id
LEFT JOIN zonas_contrato zc      ON zc.billing_id = c.billing_id
LEFT JOIN contacts_by_billing cb ON cb.contract_id = c.billing_id
LEFT JOIN caretrack ct           ON ct.billing_id = b.billing_id
LEFT JOIN wallet_dim wd          ON wd.billing_id = c.billing_id
LEFT JOIN estado_target et       ON et.billing_id = b.billing_id
LEFT JOIN dim_ult du             ON du.billing_id = b.billing_id
LEFT JOIN target_ultimo tu       ON tu.billing_id = b.billing_id
LEFT JOIN billing_account ba     ON ba.billing_id = c.billing_id
LEFT JOIN duplicated_emails de   ON de.email      = ba.email
LEFT JOIN menu_target mt         ON mt.billing_id = b.billing_id
LEFT JOIN menu_billing mb        ON mb.billing_id = b.billing_id
LEFT JOIN site_por_billing sp    ON sp.billing_id = b.billing_id
LEFT JOIN site_tablero_billing st ON st.billing_id = b.billing_id
LEFT JOIN care_site_billing csb ON csb.billing_id = b.billing_id
LEFT JOIN site_mkt sm             ON sm.billing_id = b.billing_id
LEFT JOIN am_competencia amc      ON amc.billing_id = b.billing_id

-- 1 fila por billing: su ÚLTIMA wave real (Partners Inactivos / excluidos_sale son destinos de salida).
--   Pasó de bulk_setup a wave X           -> wave_original = wave X, activo
--   Estuvo en wave X y hoy está fuera/inactivo -> wave_original = wave X, inactivo
WHERE TRUE
QUALIFY ROW_NUMBER() OVER (
  PARTITION BY b.billing_id
  ORDER BY
    IF(LOWER(TRIM(et.wave_original)) IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales'), 1, 0),
    et.ultima_carga_en_wave DESC
) = 1
),
tab_cuit AS (SELECT billing_id, REGEXP_REPLACE(CAST(rut AS STRING), r'[^0-9]', '') AS cuit FROM tablero WHERE rut IS NOT NULL),

-- ======== PARTE 5 · LOS DATOS DE CONTEXTO Y EL RESULTADO FINAL  (partes/5_datos_de_contexto.sql)
-- ######################################################################################
-- 5a · 11 · COLUMNAS CON PREFIJO: CUENTA, WALLET, RL, MKT DEL SITE, WAVE, KYC
--
-- QUÉ RESUELVE
--   Lo que antes el Code.gs consultaba aparte, llevado a una fila por billing. Cada CTE termina como un grupo
--   de columnas con prefijo en el SELECT final (parte 5e). El Code.gs separa las columnas por ese prefijo.
--
-- CTEs QUE DEJA (y su prefijo)
--   l_estado_cuenta → ec_*  : estado de la cuenta hoy y fecha del ML      (stream_rr_digital_account + journal)
--   l_wallets_da    → wda_* : wallet creada y su fecha                    (onboarding_live, account_status = 'OK')
--   l_diag          → dg_*  : diagnóstico del Representante Legal: qué falta de los 8 campos obligatorios, DNI y CUIT
--                             (cl_billing_2.account + legal_member, sobre los billings del target y de dim_accounts)
--   l_mail_site     → ms_*  : mail de MKT del site: envío, primera y última apertura, días
--                             (Braze + Appcues + vp_users + dim_partner)
--   l_dim_waves     → dw_*  : wave del billing en digital_account (solo las que cuentan: sin waves de salida;
--                             bulk_setup solo persona jurídica = CUIT que empieza con 3)
--   l_onb           → ok_*  : onboarding completed y último evento de KYC con su error (journal_activity)
--
-- OJO
--   No renombrar estas columnas: el Code.gs las busca por nombre (ver TABLA_COLS en Code.gs).
-- ######################################################################################
-- ===== datos que antes se consultaban aparte, llevados a una fila por billing =====
-- estado_cuenta (columnas ec_*)
l_estado_cuenta AS (
  SELECT * FROM (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, x.* EXCEPT (billing_id) FROM (WITH ev AS (
      SELECT
        data.id AS digital_account_id,
        CAST(data.account_id AS STRING) AS billing_id,
        UPPER(CAST(data.status AS STRING)) AS account_status,
        COALESCE(SAFE_CAST(CAST(data.last_updated AS STRING) AS TIMESTAMP),
                 TIMESTAMP_MILLIS(SAFE_CAST(CAST(data.last_updated AS STRING) AS INT64))) AS ts,
        data.last_updated
      FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
      WHERE (_PARTITIONDATE >= CURRENT_DATE() - 30 OR _PARTITIONDATE IS NULL)
        AND data.account_id IS NOT NULL
    ),
    ult AS (
      SELECT * FROM ev
      QUALIFY ROW_NUMBER() OVER (PARTITION BY digital_account_id ORDER BY last_updated DESC) = 1
    ),
    -- fecha del ML de onboarding: último USER_SEND_MAGIC_LINK del journal (data.external_created_date) de la cuenta en proceso / OK;
    -- si no hay, la primera vez que pasó a IN_PROCESS / OK
    jml AS (
      SELECT u.billing_id, MAX(j.data.external_created_date) AS j_ts
      FROM ult u
      JOIN `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account_journal_activity` j
        ON j.data.digital_account_id = u.digital_account_id
      WHERE (j._PARTITIONDATE IS NULL OR j._PARTITIONDATE IS NOT NULL)
        AND j.data.sub_type = 'USER_SEND_MAGIC_LINK'
        AND u.account_status IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')
      GROUP BY 1
    ),
    ml AS (
      SELECT x.billing_id, COALESCE(MAX(jml.j_ts), MIN(x.primera)) AS ml_ts
      FROM (
        SELECT billing_id, ts AS primera FROM ev WHERE account_status IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')
      ) x
      LEFT JOIN jml ON jml.billing_id = x.billing_id
      GROUP BY 1
    )
    SELECT u.billing_id,
      STRING_AGG(DISTINCT u.account_status, ', ') AS account_status,
      FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', DATETIME(ANY_VALUE(ml.ml_ts), 'America/Argentina/Buenos_Aires')) AS ml_ts
    FROM ult u
    LEFT JOIN ml ON ml.billing_id = u.billing_id
    WHERE u.account_status != 'DISABLED'
    GROUP BY 1
  ) x
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id) = 1
),
-- wallets_da (columnas wda_*)
l_wallets_da AS (
  SELECT * FROM (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, x.* EXCEPT (billing_id) FROM (SELECT CAST(billing_id AS STRING) AS billing_id,
      FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', DATETIME(MIN(COALESCE(SAFE_CAST(account_created AS TIMESTAMP), SAFE_CAST(kyc_completed AS TIMESTAMP),
        SAFE_CAST(onboarding_started AS TIMESTAMP), SAFE_CAST(magic_link_sent AS TIMESTAMP))), 'America/Argentina/Buenos_Aires')) AS creada
    FROM `peya-datamarts-pro.dm_digital_accounts.onboarding_live`
    WHERE billing_id IS NOT NULL AND account_status = 'OK'
    GROUP BY 1
  ) x
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id) = 1
),
-- diag (columnas dg_*)
l_diag AS (
  SELECT * FROM (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, x.* EXCEPT (billing_id) FROM (WITH target_billings AS (
      SELECT DISTINCT SAFE_CAST(billing_id AS INT64) AS billing_id FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj` WHERE billing_id IS NOT NULL
      UNION DISTINCT
      SELECT DISTINCT SAFE_CAST(billing_id AS INT64) FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
      WHERE billing_id IS NOT NULL AND (ENDS_WITH(UPPER(TRIM(wave)), '_PJ') OR UPPER(TRIM(wave)) = 'BULK_SETUP')
    ),
    billing_acc AS (
      SELECT a.billing_info_id AS billing_id,
        ARRAY_AGG(TRIM(CAST(a.company_number AS STRING)) IGNORE NULLS ORDER BY IF(a.company_number LIKE '3%', 0, 1) LIMIT 1)[SAFE_OFFSET(0)] AS cuit_empresa,
        IF(LOGICAL_OR(a.company_number LIKE '3%'), 'Persona Jurídica', 'Persona Física') AS tipo_persona
      FROM `peya-data-origins-pro.cl_billing_2.account` a
      JOIN target_billings tb ON a.billing_info_id = tb.billing_id
      WHERE a.is_test = FALSE
      GROUP BY 1
    ),
    da_live AS (
      SELECT data.account_id AS billing_id, data.status AS status_cuenta, data.date_created AS da_date_created,
        data.credential.magic_link_code AS magic_link_code
      FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
      WHERE (_PARTITIONDATE IS NULL OR _PARTITIONDATE >= DATE_SUB(CURRENT_DATE(), INTERVAL 90 DAY))
      QUALIFY ROW_NUMBER() OVER (PARTITION BY data.account_id ORDER BY messageTimestamp DESC) = 1
    ),
    rl_eval AS (
      -- los 8 campos obligatorios del Representante Legal (Ingeniería)
      SELECT
        company_number, complete_name, last_updated, date_created, document_number, tax_id,
        (complete_name IS NOT NULL AND TRIM(complete_name) != '' AND
         tax_id IS NOT NULL AND TRIM(tax_id) != '' AND NOT tax_id LIKE '3%' AND
         document_number IS NOT NULL AND TRIM(document_number) != '' AND
         email IS NOT NULL AND TRIM(email) != '' AND
         phone IS NOT NULL AND TRIM(phone) != '' AND
         gender IS NOT NULL AND TRIM(gender) != '' AND
         birth_date IS NOT NULL AND
         nationality IS NOT NULL AND TRIM(nationality) != '') AS is_rl_complete,
        ARRAY_TO_STRING([
          CASE WHEN complete_name IS NULL OR TRIM(complete_name) = '' THEN 'completeName' END,
          CASE WHEN tax_id IS NULL OR TRIM(tax_id) = '' THEN 'taxId' WHEN tax_id LIKE '3%' THEN 'taxId (inválido: CUIT empresa)' END,
          CASE WHEN document_number IS NULL OR TRIM(document_number) = '' THEN 'documentNumber' END,
          CASE WHEN email IS NULL OR TRIM(email) = '' THEN 'email' END,
          CASE WHEN phone IS NULL OR TRIM(phone) = '' THEN 'phone' END,
          CASE WHEN gender IS NULL OR TRIM(gender) = '' THEN 'gender' END,
          CASE WHEN birth_date IS NULL THEN 'birthDate' END,
          CASE WHEN nationality IS NULL OR TRIM(nationality) = '' THEN 'nationality' END
        ], ', ') AS campos_faltantes_rl
      FROM `peya-data-origins-pro.cl_billing_2.legal_member`
      WHERE company_number_country_iso = 'AR'
        AND role = 'LEGAL_REPRESENTATIVE'
        AND company_number IN (SELECT cuit_empresa FROM billing_acc)
    ),
    rl_members AS (
      -- si hay más de un RL: el más completo y, si no, el más reciente
      SELECT * FROM rl_eval
      QUALIFY ROW_NUMBER() OVER (PARTITION BY company_number ORDER BY IF(is_rl_complete, 1, 2), last_updated DESC, date_created DESC) = 1
    )
    SELECT
      CAST(b.billing_id AS STRING) AS billing_id,
      CASE
        WHEN da.status_cuenta = 'OK' THEN 'OK: Cuenta activa y operativa'
        WHEN da.status_cuenta = 'IN_PROCESS' AND da.magic_link_code IS NOT NULL AND da.magic_link_code != ''
          THEN 'EN PROCESO: Magic Link generado vigente'
        WHEN b.tipo_persona = 'Persona Jurídica' AND rl.complete_name IS NULL
          THEN 'Cargar Representante Legal en SF'
        WHEN b.tipo_persona = 'Persona Jurídica' AND rl.is_rl_complete IS FALSE
          THEN CONCAT('Completar en SF: ', rl.campos_faltantes_rl)
        WHEN da.status_cuenta = 'INCOMPLETE' AND rl.last_updated > da.da_date_created AND rl.is_rl_complete IS TRUE
          THEN 'PENDIENTE RETRY: Datos del RL completados en SF después de crear la cuenta. Reprocesar emisión de Wallet / Magic Link'
        WHEN da.status_cuenta = 'INCOMPLETE' THEN 'INCOMPLETE: Error de emisión en backend'
        ELSE 'NO_CREADA'
      END AS diagnostico_motivo,
      -- DNI y CUIT/CUIL del Representante Legal (para ver si son consistentes entre sí)
      TRIM(CAST(rl.document_number AS STRING)) AS rl_dni,
      TRIM(CAST(rl.tax_id AS STRING)) AS rl_cuit,
      rl.is_rl_complete AS rl_completo
    FROM billing_acc b
    LEFT JOIN da_live da ON b.billing_id = da.billing_id
    LEFT JOIN rl_members rl ON b.cuit_empresa = rl.company_number
  ) x
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id) = 1
),
-- mail_site (columnas ms_*)
l_mail_site AS (
  SELECT * FROM (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, x.* EXCEPT (billing_id) FROM (WITH vp_users_mapped AS (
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
    appcues_raw AS (
      SELECT dp.billing_id, DATETIME(fs.timestamp, 'America/Argentina/Buenos_Aires') AS event_dt, 'flow_seen' AS tipo_evento
      FROM `peya-data-origins-pro.cl_sales_revenue.appcues_flow_started` fs
      INNER JOIN vp_users_mapped vp ON fs.user_id = vp.user_id
      INNER JOIN partner_info dp ON vp.partner_id = dp.partner_id
      WHERE DATE(fs.timestamp) >= '2026-11-12'
        AND (LOWER(fs.attributes.flowName) LIKE '%wave_x%' OR LOWER(fs.attributes.flowName) LIKE '%newform%'
          OR LOWER(fs.attributes.flowName) LIKE '%wallet_pj%' OR LOWER(fs.attributes.flowName) LIKE '%wave_pj%')
    ),
    braze_raw AS (
      SELECT SAFE_CAST(REGEXP_REPLACE(external_user_id, r'^(DA-|BI-|PJ-)', '') AS INT64) AS billing_id,
        DATETIME(event_received, 'America/Argentina/Buenos_Aires') AS event_dt, event_type AS tipo_evento
      FROM `peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email`
      WHERE DATE(event_received) >= '2026-11-12'
        AND (LOWER(canvas_name) LIKE '%newform%' OR LOWER(canvas_name) LIKE '%wave_x%' OR LOWER(canvas_name) LIKE '%pj%')
    ),
    -- como la query de MKT: cualquier evento de esos canvas / flows cuenta como comunicación (menos rebotes y bajas)
    comms_all AS (
      SELECT billing_id, event_dt, tipo_evento FROM appcues_raw
      UNION ALL
      SELECT billing_id, event_dt, tipo_evento FROM braze_raw
      WHERE NOT REGEXP_CONTAINS(LOWER(IFNULL(tipo_evento, '')), r'bounce|unsubscribe|spam|mark_as_spam')
    ),
    por_dia AS (
      SELECT billing_id, DATE(event_dt) AS dia, MIN(event_dt) AS primer_contacto_dia
      FROM comms_all
      WHERE billing_id IS NOT NULL
      GROUP BY 1, 2
    ),
    dias AS (
      SELECT billing_id, STRING_AGG(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', primer_contacto_dia), '|' ORDER BY primer_contacto_dia) AS dias
      FROM por_dia
      GROUP BY 1
    ),
    resumen AS (
      SELECT
        billing_id,
        MIN(event_dt) AS envio,
        MIN(IF(tipo_evento IN ('email_open', 'email_click', 'flow_seen'), event_dt, NULL)) AS apertura,
        MAX(IF(tipo_evento IN ('email_open', 'email_click', 'flow_seen'), event_dt, NULL)) AS ultima_apertura
      FROM comms_all
      WHERE billing_id IS NOT NULL
      GROUP BY 1
    )
    SELECT
      CAST(r.billing_id AS STRING) AS billing_id,
      FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', r.envio) AS envio,
      FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', r.apertura) AS apertura,
      FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', r.ultima_apertura) AS ultima_apertura,
      d.dias
    FROM resumen r
    LEFT JOIN dias d ON d.billing_id = r.billing_id
  ) x
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id) = 1
),
-- dim_waves (columnas dw_*)
l_dim_waves AS (
  SELECT * FROM (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, x.* EXCEPT (billing_id) FROM (WITH jur AS (
      -- persona jurídica = CUIT que empieza con 3 (cl_billing_2.account)
      SELECT DISTINCT CAST(billing_info_id AS STRING) AS billing_id
      FROM `peya-data-origins-pro.cl_billing_2.account`
      WHERE company_number LIKE '3%' AND billing_info_id IS NOT NULL
    )
    SELECT billing_id, wave FROM (
      SELECT
        CAST(a.billing_id AS STRING) AS billing_id,
        ARRAY_AGG(UPPER(TRIM(a.wave)) ORDER BY a._ingestedAt DESC LIMIT 1)[OFFSET(0)] AS wave,
        LOGICAL_OR(j.billing_id IS NOT NULL) AS juridica
      FROM (
      SELECT CAST(account_id AS STRING) AS billing_id, flow AS wave, status AS account_status,
        date_created AS creation_timestamp, date_created AS _ingestedAt
      FROM `peya-data-origins-pro.cl_digital_account.digital_account`
      WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
      QUALIFY ROW_NUMBER() OVER (PARTITION BY id ORDER BY message_timestamp DESC, last_modified DESC) = 1
    ) a
      LEFT JOIN jur j ON j.billing_id = CAST(a.billing_id AS STRING)
      WHERE a.billing_id IS NOT NULL AND UPPER(TRIM(a.wave)) IN ('WAVE_3_PJ', 'WAVE_5_PJ', 'BULK_SETUP', 'PARTNERS INACTIVOS_PJ', 'WAVE_X_PJ', 'WAVE_7_PJ', 'NEW_PARTNER_PJ', 'WAVE_1_PJ', 'WAVE_2_PJ', 'EXCLUIDOS_SALE_PJ')
      GROUP BY 1
    )
    -- solo los que cuentan (así la respuesta es chica): sin waves de salida y bulk_setup solo Jurídica
    WHERE wave NOT IN ('PARTNERS INACTIVOS_PJ', 'EXCLUIDOS_SALE_PJ') AND (wave != 'BULK_SETUP' OR juridica)
  ) x
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id) = 1
),
-- onb (columnas ok_*)
l_onb AS (
  SELECT * FROM (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, x.* EXCEPT (billing_id) FROM (WITH last_onboarding_event AS (
      SELECT digital_account_id, date_created
      FROM `peya-data-origins-pro.cl_digital_account.journal_activity`
      WHERE sub_type = 'ONBOARDING_CHANGE_STATUS' AND JSON_VALUE(dynamic_data, '$.status') = 'onboarding_completed'
      QUALIFY ROW_NUMBER() OVER (PARTITION BY digital_account_id ORDER BY date_created DESC) = 1
    ),
    last_kyc_event AS (
      SELECT digital_account_id, date_created AS kyc_date, sub_type AS kyc_sub_type,
        COALESCE(JSON_VALUE(dynamic_data, '$.status'), 'Approved') AS kyc_status,   -- COMPLETED sin dynamic_data = aprobado
        JSON_VALUE(dynamic_data, '$.step_errors[0].code') AS kyc_error_code,
        JSON_VALUE(dynamic_data, '$.step_errors[0].message') AS kyc_error_message,
        TO_JSON_STRING(dynamic_data) AS kyc_data
      FROM `peya-data-origins-pro.cl_digital_account.journal_activity`
      WHERE sub_type IN ('ONBOARDING_KYC_KYB_COMPLETED', 'ONBOARDING_KYC_KYB_UPDATED')
      QUALIFY ROW_NUMBER() OVER (PARTITION BY digital_account_id ORDER BY date_created DESC) = 1
    ),
    last_da_version AS (
      SELECT data.id, data.account_id, data.status
      FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
      WHERE _PARTITIONDATE <= CURRENT_DATE()
      QUALIFY ROW_NUMBER() OVER (PARTITION BY data.id ORDER BY data.last_updated DESC) = 1
    )
    SELECT
      CAST(d.account_id AS STRING) AS billing_id,
      FORMAT_TIMESTAMP('%Y-%m-%d %H:%M:%S', SAFE_CAST(j.date_created AS TIMESTAMP), 'America/Argentina/Buenos_Aires') AS onb_completed_at,
      k.kyc_status AS kyc_estado, k.kyc_sub_type, k.kyc_error_code, k.kyc_error_message,
      FORMAT_TIMESTAMP('%Y-%m-%d %H:%M:%S', SAFE_CAST(k.kyc_date AS TIMESTAMP), 'America/Argentina/Buenos_Aires') AS kyc_fecha,
      k.kyc_data,
      CASE
        WHEN k.kyc_status = 'Rejected' THEN CONCAT('KYC_RECHAZADO: ', COALESCE(k.kyc_error_code, 'Sin detalle'))
        WHEN k.kyc_status = 'ReviewNeeded' THEN CONCAT('KYC_EN_REVISION: ', COALESCE(k.kyc_error_code, 'Sin detalle'))
        ELSE 'PENDIENTE_PROCESAMIENTO'
      END AS kyc_diag
    FROM last_da_version d
    JOIN last_onboarding_event j ON j.digital_account_id = d.id
    LEFT JOIN last_kyc_event k ON k.digital_account_id = d.id
    WHERE d.status != 'OK' AND d.account_id IS NOT NULL
  ) x
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id ORDER BY x.onb_completed_at DESC) = 1
),

-- ######################################################################################
-- 5b · 12 · CASOS PENDING (WIBOND) Y CONTACTO DE CARE
--
-- QUÉ RESUELVE
--   - Para las cuentas en PENDING: qué error devolvió Wibond y cuándo se envió.
--   - Si Care le mandó al partner el mail para reintentar el onboarding.
--
-- DE DÓNDE LEE (planillas manuales cargadas a BigQuery)
--   - peya-data-origins-pro.raw_digital_account.status_pending       → solapa Casos a revisar (Ingeniería, 9:30).
--   - peya-data-origins-pro.raw_digital_account.contact_care_pending → planilla de Care.
--
-- CTEs QUE DEJA (y su prefijo)
--   l_casos         → cp_* : contrato, CUIT, fecha de carga, envío a Wibond, categoría, error (la carga del día).
--   l_contacto_care → cc_* : CUIT, contrato, si se envió el mail, fecha, ticket, motivo.
--
-- REGLAS CLAVE
--   Se cruzan por CUIT con tab_cuit (parte 4d).
-- ######################################################################################
-- casos (columnas cp_*)
l_casos AS (
  SELECT * FROM (
  SELECT tc.billing_id, x.* FROM (SELECT CAST(contrato AS STRING) AS contrato, CAST(cuit_tax_id AS STRING) AS cuit,
        CAST(fecha_de_carga AS STRING) AS carga, CAST(fecha_de_envio_a_wibond AS STRING) AS envio,
        CAST(categoria AS STRING) AS categoria, CAST(error AS STRING) AS error
      FROM `peya-data-origins-pro.raw_digital_account.status_pending`
      WHERE cuit_tax_id IS NOT NULL
  ) x JOIN tab_cuit tc ON tc.cuit = REGEXP_REPLACE(CAST(x.cuit AS STRING), r'[^0-9]', '')
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id ORDER BY COALESCE(FORMAT_DATE('%Y-%m-%d', SAFE.PARSE_DATE('%d/%m/%Y', SPLIT(x.carga, ' ')[SAFE_OFFSET(0)])), SUBSTR(x.carga, 1, 10)) DESC, x.envio DESC) = 1
),
-- contacto_care (columnas cc_*)
l_contacto_care AS (
  SELECT * FROM (
  SELECT tc.billing_id, 1 AS o, x.* FROM (SELECT CAST(CUIT AS STRING) AS cuit, CAST(Nro_de_contrato AS STRING) AS contrato,
      CAST(Mail_enviado_al_partner_para_reintento_de_onboarding AS STRING) AS enviado,
      CAST(Fecha_de_env__o AS STRING) AS fecha, CAST(Ticket_HC AS STRING) AS ticket,
      CAST(Motivo_de_necesidad_de_verificaci__n AS STRING) AS motivo
    FROM `peya-data-origins-pro.raw_digital_account.contact_care_pending`
  ) x JOIN tab_cuit tc ON tc.cuit = REGEXP_REPLACE(CAST(x.cuit AS STRING), r'[^0-9]', '')
  UNION ALL
  SELECT tb.billing_id, 2 AS o, x.* FROM (SELECT CAST(CUIT AS STRING) AS cuit, CAST(Nro_de_contrato AS STRING) AS contrato,
      CAST(Mail_enviado_al_partner_para_reintento_de_onboarding AS STRING) AS enviado,
      CAST(Fecha_de_env__o AS STRING) AS fecha, CAST(Ticket_HC AS STRING) AS ticket,
      CAST(Motivo_de_necesidad_de_verificaci__n AS STRING) AS motivo
    FROM `peya-data-origins-pro.raw_digital_account.contact_care_pending`
  ) x JOIN tablero tb ON tb.billing_id = TRIM(CAST(x.contrato AS STRING))
  ) x
  WHERE x.billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY x.billing_id ORDER BY IF(REGEXP_CONTAINS(LOWER(IFNULL(x.enviado, '')), r'^(true|si|sí|1)$'), 0, 1), o) = 1
),

-- ######################################################################################
-- 5c · 13 · AMs: CONTACTO Y EQUIPO
--
-- QUÉ RESUELVE
--   El estado de contacto de Sales / AMs de cada billing según sus partners, el equipo del billing y el detalle por partner.
--
-- DE DÓNDE LEE (planilla manual cargada a BigQuery)
--   - peya-data-origins-pro.raw_digital_account.sales_contacts → sheet de AMs, solapa Base_waveX
--     (en el sheet de carga: solapa contact, rango A:BI).
--
-- CTEs QUE DEJA
--   l_sales        → sp_partners: JSON con un elemento por partner (partner, AM, equipo, provincia, status, comentarios).
--   l_sales_estado → sp_estado (el mejor estado entre sus partners: CONFIRMADO > CONTACTADO > NO INTERESADO > PENDING),
--                    sp_cant_partners y sp_equipo (el equipo más repetido entre sus partners).
--
-- OJO
--   sp_partners es JSON en una celda del sheet: máximo 50.000 caracteres por celda.
-- ######################################################################################
-- sales (columna sp_partners: JSON, un elemento por fila)
l_sales AS (
  SELECT CAST(x.billing_id AS STRING) AS billing_id, TO_JSON_STRING(ARRAY_AGG(x)) AS j
  FROM (SELECT
      CAST(billing_id AS STRING) AS billing_id,
      CAST(partner_id AS STRING) AS partner_id,
      CAST(partner_name AS STRING) AS partner_name,
      CAST(partner_account_owner AS STRING) AS partner_am,
      CAST(partner_equipo AS STRING) AS partner_equipo,
      CAST(partner_provincia AS STRING) AS partner_provincia,
      CAST(account_competencia AS STRING) AS am,
      CAST(status AS STRING) AS status,
      CAST(comentarios AS STRING) AS comentarios
    FROM `peya-data-origins-pro.raw_digital_account.sales_contacts`
    WHERE partner_id IS NOT NULL
  ) x
  WHERE x.billing_id IS NOT NULL
  GROUP BY 1
),
l_sales_estado AS (
  SELECT CAST(billing_id AS STRING) AS billing_id,
    ['PENDING', 'NO INTERESADO', 'CONTACTADO', 'CONFIRMADO'][OFFSET(MAX(CASE WHEN STARTS_WITH(UPPER(TRIM(IFNULL(status, ''))), 'CONFIRM') THEN 3 WHEN STARTS_WITH(UPPER(TRIM(IFNULL(status, ''))), 'CONTACT') THEN 2 WHEN STARTS_WITH(UPPER(TRIM(IFNULL(status, ''))), 'NO INTER') THEN 1 ELSE 0 END))] AS estado,
    COUNT(*) AS partners,
    APPROX_TOP_COUNT(NULLIF(UPPER(TRIM(partner_equipo)), ''), 1)[SAFE_OFFSET(0)].value AS equipo
  FROM (SELECT
      CAST(billing_id AS STRING) AS billing_id,
      CAST(partner_id AS STRING) AS partner_id,
      CAST(partner_name AS STRING) AS partner_name,
      CAST(partner_account_owner AS STRING) AS partner_am,
      CAST(partner_equipo AS STRING) AS partner_equipo,
      CAST(partner_provincia AS STRING) AS partner_provincia,
      CAST(account_competencia AS STRING) AS am,
      CAST(status AS STRING) AS status,
      CAST(comentarios AS STRING) AS comentarios
    FROM `peya-data-origins-pro.raw_digital_account.sales_contacts`
    WHERE partner_id IS NOT NULL
  )
  WHERE billing_id IS NOT NULL
  GROUP BY 1
),

-- ######################################################################################
-- 5d · 14 · HERO CARE (fuente principal de Care hoy)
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
-- ######################################################################################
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

-- ######################################################################################
-- 5e · 15 · SELECT FINAL
--
-- QUÉ RESUELVE
--   Devuelve bq_tablero: todas las columnas de tablero (parte 4d) + las columnas con prefijo de los partes 5a a 5d,
--   unidas por billing_id con LEFT JOIN (si un billing no tiene datos en un bloque, esas columnas quedan vacías).
--
-- ORDEN DE LAS COLUMNAS
--   t.* · sp_estado, sp_cant_partners, sp_equipo, sp_partners · hc_casos · ec_* · wda_* · dg_* · ms_* · dw_* · ok_* · cp_* · cc_*
-- ######################################################################################
SELECT
  t.*,
  l_sales_estado.estado AS sp_estado,
  l_sales_estado.partners AS sp_cant_partners,
  l_sales_estado.equipo AS sp_equipo,
  l_sales.j AS sp_partners,
  l_hero.j AS hc_casos,
  l_estado_cuenta.account_status AS ec_account_status,
  l_estado_cuenta.ml_ts AS ec_ml_ts,
  l_wallets_da.creada AS wda_creada,
  l_diag.diagnostico_motivo AS dg_diagnostico_motivo,
  l_diag.rl_dni AS dg_rl_dni,
  l_diag.rl_cuit AS dg_rl_cuit,
  l_diag.rl_completo AS dg_rl_completo,
  l_mail_site.envio AS ms_envio,
  l_mail_site.apertura AS ms_apertura,
  l_mail_site.ultima_apertura AS ms_ultima_apertura,
  l_mail_site.dias AS ms_dias,
  l_dim_waves.wave AS dw_wave,
  l_onb.onb_completed_at AS ok_onb_completed_at,
  l_onb.kyc_estado AS ok_kyc_estado,
  l_onb.kyc_sub_type AS ok_kyc_sub_type,
  l_onb.kyc_error_code AS ok_kyc_error_code,
  l_onb.kyc_error_message AS ok_kyc_error_message,
  l_onb.kyc_fecha AS ok_kyc_fecha,
  l_onb.kyc_data AS ok_kyc_data,
  l_onb.kyc_diag AS ok_kyc_diag,
  l_casos.contrato AS cp_contrato,
  l_casos.cuit AS cp_cuit,
  l_casos.carga AS cp_carga,
  l_casos.envio AS cp_envio,
  l_casos.categoria AS cp_categoria,
  l_casos.error AS cp_error,
  l_contacto_care.cuit AS cc_cuit,
  l_contacto_care.contrato AS cc_contrato,
  l_contacto_care.enviado AS cc_enviado,
  l_contacto_care.fecha AS cc_fecha,
  l_contacto_care.ticket AS cc_ticket,
  l_contacto_care.motivo AS cc_motivo
FROM tablero t
LEFT JOIN l_sales_estado ON l_sales_estado.billing_id = t.billing_id
LEFT JOIN l_sales ON l_sales.billing_id = t.billing_id
LEFT JOIN l_hero ON l_hero.billing_id = t.billing_id
LEFT JOIN l_estado_cuenta ON l_estado_cuenta.billing_id = t.billing_id
LEFT JOIN l_wallets_da ON l_wallets_da.billing_id = t.billing_id
LEFT JOIN l_diag ON l_diag.billing_id = t.billing_id
LEFT JOIN l_mail_site ON l_mail_site.billing_id = t.billing_id
LEFT JOIN l_dim_waves ON l_dim_waves.billing_id = t.billing_id
LEFT JOIN l_onb ON l_onb.billing_id = t.billing_id
LEFT JOIN l_casos ON l_casos.billing_id = t.billing_id
LEFT JOIN l_contacto_care ON l_contacto_care.billing_id = t.billing_id
ORDER BY SAFE_CAST(t.billing_id AS INT64), t.billing_id
