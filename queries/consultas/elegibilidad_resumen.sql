-- Elegibilidad · RESUMEN: cuántos billings PJ son elegibles y no elegibles, por wave, y qué estados tienen sus locales.
-- Misma lectura que elegibilidad_detalle.sql: billings PJ de hoy (dim_accounts) + locales de dim_partner.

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
  SELECT billing_id, wave FROM dim_ult WHERE ENDS_WITH(UPPER(wave), '_PJ')
),
por_billing AS (
  SELECT
    b.billing_id,
    b.wave,
    COUNT(DISTINCT p.partner_id) AS locales,
    COUNT(DISTINCT IF(p.partner_status IN ('ON_LINE', 'RETENTION'), p.partner_id, NULL)) AS locales_elegibles,
    STRING_AGG(DISTINCT p.partner_status, ', ' ORDER BY p.partner_status) AS estados
  FROM billings_pj b
  LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` p
    ON b.billing_id = CAST(p.billingInfo.billing_info_id AS STRING)
  GROUP BY 1, 2
)
SELECT
  wave,
  IF(locales_elegibles > 0, 'Elegible', 'No elegible') AS elegibilidad,
  IF(locales = 0, '(sin locales en dim_partner)', estados) AS estados_de_sus_locales,
  COUNT(*) AS billings
FROM por_billing
GROUP BY 1, 2, 3
ORDER BY wave, elegibilidad DESC, billings DESC
