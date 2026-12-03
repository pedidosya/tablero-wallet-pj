-- PARTE 1 · LA LISTA DE BILLINGS (quién entra al tablero)
--
-- Esta parte define quiénes entran al tablero. Junta:
--   - los billings que hoy están en una wave PJ (dim_accounts), y
--   - los que formaron la base inicial de cada wave (dim_accounts_target_pj), aunque hoy ya no estén.
-- A cada billing lo marca como activo o inactivo.
--
-- El resultado es el CTE `base`: una fila por billing con su wave y su estado. Todo lo que sigue se pega a esta lista.
-- Para ver el resultado: correr probar/parte_1.sql.
-- ======================================================================================
-- >>> SQL

-- DETALLE · BASE: UNIVERSO WAVES (quién entra al tablero)
--
-- QUÉ RESUELVE
--   Arma la lista de billings del tablero: una fila por billing_id, con su wave y si hoy está activo o inactivo.
--   Es el "de quién hablamos" de toda la query: todo lo demás se pega a esta lista.
--
-- DE DÓNDE LEE
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts          → foto de HOY: qué billings están en una wave PJ (_PJ).
--   - peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj → historia de cargas del target: la BASE INICIAL de cada wave.
--   - peya-data-origins-pro.cl_digital_account.digital_account      → flow de cada cuenta (para completar la wave).
--
-- CTEs QUE DEJA
--   dim_ult, dim_pj        → último registro de dim_accounts por billing y solo los PJ.
--   target_hoy             → activos hoy en una wave PJ que no es de salida.
--   target_hist            → para cada wave, sus billings iniciales (carga del target + la wave de hoy).
--   target_ultimo          → última carga de cada billing en el target.
--   estado_target          → activo / inactivo por billing.
--   target_inactivos       → estuvieron en el target (o tienen wave de salida) y hoy no están activos.
--   base                   → la lista final (activos + inactivos). La usa la parte 3 y la parte 4d.
--
-- REGLAS CLAVE
--   - Activo = hoy está en dim_accounts con una wave PJ que no es de salida.
--   - Inactivo = estuvo en la base inicial de la wave y hoy no (así Wave X mantiene a los que se fueron).
--   - Waves de salida: "Partners Inactivos" y "excluidos_sale".
--
-- COLUMNAS EN EL RESULTADO
--   billing_id, wave_seguimiento, estado (activo / inactivo).
-- --------------------------------------------------------------------------------------
WITH
-- =====================================================================================
-- 1. BASE
--    Fuente de verdad de HOY: dim_accounts, waves PJ (las que terminan en _PJ).
--    Base inicial de cada wave: historia de dim_accounts_target_pj (así Wave X mantiene
--    a los que después pasaron a inactivo).
--    1 fila por billing_id
-- =====================================================================================
dim_ult AS (
  -- última foto de cada billing en dim_accounts (si hay varias cargas, manda la más reciente)
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave,                                               -- tal cual viene en la tabla
    DATE(enforcement_date) AS enforcement_date          -- en dim_accounts es TIMESTAMP; en el target es DATE
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts`
  WHERE billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY CAST(billing_id AS STRING)
    ORDER BY _ingestedAt DESC,
             IF(ENDS_WITH(UPPER(TRIM(wave)), '_PJ'), 0, 1),   -- si el billing tiene cuenta PJ y otra, se queda con la PJ
             creation_timestamp DESC NULLS LAST
  ) = 1
),

dim_pj AS (
  SELECT
    billing_id,
    wave AS wave_dim,                                           -- valor crudo (ej.: WAVE_X_PJ)
    -- mismo formato que el target: WAVE_X_PJ -> wave x · bulk_setup_PJ -> bulk_setup · Partners Inactivos_PJ -> partners inactivos
    CASE
      WHEN REGEXP_CONTAINS(UPPER(REGEXP_REPLACE(wave, r'_PJ$', '')), r'^WAVE_')
        THEN LOWER(REPLACE(REGEXP_REPLACE(wave, r'_PJ$', ''), '_', ' '))
      ELSE LOWER(REGEXP_REPLACE(wave, r'_PJ$', ''))
    END AS wave,
    enforcement_date
  FROM (SELECT billing_id, TRIM(wave) AS wave, enforcement_date FROM dim_ult)
  WHERE ENDS_WITH(UPPER(wave), '_PJ')                       -- solo waves PJ (WAVE_4, WAVE_1, NEWBIE… son PF)
),

-- Activos hoy: en dim_accounts con una wave PJ que no es de salida
target_hoy AS (
  SELECT
    billing_id,
    wave,
    enforcement_date,
    CAST(NULL AS STRING) AS original_wave
  FROM dim_pj
  WHERE wave NOT IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales')
),

-- Historia de waves: cargas del target PJ + la wave de hoy en dim_accounts para los activos.
-- Para cada wave: sus billings iniciales y si hoy siguen activos ('activo') o no ('inactivo').
target_hist AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave,
    enforcement_date,
    original_wave,
    _ingestedAt,
    CAST(billing_id AS STRING) IN (SELECT billing_id FROM target_hoy) AS es_hoy
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`
  WHERE billing_id IS NOT NULL

  UNION ALL

  SELECT billing_id, wave, enforcement_date, original_wave, CURRENT_DATETIME('America/Argentina/Buenos_Aires') AS _ingestedAt, TRUE AS es_hoy   -- _ingestedAt del target es DATETIME
  FROM target_hoy
  -- solo billings que nunca estuvieron en el target: los que sí estuvieron mantienen su wave inicial
  -- (así Wave X sigue con sus 1107 aunque hoy en dim_accounts figuren en otra wave)
  WHERE billing_id NOT IN (
    SELECT CAST(billing_id AS STRING) FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj` WHERE billing_id IS NOT NULL
  )
),

-- Último registro de cada billing en el target (para el estado activo / inactivo)
target_ultimo AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave AS wave_ultimo_registro,
    DATE(_ingestedAt) = (SELECT MAX(DATE(_ingestedAt)) FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`) AS en_ultima_carga
  FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj`
  WHERE billing_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_id AS STRING) ORDER BY _ingestedAt DESC, enforcement_date DESC) = 1
),

estado_target AS (
  SELECT
    billing_id,
    wave AS wave_original,
    CASE WHEN COUNTIF(es_hoy) > 0 THEN 'activo' ELSE 'inactivo' END AS estado,
    MIN(_ingestedAt) AS primera_carga_en_wave,
    MAX(_ingestedAt) AS ultima_carga_en_wave
  FROM target_hist
  WHERE wave IS NOT NULL
  GROUP BY 1, 2
),

-- Inactivos: estuvieron en el target (o están en dim_accounts con wave de salida) y hoy no están activos
target_inactivos AS (
  SELECT billing_id, wave, enforcement_date, original_wave
  FROM (
    SELECT billing_id, wave, enforcement_date, original_wave, _ingestedAt
    FROM target_hist
    WHERE NOT es_hoy
    UNION ALL
    SELECT billing_id, wave, enforcement_date, CAST(NULL AS STRING), DATETIME '1900-01-01 00:00:00'
    FROM dim_pj
    WHERE billing_id NOT IN (SELECT billing_id FROM target_hoy)
  )
  QUALIFY ROW_NUMBER() OVER (PARTITION BY billing_id ORDER BY _ingestedAt DESC, enforcement_date DESC) = 1
),

base AS (
  -- Solo billings que están en dim_accounts (si no está en dim_accounts, no va en el tablero;
  -- la base inicial del target se cuenta aparte en el Code.gs)
  SELECT * FROM (
    -- Activos hoy (dim_accounts)
    SELECT billing_id, wave, enforcement_date, original_wave
    FROM target_hoy

    UNION ALL

    -- + inactivos (base inicial de cada wave)
    SELECT w.billing_id, w.wave, w.enforcement_date, w.original_wave
    FROM target_inactivos w
  )
  WHERE billing_id IN (
    SELECT DISTINCT CAST(account_id AS STRING) FROM `peya-data-origins-pro.cl_digital_account.digital_account` WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
  )
),
