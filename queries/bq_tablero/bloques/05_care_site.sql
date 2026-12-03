-- BLOQUE 05 · CARE SITE (pj_care_site, planilla de Care del site)
--
-- QUÉ RESUELVE
--   Todos los análisis de Care del site de cada billing, en un solo texto (care_hist). El Code.gs elige cuál vale.
--   Hoy la planilla está CONGELADA: el seguimiento vivo de Care sale de Hero Care (bloque 14), que manda sobre esto.
--
-- DE DÓNDE LEE
--   - peya-data-origins-pro.raw_digital_account.pj_care_site → una fila por análisis (planilla cargada a BigQuery).
--
-- CTEs QUE DEJA
--   care_site_raw     → la tabla leída como JSON (así no importa si las columnas cambian de mayúscula / minúscula).
--   care_site_filas   → una fila por análisis con sus fechas y estado.
--   care_site_billing → por billing: care_hist = análisis separados por '|', campos separados por '~':
--                       estado~fecha~cierre~ini_analisis~ini_screening~fin_screening~escalado~escalado_tipo~ticket~resultado~fin_pdf~escalado_screening~fin_carga_docs
--
-- REGLAS CLAVE
--   - Duplicados (CR4 '%duplicad%') se ignoran.
--   - Estado por CR4: satisfactorio = aprobado; fallido / doc adulterado / otro CR4 = fallido; escalado (no screening) = abierto escalado.
--   - Fechas en 'dd/mm/aaaa, hh:mm:ss' (hora local). Fecha_y_Hora a veces viene m/d y a veces d/m:
--     se usa la lectura más cercana al inicio del análisis.
-- --------------------------------------------------------------------------------------
-- >>> SQL
-- =====================================================================================
-- 3c. ANÁLISIS DE CARE DEL SITE (raw_digital_account.pj_care_site), desde el 13/11/2026 (arranque del site)
--     Una fila por análisis. Inicio_An__lisis = Care empieza a analizar. Resultado_Global = APROBADO / RECHAZADO / escalado.
--     Fechas de análisis en 'dd/mm/aaaa, hh:mm:ss' (hora local); Fecha_y_Hora a veces m/d y a veces d/m:
--     se usa la lectura que queda más cerca del inicio del análisis.
--     Fin de Care = Fin_Carga_Docs (si no viene, la hora más tarde de la fila). APROBADO* = satisfactorio; cualquier otro resultado
--     (RECHAZADO, Match positivo, Escalado a TDV / Compliance / Canal...) = fallido; vacío = abierto.
-- =====================================================================================
care_site_raw AS (
  SELECT
    REGEXP_REPLACE(COALESCE(JSON_VALUE(c.j, '$.cuit_validado_arca'), JSON_VALUE(c.j, '$.CUIT_Validado__ARCA_')), r'[^0-9]', '') AS cuit,
    REGEXP_REPLACE(COALESCE(JSON_VALUE(c.j, '$.ticket_id'), JSON_VALUE(c.j, '$.Ticket_ID')), r'[~|]', '') AS ticket,
    UPPER(TRIM(REGEXP_REPLACE(COALESCE(JSON_VALUE(c.j, '$.resultado_global'), JSON_VALUE(c.j, '$.Resultado_Global')), r'[~|]', ''))) AS resultado,
    LOWER(REGEXP_REPLACE(IFNULL(COALESCE(JSON_VALUE(c.j, '$.cr4'), JSON_VALUE(c.j, '$.CR4')), ''), r'\s', '')) AS cr4,   -- CR4: si está, manda sobre el Resultado Global
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%m/%d/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))))) AS fecha_md,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fecha_y_hora'), JSON_VALUE(c.j, '$.Fecha_y_Hora'))))) AS fecha_dm,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_analisis'), JSON_VALUE(c.j, '$.Inicio_An__lisis'))))) AS ini_analisis,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_pdf'), JSON_VALUE(c.j, '$.Fin_PDF'))))) AS fin_pdf,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_screening'), JSON_VALUE(c.j, '$.Inicio_Screening'))))) AS ini_scr,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_screening'), JSON_VALUE(c.j, '$.Fin_Screening'))))) AS fin_scr,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.inicio_carga_docs'), JSON_VALUE(c.j, '$.Inicio_Carga_Docs'))))) AS ini_docs,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.fin_carga_docs'), JSON_VALUE(c.j, '$.Fin_Carga_Docs'))))) AS fin_docs,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_screening'), JSON_VALUE(c.j, '$.Escalado_Screening'))))) AS esc_scr,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_compliance'), JSON_VALUE(c.j, '$.Escalado_Compliance'))))) AS esc_comp,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_tdv'), JSON_VALUE(c.j, '$.Escalado_TDV'))))) AS esc_tdv,
    COALESCE(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner'))) AS DATETIME), DATETIME(SAFE_CAST(TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner'))) AS TIMESTAMP), 'America/Argentina/Buenos_Aires'), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner')))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(COALESCE(JSON_VALUE(c.j, '$.escalado_partner'), JSON_VALUE(c.j, '$.Escalado_Partner'))))) AS esc_partner
  -- cada fila como JSON: si el sheet cambia o le falta una columna, queda vacía en vez de romper la query
  FROM (SELECT TO_JSON_STRING(t) AS j FROM `peya-data-origins-pro.raw_digital_account.pj_care_site` t) c
),

care_site_filas AS (
  SELECT
    r.*,
    (SELECT MAX(x) FROM UNNEST([r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.fin_docs, r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x) AS ultima,
    (SELECT MIN(x) FROM UNNEST([r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x) AS escalado,
    ARRAY_TO_STRING([IF(r.esc_scr IS NOT NULL, 'Screening', NULL), IF(r.esc_comp IS NOT NULL, 'Compliance', NULL),
                     IF(r.esc_tdv IS NOT NULL, 'TDV', NULL), IF(r.esc_partner IS NOT NULL, 'Partner', NULL),
                     -- CR4: pj---escalado-compliance = Compliance · pj---escalado / -partner = Partner (pj---escalado-screening no es un escalado)
                     IF(r.cr4 LIKE '%escalado-compliance%', 'Compliance', NULL),
                     IF(r.cr4 LIKE '%escalado%' AND r.cr4 NOT LIKE '%escalado-compliance%' AND r.cr4 NOT LIKE '%escalado-screening%', 'Partner', NULL)], ', ') AS escalado_tipo,
    -- fin de Care = Fin carga docs (si no viene, la hora más tarde de la fila)
    COALESCE(r.fin_docs, (SELECT MAX(x) FROM UNNEST([r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x)) AS cierre,
    CASE
      -- pj_care_site está congelado (ya no se actualiza): un caso con resultado se toma cerrado aunque no tenga Fin Carga Docs
      WHEN r.cr4 LIKE '%satisfactorio%' THEN 'A'                       -- CR4 pj---satisfactorio
      WHEN r.cr4 LIKE '%fallido%' THEN 'F'                            -- CR4 pj---fallido / ---mandate / pj-fallido-dni
      WHEN r.cr4 LIKE '%escalado%' AND r.cr4 NOT LIKE '%escalado-screening%' THEN 'O'   -- CR4 pj---escalado / -compliance / -partner: ON HOLD, sigue en Care
      WHEN r.cr4 != '' THEN 'F'                                       -- cualquier otro CR4 (doc adulterado, escalado-screening, issue-hc, screening-ok): cerrado, no aprobado
      WHEN STARTS_WITH(r.resultado, 'APROB') THEN 'A'                  -- APROBADO / APROBADO_CON_OBS = satisfactorio
      WHEN IFNULL(r.resultado, '') != '' THEN 'F'                     -- RECHAZADO, Match positivo, Escalado a TDV / Compliance / Canal... = fallido
      ELSE 'O'                                                        -- vacío = todavía abierto
    END AS estado
  FROM (
    SELECT
      x.* EXCEPT (fecha_md, fecha_dm),
      CASE
        WHEN x.fecha_md IS NULL THEN x.fecha_dm
        WHEN x.fecha_dm IS NULL THEN x.fecha_md
        WHEN x.ini_analisis IS NOT NULL THEN
          IF(ABS(DATETIME_DIFF(x.fecha_md, x.ini_analisis, MINUTE)) <= ABS(DATETIME_DIFF(x.fecha_dm, x.ini_analisis, MINUTE)), x.fecha_md, x.fecha_dm)
        WHEN x.fecha_md > CURRENT_DATETIME('America/Argentina/Buenos_Aires') THEN x.fecha_dm
        ELSE x.fecha_md
      END AS fecha
    FROM care_site_raw x
    WHERE x.cuit IS NOT NULL AND x.cuit != ''
  ) r
  WHERE (COALESCE(r.ini_analisis, r.fecha) >= DATETIME '2026-11-12 00:00:00' OR r.cr4 != '')   -- desde que arrancó el site (o con CR4 cargado)
    AND r.cr4 NOT LIKE '%duplicad%'   -- pj-duplicado: el billing ya tiene otro caso (si no, el duplicado lo dejaba como abierto en inicio)
),

-- Por billing: todos los análisis en un texto (el tablero elige el que vale y cuenta cada cierre en su día)
--   estado~fecha~cierre~ini_analisis~ini_screening~fin_screening~escalado~escalado_tipo~ticket~resultado~fin_pdf~escalado_screening~fin_carga_docs  (separados por |)
care_site_billing AS (
  SELECT
    cb.billing_id,
    COUNT(*) AS care_site_analisis,
    STRING_AGG(CONCAT(
      f.estado, '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fecha), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.cierre), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.ini_analisis), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.ini_scr), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_scr), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.escalado), ''), '~',
      IFNULL(f.escalado_tipo, ''), '~',
      IFNULL(f.ticket, ''), '~',
      IFNULL(f.resultado, ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_pdf), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.esc_scr), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_docs), ''), '~',
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.ini_docs), '')), '|' ORDER BY f.cierre) AS care_hist,
    MIN(f.ini_analisis) AS care_primer_inicio_analisis,
    ARRAY_AGG(f.resultado IGNORE NULLS ORDER BY f.cierre DESC LIMIT 1)[SAFE_OFFSET(0)] AS care_ultimo_resultado,
    MAX(f.cierre) AS care_ultimo_cierre
  FROM care_site_filas f
  INNER JOIN cuit_billing cb ON cb.cuit = f.cuit
  GROUP BY 1
),
