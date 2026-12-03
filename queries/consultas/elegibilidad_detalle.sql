-- Elegibilidad · DETALLE: una fila por (billing PJ, local), con el estado de cada local y la elegibilidad del billing.
--
-- Billings PJ = los que HOY están en dim_accounts con una wave que termina en _PJ (misma lectura que el tablero, parte 1).
-- Locales     = dim_partner, cruzado por billingInfo.billing_info_id.
-- Regla       = el billing es ELEGIBLE si tiene al menos un local en ON_LINE o RETENTION; si no, NO ELEGIBLE
--               (también si no tiene ningún local en dim_partner).
--
-- Para ver solo los no elegibles: descomentar el WHERE del final. El resumen por wave está en elegibilidad_resumen.sql.

WITH dim_ult AS (
  SELECT CAST(billing_id AS STRING) AS billing_id, TRIM(wave) AS wave
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
  WHERE billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY CAST(billing_id AS STRING)
    ORDER BY _ingestedAt DESC, IF(ENDS_WITH(UPPER(TRIM(wave)), '_PJ'), 0, 1), creation_timestamp DESC NULLS LAST
  ) = 1
),
billings_pj AS (
  SELECT billing_id, wave
  FROM dim_ult
  WHERE ENDS_WITH(UPPER(wave), '_PJ')
),
locales AS (
  SELECT
    b.billing_id,
    b.wave,
    p.billingInfo.rut AS cuit,
    p.partner_id,
    p.partner_name,
    p.partner_status,
    p.is_active,
    p.partner_status IN ('ON_LINE', 'RETENTION') AS local_elegible
  FROM billings_pj b
  LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` p
    ON b.billing_id = CAST(p.billingInfo.billing_info_id AS STRING)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY b.billing_id, p.partner_id ORDER BY p.is_active DESC) = 1
),
por_billing AS (
  SELECT
    billing_id,
    COUNT(partner_id) AS locales_billing,
    COUNTIF(local_elegible) AS locales_elegibles_billing,
    STRING_AGG(DISTINCT partner_status, ', ' ORDER BY partner_status) AS estados_billing
  FROM locales
  GROUP BY billing_id
)
SELECT
  l.billing_id,
  l.wave,
  l.cuit,
  l.partner_id,
  l.partner_name,
  l.partner_status,
  l.local_elegible,
  -- datos del billing (se repiten en cada local)
  b.locales_billing,
  b.locales_elegibles_billing,
  b.estados_billing,
  IF(b.locales_elegibles_billing > 0, 'Elegible', 'No elegible') AS elegibilidad_billing
FROM locales l
JOIN por_billing b USING (billing_id)
-- WHERE b.locales_elegibles_billing = 0   -- solo los no elegibles
ORDER BY elegibilidad_billing DESC, l.billing_id, l.partner_status
