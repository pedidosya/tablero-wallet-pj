-- PARTE 3 · EL PASO ACTUAL
--
-- Con todas las fechas de la parte 2, esta parte decide en qué paso está cada billing y desde cuándo.
-- En general toma el paso más avanzado con fecha, con reglas para casos especiales:
--   - entre 04 (form con errores) y 05 (completado OK) manda el último movimiento;
--   - si el partner pasó al site después del formulario viejo y no tiene caso en Care, manda el site;
--   - un caso cerrado fallido sin inicio de análisis nunca pasó por Care: queda en el paso anterior.
-- El resultado es el CTE `funnel`: paso y fecha por billing. Para verlo: probar/parte_3.sql.
-- ======================================================================================
-- >>> SQL

-- DETALLE · PASO ACTUAL (el corazón del funnel)
--
-- QUÉ RESUELVE
--   Junta las fechas de los partes 1 a 2d y decide, para cada billing, en qué paso está (00 a 18) y desde cuándo.
--
-- DE DÓNDE LEE
--   Solo CTEs anteriores: base, comms, site_mkt, tracker_pj, tracker_pc, site_por_billing, site_tablero_billing,
--   caretrack, compliance_estado, onboarding, estado_cuenta_hoy, ml_stream.
--
-- CTEs QUE DEJA
--   pasos        → una columna de fecha por paso (01 contactado ... 18 wallet creada) + datos de Care y canal.
--   funnel_flags → marcas auxiliares (caso cerrado fallido sin inicio de análisis, etc.).
--   funnel_base  → paso máximo alcanzado y paso para el estado actual.
--   funnel       → paso final (columna paso) y su fecha. La usa la parte 4d.
--
-- REGLAS CLAVE
--   - Entre 04 y 05 manda el ÚLTIMO movimiento: si lo último fue el error, queda en 04 (empate → 05).
--   - Si pasó al site DESPUÉS del formulario viejo y todavía no tiene caso en Care, manda el site:
--     En curso / Abandonada = 03, Enviada a Care = 06.
--   - Desde 07 (Care) en adelante, el paso más avanzado.
--   - Cerrado fallido SIN inicio de análisis = nunca pasó por Care: queda en el paso anterior.
--
-- OJO
--   La página puede mostrar los pasos renumerados; el Code.gs además reemplaza los pasos de Care con Hero Care (parte 5d).
-- --------------------------------------------------------------------------------------
pasos AS (
  SELECT
    b.billing_id,
    -- 01: contactado por MKT (comms PJ o el mail del nuevo site: el más reciente)
    sm.site_mkt_envio_ts AS f01,   -- contacto MKT = solo comunicaciones del site desde el 12/11
    -- 02: abrió una comm de MKT (o el mail del nuevo site)
    sm.site_mkt_ultima_apertura_ts AS f02,   -- la vio (abrió el mail, clic o flow de Appcues)
    -- 03: inició el site web y todavía no envió la solicitud
    -- inició el site y no envió: En curso o Abandonada (site_estado dice cuál)
    COALESCE(sp.site_inicio_ts, st.site_solicitud_ts) AS f03,
    -- 04: solo formulario (el site no deja avanzar con errores)
    COALESCE(ct.error_datos_ts,   IF(t.estado = 'Error de datos', CAST(t.fecha_tablero AS TIMESTAMP), NULL)) AS f04,
    -- 05: formulario "Para revisión" (todavía NO enviado a Care)
    COALESCE(ct.form_revision_ts, IF(t.estado = 'Para revisión', CAST(t.fecha_tablero AS TIMESTAMP), NULL)) AS f05,
    -- 06: enviado a Care (formulario derivado o solicitud del site 'Enviada a Care')
    (SELECT MAX(x) FROM UNNEST([
       CAST(COALESCE(ct.fecha_enviado_care, SAFE.PARSE_DATE('%m/%d/%Y', t.fecha_enviado_care_tablero)) AS TIMESTAMP),
       COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts)]) AS x) AS f06,
    -- ---------- CARE TRACK ----------
    COALESCE(ct.caso_creado, ct.inicio_analisis) AS f07,          -- Caso creado (incluye análisis iniciado)
    ct.fin_pdf AS f08,                                            -- Validación de documentación finalizada (antes: legajo PDF)
    ct.inicio_screening AS f09,                                   -- Screening iniciado
    co.compliance_ts AS f10,                                      -- Escalado a Compliance (solo si interviene)
    co.compliance_estado,
    ct.fin_screening AS f11,                                      -- Screening finalizado
    -- Fecha de cierre del caso = último hito de CareTrack con dato
    IF(ct.caretrack_case_status IN ('CLOSED', 'RESOLVED'),
       (SELECT MAX(x) FROM UNNEST([ct.caso_creado, ct.inicio_analisis, ct.fin_pdf, ct.inicio_screening,
                                   ct.escalado_screening, ct.fin_screening, ct.inicio_carga_docs, ct.fin_carga_docs]) AS x),
       NULL) AS f_cierre,
    -- Datos que ya no son paso del funnel (quedan como información)
    ct.inicio_analisis AS fx_inicio_analisis,
    ct.inicio_carga_docs AS fx_inicio_carga_docs,
    ct.fin_carga_docs AS fx_fin_carga_docs,
    COALESCE(ct.form_care_completed_ts, pc.form_care_completed_ts) AS fx_validacion_pc,
    -- ---------- FUNNEL ----------
    -- ML de onboarding: onboarding_live; si no está y la cuenta hoy está en proceso / OK en el stream, ya lo tiene
    COALESCE(ob.magic_link_sent,
             IF(IFNULL(ech.ml_hecho_hoy, FALSE), COALESCE(ms.ml_stream_ts, ob.ml_invitacion_site, CURRENT_TIMESTAMP()), NULL)) AS f14,
    ob.ml_invitacion_site AS f_ml_inv,
    COALESCE(ech.account_status_hoy, ob.account_status_hoy) AS account_status_hoy,   -- del stream
    ob.onboarding_started AS f15,
    ob.kyc_started AS f16,
    ob.kyc_completed AS f17,
    ob.onboarding_completed AS f18,
    ob.creation_ts AS f19,
    COALESCE(t.estado = 'Error de datos', FALSE) AS es_04,
    (sp.billing_id IS NOT NULL OR st.billing_id IS NOT NULL) AS sp_flag,   -- tiene sesión o solicitud en el site (en curso o abandonada)
    -- Para comparar el site con el formulario viejo (antes de CareTrack)
    (SELECT MAX(x) FROM UNNEST([sp.site_inicio_ts, sp.site_ultima_actividad_ts, st.site_solicitud_ts, st.site_enviada_care_ts]) AS x) AS site_ult_ts,
    COALESCE(st.site_enviada, FALSE) OR sp.site_enviado_ts IS NOT NULL AS site_enviada_flag,
    (SELECT MAX(x) FROM UNNEST([
       COALESCE(ct.error_datos_ts,   IF(t.estado = 'Error de datos', CAST(t.fecha_tablero AS TIMESTAMP), NULL)),
       COALESCE(ct.form_revision_ts, IF(t.estado = 'Para revisión',  CAST(t.fecha_tablero AS TIMESTAMP), NULL)),
       CAST(COALESCE(ct.fecha_enviado_care, SAFE.PARSE_DATE('%m/%d/%Y', t.fecha_enviado_care_tablero)) AS TIMESTAMP)]) AS x) AS form_ult_ts,
    COALESCE(t.estado = 'Para revisión', FALSE) AS es_05,
    COALESCE(t.enviado_a_care_tablero = 'SI', FALSE) OR COALESCE(st.site_enviada, FALSE) OR sp.site_enviado_ts IS NOT NULL AS es_06,
    -- Canal por el que completó (o está completando) el formulario
    CASE
      WHEN t.billing_id IS NOT NULL AND (sp.billing_id IS NOT NULL OR st.billing_id IS NOT NULL) THEN 'AMBOS'
      WHEN sp.billing_id IS NOT NULL OR st.billing_id IS NOT NULL THEN 'SITE'
      WHEN t.billing_id IS NOT NULL OR ct.error_datos_ts IS NOT NULL OR ct.form_revision_ts IS NOT NULL THEN 'FORM'
      ELSE 'NINGUNO'
    END AS canal_formulario,
    -- Compliance: pasó por Compliance (abierto o cerrado) y el caso todavía no se cerró
    COALESCE(co.compliance_estado = 'Abierto'
             AND COALESCE(ct.caretrack_case_status, '') NOT IN ('CLOSED', 'RESOLVED'), FALSE) AS es_10,
    -- Caso cerrado satisfactorio: cerrado y aprobado (con o sin observaciones)
    COALESCE(ct.caretrack_case_status IN ('CLOSED', 'RESOLVED') AND ct.fin_carga_docs IS NOT NULL   -- sin Fin Carga Docs sigue en Care
             AND ct.caretrack_resultado_analis_doc IN ('APROBADO', 'APROBADO_CON_OBS'), FALSE) AS es_13,
    -- Caso cerrado fallido: cerrado y no aprobado (RECHAZADO, Match positivo, etc.)
    COALESCE(ct.caretrack_case_status IN ('CLOSED', 'RESOLVED') AND ct.fin_carga_docs IS NOT NULL   -- sin Fin Carga Docs sigue en Care
             AND COALESCE(ct.caretrack_resultado_analis_doc, '') NOT IN ('APROBADO', 'APROBADO_CON_OBS'), FALSE) AS es_12
  FROM base b
  LEFT JOIN comms cm      ON cm.billing_id = b.billing_id
  LEFT JOIN site_mkt sm   ON sm.billing_id = b.billing_id
  LEFT JOIN tracker_pj t  ON t.billing_id  = b.billing_id
  LEFT JOIN tracker_pc pc ON pc.billing_id = b.billing_id
  LEFT JOIN caretrack ct  ON ct.billing_id = b.billing_id
  LEFT JOIN onboarding ob ON ob.billing_id = b.billing_id
  LEFT JOIN estado_cuenta_hoy ech ON ech.billing_id = CAST(b.billing_id AS STRING)
  LEFT JOIN ml_stream ms ON ms.billing_id = CAST(b.billing_id AS STRING)
  LEFT JOIN compliance_estado co ON co.billing_id = b.billing_id
  LEFT JOIN site_por_billing sp  ON sp.billing_id = b.billing_id
  LEFT JOIN site_tablero_billing st ON st.billing_id = b.billing_id
),

-- Paso actual:
--   * Solo entre 04 y 05 manda la última fecha/hora: si el último movimiento del
--     formulario fue el error (04), queda en 04 aunque antes haya pasado por 05.
--     Ej.: 04 el día 10 y 05 el día 9 -> 04.  Empate -> 05.
--   * Si el partner pasó al site DESPUÉS del formulario viejo y todavía no tiene caso en CareTrack (03 a 06),
--     manda el site: En curso / Abandonada = 03, Enviada a Care = 06.
--   * Desde 07 (CareTrack) en adelante: se toma el paso más avanzado.
--   * Caso cerrado fallido SIN caretrack_inicio_analisis = nunca pasó realmente a Care:
--     no cuenta ningún paso de CareTrack (07 a 13) y queda en el paso anterior (06, 05, 04...).
funnel_flags AS (
  SELECT
    p.*,
    (p.es_12 AND p.fx_inicio_analisis IS NULL) AS care_sin_analisis
  FROM pasos p
),

funnel_base AS (
  SELECT
    p.*,
    -- Máximo paso alcanzado: todo lo que tiene registrado (incluye CareTrack aunque no tenga inicio de análisis)
    CASE
      WHEN f19 IS NOT NULL THEN 19
      WHEN f18 IS NOT NULL THEN 18
      WHEN f17 IS NOT NULL THEN 17
      WHEN f16 IS NOT NULL THEN 16
      WHEN f15 IS NOT NULL THEN 15
      WHEN f14 IS NOT NULL THEN 14
      WHEN es_13 THEN 13                       -- cerrado satisfactorio (gana si hay ambigüedad)
      WHEN es_12 THEN 12                       -- cerrado fallido
      WHEN f11 IS NOT NULL THEN 11             -- screening finalizado
      WHEN f10 IS NOT NULL OR es_10 THEN 10     -- escalado a Compliance
      WHEN f09 IS NOT NULL THEN 9
      WHEN f08 IS NOT NULL THEN 8
      WHEN f07 IS NOT NULL THEN 7
      WHEN f06 IS NOT NULL OR es_06 THEN 6
      WHEN f05 IS NOT NULL OR es_05 THEN 5
      WHEN f04 IS NOT NULL OR es_04 THEN 4
      WHEN f03 IS NOT NULL OR sp_flag THEN 3   -- inició el site y no envió
      WHEN f02 IS NOT NULL THEN 2
      WHEN f01 IS NOT NULL THEN 1
      ELSE 0
    END AS paso_mas_avanzado,
    -- Paso para el estado actual: CareTrack (07 a 13) no cuenta si es cerrado fallido sin inicio de análisis
    CASE
      WHEN f19 IS NOT NULL THEN 19
      WHEN f18 IS NOT NULL THEN 18
      WHEN f17 IS NOT NULL THEN 17
      WHEN f16 IS NOT NULL THEN 16
      WHEN f15 IS NOT NULL THEN 15
      WHEN f14 IS NOT NULL THEN 14
      WHEN NOT care_sin_analisis AND es_13 THEN 13
      WHEN NOT care_sin_analisis AND es_12 THEN 12
      WHEN NOT care_sin_analisis AND f11 IS NOT NULL THEN 11
      WHEN NOT care_sin_analisis AND (f10 IS NOT NULL OR es_10) THEN 10
      WHEN NOT care_sin_analisis AND f09 IS NOT NULL THEN 9
      WHEN NOT care_sin_analisis AND f08 IS NOT NULL THEN 8
      WHEN NOT care_sin_analisis AND f07 IS NOT NULL THEN 7
      WHEN f06 IS NOT NULL OR es_06 THEN 6
      WHEN f05 IS NOT NULL OR es_05 THEN 5
      WHEN f04 IS NOT NULL OR es_04 THEN 4
      WHEN f03 IS NOT NULL OR sp_flag THEN 3   -- inició el site y no envió
      WHEN f02 IS NOT NULL THEN 2
      WHEN f01 IS NOT NULL THEN 1
      ELSE 0
    END AS paso_base
  FROM funnel_flags p
),

funnel AS (
  SELECT
    fb.*,
    CASE
      -- Site más nuevo que el formulario viejo y todavía sin CareTrack (03 a 06):
      -- manda el site -> En curso / Abandonada = 03, Enviada a Care = 06
      WHEN fb.paso_base BETWEEN 3 AND 6 AND fb.sp_flag AND fb.site_ult_ts IS NOT NULL
           AND (fb.form_ult_ts IS NULL OR fb.site_ult_ts > fb.form_ult_ts)
        THEN IF(fb.site_enviada_flag, 6, 3)
      -- Formulario (04 con errores / 05 OK): gana el de fecha más reciente
      WHEN fb.paso_base = 5 AND fb.f04 IS NOT NULL AND fb.f05 IS NOT NULL AND fb.f04 > fb.f05 THEN 4
      ELSE fb.paso_base
    END AS paso
  FROM funnel_base fb
),
