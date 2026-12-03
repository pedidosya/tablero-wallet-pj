-- BLOQUE 08 · INFO ADICIONAL (wallet en dim_accounts, emails)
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
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
