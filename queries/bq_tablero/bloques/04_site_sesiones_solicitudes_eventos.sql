-- BLOQUE 04 · SITE WEB: SESIONES, SOLICITUDES, EVENTOS (pasos 03, 05 y 06)
--
-- QUÉ RESUELVE
--   Lleva el formulario web nuevo (el site) a una fila por billing: si lo empezó, en qué paso quedó y si lo envió a Care.
--
-- DE DÓNDE LEE
--   - peya-data-origins-pro.cl_digital_account.pj_sesiones → sesiones (sale de raw_digital_account.pj_sesiones_raw, planilla).
--   - peya-data-origins-pro.cl_digital_account.pj_tablero  → solicitudes enviadas (sale de pj_tablero_raw).
--   - peya-data-origins-pro.cl_digital_account.pj_events   → eventos del front (sale de pj_events_raw).
--   - peya-data-origins-pro.cl_billing_2.account, peya-bi-tools-pro.il_core.dim_partner → CUIT → billing.
--
-- CTEs QUE DEJA
--   site_sesiones_src, site_tablero_src → última versión de cada sesión / solicitud (las tablas se recargan).
--   cuit_billing          → CUIT → billing (un CUIT con varios billings se asigna a todos).
--   site_eventos_sesion   → eventos resumidos por sesión.
--   site_por_billing      → estado del site por billing (la sesión más reciente manda).
--   site_tablero_billing  → solicitudes por billing.
--
-- REGLAS CLAVE
--   - Site iniciado y no enviado → 03. Solicitud enviada → 05. Enviada a Care → 06.
--   - El site no deja avanzar con errores: el 04 (con errores) es solo del formulario viejo.
--   - Sesiones que no pasaron el paso 1 no tienen CUIT: no se pueden asignar a un billing.
-- --------------------------------------------------------------------------------------
-- >>> SQL
-- =====================================================================================
-- 3b. SITE WEB PJ (BigQuery: pj_sesiones, pj_events, pj_tablero)
--     Convive con el formulario viejo:
--       * site iniciado y no enviado           -> 03 (inició el site, sin enviar)
--       * el site NO deja avanzar con errores -> el 04 (con errores) sigue siendo solo del form
--       * solicitud enviada desde el site      -> 05 (completado OK)
--       * solicitud del site enviada a Care    -> 06
--     Las sesiones que no pasaron el paso 1 no tienen CUIT y no se pueden asignar a un billing.
-- =====================================================================================

-- Sesiones del site: última versión de cada sesión (las tablas se cargan con _ingested_at)
site_sesiones_src AS (
  SELECT
    CAST(s.codigo_hash AS STRING)                         AS session_hash,   -- código para retomar la sesión (no es el id de la sesión)
    COALESCE(JSON_VALUE(s.borrador, '$.id'), CAST(s.codigo_hash AS STRING)) AS session_id,   -- id de la sesión (columna Sesión): con este se cruzan los eventos
    REGEXP_REPLACE(CAST(s.cuit AS STRING), r'[^0-9]', '') AS cuit,           -- vacío si no pasó el paso 1
    CAST(s.paso AS STRING)                                AS paso,           -- COMPANY / PERSON / DOCUMENTS / BENEFICIARIES / REVIEW / SUBMITTED
    CAST(s.estado AS STRING)                              AS estado,
    CAST(s.n_solicitud AS STRING)                         AS case_id,
    COALESCE(SAFE_CAST(s.creada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(s.creada AS STRING)))) AS creada_ts,
    COALESCE(SAFE_CAST(s.ultima_actividad AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING)))) AS ultima_actividad_ts
  FROM `peya-data-origins-pro.cl_digital_account.pj_sesiones` s
  WHERE s.codigo_hash IS NOT NULL
    AND NULLIF(JSON_VALUE(s.borrador, '$.testCase'), '') IS NULL               -- saca las sesiones de prueba
  QUALIFY ROW_NUMBER() OVER (PARTITION BY s.codigo_hash ORDER BY s._ingested_at DESC) = 1
),

-- Tablero del site: última versión de cada solicitud
site_tablero_src AS (
  SELECT
    CAST(t.n_solicitud AS STRING)                         AS case_id,
    REGEXP_REPLACE(CAST(t.cuit AS STRING), r'[^0-9]', '') AS cuit,
    CAST(t.estado AS STRING)                              AS estado,         -- ej.: 'Enviada a Care'
    CAST(t.paso AS STRING)                                AS paso,           -- Documentos / Revisión / Enviada ...
    COALESCE(SAFE_CAST(t.creada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(t.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(t.creada AS STRING)))) AS creada_ts,
    COALESCE(SAFE_CAST(t.actualizada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(t.actualizada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(t.actualizada AS STRING)))) AS actualizada_ts,
    COALESCE(SAFE_CAST(t.enviada_a_care AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(t.enviada_a_care AS STRING)))) AS enviada_care_ts,
    -- por si enviada_a_care viene como SI/NO o texto en vez de fecha
    COALESCE(UPPER(TRIM(CAST(t.enviada_a_care AS STRING))) NOT IN ('', 'NO', 'FALSE', '0'), FALSE) AS enviada_care_flag
  FROM `peya-data-origins-pro.cl_digital_account.pj_tablero` t
  WHERE t.n_solicitud IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY t.n_solicitud ORDER BY t._ingested_at DESC) = 1
),

-- CUIT -> billing (un CUIT puede tener más de un billing: se asigna a todos)
cuit_billing AS (
  SELECT DISTINCT cuit, billing_id
  FROM (
    SELECT
      REGEXP_REPLACE(CAST(a.company_number AS STRING), r'[^0-9]', '') AS cuit,
      CAST(a.billing_info_id AS STRING) AS billing_id
    FROM `peya-data-origins-pro.cl_billing_2.account` a
    WHERE a.country_id = 3
      AND a.is_test = FALSE
      AND a.company_number IS NOT NULL
    UNION ALL
    SELECT
      REGEXP_REPLACE(CAST(dp.billingInfo.rut AS STRING), r'[^0-9]', '') AS cuit,
      CAST(dp.billingInfo.billing_info_id AS STRING) AS billing_id
    FROM `peya-bi-tools-pro.il_core.dim_partner` dp
    WHERE dp.billingInfo.billing_info_id IS NOT NULL
      AND dp.billingInfo.rut IS NOT NULL
  )
  WHERE LENGTH(cuit) = 11
),

-- Eventos de FE resumidos por sesión (session_id = primeros 16 caracteres del hash de la sesión)
site_eventos_sesion AS (
  SELECT
    CAST(e.session_id AS STRING) AS session_id_corto,
    MIN(IF(e.event = 'SESSION_STARTED', SAFE_CAST(e.timestamp AS TIMESTAMP), NULL)) AS inicio_ts,
    MAX(IF(e.event = 'CASE_SUBMITTED',  SAFE_CAST(e.timestamp AS TIMESTAMP), NULL)) AS enviado_ts,
    COUNT(DISTINCT IF(e.event = 'ERROR_SHOWN', CONCAT(CAST(e.timestamp AS STRING), '|', IFNULL(e.rule_code, '')), NULL)) AS cant_errores,  -- distinct: la tabla se recarga
    ARRAY_AGG(IF(e.event = 'ERROR_SHOWN', CONCAT(e.step, ': ', e.rule_code), NULL)
              IGNORE NULLS ORDER BY e.timestamp DESC LIMIT 1)[SAFE_OFFSET(0)] AS ultimo_error
  FROM `peya-data-origins-pro.cl_digital_account.pj_events` e
  WHERE UPPER(IFNULL(e.environment, '')) NOT IN ('TEST', 'DEV', 'QA', 'STAGING')   -- producción (el valor exacto puede ser PROD / PRD / production)
  GROUP BY 1
),

-- Resumen del site por billing (la sesión con actividad más reciente manda el paso actual)
site_por_billing AS (
  SELECT
    cb.billing_id,
    COUNT(DISTINCT s.session_hash)                                   AS site_sesiones,
    MIN(COALESCE(se.inicio_ts, s.creada_ts))                         AS site_inicio_ts,
    MAX(COALESCE(se.enviado_ts, IF(UPPER(s.paso) IN ('SUBMITTED', 'ENVIADA'), s.ultima_actividad_ts, NULL))) AS site_enviado_ts,
    MAX(s.ultima_actividad_ts)                                       AS site_ultima_actividad_ts,
    LOGICAL_OR(UPPER(IFNULL(s.estado, '')) NOT IN ('ABANDONADA', 'ABANDONED', 'VENCIDA', 'EXPIRED', 'ENVIADA', 'SUBMITTED')
               AND UPPER(IFNULL(s.paso, '')) NOT IN ('SUBMITTED', 'ENVIADA')) AS site_en_curso,
    SUM(COALESCE(se.cant_errores, 0))                                AS site_cant_errores,
    ARRAY_AGG(se.ultimo_error IGNORE NULLS ORDER BY s.ultima_actividad_ts DESC LIMIT 1)[SAFE_OFFSET(0)] AS site_ultimo_error,
    ARRAY_AGG(s.paso IGNORE NULLS ORDER BY s.ultima_actividad_ts DESC LIMIT 1)[SAFE_OFFSET(0)]       AS site_paso_actual,
    ARRAY_AGG(s.case_id IGNORE NULLS ORDER BY s.ultima_actividad_ts DESC LIMIT 1)[SAFE_OFFSET(0)]    AS site_case_id
  FROM site_sesiones_src s
  INNER JOIN cuit_billing cb ON cb.cuit = s.cuit
  LEFT JOIN site_eventos_sesion se ON se.session_id_corto IN (SUBSTR(s.session_id, 1, 16), s.session_id)
  GROUP BY 1
),

-- Solicitudes del site (tablero) por billing
site_tablero_billing AS (
  SELECT
    cb.billing_id,
    MIN(t.creada_ts) AS site_solicitud_ts,                                  -- solicitud creada (En curso, Abandonada o Enviada)
    LOGICAL_OR(t.estado = 'En curso') AS site_en_curso,                       -- FALSE = Abandonada
    LOGICAL_OR(t.estado = 'Enviada a Care' OR UPPER(t.paso) IN ('ENVIADA', 'SUBMITTED') OR t.enviada_care_ts IS NOT NULL) AS site_enviada,
    MAX(COALESCE(t.enviada_care_ts,
                 IF(t.estado = 'Enviada a Care' OR UPPER(t.paso) IN ('ENVIADA', 'SUBMITTED'),
                    COALESCE(t.actualizada_ts, t.creada_ts), NULL))) AS site_enviada_care_ts,
    ARRAY_AGG(t.estado IGNORE NULLS ORDER BY t.actualizada_ts DESC LIMIT 1)[SAFE_OFFSET(0)]          AS site_estado_solicitud,
    ARRAY_AGG(t.case_id IGNORE NULLS ORDER BY t.actualizada_ts DESC LIMIT 1)[SAFE_OFFSET(0)]         AS site_case_id_tablero
  FROM site_tablero_src t
  INNER JOIN cuit_billing cb ON cb.cuit = t.cuit
  GROUP BY 1
),
