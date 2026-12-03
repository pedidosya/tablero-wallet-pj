-- BLOQUE 11 · COLUMNAS CON PREFIJO: CUENTA, WALLET, RL, MKT DEL SITE, WAVE, KYC
--
-- QUÉ RESUELVE
--   Lo que antes el Code.gs consultaba aparte, llevado a una fila por billing. Cada CTE termina como un grupo
--   de columnas con prefijo en el SELECT final (bloque 15). El Code.gs separa las columnas por ese prefijo.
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
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
