-- BLOQUE 07 · DATOS DEL PARTNER (comerciales)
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
--   contratos          → una fila por billing (lo usa el bloque 10 como tabla principal de datos).
--   zonas_contrato     → zonas del billing, primero la de mayor GMV.
--   contacts_by_billing → teléfono verificado.
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
