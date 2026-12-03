-- BLOQUE 15 · SELECT FINAL
--
-- QUÉ RESUELVE
--   Devuelve bq_tablero: todas las columnas de tablero (bloque 10) + las columnas con prefijo de los bloques 11 a 14,
--   unidas por billing_id con LEFT JOIN (si un billing no tiene datos en un bloque, esas columnas quedan vacías).
--
-- ORDEN DE LAS COLUMNAS
--   t.* · sp_estado, sp_cant_partners, sp_equipo, sp_partners · hc_casos · ec_* · wda_* · dg_* · ms_* · dw_* · ok_* · cp_* · cc_*
-- --------------------------------------------------------------------------------------
-- >>> SQL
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
