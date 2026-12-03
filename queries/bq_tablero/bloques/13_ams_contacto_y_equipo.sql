-- BLOQUE 13 · AMs: CONTACTO Y EQUIPO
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
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
