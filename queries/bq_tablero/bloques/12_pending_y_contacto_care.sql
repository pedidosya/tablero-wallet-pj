-- BLOQUE 12 · CASOS PENDING (WIBOND) Y CONTACTO DE CARE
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
--   Se cruzan por CUIT con tab_cuit (bloque 10).
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
