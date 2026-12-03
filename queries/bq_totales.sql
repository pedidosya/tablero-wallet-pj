-- bq_totales · números que NO salen de las filas del tablero (incluyen billings fuera de las waves del tablero)
--
-- Son 3 consultas unidas con UNION ALL. La columna tipo dice cuál es cada fila:
--   tipo = 'flow'         clave = flow de digital_account (NEWBIE, NEWBIE_WINBACK, WAVE_X_PJ...)
--                         n = wallets PJ creadas (OK en onboarding_live) de ese flow → tarjeta de wallets por flow.
--   tipo = 'wave'         clave = wave PJ; n = billings de la wave; ok = con wallet creada → grand total por wave.
--                         BULK_SETUP cuenta solo persona jurídica (CUIT que empieza con 3).
--   tipo = 'waves_target' clave = waves del target de un grupo de billings; ids = billings separados por '|',
--                         de a 3.000 por fila (límite de 50.000 caracteres por celda) → base inicial por wave.
--
-- DE DÓNDE LEE: cl_digital_account.digital_account (última versión de cada cuenta, sin test),
--               dm_digital_accounts.onboarding_live, cl_billing_2.account, dm_digital_accounts.dim_accounts_target_pj
-- tipo = flow: wallets PJ creadas por flow (todos) · tipo = wave: billings (n) y wallets creadas (ok) por wave en dim_accounts
-- tipo = waves_target: waves del target de cada billing (clave = waves, ids = billings separados por |, de a 3.000)
SELECT 'flow' AS tipo, flow AS clave, n, CAST(NULL AS INT64) AS ok, CAST(NULL AS STRING) AS ids FROM (SELECT UPPER(TRIM(d.flow)) AS flow, COUNT(DISTINCT CAST(d.account_id AS STRING)) AS n
    FROM (
      SELECT account_id, flow
      FROM `peya-data-origins-pro.cl_digital_account.digital_account`
      WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
      QUALIFY ROW_NUMBER() OVER (PARTITION BY id ORDER BY message_timestamp DESC, last_modified DESC) = 1
    ) d
    JOIN (SELECT DISTINCT CAST(billing_info_id AS STRING) AS billing_id FROM `peya-data-origins-pro.cl_billing_2.account` WHERE company_number LIKE '3%') j
      ON j.billing_id = CAST(d.account_id AS STRING)
    JOIN (SELECT DISTINCT CAST(billing_id AS STRING) AS billing_id FROM `peya-datamarts-pro.dm_digital_accounts.onboarding_live` WHERE account_status = 'OK') o
      ON o.billing_id = CAST(d.account_id AS STRING)
    GROUP BY 1
)
UNION ALL
SELECT 'wave', wave, n, ok, CAST(NULL AS STRING) FROM (WITH jur AS (
      -- persona jurídica = CUIT que empieza con 3 (cl_billing_2.account)
      SELECT DISTINCT CAST(billing_info_id AS STRING) AS billing_id
      FROM `peya-data-origins-pro.cl_billing_2.account`
      WHERE company_number LIKE '3%' AND billing_info_id IS NOT NULL
    ),
    ol AS (   -- wallets creadas: account_status = 'OK' en onboarding_live
      SELECT DISTINCT CAST(billing_id AS STRING) AS billing_id
      FROM `peya-datamarts-pro.dm_digital_accounts.onboarding_live`
      WHERE billing_id IS NOT NULL AND account_status = 'OK'
    )
    SELECT UPPER(TRIM(a.wave)) AS wave, COUNT(DISTINCT CAST(a.billing_id AS STRING)) AS n,
      COUNT(DISTINCT IF(ol.billing_id IS NOT NULL, CAST(a.billing_id AS STRING), NULL)) AS ok   -- wallet creada: OK en onboarding_live
    FROM (
      SELECT CAST(account_id AS STRING) AS billing_id, flow AS wave, status AS account_status,
        date_created AS creation_timestamp, date_created AS _ingestedAt
      FROM `peya-data-origins-pro.cl_digital_account.digital_account`
      WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
      QUALIFY ROW_NUMBER() OVER (PARTITION BY id ORDER BY message_timestamp DESC, last_modified DESC) = 1
    ) a
    LEFT JOIN jur j ON j.billing_id = CAST(a.billing_id AS STRING)
    LEFT JOIN ol ON ol.billing_id = CAST(a.billing_id AS STRING)
    WHERE a.billing_id IS NOT NULL AND UPPER(TRIM(a.wave)) IN ('WAVE_3_PJ', 'WAVE_5_PJ', 'BULK_SETUP', 'WAVE_X_PJ', 'WAVE_7_PJ', 'NEW_PARTNER_PJ', 'WAVE_1_PJ', 'WAVE_2_PJ')
      AND (UPPER(TRIM(a.wave)) != 'BULK_SETUP' OR j.billing_id IS NOT NULL)
    GROUP BY 1
)
UNION ALL
SELECT 'waves_target', waves, COUNT(*), CAST(NULL AS INT64), STRING_AGG(billing_id, '|') FROM (
  SELECT CAST(billing_id AS STRING) AS billing_id, waves, DIV(ROW_NUMBER() OVER (PARTITION BY waves ORDER BY CAST(billing_id AS STRING)) - 1, 3000) AS parte
  FROM (SELECT CAST(billing_id AS STRING) AS billing_id, STRING_AGG(DISTINCT TRIM(wave), '|') AS waves FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj` WHERE billing_id IS NOT NULL AND wave IS NOT NULL GROUP BY 1
  )
)
GROUP BY waves, parte
