-- PARTE 4 · LA FILA POR BILLING
--
-- Esta parte suma los datos de quién es cada billing y une todo en UNA FILA POR BILLING:
--   4a · Datos del partner: razón social, CUIT, provincia, zona, equipo comercial, órdenes, teléfono.
--        También cuenta los locales en ON_LINE o RETENTION: si no tiene ninguno, el billing es NO ELEGIBLE (columna no_elegible).
--   4b · Info adicional: estado en dim_accounts, emails de facturación repetidos.
--   4c · Menú compartido y AM asignado.
--   4d · La unión: lista (parte 1) + paso (parte 3) + fechas (parte 2) + datos (4a-4c) → CTE `tablero`.
-- `tablero` es lo que antes era "la query mínima". Para verlo: probar/parte_4.sql.
-- ======================================================================================
-- >>> SQL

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
