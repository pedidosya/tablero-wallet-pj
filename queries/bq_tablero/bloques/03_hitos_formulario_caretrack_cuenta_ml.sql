-- BLOQUE 03 · HITOS: FORMULARIO VIEJO, CARETRACK, CUENTA Y MAGIC LINK
--
-- QUÉ RESUELVE
--   Trae las fechas de los hitos que no son del site:
--   formulario viejo (04 / 05 / 06), CareTrack (respaldo de Care), estado de la cuenta hoy, magic link de onboarding,
--   KYC y onboarding completed (onboarding_live).
--
-- DE DÓNDE LEE
--   - peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero        → formulario viejo: error de datos (04), para revisión (05), derivado a Care (06).
--   - peya-datamarts-pro.dm_digital_accounts.tracker_pj_customer_care  → carga documental del proceso tradicional de Care.
--   - peya-data-origins-pro.raw_digital_account.stream_rr_digital_account (+ _journal_activity) → estado de la cuenta AL MOMENTO y envío del ML.
--   - peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail     → foto diaria: invitaciones al site y CareTrack.
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts              → respaldo del estado si no hay stream.
--   - peya-datamarts-pro.dm_digital_accounts.onboarding_live           → ML, KYC started / completed, onboarding completed, wallet.
--
-- CTEs QUE DEJA
--   tracker_pj, tracker_pc   → formulario viejo.
--   estado_cuenta_stream, estado_cuenta_hoy → estado de la cuenta hoy (INCOMPLETE, PENDING, IN_PROCESS, OK).
--   ml_stream                → fecha del ML de onboarding según el stream (si onboarding_live todavía no lo tiene).
--   ml_invitacion            → ML de invitación al site (se manda con la cuenta INCOMPLETE): se descarta.
--   onboarding               → hitos 14 a 18 (ML, KYC, onboarding completed, wallet creada).
--   caretrack                → hitos de Care de accounts_daily_detail (respaldo de Hero Care).
--   compliance_estado        → casos que el screening escaló a Compliance.
--
-- REGLAS CLAVE
--   - Desde el 16/11/2026 hay 2 magic links: invitación al site y onboarding. Solo cuenta el de onboarding.
--   - Si la cuenta hoy está IN_PROCESS / OK en el stream, ya tiene ML aunque onboarding_live no lo muestre.
-- --------------------------------------------------------------------------------------
-- >>> SQL
-- =====================================================================================
-- 3. HITOS DEL FUNNEL (CARETRACK + TRACKER + ONBOARDING)
-- =====================================================================================
tracker_pj AS (
  SELECT
    CAST(billing_info_id AS STRING) AS billing_id,
    estado,
    fecha AS fecha_tablero,
    fecha_enviado_care AS fecha_enviado_care_tablero,
    Enviado_a_Care AS enviado_a_care_tablero
  FROM `peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero`
  WHERE billing_info_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_info_id AS STRING) ORDER BY iteracion DESC, fecha DESC) = 1
),

tracker_pc AS (
  SELECT
    CAST(billing_info_id AS STRING) AS billing_id,
    MAX(timestamp) AS form_care_completed_ts
  FROM `peya-datamarts-pro.dm_digital_accounts.tracker_pj_customer_care`
  WHERE billing_info_id IS NOT NULL
  GROUP BY 1
),

-- Desde el 16/11/2026 hay 2 magic links: el de invitación al site (se manda con la cuenta en INCOMPLETE) y el de onboarding.
-- Acá juntamos los de invitación (por día de accounts_daily_detail, con la cuenta en INCOMPLETE) para sacarlos del ML de onboarding.
-- estado actual de la cuenta: si hoy está INCOMPLETE, el ML (desde el 16/11) es la invitación al site, venga de la tabla que venga
-- Estado de la cuenta HOY (INCOMPLETE, PENDING, IN_PROCESS, OK...): sale del stream de digital accounts,
-- que se actualiza al momento (accounts_daily_detail / dim_accounts tardan). Último estado de cada cuenta.
estado_cuenta_stream AS (
  SELECT
    data.id AS digital_account_id,
    CAST(data.account_id AS STRING) AS billing_id,
    data.status AS account_status,
    data.last_updated
  FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
  WHERE (_PARTITIONDATE >= CURRENT_DATE() - 30 OR _PARTITIONDATE IS NULL)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY data.id ORDER BY data.last_updated DESC) = 1
),

estado_cuenta_hoy AS (
  SELECT billing_id, LOGICAL_OR(est = 'INCOMPLETE') AS incomplete_hoy,
    LOGICAL_OR(est IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')) AS ml_hecho_hoy,   -- en proceso u OK = ya tiene el ML de onboarding
    STRING_AGG(DISTINCT est, ', ') AS account_status_hoy
  FROM (
    SELECT billing_id, account_status AS est
    FROM estado_cuenta_stream
    WHERE billing_id IS NOT NULL AND account_status != 'DISABLED'
    UNION ALL
    -- solo si el billing no tiene ninguna cuenta en el stream (sin movimiento en 30 días): como antes
    SELECT x.billing_id, x.est
    FROM (
      SELECT CAST(billing_id AS STRING) AS billing_id, account_status AS est
      FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
      WHERE day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`) AND billing_id IS NOT NULL
      UNION ALL
      SELECT CAST(billing_id AS STRING), account_status
      FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
      WHERE billing_id IS NOT NULL AND account_status != 'DISABLED'
    ) x
    WHERE x.billing_id NOT IN (SELECT billing_id FROM estado_cuenta_stream WHERE billing_id IS NOT NULL)
  )
  WHERE est IS NOT NULL
  GROUP BY 1
),

-- Cuándo salió el ML de onboarding según el stream: la primera vez que la cuenta pasó a IN_PROCESS / OK
-- (con el ML la cuenta pasa de PENDING a en proceso). Se usa si onboarding_live todavía no tiene el ML.
ml_stream AS (
  -- fecha del ML de onboarding: último USER_SEND_MAGIC_LINK del journal (data.external_created_date) de la cuenta en proceso / OK;
  -- si no hay, la primera vez que pasó a IN_PROCESS / OK
  WITH ev AS (
    SELECT
      data.id AS digital_account_id,
      CAST(data.account_id AS STRING) AS billing_id,
      UPPER(CAST(data.status AS STRING)) AS st,
      data.last_updated,
      COALESCE(SAFE_CAST(CAST(data.last_updated AS STRING) AS TIMESTAMP),
               TIMESTAMP_MILLIS(SAFE_CAST(CAST(data.last_updated AS STRING) AS INT64))) AS ts
    FROM `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account`
    WHERE (_PARTITIONDATE >= CURRENT_DATE() - 30 OR _PARTITIONDATE IS NULL)
      AND data.account_id IS NOT NULL
  ),
  ult AS (
    SELECT * FROM ev
    QUALIFY ROW_NUMBER() OVER (PARTITION BY digital_account_id ORDER BY last_updated DESC) = 1
  ),
  jml AS (
    SELECT u.billing_id, MAX(j.data.external_created_date) AS j_ts
    FROM ult u
    JOIN `peya-data-origins-pro.raw_digital_account.stream_rr_digital_account_journal_activity` j
      ON j.data.digital_account_id = u.digital_account_id
    WHERE (j._PARTITIONDATE IS NULL OR j._PARTITIONDATE IS NOT NULL)
      AND j.data.sub_type = 'USER_SEND_MAGIC_LINK'
      AND u.st IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')
    GROUP BY 1
  )
  SELECT x.billing_id, COALESCE(MAX(jml.j_ts), MIN(x.primera)) AS ml_stream_ts
  FROM (
    SELECT billing_id, ts AS primera FROM ev WHERE st IN ('IN_PROCESS', 'IN_PROGRESS', 'OK')
  ) x
  LEFT JOIN jml ON jml.billing_id = x.billing_id
  GROUP BY 1
  HAVING ml_stream_ts IS NOT NULL
),

ml_invitacion AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    MAX(magic_link_sent) AS ml_invitacion_site
  FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
  WHERE billing_id IS NOT NULL
    AND account_status = 'INCOMPLETE'
    AND magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires')
  GROUP BY 1
),

onboarding AS (
  SELECT
    CAST(src.billing_id AS STRING) AS billing_id,
    MAX(src.creation_ts) AS creation_ts,
    MAX(src.onboarding_completed) AS onboarding_completed,
    MAX(src.kyc_completed) AS kyc_completed,
    MAX(src.kyc_started) AS kyc_started,
    MAX(src.onboarding_started) AS onboarding_started,
    -- solo el magic link de onboarding (no el de invitación al site)
    COALESCE(
      MAX(IF(src.es_onboarding
           AND NOT (IFNULL(ech.incomplete_hoy, FALSE) AND IFNULL(src.magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), FALSE))
           AND (src.magic_link_sent < TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires') OR inv.ml_invitacion_site IS NULL OR src.magic_link_sent > inv.ml_invitacion_site), src.magic_link_sent, NULL)),
      -- la cuenta hoy está en proceso / OK en el stream = ya tiene ML de onboarding, aunque onboarding_live no lo tenga todavía
      IF(LOGICAL_OR(IFNULL(ech.ml_hecho_hoy, FALSE)),
         COALESCE(ANY_VALUE(ms.ml_stream_ts),
                  MAX(IF(src.magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), src.magic_link_sent, NULL))),
         NULL)
    ) AS magic_link_sent,
    ANY_VALUE(inv.ml_invitacion_site) AS ml_invitacion_site,
    ANY_VALUE(ech.account_status_hoy) AS account_status_hoy
  FROM (
    SELECT billing_id, account_created AS creation_ts, CAST(NULL AS TIMESTAMP) AS onboarding_completed,
           kyc_completed, kyc_started, onboarding_started, magic_link_sent, TRUE AS es_onboarding
    FROM `peya-datamarts-pro.dm_digital_accounts.onboarding_live`
    WHERE billing_id IS NOT NULL
    UNION ALL
    SELECT billing_id, creation_timestamp, onboarding_completed,
           kyc_completed, kyc_started, onboarding_started, magic_link_sent,
           -- con la cuenta en INCOMPLETE, el ML (desde el 16/11) es la invitación al site
           NOT (IFNULL(account_status, '') = 'INCOMPLETE' AND IFNULL(magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), FALSE)) AS es_onboarding
    FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
    WHERE day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
      AND billing_id IS NOT NULL
  ) src
  LEFT JOIN ml_invitacion inv ON inv.billing_id = CAST(src.billing_id AS STRING)
  LEFT JOIN estado_cuenta_hoy ech ON ech.billing_id = CAST(src.billing_id AS STRING)
  LEFT JOIN ml_stream ms ON ms.billing_id = CAST(src.billing_id AS STRING)
  GROUP BY 1
),

caretrack AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    MAX(error_datos_timestamp) AS error_datos_ts,
    MAX(form_revision_timestamp) AS form_revision_ts,
    MAX(fecha_enviado_care) AS fecha_enviado_care,
    MAX(CAST(caretrack_created_at_mvd AS TIMESTAMP)) AS caso_creado,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_inicio_analisis)) AS inicio_analisis,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_fin_pdf)) AS fin_pdf,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_inicio_screening)) AS inicio_screening,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_fin_screening)) AS fin_screening,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_escalado_screening)) AS escalado_screening,  -- escalado a Compliance (solo si interviene)
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_inicio_carga_docs)) AS inicio_carga_docs,
    MAX(SAFE.PARSE_TIMESTAMP('%d/%m/%E4Y, %H:%M:%S', caretrack_fin_carga_docs)) AS fin_carga_docs,
    MAX(form_care_completed_timestamp) AS form_care_completed_ts,
    MAX(caretrack_resultado_analis_doc) AS caretrack_resultado_analis_doc,
    MAX(caretrack_case_status) AS caretrack_case_status,
    MAX(caretrack_motivos_de_rechazo) AS caretrack_motivos_de_rechazo
  FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`
  WHERE day_date = (SELECT MAX(day_date) FROM `peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail`)
    AND billing_id IS NOT NULL
  GROUP BY 1
),

-- Compliance: solo los casos que el screening escala (caretrack_escalado_screening con fecha).
--   Abierto       = escalado y todavía sin fin de screening
--   Cerrado OK    = escalado, screening finalizado y resultado APROBADO / APROBADO_CON_OBS
--   Cerrado No OK = escalado, screening finalizado y otro resultado (RECHAZADO, Match positivo, ...)
--   NULL          = no pasó por Compliance
compliance_estado AS (
  SELECT
    billing_id,
    escalado_screening AS compliance_ts,
    CASE
      WHEN escalado_screening IS NULL THEN NULL
      WHEN fin_screening IS NULL THEN 'Abierto'
      WHEN caretrack_resultado_analis_doc IN ('APROBADO', 'APROBADO_CON_OBS') THEN 'Cerrado OK'
      WHEN caretrack_resultado_analis_doc IS NULL THEN 'Cerrado sin resultado'
      ELSE 'Cerrado No OK'
    END AS compliance_estado
  FROM caretrack
),
