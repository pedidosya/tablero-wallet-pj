-- PARTE 5 · LOS DATOS DE CONTEXTO Y EL RESULTADO FINAL
--
-- Esta parte agrega a cada fila columnas que no son pasos del funnel pero sirven para el seguimiento.
-- Cada tema lleva un prefijo en el nombre de sus columnas, así el Code.gs sabe a qué pertenece cada una:
--   5a · Cuenta, wallet, representante legal, mail del site, wave y KYC → ec_, wda_, dg_, ms_, dw_, ok_
--   5b · Cuentas en PENDING (error de Wibond) y contacto de Care       → cp_, cc_
--   5c · AMs: estado de contacto, equipo y detalle por partner          → sp_estado, sp_equipo, sp_partners (JSON)
--   5d · Hero Care: casos con sus instancias, CR4 y last_status          → hc_casos (JSON)
--   5e · SELECT final: la fila de `tablero` (parte 4) + todas estas columnas, unidas por billing_id.
-- El resultado de esta parte es bq_tablero completa.
-- ======================================================================================
-- >>> SQL

-- ######################################################################################
-- 5a · 11 · COLUMNAS CON PREFIJO: CUENTA, WALLET, RL, MKT DEL SITE, WAVE, KYC
--
-- QUÉ RESUELVE
--   Lo que antes el Code.gs consultaba aparte, llevado a una fila por billing. Cada CTE termina como un grupo
--   de columnas con prefijo en el SELECT final (parte 5e). El Code.gs separa las columnas por ese prefijo.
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
-- ######################################################################################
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

-- ######################################################################################
-- 5b · 12 · CASOS PENDING (WIBOND) Y CONTACTO DE CARE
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
--   Se cruzan por CUIT con tab_cuit (parte 4d).
-- ######################################################################################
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

-- ######################################################################################
-- 5c · 13 · AMs: CONTACTO Y EQUIPO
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
-- ######################################################################################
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

-- ######################################################################################
-- 5d · 14 · HERO CARE (fuente principal de Care hoy)
--
-- QUÉ RESUELVE
--   Los casos de Care de cada billing, con los hitos de cada instancia, el CR4 y el last_status. Va como JSON en hc_casos.
--   Es la misma lógica que la query de Care (Hero), resumida.
--
-- DE DÓNDE LEE
--   - peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions → interacciones del caso (cola, inicio, duración).
--   - peya-delivery-and-support.automated_tables_reports.ops_contacts           → el caso: last_status, CR4, partner.
--   - peya-delivery-and-support.automated_tables_reports.wallet_existing_pj     → Resultado_Global y motivos de rechazo.
--   - peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail + peya-bi-tools-pro.il_core.dim_partner → partner → billing / CUIT.
--
-- INSTANCIAS (por cola)
--   Análisis / PDF   : VS-email-spa-AR-wallet-pj                       → ini_analisis, fin_pdf
--   Screening        : VS-case-inbox-spa-AR-screening-pj               → ini_scr, fin_scr
--   Carga de docs    : VS-case-inbox-spa-ALL-wallet-pj-carga-documentos,
--                      VS-internal-spa-AR-wallet-pj-carga-documentos   → ini_docs, fin_docs
--   Inicio = primera interacción en la cola. Fin = fin de la última interacción en la cola.
--
-- REGLAS CLAVE
--   - Caso en gestión (last_status distinto de CLOSED / RESOLVED): la instancia en la que está ahora
--     (la cola de su última interacción, por orden_secuencia) NO tiene fecha de fin.
--   - Se cruza dos veces y se une: por CUIT (tab_cuit) y por billing_id (tablero).
--   - Se excluyen la cola proactiva y los CR4 de test. Casos desde el 18/11/2026.
--   - El Code.gs decide el estado con CR4 + last_status (ver docs/reglas.md).
--
-- CTEs QUE DEJA
--   l_hero → hc_casos (JSON, un elemento por caso).
-- ######################################################################################
-- hero (columna hc_casos: JSON, un elemento por fila; por billing o por CUIT)
l_hero AS (
  SELECT billing_id, TO_JSON_STRING(ARRAY_AGG(h)) AS j FROM (
    SELECT tc.billing_id, h FROM (WITH partners AS (
      SELECT DISTINCT pw.*, dp.partner_id
      FROM (
        SELECT DISTINCT da.day_date AS update_date, da.billing_id, dpi.rut AS CUIT, CAST(dpi.contract_number AS STRING) AS contrato
        FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail` AS da
        LEFT JOIN (SELECT DISTINCT billingInfo.rut AS rut, billingInfo.contract_number, billingInfo.billing_info_id FROM `peya-bi-tools-pro.il_core.dim_partner`) AS dpi
          ON dpi.billing_info_id = da.billing_id
        WHERE da.day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
      ) AS pw
      LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dp ON CAST(pw.contrato AS STRING) = CAST(dp.billingInfo.contract_number AS STRING)
    ),
    partners_dedup AS (
      SELECT partner_id, CUIT, billing_id FROM partners WHERE partner_id IS NOT NULL
      QUALIFY ROW_NUMBER() OVER (PARTITION BY partner_id ORDER BY update_date DESC) = 1
    ),
    contactos AS (
      SELECT DISTINCT i.case_id, i.case_created_at_mvd, oc.l_resol_at_Mvd, oc.closed_at_Mvd, i.queue_name, oc.case_status AS last_status, oc.CR4,
        i.int_created_at_mvd, i.orden_secuencia,
        DATETIME_ADD(i.int_created_at_mvd, INTERVAL CAST(COALESCE(i.tiempo_en_seg, 0) AS INT64) SECOND) AS int_ended_at_mvd,
        oc.visitor_id, oc.billing_id, oc.CUIT
      FROM `peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions` AS i
      INNER JOIN (
        SELECT o.contact_id, o.l_resol_at_Mvd, o.closed_at_Mvd, o.case_status, o.visitor_id, o.CR4,
          COALESCE(p.billing_id, dm.billingInfo.billing_info_id) AS billing_id, COALESCE(p.CUIT, dm.billingInfo.rut) AS CUIT
        FROM `peya-delivery-and-support.automated_tables_reports.ops_contacts` AS o
        LEFT JOIN partners_dedup AS p ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(p.partner_id AS STRING)
        LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dm ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(dm.partner_id AS STRING)
        WHERE o.created_date_Mvd >= "2026-11-18" AND o.lob = "PI30-PI Wallet PJ" AND COALESCE(o.CR4, '') NOT LIKE "%test%"
      ) AS oc ON oc.contact_id = i.case_id
      WHERE i.lob = 'PI30-PI Wallet PJ' AND i.case_created_date_mvd >= "2026-11-18" AND i.queue_name != 'VS-internal-spa-AR-wallet-pj-proactivo'
    ),
    casos AS (
      SELECT c.case_id,
        MIN(c.case_created_at_mvd) AS creado,
        MAX(COALESCE(c.l_resol_at_Mvd, c.closed_at_Mvd)) AS resuelto,
        MIN(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_created_at_mvd, NULL)) AS ini_analisis,
        -- caso en gestión: la instancia en la que está todavía no tiene fin
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-email-spa-AR-wallet-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_ended_at_mvd, NULL)) END AS fin_pdf,
        MIN(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_created_at_mvd, NULL)) AS ini_scr,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-case-inbox-spa-AR-screening-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_ended_at_mvd, NULL)) END AS fin_scr,
        MIN(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_created_at_mvd, NULL)) AS ini_docs,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos') THEN NULL
          ELSE MAX(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_ended_at_mvd, NULL)) END AS fin_docs,
        ANY_VALUE(c.last_status) AS last_status, ANY_VALUE(c.CR4) AS cr4, ANY_VALUE(c.billing_id) AS billing_id,
        ANY_VALUE(COALESCE(c.CUIT, SAFE_CAST(e.CUIT_Validado AS STRING))) AS cuit,
        ANY_VALUE(e.Resultado_Global) AS resultado, ANY_VALUE(e.Motivos_de_Rechazo) AS motivos
      FROM contactos AS c
      LEFT JOIN (
        SELECT DISTINCT TRIM(ticket_id) AS ticket_id, Fecha_y_Hora, CUIT_Validado, Resultado_Global, Motivos_de_Rechazo
        FROM `peya-delivery-and-support.automated_tables_reports.wallet_existing_pj`
        QUALIFY ROW_NUMBER() OVER (PARTITION BY TRIM(ticket_id) ORDER BY Fecha_y_Hora ASC) = 1
      ) AS e ON c.case_id = e.ticket_id
      GROUP BY c.case_id
    )
    SELECT CAST(case_id AS STRING) AS ticket, CAST(billing_id AS STRING) AS billing_id, REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS cuit,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', creado) AS creado, FORMAT_DATETIME('%Y-%m-%d %H:%M', resuelto) AS resuelto,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_analisis) AS ini_analisis, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_pdf) AS fin_pdf,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_scr) AS ini_scr, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_scr) AS fin_scr,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_docs) AS ini_docs, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_docs) AS fin_docs,
      last_status, cr4, resultado, motivos
    FROM casos
    ) h JOIN tab_cuit tc ON tc.cuit = REGEXP_REPLACE(CAST(h.cuit AS STRING), r'[^0-9]', '')
    UNION ALL
    SELECT tb.billing_id, h FROM (WITH partners AS (
      SELECT DISTINCT pw.*, dp.partner_id
      FROM (
        SELECT DISTINCT da.day_date AS update_date, da.billing_id, dpi.rut AS CUIT, CAST(dpi.contract_number AS STRING) AS contrato
        FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail` AS da
        LEFT JOIN (SELECT DISTINCT billingInfo.rut AS rut, billingInfo.contract_number, billingInfo.billing_info_id FROM `peya-bi-tools-pro.il_core.dim_partner`) AS dpi
          ON dpi.billing_info_id = da.billing_id
        WHERE da.day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
      ) AS pw
      LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dp ON CAST(pw.contrato AS STRING) = CAST(dp.billingInfo.contract_number AS STRING)
    ),
    partners_dedup AS (
      SELECT partner_id, CUIT, billing_id FROM partners WHERE partner_id IS NOT NULL
      QUALIFY ROW_NUMBER() OVER (PARTITION BY partner_id ORDER BY update_date DESC) = 1
    ),
    contactos AS (
      SELECT DISTINCT i.case_id, i.case_created_at_mvd, oc.l_resol_at_Mvd, oc.closed_at_Mvd, i.queue_name, oc.case_status AS last_status, oc.CR4,
        i.int_created_at_mvd, i.orden_secuencia,
        DATETIME_ADD(i.int_created_at_mvd, INTERVAL CAST(COALESCE(i.tiempo_en_seg, 0) AS INT64) SECOND) AS int_ended_at_mvd,
        oc.visitor_id, oc.billing_id, oc.CUIT
      FROM `peya-delivery-and-support.automated_tables_reports.HrC_cases_interactions` AS i
      INNER JOIN (
        SELECT o.contact_id, o.l_resol_at_Mvd, o.closed_at_Mvd, o.case_status, o.visitor_id, o.CR4,
          COALESCE(p.billing_id, dm.billingInfo.billing_info_id) AS billing_id, COALESCE(p.CUIT, dm.billingInfo.rut) AS CUIT
        FROM `peya-delivery-and-support.automated_tables_reports.ops_contacts` AS o
        LEFT JOIN partners_dedup AS p ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(p.partner_id AS STRING)
        LEFT JOIN `peya-bi-tools-pro.il_core.dim_partner` AS dm ON TRIM(CAST(o.visitor_id AS STRING)) = CAST(dm.partner_id AS STRING)
        WHERE o.created_date_Mvd >= "2026-11-18" AND o.lob = "PI30-PI Wallet PJ" AND COALESCE(o.CR4, '') NOT LIKE "%test%"
      ) AS oc ON oc.contact_id = i.case_id
      WHERE i.lob = 'PI30-PI Wallet PJ' AND i.case_created_date_mvd >= "2026-11-18" AND i.queue_name != 'VS-internal-spa-AR-wallet-pj-proactivo'
    ),
    casos AS (
      SELECT c.case_id,
        MIN(c.case_created_at_mvd) AS creado,
        MAX(COALESCE(c.l_resol_at_Mvd, c.closed_at_Mvd)) AS resuelto,
        MIN(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_created_at_mvd, NULL)) AS ini_analisis,
        -- caso en gestión: la instancia en la que está todavía no tiene fin
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-email-spa-AR-wallet-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-email-spa-AR-wallet-pj', c.int_ended_at_mvd, NULL)) END AS fin_pdf,
        MIN(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_created_at_mvd, NULL)) AS ini_scr,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] = 'VS-case-inbox-spa-AR-screening-pj' THEN NULL
          ELSE MAX(IF(c.queue_name = 'VS-case-inbox-spa-AR-screening-pj', c.int_ended_at_mvd, NULL)) END AS fin_scr,
        MIN(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_created_at_mvd, NULL)) AS ini_docs,
        CASE WHEN COALESCE(ANY_VALUE(c.last_status), '') NOT IN ('CLOSED', 'RESOLVED') AND ARRAY_AGG(c.queue_name ORDER BY c.orden_secuencia DESC, c.int_created_at_mvd DESC LIMIT 1)[OFFSET(0)] IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos') THEN NULL
          ELSE MAX(IF(c.queue_name IN ('VS-case-inbox-spa-ALL-wallet-pj-carga-documentos', 'VS-internal-spa-AR-wallet-pj-carga-documentos'), c.int_ended_at_mvd, NULL)) END AS fin_docs,
        ANY_VALUE(c.last_status) AS last_status, ANY_VALUE(c.CR4) AS cr4, ANY_VALUE(c.billing_id) AS billing_id,
        ANY_VALUE(COALESCE(c.CUIT, SAFE_CAST(e.CUIT_Validado AS STRING))) AS cuit,
        ANY_VALUE(e.Resultado_Global) AS resultado, ANY_VALUE(e.Motivos_de_Rechazo) AS motivos
      FROM contactos AS c
      LEFT JOIN (
        SELECT DISTINCT TRIM(ticket_id) AS ticket_id, Fecha_y_Hora, CUIT_Validado, Resultado_Global, Motivos_de_Rechazo
        FROM `peya-delivery-and-support.automated_tables_reports.wallet_existing_pj`
        QUALIFY ROW_NUMBER() OVER (PARTITION BY TRIM(ticket_id) ORDER BY Fecha_y_Hora ASC) = 1
      ) AS e ON c.case_id = e.ticket_id
      GROUP BY c.case_id
    )
    SELECT CAST(case_id AS STRING) AS ticket, CAST(billing_id AS STRING) AS billing_id, REGEXP_REPLACE(CAST(cuit AS STRING), r'[^0-9]', '') AS cuit,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', creado) AS creado, FORMAT_DATETIME('%Y-%m-%d %H:%M', resuelto) AS resuelto,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_analisis) AS ini_analisis, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_pdf) AS fin_pdf,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_scr) AS ini_scr, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_scr) AS fin_scr,
      FORMAT_DATETIME('%Y-%m-%d %H:%M', ini_docs) AS ini_docs, FORMAT_DATETIME('%Y-%m-%d %H:%M', fin_docs) AS fin_docs,
      last_status, cr4, resultado, motivos
    FROM casos
    ) h JOIN tablero tb ON tb.billing_id = TRIM(CAST(h.billing_id AS STRING))
  ) GROUP BY 1
)

-- ######################################################################################
-- 5e · 15 · SELECT FINAL
--
-- QUÉ RESUELVE
--   Devuelve bq_tablero: todas las columnas de tablero (parte 4d) + las columnas con prefijo de los partes 5a a 5d,
--   unidas por billing_id con LEFT JOIN (si un billing no tiene datos en un bloque, esas columnas quedan vacías).
--
-- ORDEN DE LAS COLUMNAS
--   t.* · sp_estado, sp_cant_partners, sp_equipo, sp_partners · hc_casos · ec_* · wda_* · dg_* · ms_* · dw_* · ok_* · cp_* · cc_*
-- ######################################################################################
SELECT
  t.*,
  l_sales_estado.estado AS sp_estado,
  l_sales_estado.partners AS sp_cant_partners,
  l_sales_estado.equipo AS sp_equipo,
  l_sales.j AS sp_partners,
  l_hero.j AS hc_casos,
  l_estado_cuenta.account_status AS ec_account_status,
  l_estado_cuenta.ml_ts AS ec_ml_ts,
  l_wallets_da.creada AS wda_creada,
  l_diag.diagnostico_motivo AS dg_diagnostico_motivo,
  l_diag.rl_dni AS dg_rl_dni,
  l_diag.rl_cuit AS dg_rl_cuit,
  l_diag.rl_completo AS dg_rl_completo,
  l_mail_site.envio AS ms_envio,
  l_mail_site.apertura AS ms_apertura,
  l_mail_site.ultima_apertura AS ms_ultima_apertura,
  l_mail_site.dias AS ms_dias,
  l_dim_waves.wave AS dw_wave,
  l_onb.onb_completed_at AS ok_onb_completed_at,
  l_onb.kyc_estado AS ok_kyc_estado,
  l_onb.kyc_sub_type AS ok_kyc_sub_type,
  l_onb.kyc_error_code AS ok_kyc_error_code,
  l_onb.kyc_error_message AS ok_kyc_error_message,
  l_onb.kyc_fecha AS ok_kyc_fecha,
  l_onb.kyc_data AS ok_kyc_data,
  l_onb.kyc_diag AS ok_kyc_diag,
  l_casos.contrato AS cp_contrato,
  l_casos.cuit AS cp_cuit,
  l_casos.carga AS cp_carga,
  l_casos.envio AS cp_envio,
  l_casos.categoria AS cp_categoria,
  l_casos.error AS cp_error,
  l_contacto_care.cuit AS cc_cuit,
  l_contacto_care.contrato AS cc_contrato,
  l_contacto_care.enviado AS cc_enviado,
  l_contacto_care.fecha AS cc_fecha,
  l_contacto_care.ticket AS cc_ticket,
  l_contacto_care.motivo AS cc_motivo
FROM tablero t
LEFT JOIN l_sales_estado ON l_sales_estado.billing_id = t.billing_id
LEFT JOIN l_sales ON l_sales.billing_id = t.billing_id
LEFT JOIN l_hero ON l_hero.billing_id = t.billing_id
LEFT JOIN l_estado_cuenta ON l_estado_cuenta.billing_id = t.billing_id
LEFT JOIN l_wallets_da ON l_wallets_da.billing_id = t.billing_id
LEFT JOIN l_diag ON l_diag.billing_id = t.billing_id
LEFT JOIN l_mail_site ON l_mail_site.billing_id = t.billing_id
LEFT JOIN l_dim_waves ON l_dim_waves.billing_id = t.billing_id
LEFT JOIN l_onb ON l_onb.billing_id = t.billing_id
LEFT JOIN l_casos ON l_casos.billing_id = t.billing_id
LEFT JOIN l_contacto_care ON l_contacto_care.billing_id = t.billing_id
ORDER BY SAFE_CAST(t.billing_id AS INT64), t.billing_id
