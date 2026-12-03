-- BLOQUE 09 · MENÚ COMPARTIDO Y AM ASIGNADO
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
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
