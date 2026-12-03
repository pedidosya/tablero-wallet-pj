/**
 * Seguimiento Wallet PJ — Apps Script (Code.gs)
 *
 *  - Datos: 3 tablas conectadas a BigQuery en el sheet fuente (CONFIG.FUENTE_SHEET_ID), una por solapa:
 *      bq_tablero (una fila por billing), bq_site (sesiones y solicitudes del site) y bq_totales (totales por flow / wave).
 *    Las queries están en el sheet (clic en la tabla → Editar la conexión). El Code.gs no consulta BigQuery por su cuenta:
 *    cada hora refresca las 3 tablas, las lee, arma el tablero y lo guarda en un archivo de Drive (cache) para que abra rápido.
 *  - Planes: solapas target_semanal, bot_diario, bot_semanal y plan_vs_real del mismo sheet (se cargan a mano).
 *
 * Puesta en marcha (solo la primera vez):
 *  1. Ejecutar actualizarBillings (pide permisos de Sheets, BigQuery para refrescar las tablas, y Drive).
 *  2. Ejecutar crearActivadorDiario.
 *  3. Implementar → aplicación web (ejecutar como "Yo", acceso solo usuarios del dominio).
 *     Cada vez que cambies Index.html: Gestionar implementaciones → editar → Nueva versión.
 */

// ============================== CONFIGURACIÓN ==============================
const CONFIG = {
  TZ: 'America/Argentina/Buenos_Aires',

  // Sheet fuente del tablero: tiene las 3 tablas conectadas a BigQuery (bq_tablero, bq_site, bq_totales),
  // los planes (target_semanal, bot_diario, bot_semanal, plan_vs_real) y las solapas que escribe el tablero.
  FUENTE_SHEET_ID: '1ws0XdAIfZwegEJ0yqu09Jmp-Wlo2w3kMSFxS4LV7DQI',

  // Target semanal de wallets creadas por equipo (Wave X activos: 1.098 en 30 días).
  // equipos = partner_equipo; periodos = [nombre, desde, hasta (inclusive), [target por equipo, en el mismo orden]]
  TARGET_SEMANAL: {
    wave: 'wave x',
    equipos: ['GROWTH & DEVELOPMENT', 'TOP BRANDS AMBA'],
    periodos: [
      ['Semana 1', '2026-11-16', '2026-11-22', [167, 89]],
      ['Semana 2', '2026-11-23', '2026-11-29', [167, 89]],
      ['Semana 3', '2026-11-30', '2026-12-06', [167, 89]],
      ['Semana 4', '2026-12-07', '2026-12-13', [167, 90]],   // G&D 716 · TB AMBA 382 · total 1.098
      ['Cierre', '2026-12-14', '2026-12-15', [48, 25]],
    ],
  },

  // Resumen "cómo venimos" en Slack (Incoming Webhook configurable vía Script Properties)
  SLACK: {
    WEBHOOKS: [],            // Configurar URLs en Script Properties (clave: SLACK_WEBHOOKS) o en este array
    PREVIEW: true,           // true = solo se ve en el registro de ejecución, no se postea
    TABLERO_URL: 'https://script.google.com/a/macros/pedidosya.com/s/AKfycbyK3koBN2GTMvaIS0rIhSKOWLUatrdgcw-gtNVo1iCP4o0FM3gosPJ_falhB7n7kpGLpA/exec',         // link de la app web del tablero (para el pie del mensaje)
    DIAS: ['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY'],   // días en que se postea (lunes a viernes)
    HORA: 9,                 // hora (Argentina); después de la actualización de las 7 am
  },

  // Sheet de asignación de AMs (Wave X)
  AM_SHEET_ID: '1-YplvtR0BBG5LWTk2Busbf2KOhDvDfq9cIgUSUS5_lw',
  // Columna con el nombre del AM en Base_waveX: letra (ej.: 'C') o vacío = se busca por encabezado
  AM_COL_NOMBRE: 'BA',   // account_competencia
  AM_COL_NOMBRE_ENCABEZADOS: ['account_competencia', 'am', 'am asignado', 'am_asignado', 'am_asignado_owner', 'account owner', 'account_owner', 'partner_account_owner', 'owner'],

  // Diccionario: de dónde sale cada dato. La última actualización se lee sola (BigQuery / Drive);
  // la frecuencia se completa a mano acá ('Diaria', 'Cada hora', 'Manual', ...).
  DICCIONARIO: [
    // [tabla, para qué sirve en la query, cómo se alimenta / de dónde sale, frecuencia, origen]
    // 1. Formularios, Google Sheets y cargas operativas
    ['peya-datamarts-pro.dm_digital_accounts.tracker_pj_customer_care', 'Timestamp de finalización de la carga documental del partner en el proceso tradicional de Customer Care (form_care_completed_ts).', 'Nace de un Google Form / Drive donde los partners PJ cargaban sus documentos societarios y fiscales. Un batch sincroniza la planilla a BigQuery con reemplazo completo (WRITE_TRUNCATE).', 'Batch intradiario (varias veces al día)', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero', 'Estado del formulario viejo (Error de datos = 04, Para revisión = 05) y si fue derivado a Care (Enviado_a_Care = SI, fecha_enviado_care = 06).', 'Planilla operativa / Google Sheet de Customer Care & Onboarding PJ (gestión manual, Apps Script y validaciones de Gemini). Conector incremental / batch a BigQuery.', 'Batch intradiario (múltiples veces al día)', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-datamarts-pro.dm_digital_accounts.tracker_pj_AM_competencia', 'AM asignado a cada billing (account_competencia) · solapa AMs.', 'Sheet de asignación de AMs (1-YplvtR0BBG5LWTk2Busbf2KOhDvDfq9cIgUSUS5_lw), cargado a BigQuery.', 'A confirmar', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-data-origins-pro.raw_digital_account.sales_contacts', 'Contacto de Sales / AMs por partner: estado (PENDING / CONTACTADO / CONFIRMADO / NO INTERESADO / ELIMINADO), comentarios, AM (account_competencia) y equipo · solapas Estado del contrato y AMs.', 'Sheet de AMs (solapa Base_waveX) cargado a BigQuery. Si falla, el tablero lee el sheet en vivo.', 'Lo que tarde la carga del sheet', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-data-origins-pro.raw_digital_account.status_pending', 'Cuentas en PENDING: categoría y error que devolvió Wibond, fecha de envío a Wibond y fecha de carga, por CUIT (se usa la carga del día) · Diagnóstico motivo de los PENDING.', 'Solapa Casos a revisar del sheet de Ingeniería cargada a BigQuery. Si falla, el tablero lee la solapa.', 'Diaria · 9:30', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-data-origins-pro.raw_digital_account.contact_care_pending', 'Si Care le mandó al partner el mail para reintentar el onboarding (columna Mail_enviado_al_partner_para_reintento_de_onboarding), por CUIT · columna Contactado por Care de los Onboarding completed sin wallet.', 'Planilla de Care cargada a BigQuery.', 'A confirmar', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra', 'Contactos salientes y respuestas del bot de WhatsApp Medra (tratamiento LIKE %WALLET%): canal WAB_MEDRA de los touchpoints.', 'Reportes / sheets de la plataforma de bots (Medra), volcados con conectores de Google Sheets o scripts programados.', 'Diaria (madrugada, actividad del día anterior)', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-argentina.automated_tables_reports.partners_peya_arg', 'Segmentación comercial de Argentina: zona de la cuenta (CAPINOR, AMBA, AI Agent) y equipo (TOP BRANDS INTERIOR, GROWTH & DEVELOPMENT).', 'Tabla puente operativa de Sales Operations Argentina: mapeos de zonas, oficinas comerciales y cruces con Salesforce.', 'Diaria (primera hora de la mañana)', '1. Formularios, Google Sheets y cargas operativas'],
    ['peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj', 'Fuente histórica de las waves: qué billings pertenecían a cada wave (base inicial, aunque después pasen a inactivo) y flag tiene_menu_compartido.', 'Archivos / sheets de definición de waves del equipo de FinTech / Onboarding para cada migración.', 'Por cada carga / corte de wave (sincronizado en batch)', '1. Formularios, Google Sheets y cargas operativas'],
    // 2. Nuevo site web de onboarding digital PJ
    ['peya-data-origins-pro.cl_digital_account.pj_sesiones', 'Progreso de las sesiones del site (paso actual COMPANY, PERSON, DOCUMENTS... y estado Abandonada / En curso / Enviada). Define el paso 03.', 'Backend del microservicio del site de Digital Account (base de sesiones por CUIT).', 'Incremental intradiaria (casi en tiempo real)', '2. Nuevo site web de onboarding digital PJ'],
    ['peya-data-origins-pro.raw_digital_account.pj_care_site', 'Análisis de Care del site (desde el 12/11/2026): inicio del análisis, screening, escalados y Resultado Global (APROBADO / RECHAZADO). Da los pasos de Care, el cierre aprobado / fallido y el tiempo de Care.', 'Carga del formulario de análisis de Care (una fila por análisis, se cruza con el billing por CUIT).', 'Incremental intradiaria', '2. Nuevo site web de onboarding digital PJ'],
    ['peya-data-origins-pro.cl_digital_account.pj_tablero', 'Ciclo de vida de la solicitud del site: Enviada a Care, número de caso (n_solicitud) y fecha de envío.', 'Base de datos operativa de solicitudes PJ del nuevo flujo digital.', 'Incremental intradiaria', '2. Nuevo site web de onboarding digital PJ'],
    ['peya-data-origins-pro.cl_digital_account.pj_events', 'Telemetría del front del site: errores mostrados (ERROR_SHOWN), último error (rule_code), inicio (SESSION_STARTED) y envío (CASE_SUBMITTED).', 'Stream de eventos del frontend hacia un colector / API de ingesta.', 'Streaming / micro-batch (minutos de latencia)', '2. Nuevo site web de onboarding digital PJ'],
    // 3. Sistemas transaccionales y microservicios (CDC / replicación)
    ['peya-data-origins-pro.cl_billing_2.account', 'Relaciona billing con CUIT (company_number), email de facturación y emails duplicados entre billings.', 'Replicación CDC desde la base transaccional de facturación (billing_2).', 'Intradiaria / replicación continua', '3. Sistemas transaccionales y microservicios (CDC / replicación)'],
    ['peya-data-origins-pro.cl_vendor_portal.vp_users', 'Usuarios de Vendor Portal con rol ADMIN / FINANCE, para cruzar con Appcues.', 'Replicación del servicio UMS (User Management Service) de Vendor Portal.', 'Diaria (se recrea completa a las 05:00 UTC)', '3. Sistemas transaccionales y microservicios (CDC / replicación)'],
    ['peya-data-origins-pro.cl_financial_services.credits_client', 'Clientes corporativos de créditos (client_type = CONTRACT, country_iso = AR).', 'Replicación de la base del microservicio de Lending / Financial Services.', 'Periódica intradiaria', '3. Sistemas transaccionales y microservicios (CDC / replicación)'],
    ['peya-data-origins-pro.cl_financial_services.credits_offer', 'Oferta de crédito activa (status = ACTIVE) y monto máximo preaprobado (max_capital).', 'Base del motor de ofertas de crédito de PedidosYa FinTech.', 'Periódica intradiaria', '3. Sistemas transaccionales y microservicios (CDC / replicación)'],
    // 4. Herramientas de marketing, CRM y mensajería
    ['peya-data-origins-pro.cl_salesforce.account', 'Razón social (Legal_Name), ciudad, email / teléfono de Salesforce y flag de menú compartido (Shared_Menu).', 'Conector de Salesforce (Fivetran / Airflow) que sincroniza los objetos de CRM.', 'Periódica (varias veces al día)', '4. Herramientas de marketing, CRM y mensajería'],
    ['peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email', 'Entregas, aperturas y clics de mails de Braze (campañas de waves PJ y campaña del site 121126_PY_AR_PW_pj_newforms).', 'Braze Currents: exporta eventos en tiempo real a Cloud Storage / BigQuery.', 'Streaming / casi tiempo real', '4. Herramientas de marketing, CRM y mensajería'],
    ['peya-data-origins-pro.cl_food.twilio_messages', 'Envío y lectura de WhatsApps de FinTech (DELIVERED, READ).', 'Webhooks de Twilio hacia un pipeline de streaming.', 'Streaming / casi tiempo real', '4. Herramientas de marketing, CRM y mensajería'],
    ['peya-data-origins-pro.cl_sales_revenue.appcues_flow_started', 'Si el usuario vio o inició un flow del Vendor Portal de la migración PJ (flowName LIKE %PJ%).', 'Integración SaaS de Appcues (eventos de navegación y modales).', 'Intradiaria', '4. Herramientas de marketing, CRM y mensajería'],
    // 5. Data Warehouse core y modelos de BI (Airflow)
    ['peya-datamarts-pro.dm_digital_accounts.dim_accounts', 'Fuente de verdad actual de la wallet: wave vigente, fecha de enforcement, wallet creada (account_status = OK), step de enforcement (RETENTION) y CVU.', 'Modelo dimensional en Airflow (squad data_billing_merchant_and_wallet) con el backend de billetera digital y contratos.', 'Diaria (00:00 UTC)', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail', 'Hitos de CareTrack y Compliance: inicio de análisis, PDF, screening, escalado a Compliance, resultado (APROBADO / RECHAZADO), motivos de rechazo y estado del caso.', 'Snapshot diario de Airflow con el estado de cada cuenta al cierre del día (logs de CareTrack Montevideo y motores de compliance).', 'Diaria (una partición por day_date)', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-datamarts-pro.dm_digital_accounts.onboarding_live', 'Hitos finales del onboarding (magic link, inicio y fin de KYC) y wallet creada (account_status = OK, fecha account_created).', 'Se rearma completa (TRUNCATE + INSERT) desde dim_accounts, el stream de la cuenta y el journal de actividad.', 'Cada hora, de 9 a 18 h', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-data-origins-pro.cl_billing_2.legal_member', 'Representante Legal (rol LEGAL_REPRESENTATIVE, se carga en SF): los 8 campos obligatorios. Diagnóstico motivo de las cuentas INCOMPLETE después de Care (qué completar en SF).', 'Replicación CDC desde la base transaccional de facturación (billing_2).', 'Intradiaria / replicación continua', '3. Sistemas transaccionales y microservicios (CDC / replicación)'],
    ['peya-datamarts-pro.dm_fintech.fintech_priority_contacts', 'Teléfono principal verificado del contrato (main_phone).', 'Data Mart FinTech que deduplica y califica teléfonos y correos (usuarios, contratos y locales).', 'Diaria', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-bi-tools-pro.il_core.dim_partner', 'Dimensión maestra de locales: RUT / CUIT, razón social, estado, darkstore, menu_id (menús compartidos) y salesforce_id (GRID).', 'DAG central de partners (data_food): base relacional de partners + configuraciones operativas.', 'Diaria (00:00 UTC)', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-bi-tools-pro.il_core.dim_billing_info', 'Email de facturación oficial si falta en Salesforce.', 'Modelo maestro de facturación sobre las tablas core de billing.', 'Diaria', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-bi-tools-pro.il_core.dim_city', 'Provincia (state_name) a partir del city_id del partner.', 'Dimensión geográfica estandarizada de la plataforma.', 'Diaria', '5. Data Warehouse core y modelos de BI (Airflow)'],
    ['peya-bi-tools-pro.il_core.fact_orders', 'Órdenes y GMV del mes cerrado anterior en Argentina para clasificar HO (30+), LO (1-29) o Z (0).', 'Hecho central de pedidos completados.', 'Diaria (cierra particiones diarias)', '5. Data Warehouse core y modelos de BI (Airflow)'],
  ],
  DICCIONARIO_SHEETS: [
    // [nombre, id del sheet, qué aporta, frecuencia]
    ['Sheet de Sales (wallet_pj_contacto_sales)', '1P3AbbnFm3_fr6S3HcnszQFynxoaPczJkKVSF8KfxLwk', 'Estado del contacto de Sales por partner (se lee en vivo)', 'En vivo'],
    ['Sheet de AMs (Base_waveX y billing)', '1-YplvtR0BBG5LWTk2Busbf2KOhDvDfq9cIgUSUS5_lw', 'Base_waveX: AM asignado (BA) y contacto del AM por partner (BE: PENDING / CONTACTADO / CONFIRMADO / NO INTERESADO). billing: equipo de cada billing (BE) para el target semanal. Se lee en vivo', 'En vivo'],
    ['Sheet de análisis de Care', '1TFMQjr-7N2N5U12soD2w3Vx2QwSJgk1dQjejDMHubmY', 'Solapa historial. Tiempos de Care por CUIT: inicio análisis, fin PDF, inicio / fin screening, inicio / fin carga docs, escalados y resultado global. Si un CUIT tiene varios análisis se toma el último. Se lee en vivo', 'En vivo'],
    ['Sheet fuente · solapa Casos a revisar', '1ws0XdAIfZwegEJ0yqu09Jmp-Wlo2w3kMSFxS4LV7DQI', 'Cuentas en PENDING: error que devolvió Wibond, fecha de envío a Wibond y fecha de carga, por CUIT. Se lee en vivo', 'Diaria · 9:30'],
    ['Sheet del site (respaldo)', '1xsBzFRk_UcR4JUMMP1fCw6-h3GiUEGeHvtIU2JMLj8k', 'Respaldo del site si falla BigQuery', 'A confirmar'],
  ],

  // Grupos de waves (en minúscula y sin paréntesis)
  GRUPOS: {
    interesan: ['bulk_setup', 'wave x', 'wave 1', 'wave 2'],
    newpartner: ['new_partner'],
    creadas: ['wave 3', 'wave 4', 'wave 5', 'wave 6', 'wave 7'],
    inactivos: ['excluidos_sale', 'partners inactivos'],
  },
};

// ============================== WEB APP ==============================
function doGet() {
  return HtmlService.createHtmlOutputFromFile('Index')
    .setTitle('Seguimiento Wallet PJ')
    .addMetaTag('viewport', 'width=device-width, initial-scale=1')
    .setXFrameOptionsMode(HtmlService.XFrameOptionsMode.DEFAULT);
}

/** Activador horario: corre actualizarBillings a las 7 y de 9 a 18 (hora Argentina); fuera de ese horario no hace nada. */
function actualizarBillingsHorario() {
  const h = Number(Utilities.formatDate(new Date(), CONFIG.TZ, 'H'));
  if (h === 7 || (h >= 9 && h <= 18)) actualizarBillings();
}

/** Lo llama el tablero al abrir. Para que cargue rápido:
 *  - La respuesta ya está armada (la rearma un activador cada 10 min y actualizarBillings): la visita no espera nada.
 *  - Viaja comprimida (gzip, ~10 veces más chica) y se guarda en CacheService (más rápido que leer Drive).
 *  - Solo si tiene más de PAYLOAD_MAX minutos (el activador no corrió) se rearma en la visita.
 *  crudo = true: sin comprimir (navegadores viejos sin DecompressionStream). */
const VERSION_CODIGO = '2026-12-03z';   // si cambia el código, la respuesta guardada no sirve y se rearma
const PAYLOAD_MIN = 10;    // cada cuánto la rearma el activador (refrescarPayload)
const PAYLOAD_MAX = 60;    // más vieja que esto: se rearma en la visita
const PL_CHUNK = 90000;    // CacheService: hasta 100 KB por valor

function getData(crudo) {
  const props = PropertiesService.getScriptProperties();
  const ts = Number(props.getProperty('PAYLOAD_TS') || 0);
  const vigente = ts && Date.now() - ts < PAYLOAD_MAX * 60000 && props.getProperty('PAYLOAD_VER') === VERSION_CODIGO;
  let gz = null;
  if (vigente) gz = leerPayloadGz_(props);
  if (!gz) gz = refrescarPayload();
  if (!crudo) return 'gz:' + gz;
  return Utilities.ungzip(Utilities.newBlob(Utilities.base64Decode(gz), 'application/x-gzip')).getDataAsString();
}

/** Respuesta guardada (gzip en base64): primero CacheService, si no el archivo de Drive. */
function leerPayloadGz_(props) {
  try {
    const c = CacheService.getScriptCache();
    const meta = c.get('pl_meta');
    if (meta) {
      const [n, ver, ts] = meta.split('|');
      if (ver === VERSION_CODIGO && ts === props.getProperty('PAYLOAD_TS')) {
        const keys = Array.from({ length: Number(n) }, (_, i) => 'pl_' + i);
        const got = c.getAll(keys);
        if (keys.every((k) => got[k] !== undefined && got[k] !== null)) return keys.map((k) => got[k]).join('');
      }
    }
  } catch (e) { /* se lee de Drive */ }
  const id = props.getProperty('PAYLOAD_FILE_ID');
  if (!id) return null;
  try {
    const gz = DriveApp.getFileById(id).getBlob().getDataAsString();
    if (gz && !/^\s*[{[]/.test(gz)) { guardarEnCache_(gz, props.getProperty('PAYLOAD_TS')); return gz; }   // archivo viejo sin comprimir: se rearma
  } catch (e) { /* se rearma */ }
  return null;
}

function guardarEnCache_(gz, ts) {
  try {
    const c = CacheService.getScriptCache();
    const parts = {}; let n = 0;
    for (let i = 0; i < gz.length; i += PL_CHUNK) parts['pl_' + (n++)] = gz.slice(i, i + PL_CHUNK);
    c.putAll(parts, 21600);
    c.put('pl_meta', n + '|' + VERSION_CODIGO + '|' + ts, 21600);
  } catch (e) { console.warn('No se pudo guardar en CacheService: ' + e.message); }
}

/** Arma la respuesta del tablero y la guarda (Drive + CacheService). La corre el activador cada 10 min. */
function refrescarPayload() {
  const lock = LockService.getScriptLock();
  try { lock.waitLock(30000); } catch (e) { /* sigue igual */ }
  try {
    const txt = armarPayload_();
    const gz = Utilities.base64Encode(Utilities.gzip(Utilities.newBlob(txt, 'application/json')).getBytes());
    const props = PropertiesService.getScriptProperties();
    const ts = String(Date.now());
    try {
      let fid = props.getProperty('PAYLOAD_FILE_ID');
      try { if (fid) DriveApp.getFileById(fid).setContent(gz); } catch (e) { fid = null; }
      if (!fid) { fid = DriveApp.createFile('payload_tablero_wallet_pj.txt', gz, MimeType.PLAIN_TEXT).getId(); props.setProperty('PAYLOAD_FILE_ID', fid); }
      props.setProperty('PAYLOAD_TS', ts);
      props.setProperty('PAYLOAD_VER', VERSION_CODIGO);
    } catch (e) { console.warn('No se pudo guardar la respuesta del tablero: ' + e.message); }
    guardarEnCache_(gz, ts);
    console.log('Respuesta del tablero: ' + Math.round(txt.length / 1024) + ' KB → comprimida ' + Math.round(gz.length / 1024) + ' KB');
    return gz;
  } finally { try { lock.releaseLock(); } catch (e) { /* nada */ } }
}


function armarPayload_() {
  const cache = leerCache_();
  if (!cache) throw new Error('Todavía no hay datos de billing: ejecutá actualizarBillings una vez desde el editor de Apps Script.');
  if (!FU_.datos && cache.fu) FU_.datos = cache.fu;   // tablas del sheet: contacto, PENDING y contacto de Care salen de ahí
  const ps = leerSales_();
  const site = cache.site || { site_sesiones: [], site_errores: [], site_solicitudes: [], porCuit: {} };
  const siteFuente = 'sheet: bq_site';
  let contratos = agregarSite_(agregarSales_(cache.rows, ps), site.porCuit);
  let amError = '';
  // equipo para el target semanal (BigQuery sales_contacts; respaldo: sheet de AMs, solapa billing)
  let equipoError = '';
  let equipoInfo = null;
  try {
    const eq = leerEquipos_();
    contratos = contratos.map((r) => (eq[String(r.billing_id)] ? Object.assign({}, r, { equipo_target: eq[String(r.billing_id)] }) : r));
    const enTab = new Set(contratos.map((r) => String(r.billing_id)));
    const ids = Object.keys(eq);
    const fuera = ids.filter((b) => !enTab.has(b));
    const porEq = {}; fuera.forEach((b) => { porEq[eq[b]] = (porEq[eq[b]] || 0) + 1; });
    equipoInfo = { billings: ids.length, fuera: fuera.length, fuera_por_equipo: porEq, fuente: leerEquipos_.fuente || '' };
  }
  catch (e) { equipoError = e.message; console.warn('No se pudo leer el equipo: ' + e.message); }
  // tiempos de Care: query pj_care_site (columna care_hist, por billing); si la query de Extract 1 no la trae, el sheet de Care (por CUIT)
  let careError = ''; let careInfo = null;
  try {
    const desdeQuery = contratos.some((r) => r.care_hist);
    const care = desdeQuery ? careDesdeQuery_(contratos) : {};
    const hero = completarConHero_(care, cache.hero_care, contratos, desdeQuery);
    contratos = agregarCare_(contratos, care, desdeQuery);
    // duplicado en Hero sin el caso anterior (ni en Hero ni en el análisis de Care): se marca para revisar
    const dup = (cache.hero_care && cache.hero_care.dup) || { b: {}, c: {} };
    contratos = contratos.map((r) => {
      const d = dup.b[String(r.billing_id)] || dup.c[String(r.rut || '').replace(/\D/g, '')];
      if (!d || r.fp_care_fuente === 'Hero Care' || r.fp_care_fuente === 'Análisis de Care') return r;
      return Object.assign({}, r, { cs_dup_sin_anterior: d.ticket || 'SI' });
    });
    // Hero Care: casos abiertos (ON HOLD, OPEN...) contra el tablero. Un caso abierto puede no verse como "abierto en Care" porque:
    // el billing no está en el tablero, el billing tiene un caso más nuevo, el billing está inactivo o ya pasó al magic link.
    const heroAb = (() => {
      const ab = (cache.hero_care && cache.hero_care.abiertos) || [];
      const porB = {}; const porC = {}; contratos.forEach((r) => { porB[String(r.billing_id)] = r; const cu = String(r.rut || '').replace(/\D/g, ''); if (cu && !porC[cu]) porC[cu] = r; });
      const o = { casos: ab.length, por_estado: {}, en_tablero: 0, sin_billing: 0, otro_caso: 0, inactivos: 0, con_ml: 0 };
      ab.forEach((x) => {
        o.por_estado[x.last_status || 'sin estado'] = (o.por_estado[x.last_status || 'sin estado'] || 0) + 1;
        const r = porB[x.billing_id] || porC[x.cuit];
        if (!r) o.sin_billing++;
        else if (String(r.cs_ticket || '') !== String(x.ticket)) o.otro_caso++;
        else if (r.estado === 'inactivo') o.inactivos++;
        else if (Number(r.etapa_num) >= 13) o.con_ml++;
        else o.en_tablero++;
      });
      console.log('Hero Care abiertos: ' + JSON.stringify(o));
      return o;
    })();
    careInfo = { fuente: desdeQuery ? 'query pj_care_site' : 'sheet de Care', cuits: Object.keys(care).length,
      cruzados: contratos.filter((r) => r.fp_care_fuente === 'Análisis de Care').length,
      sin_cuit: desdeQuery ? 0 : contratos.filter((r) => !String(r.rut || '').replace(/\D/g, '')).length, billings: contratos.length,
      hero_care: hero, hero_error: cache.hero_care_error || '', hero_abiertos: heroAb,
      aprobados: Object.values(care).filter((c) => c.estado === 'satisfactorio').length, rechazados: Object.values(care).filter((c) => c.estado === 'fallido').length,
      cierres_tablero: contratos.filter((r) => r.fp_satisf || r.fp_fallido).length,
      ultimo_cierre: Object.values(care).map((c) => (c.estado ? c.ultima : '')).filter(Boolean).sort().pop() || '' };
  } catch (e) { careError = e.message; console.warn('No se pudo leer el análisis de Care: ' + e.message); contratos = agregarCare_(contratos, {}); }
  // Cuentas en PENDING: error y fecha de envío a Wibond (solapa Casos a revisar, por CUIT)
  let casosError = ''; let casosInfo = null;
  try {
    const cs = leerCasosRevisar_();
    let n = 0;
    contratos = contratos.map((r) => { const c = cs[cuit_(r.rut)]; if (!c) return r; n++; return Object.assign({}, r, { wibond_error: c.error, wibond_envio: c.envio, wibond_carga: c.carga }); });
    casosInfo = { cuits: Object.keys(cs).length, cruzados: n, dia: leerCasosRevisar_.dia || '' };
  } catch (e) { casosError = e.message; console.warn('No se pudo leer Casos a revisar: ' + e.message); }
  // Contactado por Care (reintento de onboarding): contact_care_pending, por CUIT (o por contrato = billing)
  let contactoCareInfo = null;
  try {
    const cc = leerContactoCare_();
    let n = 0;
    contratos = contratos.map((r) => { const c = cc.cuit[cuit_(r.rut)] || cc.contrato[String(r.billing_id)]; if (!c) return r; n++; return Object.assign({}, r, { care_contacto: c.enviado, care_contacto_fecha: c.fecha, care_contacto_ticket: c.ticket, care_contacto_motivo: c.motivo }); });
    contactoCareInfo = { filas: cc.filas, cruzados: n };
  } catch (e) { console.warn('No se pudo leer contact_care_pending: ' + e.message); }
  let amSheetInfo = null;
  try { const am = leerAmStatus_(); const ids = new Set(am.map((a) => a.billing_id)); const enTablero = new Set(contratos.map((r) => String(r.billing_id))); amSheetInfo = { billings: ids.size, partners: am.length, fuera: Array.from(ids).filter((b) => !enTablero.has(b)).length }; if (am.colAm < 0) amError = 'no encontré la columna del AM en ' + CONFIG.AM_TAB + ' (se usa tracker_pj_AM_competencia): poné la letra en CONFIG.AM_COL_NOMBRE'; contratos = agregarAmStatus_(contratos, am); } catch (e) { amError = e.message; console.warn('No se pudo leer el seguimiento de AMs: ' + e.message); }
  return JSON.stringify({
    contratos: empaquetar_(contratos), partners_sales: empaquetar_(ps), actualizado: cache.actualizado, version: VERSION_CODIGO,
    site_sesiones: empaquetar_(site.site_sesiones), site_errores: empaquetar_(site.site_errores),
    site_solicitudes: empaquetar_(site.site_solicitudes),
    site_fuente: siteFuente, site_error: cache.site_error || '',
    diccionario: empaquetar_(diccionarioActual_(cache)),
    target_semanal: leerTargetSemanal_(),
    am_error: amError,
    equipo_error: equipoError,
    equipo_info: equipoInfo,
    am_sheet_info: amSheetInfo,
    casos_error: casosError, casos_info: casosInfo,
    origen_error: cache.origen_error || '',
    care_error: careError, care_info: careInfo,
    base_inicial: (cache && cache.base_inicial) || null,
    sin_crear: (cache && cache.sin_crear) || null,   // en el target pero no en dim_accounts, por wave
    grand_total: (cache && cache.grand_total) || null,
    wallets_pj_flow: walletsPjFlowSeguro_(cache),   // wallets creadas PJ por flow, también los que no están en el tablero (NEWBIE, NEWBIE_WINBACK...)
    creadas_dim: (cache && cache.creadas_dim) || null,   // wallets creadas por wave en dim_accounts (account_status OK)   // grand total por wave, contado directo en dim_accounts   // base inicial por wave, contada directo del target
    mail_site_dias: (() => { const o = {}; Object.values((cache && cache.mail_site) || {}).forEach((m) => { String(m[3] || m[0] || '').split('|').filter(Boolean).forEach((x) => { const d = x.slice(0, 10); o[d] = (o[d] || 0) + 1; }); }); return o; })(),
    fuente_url: cache.fuente_url || '', fuente_error: cache.fuente_error || '',
  });
}

/** Arma el tablero. Activador cada hora.
 *  1) Refresca y lee las 3 tablas del sheet fuente (bq_tablero, bq_site, bq_totales): todo sale de ahí.
 *  2) Escribe el diccionario y el LEEME; target_semanal se crea una vez y no se pisa.
 *  3) Guarda el resultado (cache), rearma la página y completa el Real de bot_diario / bot_semanal / plan_vs_real. */
function actualizarBillings() {
  const cache = { actualizado: Utilities.formatDate(new Date(), CONFIG.TZ, 'd/M/yy HH:mm') };
  let ss = null;
  try { ss = fuenteSS_(); } catch (e) { cache.fuente_error = e.message; console.warn('No se pudo abrir el sheet fuente: ' + e.message); }

  // Todo sale de las 3 tablas del sheet fuente (bq_tablero, bq_site, bq_totales), conectadas a BigQuery.
  if (!ss) throw new Error('No se pudo abrir el sheet fuente: ' + cache.fuente_error);
  FU_.datos = null; FU_.site = null;
  let filas = leerTablasSheet_(ss);
  if (!filas) throw new Error('El sheet fuente no tiene las solapas ' + TABLAS_SHEET.map((t) => t[0]).join(', ') + '.');
  const faltan = ['billing_id', 'wallet_status', 'paso_mas_avanzado', 'wave_seguimiento', 'estado'].filter((c) => !filas.length || !(c in filas[0]));
  if (faltan.length) throw new Error('bq_tablero no trae las columnas del tablero (' + faltan.join(', ') + '): revisá la query de la solapa.');
  cache.query_fuente = 'sheet: tablas ' + TABLAS_SHEET.map((t) => t[0]).join(', ');
  cache.fuente_url = ss.getUrl();
  try { cache.diccionario = leerDiccionario_(cache.actualizado); } catch (e) { console.warn('No se pudo armar el diccionario: ' + e.message); }
  try {
    if (cache.diccionario) escribirFuente_(ss, 'diccionario', cache.diccionario);
    asegurarTarget_(ss);
    escribirLeeme_(ss, cache.actualizado, cache.query_fuente);
  } catch (e) { console.warn('No se pudo escribir el sheet fuente: ' + e.message); }
  // estado de la cuenta HOY (bq_tablero, columnas ec_)
  try {
    const est = leerEstadoCuenta_();
    let n = 0, nMl = 0;
    filas = filas.map((r) => { const e = est[String(r.billing_id)]; if (!e) return r; n++; const x = ponerEstadoCuenta_(r, e); if (x._ml_stream) nMl++; return x; });
    cache.estado_cuenta = { billings_stream: Object.keys(est).length, cruzados: n, ml_por_stream: nMl };
    console.log('Estado de la cuenta (stream): ' + Object.keys(est).length + ' billings · ' + n + ' en el tablero · ' + nMl + ' con ML agregado por estar en proceso / OK');
  } catch (e) { cache.estado_cuenta_error = e.message; console.warn('No se pudo leer el estado de la cuenta del stream: ' + e.message); }
  // Wallet creada = alguna cuenta del billing en onboarding_live tiene account_status = 'OK' (no alcanza con tener fecha de creación)
  try {
    const da = leerWalletsDA_();
    let nOk = 0, nSac = 0, nAgr = 0;
    filas.forEach((r) => { const x = aplicarWalletDA_(r, da[String(r.billing_id)]); if (x === 'ok') nOk++; else if (x === 'sacada') nSac++; else if (x === 'agregada') { nOk++; nAgr++; } });
    cache.wallets_da = { ok: nOk, agregadas: nAgr, sacadas: nSac };
    console.log('Wallets creadas (onboarding_live account_status OK): ' + nOk + ' en el tablero · ' + nAgr + ' agregadas · ' + nSac + ' sacadas (tenían fecha de creación pero la cuenta no está OK)');
  } catch (e) { cache.wallets_da_error = e.message; console.warn('No se pudo leer el account_status de onboarding_live: ' + e.message); }
  // Diagnóstico motivo por billing (estado de la cuenta, magic link, contacto Owner/UBO en Salesforce, motivo de no creación)
  try {
    const dg = leerDiagnostico_();
    let nD = 0; filas.forEach((r) => { const v = dg[String(r.billing_id)]; if (v) { Object.assign(r, v); nD++; } });
    console.log('Diagnóstico motivo: ' + nD + ' billings');
  } catch (e) { console.warn('No se pudo armar el diagnóstico motivo: ' + e.message); }
  // Onboarding completed sin wallet: motivo del KYC (journal_activity) para las cuentas IN_PROCESS que ya completaron el onboarding
  try {
    const ok = leerOnbSinWallet_();
    let nK = 0; filas.forEach((r) => { const v = ok[String(r.billing_id)]; if (v) { Object.assign(r, v); nK++; } });
    console.log('Onboarding completed sin wallet (cuenta no OK): ' + Object.keys(ok).length + ' cuentas · ' + nK + ' en el tablero');
  } catch (e) { console.warn('No se pudo leer el motivo de onboarding completed sin wallet: ' + e.message); }
  // Total wallets creadas (todos los flows PJ: NEWBIE, NEWBIE_WINBACK, WAVE_6...): aparte, para que no se pierda si falla otra query
  try { cache.wallets_pj_flow = leerWalletsPjPorFlow_(); } catch (e) { console.warn('Wallets PJ por flow: ' + e.message); }
  // Universo de HOY = dim_accounts (waves PJ de la lista; BULK_SETUP solo rut_type Jurídica). La base inicial sigue siendo la del target.
  try {
    const dim = leerDimWaves_();
    try {
      cache.grand_total = leerGrandTotal_(); cache.creadas_dim = leerGrandTotal_.creadas || null;
      console.log('Grand total (digital_account, flow): ' + JSON.stringify(cache.grand_total));
      console.log('Wallets creadas por wave (onboarding_live OK, wave de digital_account): ' + JSON.stringify(cache.creadas_dim));
    }
    catch (e) { console.warn('No se pudo contar el grand total en dim_accounts: ' + e.message); }
    // base inicial: TODAS las waves en las que estuvo cada billing en el target (un billing puede estar en más de una)
    const wt = leerWavesTarget_();
    filas.forEach((r) => { r.waves_target = wt[String(r.billing_id)] || ''; });
    // base inicial = conteo directo del target (igual que la query: COUNT(DISTINCT billing_id) por wave), estén o no en la query del tablero
    const baseCnt = {}; const enQuery = {}; filas.forEach((r) => { enQuery[String(r.billing_id)] = 1; });
    const fueraQuery = {};
    Object.keys(wt).forEach((b) => wt[b].split('|').filter(Boolean).forEach((w) => {
      baseCnt[w] = (baseCnt[w] || 0) + 1;
      if (!enQuery[b]) (fueraQuery[w] = fueraQuery[w] || []).push(b);
    }));
    cache.base_inicial = baseCnt;   // base inicial = dim_accounts_target_pj (COUNT DISTINCT billing por wave, cualquier carga)
    // sin pre-crear = en el target pero no en dim_accounts (no vienen en la query): por wave, separando los de "otro error"
    cache.sin_crear = {};
    Object.keys(fueraQuery).forEach((w) => { const l = fueraQuery[w]; const otro = l.filter((b) => BULK_OTRO_ERROR[b]).length; cache.sin_crear[w] = { otro: otro, resto: l.length - otro }; });
    console.log('Base inicial (dim_accounts_target_pj): ' + JSON.stringify(baseCnt));
    console.log('Del target pero no en dim_accounts (no van en el tablero; cuentan como inactivos / sin pre-crear): ' + JSON.stringify(Object.fromEntries(Object.entries(fueraQuery).map(([w, l]) => [w, l.length + (l.length <= 10 ? ' → ' + l.join(', ') : '')]))));
    let nAct = 0; const porWave = {};
    const enFilas = {};
    filas.forEach((r) => { enFilas[String(r.billing_id)] = WAVES_POR_TARGET.indexOf(limpiarWave_(r.wave_seguimiento)) >= 0 ? 2 : 1; aplicarDimAccounts_(r, dim); if (r.en_dim_pj && r.estado === 'activo') { nAct++; const kw = limpiarWave_(r.wave_seguimiento); porWave[kw] = (porWave[kw] || 0) + 1; } });
    // control contra la query de dim_accounts: por wave, cuántos hay en dim_accounts y cuántos quedaron activos en el tablero
    const enDim = {}; const faltan = {};
    Object.keys(dim).forEach((b) => { const w = dim[b]; if (enFilas[b] === 2) return; enDim[w] = (enDim[w] || 0) + 1; if (!enFilas[b]) faltan[w] = (faltan[w] || 0) + 1; });
    cache.dim_info = { en_dim: nAct, por_wave: porWave, dim_por_wave: enDim, faltan_en_query: faltan };
    console.log('dim_accounts por wave (WAVE_X_PJ todos · BULK_SETUP solo Jurídica): ' + JSON.stringify(enDim));
    const baseIni = {}; filas.forEach((r) => { String(r.waves_target || '').split('|').filter(Boolean).forEach((w) => { baseIni[w] = (baseIni[w] || 0) + 1; }); });
    console.log('Base inicial por wave (target): ' + JSON.stringify(baseIni));
    console.log('Activos en el tablero por wave: ' + JSON.stringify(porWave) + ' · en dim_accounts pero no en la query del tablero: ' + JSON.stringify(faltan));
  } catch (e) { cache.dim_error = e.message; console.warn('No se pudo leer rut_type de accounts_daily_detail: ' + e.message); }
  cache.rows = filas.map(transformar_);
  cache.site = FU_.site; cache.site_fuente = 'sheet: bq_site';
  // Hero Care (bq_tablero, columna hc_casos): estado de Care por CR4 y last_status
  try {
    cache.hero_care = leerHeroCare_();
    console.log('Hero Care: ' + Object.keys(cache.hero_care.b).length + ' billings · ' + Object.keys(cache.hero_care.c).length + ' CUITs con casos de Wallet PJ');
  } catch (e) { cache.hero_care_error = e.message; console.warn('No se pudo leer Hero Care: ' + e.message); }
  // mail de MKT del nuevo site (bq_tablero, columnas ms_)
  try {
    cache.mail_site = leerMailSite_();
    const n = agregarMailSite_(cache.rows, cache.mail_site);
    console.log('Comunicaciones de MKT del site (Braze + Appcues): ' + Object.keys(cache.mail_site).length + ' billings · ' + n + ' están en el tablero');
    const ayer = Utilities.formatDate(new Date(Date.now() - 864e5), CONFIG.TZ, 'yyyy-MM-dd');
    const enTab = {}; (cache.rows || []).forEach((r) => { enTab[String(r.billing_id)] = 1; });
    const conAyer = Object.keys(cache.mail_site).filter((b) => String(cache.mail_site[b][3] || '').indexOf(ayer) >= 0);
    console.log('MKT ' + ayer + ': ' + conAyer.length + ' billings con comunicación · ' + conAyer.filter((b) => enTab[b]).length + ' están en el tablero');
  } catch (e) { console.warn('No se pudo leer el mail del site desde Braze: ' + e.message); }
  // lo que el tablero vuelve a leer al armar la página (cada 10 minutos), para no ir a BigQuery
  cache.fu = { sales: FU_.datos.sales, casos: FU_.datos.casos, contacto_care: FU_.datos.contacto_care, wallets_flow: FU_.datos.wallets_flow };
  guardarCache_(cache);
  if (ss) {
    try { ocultarSolapasBot_(ss); }
    catch (e) { console.warn('No se pudieron ocultar las solapas del tablero: ' + e.message); }

  }
  try { refrescarPayload(); } catch (e) { console.warn('No se pudo rearmar la respuesta del tablero: ' + e.message); }   // la próxima visita ya la encuentra armada
  // Real de bot_diario / bot_semanal / plan_vs_real: con las filas del tablero recién armadas (mismo canal web y estado del site que el tablero)
  if (ss) {
    try { let filasTab = cache.rows; try { filasTab = contratosTablero_(); } catch (e) { console.warn('Filas del tablero: ' + e.message); } escribirBotPlan_(ss, filasTab); }
    catch (e) { console.warn('No se pudo completar bot_diario / bot_semanal: ' + e.message); }
  }
  console.log('actualizarBillings OK · ' + cache.rows.length + ' billings · query: ' + cache.query_fuente + (cache.fuente_url ? ' · fuente: ' + cache.fuente_url : ''));
  return cache;
}


// ============================== SHEET FUENTE DEL TABLERO ==============================
function fuenteSS_() {
  const props = PropertiesService.getScriptProperties();
  const id = CONFIG.FUENTE_SHEET_ID || props.getProperty('FUENTE_SHEET_ID');
  if (id) return SpreadsheetApp.openById(id);
  const ss = SpreadsheetApp.create('Seguimiento Wallet PJ · fuente del tablero');
  props.setProperty('FUENTE_SHEET_ID', ss.getId());
  console.log('Se creó el sheet fuente del tablero: ' + ss.getUrl());
  return ss;
}

/** Escribe filas (objetos) en una solapa, como texto para no perder el formato; los tipos de BigQuery van a _tipos. */
function escribirFuente_(ss, nombre, filas, tipos) {
  const sh = ss.getSheetByName(nombre) || ss.insertSheet(nombre);
  sh.clear();
  if (!filas || !filas.length) { sh.getRange(1, 1).setValue('(sin datos)'); return; }
  const head = Object.keys(filas[0]);
  const txt = (v) => (v === null || v === undefined ? '' : typeof v === 'object' ? JSON.stringify(v) : String(v));
  const data = filas.map((r) => head.map((h) => txt(r[h])));
  if (sh.getMaxColumns() < head.length) sh.insertColumnsAfter(sh.getMaxColumns(), head.length - sh.getMaxColumns());
  sh.getRange(1, 1, 1, head.length).setValues([head]).setFontWeight('bold');
  const BLOQUE = 4000;
  for (let i = 0; i < data.length; i += BLOQUE) {
    const parte = data.slice(i, i + BLOQUE);
    sh.getRange(2 + i, 1, parte.length, head.length).setNumberFormat('@').setValues(parte);
  }
  sh.setFrozenRows(1);
  if (tipos) {
    const t = ss.getSheetByName('_tipos') || ss.insertSheet('_tipos');
    const prev = t.getLastRow() > 1 ? t.getRange(2, 1, t.getLastRow() - 1, 3).getValues().filter((x) => x[0] !== nombre) : [];
    const filasT = prev.concat(head.map((h) => [nombre, h, tipos[h] || 'STRING']));
    t.clear();
    t.getRange(1, 1, 1, 3).setValues([['solapa', 'columna', 'tipo']]);
    if (filasT.length) t.getRange(2, 1, filasT.length, 3).setValues(filasT);
    t.hideSheet();
  }
}


/** Solapa editable del target semanal: se crea una vez con los valores de CONFIG y después no se pisa. */
function asegurarTarget_(ss) {
  if (ss.getSheetByName('target_semanal')) return;
  const sh = ss.insertSheet('target_semanal');
  const c = CONFIG.TARGET_SEMANAL;
  const fmt = (s) => s.slice(8, 10) + '/' + s.slice(5, 7) + '/' + s.slice(0, 4);
  const data = [['Período', 'Desde', 'Hasta'].concat(c.equipos)].concat(c.periodos.map((p) => [p[0], fmt(p[1]), fmt(p[2])].concat(p[3])));
  sh.getRange(1, 1, data.length, data[0].length).setNumberFormat('@').setValues(data.map((r) => r.map(String)));
  sh.getRange(1, 1, 1, data[0].length).setFontWeight('bold');
  sh.setFrozenRows(1);
}

/** Target semanal desde el sheet fuente (se lee en vivo, es chico); si no se puede, el de CONFIG. */
function leerTargetSemanal_() {
  const base = CONFIG.TARGET_SEMANAL;
  const id = CONFIG.FUENTE_SHEET_ID || PropertiesService.getScriptProperties().getProperty('FUENTE_SHEET_ID');
  if (!id) return Object.assign({}, base, { fuente: 'Code.gs' });
  try {
    const ss = SpreadsheetApp.openById(id);
    const sh = ss.getSheetByName('target_semanal');
    if (!sh || sh.getLastRow() < 2) return Object.assign({}, base, { fuente: 'Code.gs' });
    const v = sh.getDataRange().getValues();
    const iso = (x) => {
      if (x instanceof Date) return Utilities.formatDate(x, CONFIG.TZ, 'yyyy-MM-dd');
      const m = String(x).trim().match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/);
      return m ? m[3] + '-' + m[2].padStart(2, '0') + '-' + m[1].padStart(2, '0') : String(x).trim().slice(0, 10);
    };
    // equipos = encabezados seguidos desde la columna D, hasta el primer vacío o una columna que no es de equipo (Semana, Target plan, Real...)
    const NO_EQ = /^(semana|target|real|%|desv|acumulado|plan|paso|fechas?)/i;
    const equipos = [];
    for (const h of v[0].slice(3)) { const t = String(h).trim(); if (!t || NO_EQ.test(t)) break; equipos.push(t); }
    const periodos = v.slice(1).filter((r) => String(r[0]).trim() && (iso(r[1]) || '').match(/^\d{4}-\d{2}-\d{2}$/)).map((r) => [String(r[0]), iso(r[1]), iso(r[2]), equipos.map((_, i) => Number(r[3 + i]) || 0)]);
    if (!equipos.length || !periodos.length) return Object.assign({}, base, { fuente: 'Code.gs', error: 'la solapa target_semanal no tiene el formato Período · Desde · Hasta · equipos' });
    const pv = ss.getSheetByName('bot_semanal') || ss.getSheetByName(PLAN_TAB);
    const planUrl = pv ? ss.getUrl() + '#gid=' + pv.getSheetId() : '';
    return { wave: base.wave, equipos: equipos, periodos: periodos, fuente: 'sheet', url: planUrl || ss.getUrl() + '#gid=' + sh.getSheetId(), plan_url: planUrl };
  } catch (e) {
    return Object.assign({}, base, { fuente: 'Code.gs', error: e.message });
  }
}

/** Solapa LEEME: qué hay en cada solapa del sheet fuente. */
function escribirLeeme_(ss, actualizado, queryFuente) {
  const sh = ss.getSheetByName('LEEME') || ss.insertSheet('LEEME', 0);
  sh.clear();
  const d = [
    ['Seguimiento Wallet PJ · fuente del tablero', ''],
    ['Última actualización', actualizado],
    ['', ''],
    ['Solapa', 'Qué tiene'],
    ['De dónde sale', queryFuente || ''],
    ['bq_tablero', 'Tabla conectada a BigQuery: una fila por billing (paso, fechas, Care, AM, KYC, PENDING...). La refresca el tablero cada hora.'],
    ['bq_site', 'Tabla conectada a BigQuery: sesiones (con sus errores) y solicitudes del site. La refresca el tablero cada hora.'],
    ['bq_totales', 'Tabla conectada a BigQuery: wallets por flow, grand total por wave y waves del target. La refresca el tablero cada hora.'],
    ['diccionario', 'De qué tablas sale cada dato, frecuencia y última actualización. Se reemplaza en cada actualización.'],
    ['bot_diario / bot_semanal', 'Plan vs. real por día y por semana (Inicio de Site, Enviado a Care, Magic Link, Wallet creada). El mensaje de Slack toma el Target Plan de bot_diario.'],
    ['target_semanal (oculta)', 'Target semanal de wallets por equipo (Wave X). EDITABLE: no se pisa y el tablero lo lee en vivo.'],
    ['', ''],
    ['Importante', 'Salvo target_semanal, no edites las solapas: se reemplazan en la próxima actualización. Las solapas del tablero quedan ocultas.'],
  ];
  sh.getRange(1, 1, d.length, 2).setValues(d);
  sh.getRange(1, 1).setFontWeight('bold').setFontSize(13);
  sh.getRange(4, 1, 1, 2).setFontWeight('bold');
  sh.setColumnWidth(1, 320);
  sh.setColumnWidth(2, 640);
}


/** Diccionario para el tablero: los textos salen siempre de CONFIG (así un cambio acá se ve sin esperar
 *  la actualización) y la última actualización / filas del último actualizarBillings. */
function diccionarioActual_(cache) {
  const prev = {}; (cache.diccionario || []).forEach((r) => { prev[r.fuente] = r; });
  return diccionarioBase_(cache.actualizado).map((r) => {
    const p = prev[r.fuente];
    return r.tipo === 'Tablero' || !p ? r : Object.assign({}, r, { ultima: p.ultima, filas: p.filas });
  });
}

/** Diccionario sin la última actualización (cuando todavía no corrió actualizarBillings con esta versión). */
function diccionarioBase_(actualizado) {
  const out = [{ tipo: 'Tablero', dominio: 'Tablero', fuente: 'Este tablero (query de billings)', uso: 'Corre todas las tablas y guarda el resultado', alimenta: 'Apps Script (actualizarBillings) → archivo de cache en Drive', frecuencia: '7 am y cada hora de 9 a 18', ultima: actualizado, filas: '' }];
  CONFIG.DICCIONARIO.forEach(([t, uso, ali, frec, dom]) => out.push({ tipo: 'BigQuery', dominio: dom || '', fuente: t, uso: uso, alimenta: ali, frecuencia: frec, ultima: 'se completa al correr actualizarBillings', filas: '' }));
  const idF = CONFIG.FUENTE_SHEET_ID || PropertiesService.getScriptProperties().getProperty('FUENTE_SHEET_ID');
  if (idF) out.push({ tipo: 'Sheet', dominio: '6. Sheets que lee el tablero', fuente: 'Sheet fuente del tablero', uso: 'Resultado de la query, site, diccionario y target semanal: el tablero se arma desde acá', alimenta: 'Apps Script (actualizarBillings) a las 7 am', frecuencia: 'Diaria · 7 am (target_semanal en vivo)', ultima: actualizado, filas: '' });
  CONFIG.DICCIONARIO_SHEETS.forEach(([nombre, id, uso, frec]) => out.push({ tipo: 'Sheet', dominio: '6. Sheets que lee el tablero', fuente: nombre, uso: uso, alimenta: 'Google Sheets', frecuencia: frec, ultima: 'se completa al correr actualizarBillings', filas: '' }));
  return out;
}

/** Diccionario de datos: tabla, para qué se usa, frecuencia y última actualización. */
function leerDiccionario_(actualizado) {
  const fmt = (d) => (d ? Utilities.formatDate(d, CONFIG.TZ, 'd/M/yy HH:mm') : '');
  const ult = {};   // las tablas de BigQuery ya no se consultan desde acá (última actualización: ver la conexión de cada tabla del sheet)
  const out = [{ tipo: 'Tablero', dominio: 'Tablero', fuente: 'Este tablero (query de billings)', uso: 'Corre todas las tablas y guarda el resultado', alimenta: 'Apps Script (actualizarBillings) → archivo de cache en Drive', frecuencia: '7 am y cada hora de 9 a 18', ultima: actualizado, filas: '' }];
  CONFIG.DICCIONARIO.forEach(([t, uso, ali, frec, dom]) => {
    const u = ult[t] || {};
    out.push({ tipo: 'BigQuery', dominio: dom || '', fuente: t, uso: uso, alimenta: ali, frecuencia: frec, ultima: u.error || (u.ts ? fmt(u.ts) : 'sin dato (puede ser una vista)'), filas: u.filas === undefined ? '' : Number(u.filas) });
  });
  CONFIG.DICCIONARIO_SHEETS.forEach(([nombre, id, uso, frec]) => {
    let ultima = '';
    try { ultima = fmt(DriveApp.getFileById(id).getLastUpdated()); } catch (e) { ultima = 'sin acceso'; }
    out.push({ tipo: 'Sheet', dominio: '6. Sheets que lee el tablero', fuente: nombre, uso: uso, alimenta: 'Google Sheets', frecuencia: frec, ultima: ultima, filas: '' });
  });
  return out;
}

/** Ejecutar 1 vez a mano: crea los activadores (actualización diaria 7 am + resumen en Slack). */
function crearActivadorDiario() {
  // Borra los activadores de este tablero (y los viejos) y los vuelve a crear
  ScriptApp.getProjectTriggers()
    .filter((t) => ['actualizarBillings', 'actualizarBillingsHorario', 'refrescarDatosDiarios', 'enviarResumenSlack', 'refrescarPayload'].includes(t.getHandlerFunction()))
    .forEach((t) => ScriptApp.deleteTrigger(t));
  // actualización de los datos de BigQuery: 7 am y cada hora de 9 a 18 (como onboarding_live)
  ScriptApp.newTrigger('actualizarBillingsHorario').timeBased().everyHours(1).create();
  // rearma la respuesta del tablero cada 10 min (Sales, AMs y equipos en vivo) para que nadie espere al abrir
  ScriptApp.newTrigger('refrescarPayload').timeBased().everyMinutes(PAYLOAD_MIN).create();
  (CONFIG.SLACK.DIAS || []).forEach((d) => {
    ScriptApp.newTrigger('enviarResumenSlack').timeBased().onWeekDay(ScriptApp.WeekDay[d]).atHour(CONFIG.SLACK.HORA)
      .inTimezone(CONFIG.TZ).create();
  });
}

// ============================== RESUMEN EN SLACK ==============================
/** Arma el resumen de "cómo venimos" y lo postea en Slack (Incoming Webhook).
 *  Con CONFIG.SLACK.PREVIEW = true (o sin webhook) solo lo muestra en el registro de ejecución. */
function enviarResumenSlack(e) {
  // solo lunes a viernes cuando lo dispara un activador (aunque el activador sea "todos los días"); a mano se manda siempre
  const dia = Number(Utilities.formatDate(new Date(), CONFIG.TZ, 'u'));   // 1 = lunes … 7 = domingo
  if (e && e.triggerUid && dia >= 6) { console.log('Fin de semana: no se manda el resumen.'); return ''; }
  const msg = armarResumenSlack_();   // { text, blocks }
  let hooks = CONFIG.SLACK.WEBHOOKS || [];
  try {
    const propHooks = PropertiesService.getScriptProperties().getProperty('SLACK_WEBHOOKS');
    if (propHooks) {
      const parsed = JSON.parse(propHooks);
      if (Array.isArray(parsed) && parsed.length) hooks = parsed;
    }
  } catch (e) {
    console.warn('No se pudo leer SLACK_WEBHOOKS de ScriptProperties: ' + e.message);
  }
  hooks = (hooks || []).filter((u) => typeof u === 'string' && u.startsWith('https://hooks.slack.com/'));
  if (CONFIG.SLACK.PREVIEW || !hooks.length) {
    // para verlo: copiar el JSON en https://app.slack.com/block-kit-builder
    console.log('PREVIEW (no se postea' + (hooks.length ? '' : ': falta el webhook') + '):\n\n' + JSON.stringify({ blocks: msg.blocks }, null, 1));
    return msg;
  }
  hooks.forEach((u) => {
    const r = UrlFetchApp.fetch(u, { method: 'post', contentType: 'application/json', payload: JSON.stringify({ text: msg.text, blocks: msg.blocks }), muteHttpExceptions: true });
    if (r.getResponseCode() !== 200) throw new Error('Error de Slack (' + r.getResponseCode() + '): ' + r.getContentText());
  });
  console.log('Resumen posteado en ' + hooks.length + ' canal(es).');
  return msg;
}

// ============================== PLAN VS. REAL (por paso del onboarding) ==============================
// Pasos que se siguen contra un plan semanal. El plan de Wallet creada sale de target_semanal (suma de los equipos);
// el de los otros pasos se carga a mano en la solapa plan_vs_real (columna Target plan, celdas amarillas).
const PLAN_TAB = 'plan_vs_real';
// site: igual que la solapa Funnel por día (billings del site de la wave, inicio = inicio del site)
// wallet: igual que Wallets por día (activos de la wave, fecha de creación de la wallet)
const PASOS_PLAN = [
  // Inicio de Site / Site completo: mismos billings que el Funnel 1 del tablero (canal web con site · solicitud del site enviada), sin formulario
  { paso: 'Inicio de Site', site: true, en: (r) => /site/i.test(String(r.canal_web || '')), fecha: (r) => r.fp_inicio_site },
  { paso: 'Enviado a Care', etiqueta: 'Site Completo - Enviado a Care', site: true, en: (r) => /site/i.test(String(r.canal_web || '')) && r.site_estado === 'Enviada', fecha: (r) => r.fp_envio_site || r.fp_envio },
  // Magic Link y Wallet creada: incluyen formulario (todos los activos de la wave)
  // ML enviado = como el tablero: llegó al paso del magic link (etapa 13 o más) y la cuenta no está INCOMPLETE (OK, o PENDING que pasa a OK)
  { paso: 'Magic Link enviado', en: (r) => etapaMax_(r) >= 13 && estadoCuenta_(r) !== 'INCOMPLETE', fecha: (r) => r.fp_ml },
  { paso: 'Wallet creada', en: (r) => Number(r.wallet_creada) === 1, fecha: (r) => r.fecha_wallet || r.fp_wallet },
];
// mismo criterio que WP.fdRows del tablero: recibió el mail del nuevo site o tiene algún rastro del site
const etapaMax_ = (r) => Number(r.etapa_num_max !== undefined && r.etapa_num_max !== '' && r.etapa_num_max !== null ? r.etapa_num_max : r.etapa_num);
const estadoCuenta_ = (r) => String(r.cuenta_estado || r.account_status || '').toUpperCase().split(',').map((x) => x.trim()).filter(Boolean)[0] || '';
// Solapas que escribe el tablero: quedan ocultas y protegidas (solo plan_vs_real queda a la vista)
const SOLAPAS_BOT = ['LEEME', 'billings', 'site_eventos', 'site_solicitudes', 'site_sesiones', 'diccionario', '_tipos', 'target_semanal'];

const semanaDe_ = (nombre) => { const m = String(nombre).match(/(\d+)/); return /cierre/i.test(nombre) || !m ? 'Cierre' : m[1]; };
const diasEntre_ = (a, b) => Math.round((new Date(b + 'T00:00:00Z') - new Date(a + 'T00:00:00Z')) / 86400000) + 1;

/** Plan semanal de los pasos que no son Wallet creada, leído de plan_vs_real: { paso: { semana: plan } }. */
function leerPlanesPasos_(ss) {
  const out = {};
  const sh = ss && ss.getSheetByName(PLAN_TAB);
  if (!sh || sh.getLastRow() < 2) return null;
  const v = sh.getRange(1, 1, sh.getLastRow(), 3).getValues();
  let paso = '';
  v.slice(1).forEach((r) => {
    if (String(r[0]).trim()) paso = String(r[0]).trim();
    const sem = String(r[1]).trim();
    if (!paso || !sem) return;
    const k = /cierre/i.test(sem) ? 'Cierre' : sem.replace(/\D/g, '');
    const n = r[2] === '' || r[2] === null ? null : Number(r[2]);
    (out[paso] = out[paso] || {})[k] = isNaN(n) ? null : n;
  });
  return out;
}

/** Plan diario por hito y equipo desde la solapa bot_diario del sheet fuente
 *  (Día · Hito · Equipo · Wave · Target Plan · Real · ...). Devuelve { paso: { EQUIPO: { 'aaaa-mm-dd': plan } } } y el Real del sheet (para control). */
const DIARIO_TAB = 'bot_diario';
function leerPlanDiario_(ss) {
  const sh = ss && ss.getSheetByName(DIARIO_TAB);
  if (!sh || sh.getLastRow() < 2) return null;
  const v = sh.getDataRange().getValues();
  const head = v[0].map((h) => String(h).trim().toLowerCase());
  const col = (re) => head.findIndex((h) => re.test(h));
  const iD = col(/^d[ií]a|fecha/), iH = col(/^hito|paso/), iE = col(/^equipo/), iW = col(/^wave/), iP = col(/target/), iR = col(/^real/);
  if (iD < 0 || iH < 0 || iP < 0) throw new Error('la solapa ' + DIARIO_TAB + ' no tiene las columnas Día, Hito y Target Plan');
  const pasoDe = (h) => (/inicio.*site/i.test(h) ? 'Inicio de Site' : /care/i.test(h) ? 'Enviado a Care' : /magic/i.test(h) ? 'Magic Link enviado' : /wallet/i.test(h) ? 'Wallet creada' : '');
  const iso = (x) => {
    if (x instanceof Date) return Utilities.formatDate(x, CONFIG.TZ, 'yyyy-MM-dd');
    const t = String(x).trim(); const m = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/);
    return m ? m[3] + '-' + m[2].padStart(2, '0') + '-' + m[1].padStart(2, '0') : t.slice(0, 10);
  };
  const wave = String(CONFIG.TARGET_SEMANAL.wave || '').toLowerCase();
  const plan = {}, real = {};
  v.slice(1).forEach((r) => {
    const paso = pasoDe(String(r[iH])); const d = iso(r[iD]);
    if (!paso || !/^\d{4}-\d{2}-\d{2}$/.test(d)) return;
    if (iW >= 0 && String(r[iW]).trim() && String(r[iW]).trim().toLowerCase() !== wave) return;
    const eq = iE >= 0 ? String(r[iE]).trim().toUpperCase() || 'TOTAL' : 'TOTAL';
    const p = Number(String(r[iP]).replace(',', '.'));
    ((plan[paso] = plan[paso] || {})[eq] = plan[paso][eq] || {})[d] = isNaN(p) ? 0 : p;
    if (iR >= 0 && r[iR] !== '' && r[iR] !== null) ((real[paso] = real[paso] || {})[eq] = real[paso][eq] || {})[d] = Number(r[iR]);
  });
  return Object.keys(plan).length ? { plan, real } : null;
}

/** Filas de contratos tal como las recibe el tablero (después de sumar site, Care, Sales...): de la respuesta guardada del tablero,
 *  o armándola si no hay una vigente. Así las alertas del mensaje cuentan lo mismo que la tarjeta de Alertas del tablero. */
function contratosTablero_() {
  let txt = null;
  try {
    const gz = leerPayloadGz_(PropertiesService.getScriptProperties());
    if (gz) txt = Utilities.ungzip(Utilities.newBlob(Utilities.base64Decode(gz), 'application/x-gzip')).getDataAsString('UTF-8');
  } catch (e) { console.warn('No se pudo leer la respuesta guardada del tablero: ' + e.message); }
  if (!txt) txt = armarPayload_();
  const todo = JSON.parse(txt);
  contratosTablero_.actualizado = todo.actualizado || '';   // hora de los datos que ve el tablero (para las alertas de Slack)
  const p = todo.contratos;
  return p && p.c ? p.r.map((v) => { const o = {}; p.c.forEach((k, i) => { o[k] = v[i]; }); return o; }) : (p || []);
}

/** Alertas = billings activos de la wave parados en un paso que debería pasar enseguida al siguiente.
 *  Misma regla que el tablero (Index.html, derive): Enviado a Care y Care track solo cuentan si el billing envió el site. */
/** Última carga de Care (la query de Care se actualiza entre las 11 y las 12), en el mismo marco que fechaMs_
 *  (hora de Buenos Aires leída como UTC). Con datos de las 12 o más tarde: ese día 12:00; antes: el día anterior 12:00. */
function corteCare_(actualizado) {
  const m = String(actualizado || '').match(/(\d{1,2})\/(\d{1,2})\/(\d{2,4})\s+(\d{1,2}):(\d{2})/);
  let y, mo, d, h;
  if (m) { y = m[3].length === 2 ? 2000 + Number(m[3]) : Number(m[3]); mo = Number(m[2]); d = Number(m[1]); h = Number(m[4]); }
  else { const t = Utilities.formatDate(new Date(), CONFIG.TZ, 'yyyy-M-d-H').split('-').map(Number); [y, mo, d, h] = t; }
  return Date.UTC(y, mo - 1, d - (h < 12 ? 1 : 0), 12, 0);
}

function alertasTablero_(wave) {
  const rows = contratosTablero_().filter((r) => r.estado !== 'inactivo' && r.wave === wave);
  const siteEnviado = (r) => /site/i.test(String(r.canal_web || '')) && r.site_estado === 'Enviada';
  const conCare = (r) => r.fp_care_fuente === 'Análisis de Care' || r.fp_care_fuente === 'Hero Care';
  const cuenta = (n, ok) => rows.filter((r) => Number(r.etapa_num) === n && (!ok || ok(r))).length;
  // Care se actualiza a día vencido: enviado a Care sin inicio de análisis recién es alerta pasadas 48 h del envío
  // (las fechas vienen en hora de Buenos Aires y fechaMs_ las lee como UTC: +3 h)
  const horas = (t) => (t ? (Date.now() - (fechaMs_(t) + 3 * 3600e3)) / 3600e3 : NaN);
  const corte = corteCare_(contratosTablero_.actualizado);
  return [
    // sin inicio de análisis: las 48 h se miden hasta la última carga de Care (11-12 h), no hasta ahora
    { n: cuenta(6, (r) => r.site_estado === 'Enviada' && r.fp_envio && (corte - fechaMs_(r.fp_envio)) / 3600e3 > 48), txt: 'enviados a Care hace más de 48 h sin inicio de análisis', care: true },
    // aprobados sin ML: igual que el tablero (site enviado o con análisis de Care / Hero Care) y más de 24 h desde la aprobación
    { n: cuenta(12.5, (r) => (siteEnviado(r) || conCare(r)) && horas(r.fp_satisf || r.fp_cierre) > 24), txt: 'aprobados por Care hace más de 24 h sin magic link enviado', care: true },
    { n: cuenta(16), txt: 'terminaron el onboarding sin wallet creada' },
  ];
}

/** "16/11 – 22/11" → ['aaaa-11-16', 'aaaa-11-22'] (año del corte; si la semana cruza de año, el inicio es del año anterior). */
function rangoSemana_(t, anio) {
  const m = String(t).match(/(\d{1,2})\/(\d{1,2}).*?(\d{1,2})\/(\d{1,2})/); if (!m) return null;
  const f = (d, mo, y) => y + '-' + String(mo).padStart(2, '0') + '-' + String(d).padStart(2, '0');
  const y2 = Number(m[4]) < Number(m[2]) ? anio + 1 : anio;
  return [f(m[1], m[2], Number(m[2]) > Number(m[4]) ? y2 - 1 : y2), f(m[3], m[4], y2)];
}

/** Plan semanal por hito y equipo de la solapa bot_semanal: { paso: { EQUIPO: [{ desde, hasta, plan }] } }. */
function leerPlanSemanal_(ss, anio) {
  const sh = ss && ss.getSheetByName('bot_semanal');
  if (!sh || sh.getLastRow() < 2) return null;
  const v = sh.getDataRange().getValues();
  const head = v[0].map((h) => String(h).trim().toLowerCase());
  const col = (re) => head.findIndex((h) => re.test(h));
  const iS = col(/^semana/), iH = col(/^hito|paso/), iE = col(/^equipo/), iW = col(/^wave/), iP = col(/target/);
  if (iS < 0 || iH < 0 || iP < 0) return null;
  const pasoDe = (h) => (/inicio.*site/i.test(h) ? 'Inicio de Site' : /care/i.test(h) ? 'Enviado a Care' : /magic/i.test(h) ? 'Magic Link enviado' : /wallet/i.test(h) ? 'Wallet creada' : '');
  const wave = String(CONFIG.TARGET_SEMANAL.wave || '').toLowerCase();
  const out = {};
  v.slice(1).forEach((r) => {
    const paso = pasoDe(String(r[iH])); const rg = rangoSemana_(r[iS], anio);
    if (!paso || !rg) return;
    if (iW >= 0 && String(r[iW]).trim() && String(r[iW]).trim().toLowerCase() !== wave) return;
    const eq = iE >= 0 ? String(r[iE]).trim().toUpperCase() || 'TOTAL' : 'TOTAL';
    const pl = Number(String(r[iP]).replace(',', '.'));
    ((out[paso] = out[paso] || {})[eq] = out[paso][eq] || []).push({ desde: rg[0], hasta: rg[1], plan: isNaN(pl) ? 0 : pl });
  });
  return out;
}

/** Plan vs. real por paso y período, contando lo que pasó hasta `corte` (aaaa-mm-dd, inclusive).
 *  Universo = el mismo que el seguimiento semanal: billings activos de la solapa billing (o de la wave del target). */
function calcularPlanReal_(rows, eq, cfg, planes, corte, diario) {
  // universo = la wave del target (Wave X), como el filtro de arriba del tablero
  const enWave = rows.filter((r) => r.wave === cfg.wave || (!r.wave && limpiarWave_(r.wave_seguimiento) === cfg.wave));
  const act = enWave.filter((r) => r.estado !== 'inactivo');
  const univ = (def) => (def.en ? act.filter(def.en) : act);   // activos de la wave (como el tablero) que cumplen la condición del paso
  const equipoDe = (r) => String((eq || {})[String(r.billing_id)] || r.partner_equipo || '').trim().toUpperCase();
  const per = cfg.periodos.map(([nombre, desde, hasta, tg]) => ({ nombre, semana: semanaDe_(nombre), desde, hasta, tg, dias: diasEntre_(desde, hasta) }));
  const ini = per.length ? per[0].desde : corte;
  // cuánto del período ya pasó al corte (0 = futuro, 1 = completo)
  const frac = (p) => (corte < p.desde ? 0 : corte >= p.hasta ? 1 : diasEntre_(p.desde, corte) / p.dias);
  const pAct = per.find((p) => corte >= p.desde && corte <= p.hasta) || (corte > (per[per.length - 1] || {}).hasta ? per[per.length - 1] : per[0]);
  const fechasDe = (paso) => { const def = PASOS_PLAN.find((d) => d.paso === paso); return univ(def).map((r) => String(def.fecha(r) || '').slice(0, 10)).filter((f) => f && f >= ini && f <= corte); };
  const pasos = PASOS_PLAN.map((def) => {
    const esW = def.paso === 'Wallet creada';
    const pvr = (planes || {})[def.paso];
    const planDe = (p) => (pvr && pvr[p.semana] !== undefined && pvr[p.semana] !== null ? pvr[p.semana] : esW ? p.tg.reduce((a, b) => a + b, 0) : undefined);
    const fechas = univ(def).map((r) => ({ r, f: String(def.fecha(r) || '').slice(0, 10) })).filter((x) => x.f && x.f >= ini && x.f <= corte);
    const cuenta = (a, b) => fechas.filter((x) => x.f >= a && x.f <= b).length;
    const semanas = per.map((p) => ({ semana: p.semana, desde: p.desde, hasta: p.hasta, plan: planDe(p), real: corte < p.desde ? null : cuenta(p.desde, p.hasta < corte ? p.hasta : corte) }));
    const tienePlan = semanas.some((s) => s.plan !== null && s.plan !== undefined && s.plan !== '');
    const pl = (p) => Number(planDe(p)) || 0;
    const o = { paso: def.paso, semanas, tienePlan, total: per.reduce((a, p) => a + pl(p), 0) };
    // todas las fechas hasta el corte, también antes del 16/11 (el Total del mensaje cuenta todo lo de la wave, como el tablero)
    // todos los billings del paso: con su fecha (hasta el corte) o sin fecha (cuentan en el Total, como en el tablero, pero no en Ayer / Semana)
    o.fechasL = univ(def).map((r) => { const f = String(def.fecha(r) || '').slice(0, 10); return { f: /^\d{4}-\d{2}-\d{2}$/.test(f) ? f : '', e: equipoDe(r) }; }).filter((x) => !x.f || x.f <= corte);
    o.daily = { real: cuenta(corte, corte), plan: pAct ? pl(pAct) / pAct.dias : 0 };
    o.wtd = { real: pAct ? cuenta(pAct.desde, corte) : 0, plan: pAct ? pl(pAct) * frac(pAct) : 0 };
    o.acum = { real: fechas.length, plan: per.reduce((a, p) => a + pl(p) * frac(p), 0) };
    if (esW) o.equipos = cfg.equipos.map((e, i) => ({
      equipo: e, real: fechas.filter((x) => equipoDe(x.r) === e.toUpperCase()).length,
      plan: per.reduce((a, p) => a + (Number(p.tg[i]) || 0) * frac(p), 0), total: per.reduce((a, p) => a + (Number(p.tg[i]) || 0), 0),
    }));
    return o;
  });
  if (diario && diario.plan) {
    // semana = lunes a domingo (como bot_semanal)
    const dow = (new Date(corte + 'T12:00:00Z').getUTCDay() + 6) % 7;
    const lunes = Utilities.formatDate(new Date(new Date(corte + 'T12:00:00Z').getTime() - dow * 864e5), 'UTC', 'yyyy-MM-dd');
    const suma = (m, a, b) => Object.keys(m || {}).reduce((t, d) => t + (d >= a && d <= b ? Number(m[d]) || 0 : 0), 0);
    pasos.forEach((o) => {
      const def = PASOS_PLAN.find((d) => d.paso === o.paso) || {};
      const dp = diario.plan[def.planDe || o.paso]; if (!dp || !dp.TOTAL) return;
      o.tienePlan = true; o.plan_fuente = DIARIO_TAB;
      o.daily.plan = suma(dp.TOTAL, corte, corte);
      o.wtd.plan = suma(dp.TOTAL, lunes, corte);
      o.wtd.real = fechasDe(o.paso).filter((f) => f >= lunes && f <= corte).length;
      o.acum.plan = suma(dp.TOTAL, '0000-00-00', corte);
      o.total = suma(dp.TOTAL, '0000-00-00', '9999-99-99');
      (o.equipos || []).forEach((e) => {
        const m = dp[e.equipo.toUpperCase()]; if (!m) return;
        e.plan = suma(m, '0000-00-00', corte); e.total = suma(m, '0000-00-00', '9999-99-99');
      });
    });
  }
  const creadasCorte = act.filter((r) => Number(r.wallet_creada) === 1 && String(r.fecha_wallet || r.fp_wallet || '').slice(0, 10) <= corte).length;
  // alertas: billings activos de la wave parados hoy en un paso que debería pasar enseguida al siguiente (mismas etapas que el tablero)
  // como el tablero: Enviado a Care y Care track solo cuentan si el billing envió el site (los del formulario viejo vuelven a Contacto / site)
  const siteEnv = (r) => r.site_estado === 'Enviada';
  const porSite = (r) => siteEnv(r) && (!r.canal_formulario || /SITE|AMBOS/i.test(r.canal_formulario));
  const enEtapa = (n, ok) => act.filter((r) => Number(r.etapa_num) === n && (!ok || ok(r))).length;
  const alertas = [
    { n: enEtapa(6, (r) => siteEnv(r) && r.fp_envio && (corteCare_('') - fechaMs_(r.fp_envio)) / 3600e3 > 48), txt: 'enviados a Care hace más de 48 h sin inicio de análisis', care: true },
    { n: enEtapa(12.5, (r) => porSite(r) && (r.fp_satisf || r.fp_cierre) && (Date.now() - (fechaMs_(r.fp_satisf || r.fp_cierre) + 3 * 3600e3)) / 3600e3 > 24), txt: 'aprobados por Care hace más de 24 h sin magic link enviado', care: true },
    { n: enEtapa(16), txt: 'terminaron el onboarding sin wallet creada' },
  ];
  return { pasos, desde: ini, corte, actual: pAct, wave: { base: act.length, creadas: creadasCorte }, alertas };
}

/** Completa el Real de las solapas bot_diario y bot_semanal del sheet fuente en cada actualización.
 *  Solo escribe las columnas Real · % Cumplimiento · Desvío · Acum. Plan · Acum. Real; Día/Semana, Hito, Equipo, Wave y Target Plan
 *  los carga una persona y no se tocan. También plan_vs_real (Paso · Semana · Target plan · Real · … · Fechas). El real se cuenta igual que el mensaje de Slack (Funnel por día / Wallets por día, Wave X),
 *  hasta ayer inclusive (el día en curso queda vacío). TOTAL = toda la wave; cada equipo = sus billings (solapa billing del sheet de AMs). */
function escribirBotPlan_(ss, rows) {
  let eq = {}; try { eq = leerEquipos_(); } catch (e) { console.warn('Equipo: ' + e.message); }
  const wave = String(CONFIG.TARGET_SEMANAL.wave || 'wave x');
  const ayer = Utilities.formatDate(new Date(Date.now() - 864e5), CONFIG.TZ, 'yyyy-MM-dd');
  const enWave = rows.filter((r) => r.wave === wave || (!r.wave && limpiarWave_(r.wave_seguimiento) === wave));
  const act = enWave.filter((r) => r.estado !== 'inactivo');
  const equipoDe = (r) => String(eq[String(r.billing_id)] || r.partner_equipo || '').trim().toUpperCase();
  // fechas[paso][EQUIPO] = lista de días (aaaa-mm-dd) en que cada billing llegó al paso
  const fechas = {};
  PASOS_PLAN.forEach((def) => {
    const m = (fechas[def.paso] = { TOTAL: [] });
    (def.en ? act.filter(def.en) : act).forEach((r) => {
      const d = String(def.fecha(r) || '').slice(0, 10);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(d) || d > ayer) return;
      m.TOTAL.push(d);
      const e = equipoDe(r); if (e) (m[e] = m[e] || []).push(d);
    });
  });
  const pasoDe = (h) => (/inicio.*site/i.test(h) ? 'Inicio de Site' : /care/i.test(h) ? 'Enviado a Care' : /magic/i.test(h) ? 'Magic Link enviado' : /wallet/i.test(h) ? 'Wallet creada' : '');
  const iso = (x) => {
    if (x instanceof Date) return Utilities.formatDate(x, CONFIG.TZ, 'yyyy-MM-dd');
    const t = String(x).trim(); const m = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/);
    return m ? m[3] + '-' + m[2].padStart(2, '0') + '-' + m[1].padStart(2, '0') : t.slice(0, 10);
  };
  const anio = Number(ayer.slice(0, 4));
  // "16/11 – 22/11" → [aaaa-11-16, aaaa-11-22] (si la semana cruza de año, el inicio es del año anterior)
  const rango = (t) => {
    const m = String(t).match(/(\d{1,2})\/(\d{1,2}).*?(\d{1,2})\/(\d{1,2})/); if (!m) return null;
    const f = (d, mo, y) => y + '-' + String(mo).padStart(2, '0') + '-' + String(d).padStart(2, '0');
    const y2 = Number(m[4]) < Number(m[2]) ? anio + 1 : anio;
    return [f(m[1], m[2], Number(m[2]) > Number(m[4]) ? y2 - 1 : y2), f(m[3], m[4], y2)];
  };
  const num = (x) => { const n = Number(String(x).replace(',', '.')); return x === '' || x === null || isNaN(n) ? null : n; };
  const r1 = (x) => Math.round(x * 10) / 10;

  // plan_vs_real: una fila por paso y semana (el paso solo en la primera), el período en la columna Fechas, todo TOTAL
  [['bot_diario', 'dia'], ['bot_semanal', 'semana'], [PLAN_TAB, 'fechas']].forEach(([tab, tipo]) => {
    const sh = ss.getSheetByName(tab);
    if (!sh || sh.getLastRow() < 2) return;
    const v = sh.getDataRange().getValues();
    const head = v[0].map((h) => String(h).trim().toLowerCase());
    const col = (re) => head.findIndex((h) => re.test(h));
    const iT = col(tipo === 'dia' ? /^d[ií]a|fecha/ : tipo === 'fechas' ? /^fechas?$/ : /^semana/), iH = col(/^hito|paso/), iE = col(/^equipo/), iW = col(/^wave/), iP = col(/target/);
    const iR = col(/^real/), iPct = col(/cumpl/), iD = col(/desv/), iAP = col(/acum.*plan/), iAR = col(/acum.*real/);
    if ([iT, iH, iP, iR, iPct, iD, iAP, iAR].some((i) => i < 0)) { console.warn('La solapa ' + tab + ' no tiene las columnas esperadas: no se completa.'); return; }
    const acum = {};   // por hito + equipo, en el orden de las filas
    let pasoAnt = '';
    const out = v.slice(1).map((r) => {
      const fila = [r[iR], r[iPct], r[iD], r[iAP], r[iAR]];
      if (String(r[iH]).trim()) pasoAnt = String(r[iH]);   // en plan_vs_real el paso va solo en su primera fila
      const paso = pasoDe(tipo === 'fechas' ? pasoAnt : String(r[iH]));
      if (!paso || (iW >= 0 && String(r[iW]).trim() && String(r[iW]).trim().toLowerCase() !== wave)) return fila;
      const equipo = iE >= 0 ? String(r[iE]).trim().toUpperCase() || 'TOTAL' : 'TOTAL';
      let desde, hasta;
      if (tipo === 'dia') { desde = hasta = iso(r[iT]); if (!/^\d{4}-\d{2}-\d{2}$/.test(desde)) return fila; }
      else { const rg = rango(r[iT]); if (!rg) return fila; [desde, hasta] = rg; }
      const k = paso + '|' + equipo; const a = (acum[k] = acum[k] || { plan: 0, real: 0 });
      const plan = num(r[iP]); a.plan += plan || 0;
      if (desde > ayer) return ['', '', '', r1(a.plan), ''];   // día o semana que todavía no empezó
      const lista = (fechas[paso] || {})[equipo] || [];
      const real = lista.filter((d) => d >= desde && d <= hasta).length;
      a.real += real;
      return [real, plan ? real / plan : '', plan === null ? '' : r1(real - plan), r1(a.plan), a.real];
    });
    sh.getRange(2, iR + 1, out.length, 1).setValues(out.map((x) => [x[0]]));
    sh.getRange(2, iPct + 1, out.length, 1).setValues(out.map((x) => [x[1]])).setNumberFormat('0%');
    sh.getRange(2, iD + 1, out.length, 1).setValues(out.map((x) => [x[2]]));
    sh.getRange(2, iAP + 1, out.length, 1).setValues(out.map((x) => [x[3]]));
    sh.getRange(2, iAR + 1, out.length, 1).setValues(out.map((x) => [x[4]]));
    console.log('Solapa ' + tab + ': real completado hasta el ' + ayer + ' (' + out.length + ' filas).');
  });
}

/** Oculta y protege (solo aviso) las solapas que escribe el tablero, para que nadie las toque sin querer. */
function ocultarSolapasBot_(ss) {
  // tiene que quedar al menos una solapa a la vista que no sea del tablero (bot_semanal, bot_diario, Casos a revisar...)
  if (!ss.getSheets().some((sh) => SOLAPAS_BOT.indexOf(sh.getName()) < 0 && !sh.isSheetHidden())) return;
  SOLAPAS_BOT.forEach((n) => {
    const sh = ss.getSheetByName(n);
    if (!sh) return;
    if (!sh.getProtections(SpreadsheetApp.ProtectionType.SHEET).length) {
      sh.protect().setDescription('La escribe el tablero de Wallet PJ: no editar (se pisa en cada actualización)' + (n === 'target_semanal' ? ' · salvo el target por equipo' : '')).setWarningOnly(true);
    }
    if (!sh.isSheetHidden()) sh.hideSheet();
  });
}

/** Texto del resumen (formato mrkdwn de Slack). Usa los mismos datos que el tablero.
 *  Arranca por el resumen general (wallets creadas vs. lo esperado), después el detalle por paso y por equipo. Datos al cierre de ayer. */
function armarResumenSlack_() {
  const cache = leerCache_();
  if (!cache) throw new Error('Todavía no hay datos: corré actualizarBillings.');
  let eq = {}; try { eq = leerEquipos_(); } catch (e) { console.warn('Equipo: ' + e.message); }
  const cfg = leerTargetSemanal_();
  let ss = null; try { ss = fuenteSS_(); } catch (e) { console.warn('Sheet fuente: ' + e.message); }
  const planes = (ss && leerPlanesPasos_(ss)) || {};
  let diario = null; try { diario = ss && leerPlanDiario_(ss); } catch (e) { console.warn('Plan diario (' + DIARIO_TAB + '): ' + e.message); }
  const bd = diario;   // bot_diario: target del día
  if (planes && Object.keys(planes).length) { diario = null; console.log('Plan del mensaje: total de ' + PLAN_TAB + ' · día de bot_diario · semana de bot_semanal.'); }
  else if (!diario) console.warn('No se encontró la solapa ' + DIARIO_TAB + ': el plan sale del target semanal prorrateado.');
  const ayerD = new Date(Date.now() - 864e5);
  const ayer = Utilities.formatDate(ayerD, CONFIG.TZ, 'yyyy-MM-dd');
  let filasTab = cache.rows;
  try { filasTab = contratosTablero_(); } catch (e) { console.warn('Filas del tablero: ' + e.message + ' · se usa el cache'); }
  const pr = calcularPlanReal_(filasTab, eq, cfg, planes, ayer, diario);
  // Cada paso (y cada equipo): Total = real acumulado vs. el TOTAL del plan de plan_vs_real (lo que falta para el objetivo);
  // Ayer = real del día vs. el target del día de bot_diario; Semana = lo que va de la semana vs. el target de la semana de bot_semanal.
  let bs = null; try { bs = ss && leerPlanSemanal_(ss, Number(ayer.slice(0, 4))); } catch (e) { console.warn('Plan semanal (bot_semanal): ' + e.message); }
  const sumaDias = (m, a, b) => Object.keys(m || {}).reduce((t, d) => t + (d >= a && d <= b ? Number(m[d]) || 0 : 0), 0);
  const cuentaF = (L, a, b, eqN) => L.filter((x) => x.f >= a && x.f <= b && (!eqN || x.e === eqN)).length;
  pr.pasos.forEach((p) => {
    const pv = planes[p.paso];
    if (pv) p.total = Object.keys(pv).reduce((t, k) => t + (Number(pv[k]) || 0), 0);
    p.acum.real = p.fechasL.length;   // Total: todo lo de la wave hasta ayer, como el tablero (los sin fecha también)
    const dTot = bd && bd.plan && bd.plan[p.paso] && bd.plan[p.paso].TOTAL;
    if (dTot) p.daily = { real: cuentaF(p.fechasL, ayer, ayer), plan: Number(dTot[ayer]) || 0 };
    const semT = ((bs || {})[p.paso] || {}).TOTAL || [];
    const wk = semT.find((x) => ayer >= x.desde && ayer <= x.hasta);
    if (wk) { p.wtd = { real: cuentaF(p.fechasL, wk.desde, ayer), plan: wk.plan }; p.semRango = wk; }
    p.tienePlan = !!(p.total || p.daily.plan || p.wtd.plan);
    (p.equipos || []).forEach((e) => {
      const E = e.equipo.toUpperCase();
      const dE = bd && bd.plan && bd.plan[p.paso] && bd.plan[p.paso][E];
      if (dE) e.total = sumaDias(dE, '0000-00-00', '9999-99-99');
      e.real = p.fechasL.filter((x) => x.e === E).length;
      e.daily = { real: cuentaF(p.fechasL, ayer, ayer, E), plan: dE ? Number(dE[ayer]) || 0 : 0 };
      const r = p.semRango;
      const wE = r ? ((((bs || {})[p.paso] || {})[E]) || []).find((x) => x.desde === r.desde) : null;
      e.wtd = r ? { real: cuentaF(p.fechasL, r.desde, ayer, E), plan: wE ? wE.plan : sumaDias(dE, r.desde, r.hasta) } : { real: 0, plan: 0 };
    });
  });
  // Proyección: si seguimos al ritmo de los últimos 7 días, a qué % del total llegamos el último día del plan (14/12)
  const isoMas = (d, n) => Utilities.formatDate(new Date(new Date(d + 'T12:00:00Z').getTime() + n * 864e5), 'UTC', 'yyyy-MM-dd');
  let fin = '';
  if (bd && bd.plan) Object.keys(bd.plan).forEach((k) => Object.keys((bd.plan[k] || {}).TOTAL || {}).forEach((d) => { if (Number(bd.plan[k].TOTAL[d]) > 0 && d > fin) fin = d; }));
  if (!fin) fin = (cfg.periodos[cfg.periodos.length - 1] || [])[2] || ayer;
  const hace7 = isoMas(ayer, -6);
  const diasRest = Math.max(0, Math.round((new Date(fin + 'T12:00:00Z') - new Date(ayer + 'T12:00:00Z')) / 864e5));   // de hoy al último día, inclusive
  const proyecta = (L, eqN) => { const ritmo = cuentaF(L, hace7, ayer, eqN) / 7; const real = L.filter((x) => !eqN || x.e === eqN).length; return { ritmo, proy: real + ritmo * diasRest }; };
  pr.fin = fin;
  pr.pasos.forEach((p) => {
    Object.assign(p, proyecta(p.fechasL));
    (p.equipos || []).forEach((e) => Object.assign(e, proyecta(p.fechasL, e.equipo.toUpperCase())));
  });
  try { pr.alertas = alertasTablero_(cfg.wave); pr.alertasHora = contratosTablero_.actualizado || ''; }   // mismos números que la tarjeta de Alertas del tablero
  catch (e) { console.warn('Alertas con los datos del tablero: ' + e.message + ' · se usan las del cache'); }
  if (diario && diario.real) pr.pasos.forEach((p) => {   // control: real del tablero vs. el Real de bot_diario para ayer
    const rs = ((diario.real[p.paso] || {}).TOTAL || {})[ayer];
    if (rs !== undefined && rs !== p.daily.real) console.warn('Real de ayer distinto en ' + p.paso + ': tablero ' + p.daily.real + ' · ' + DIARIO_TAB + ' ' + rs);
  });

  const n = (x) => Math.round(Number(x || 0)).toLocaleString('es-AR');
  const pct = (a, b) => (b ? Math.round((a / b) * 100) + '%' : '—');
  const gap = (a, b) => { const g = Math.round(a) - Math.round(b); return (g > 0 ? '+' : '') + n(g); };
  const DIAS = ['domingo', 'lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado'];
  const diaAyer = DIAS[Number(Utilities.formatDate(ayerD, CONFIG.TZ, 'u')) % 7] + ' ' + Utilities.formatDate(ayerD, CONFIG.TZ, 'dd/MM');
  // semáforo: verde ≥ 80% del plan · amarillo (at risk) > 50% y < 80% · rojo ≤ 50%
  const nivel = (real, plan) => { plan = Math.round(plan); if (!plan) return ''; const r = real / plan; return r >= 0.8 ? 'green' : r > 0.5 ? 'yellow' : 'red'; };
  const circ = (real, plan) => { const k = nivel(real, plan); return k ? (k === 'red' ? ':red_circle:' : ':large_' + k + '_circle:') + ' ' : ''; };
  // barra de 10 cuadraditos (cada uno = 10%), del color del semáforo
  const barra = (real, plan, color) => {
    const r = plan ? Math.min(real / plan, 1) : 0; const llenos = Math.max(0, Math.min(10, Math.round(r * 10)));
    const c = color || nivel(real, plan) || 'blue';
    return (':large_' + c + '_square:').repeat(llenos) + ':white_large_square:'.repeat(10 - llenos);
  };
  const etiqueta = (p) => (PASOS_PLAN.find((d) => d.paso === p.paso) || {}).etiqueta || p.paso;
  const md = (t) => ({ type: 'mrkdwn', text: t });
  const esc = (t) => String(t).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');   // Slack pide escapar & < >
  const sec = (t, fields) => Object.assign({ type: 'section', text: md(t) }, fields ? { fields } : {});
  const div = { type: 'divider' };

  const w = pr.pasos.find((p) => p.paso === 'Wallet creada');
  const wv = pr.wave; const nomWave = cfg.wave.replace(/\b\w/g, (c) => c.toUpperCase());
  const avance = wv.base ? (wv.creadas / wv.base * 100).toLocaleString('es-AR', { minimumFractionDigits: 1, maximumFractionDigits: 1 }) : '0';

  // línea "Ayer" / "Semana": real / plan (cumplimiento) con su semáforo
  const lineaRP = (lbl, x) => lbl + ': ' + (Math.round(x.plan) ? circ(x.real, x.plan) + n(x.real) + ' / ' + n(x.plan) + ' (' + pct(x.real, Math.round(x.plan)) + ')' : n(x.real) + ' (sin plan)');
  // barra = % del total que llevamos; la línea en negrita proyecta al último día del plan con el ritmo de los últimos 7 días
  const finTxt = () => pr.fin.slice(8, 10) + '/' + pr.fin.slice(5, 7);
  const lineasTotal = (x, total) => {
    const real = x.acum ? x.acum.real : x.real;
    if (!Math.round(total)) return ['Total: ' + n(real)];
    const g = Math.round(real) - Math.round(total);
    return [
      barra(real, total) + '  *' + pct(real, Math.round(total)) + '*',   // barra = cuánto llevamos del total
      'Total: ' + n(real) + ' / ' + n(total) + ' · ' + (g < 0 ? 'faltan ' + n(-g) : 'objetivo cumplido (+' + n(g) + ')'),
    ];
  };
  const campoPaso = (p) => md(['*' + esc(etiqueta(p)) + '*'].concat(lineasTotal(p, p.total), [lineaRP('Ayer', p.daily), lineaRP('Semana', p.wtd)]).join('\n'));
  const campoEquipo = (e) => md(['*' + esc(e.equipo) + '*'].concat(lineasTotal(e, e.total), [lineaRP('Ayer', e.daily), lineaRP('Semana', e.wtd)]).join('\n'));

  const B = [];
  B.push({ type: 'header', text: { type: 'plain_text', text: ':sunny: Daily Wallet PJ | Acquisition Performance', emoji: true } });
  B.push({ type: 'context', elements: [md(':wave: ¡Hola equipo! :date: Así cerramos ayer *' + diaAyer + '* · ' + nomWave)] });
  B.push(sec(':dart: *1. Wallets creadas de ' + nomWave + '*\n*' + n(wv.creadas) + ' / ' + n(wv.base) + '*   ' + barra(wv.creadas, wv.base, 'blue') + '  *' + avance + '%*\nFaltan ' + n(wv.base - wv.creadas) + ' wallets para el total de la wave'
    // proyección de wallets creadas al último día del plan (solo acá, no en los pasos ni en los equipos)
    + (w ? '\n*A este ritmo (' + (Math.round(w.ritmo * 10) / 10).toLocaleString('es-AR') + '/día) llegamos a ' + n(w.proy) + ' / ' + n(w.total || wv.base) + ' al ' + finTxt() + '*' : '')));
  B.push(div);
  B.push(sec(':bar_chart: *2. Onboarding | Real vs. Plan*', pr.pasos.map(campoPaso)));
  let num = 3;
  if (w.equipos && w.equipos.length) {
    B.push(div);
    B.push(sec(':busts_in_silhouette: *' + (num++) + '. Wallets creadas por equipo*', w.equipos.map(campoEquipo)));
  }
  // alertas al final: solo las que tienen billings trabados; sin ninguna, la sección no aparece
  const al = (pr.alertas || []).filter((x) => x.n > 0);
  if (al.length) {
    B.push(div);
    // a diferencia del resto del mensaje (cierre de ayer), las alertas son las de HOY: lo que muestra el tablero ahora
    const hAl = String(pr.alertasHora || '').split(' ')[1] || '';
    B.push(sec(':rotating_light: *' + (num++) + '. Alertas de hoy' + (hAl ? ' (tablero de las ' + hAl + ')' : '') + ' · billings trabados entre pasos*\n' + al.map((x) => ':warning: *' + n(x.n) + '* ' + x.txt + (x.care ? ' · `Care`' : '')).join('\n') + (al.some((x) => x.care) ? '\n_Care se actualiza a día vencido (carga entre las 11 y las 12): "sin inicio de análisis" cuenta a las 48 h del envío hasta la última carga de Care; "sin magic link", a las 24 h de la aprobación._' : '')));
  }
  B.push(div);
  B.push({ type: 'context', elements: [md('Barras: % del total que llevamos · ritmo = promedio de los últimos 7 días · :large_green_circle: 80% o más · :large_yellow_circle: at risk (51–79%) · :red_circle: 50% o menos' + (CONFIG.SLACK.TABLERO_URL ? ' · <' + CONFIG.SLACK.TABLERO_URL + '|Link del dash>' : ''))] });
  // texto de respaldo: lo que se ve en la notificación del celular
  const text = 'Daily Wallet PJ · ' + diaAyer + ': ' + n(wv.creadas) + ' / ' + n(wv.base) + ' wallets creadas de ' + nomWave + ' (' + avance + '%)';
  return { text, blocks: B };
}

/** Manda las filas como {c: columnas, r: valores}: viaja la mitad de datos y carga más rápido. */
function empaquetar_(rows) {
  if (!rows || !rows.length) return { c: [], r: [] };
  // columnas = todas las que aparecen en alguna fila (no solo en la primera: los datos agregados del sheet de Care, AMs, etc. no están en todas)
  const vistos = new Set(); const c = [];
  rows.forEach((o) => Object.keys(o).forEach((k) => { if (!vistos.has(k)) { vistos.add(k); c.push(k); } }));
  return { c: c, r: rows.map((o) => c.map((k) => (o[k] === null || o[k] === undefined ? '' : o[k]))) };
}

// ============================== BIGQUERY ==============================
// ============================== TABLAS DEL SHEET (fuente del tablero) ==============================
// El tablero se alimenta de tablas conectadas a BigQuery dentro del sheet fuente, una por solapa (bq_*).
// Cada tabla tiene su query a la vista (en el sheet: clic en la tabla → Editar la conexión; y en la solapa tablas_LEEME).
// Son 3: bq_tablero (una fila por billing, con todo lo que se puede llevar a billing), bq_site (sesiones y solicitudes del
// site) y bq_totales (totales por flow / wave y las waves del target).
// crearTablasSheet() las crea o actualiza; actualizarBillings las refresca y lee. Con las tablas, el Code.gs no consulta
// nada más en BigQuery: cada lector toma sus filas de la tabla que le corresponde (consultaX_).
const FU_ = { datos: null, captura: null, site: null };

// Lectores que van como columnas de bq_tablero (un dato por billing): prefijo, columnas y, si hace falta, cómo se cruzan
//   join: 'billing' (por billing_id, default) · 'cuit' (por el CUIT del billing) · 'cuit_contrato' (CUIT o contrato = billing)
//   uno: orden para quedarse con una fila por billing cuando la consulta trae más de una
const TABLA_COLS = {
  estado_cuenta: { p: 'ec_', cols: ['account_status', 'ml_ts'] },
  wallets_da: { p: 'wda_', cols: ['creada'] },
  diag: { p: 'dg_', cols: ['diagnostico_motivo', 'rl_dni', 'rl_cuit', 'rl_completo'] },
  mail_site: { p: 'ms_', cols: ['envio', 'apertura', 'ultima_apertura', 'dias'] },
  dim_waves: { p: 'dw_', cols: ['wave'] },
  onb: { p: 'ok_', cols: ['onb_completed_at', 'kyc_estado', 'kyc_sub_type', 'kyc_error_code', 'kyc_error_message', 'kyc_fecha', 'kyc_data', 'kyc_diag'], uno: 'onb_completed_at DESC' },
  casos: { p: 'cp_', cols: ['contrato', 'cuit', 'carga', 'envio', 'categoria', 'error'], join: 'cuit',
    uno: "COALESCE(FORMAT_DATE('%Y-%m-%d', SAFE.PARSE_DATE('%d/%m/%Y', SPLIT(x.carga, ' ')[SAFE_OFFSET(0)])), SUBSTR(x.carga, 1, 10)) DESC, x.envio DESC" },
  contacto_care: { p: 'cc_', cols: ['cuit', 'contrato', 'enviado', 'fecha', 'ticket', 'motivo'], join: 'cuit_contrato',
    uno: "IF(REGEXP_CONTAINS(LOWER(IFNULL(x.enviado, '')), r'^(true|si|sí|1)$'), 0, 1), o" },
};
// Lectores con varias filas por billing: van empaquetadas (JSON) en una columna de bq_tablero
const TABLA_JSON = {
  sales: { col: 'sp_partners', join: 'billing' },   // un elemento por partner del billing
  hero: { col: 'hc_casos', join: 'billing_cuit' },   // un elemento por caso de Hero Care del billing (por billing o por CUIT)
};
// Tablas del sheet: [solapa, una fila por, qué tiene, para qué la usa el tablero]
const TABLAS_SHEET = [
  ['bq_tablero', 'billing', 'Paso, fechas, datos comerciales, AM asignado, site y Care (query mínima) + contacto del AM y equipo (sp_: estado del billing según sus partners y el detalle por partner), Hero Care (hc_), estado de la cuenta (ec_), wallet creada (wda_), RL (dg_), MKT del site (ms_), wave en dim_accounts (dw_), KYC / onboarding (ok_), PENDING de Wibond (cp_) y contacto de Care (cc_)', 'Todo el tablero'],
  ['bq_site', 'sesión del site (tipo = sesion) o solicitud (tipo = solicitud)', 'Sesiones: inicio, paso máximo, solicitud, CUIT, canal de MKT, abandono, días entre pasos y errores que mostró el site · Solicitudes: estado, paso, CUIT y razón social', 'Solapa Site web'],
  ['bq_totales', 'flow, wave o grupo de billings del target', 'Wallets PJ por flow (todos los flows), billings y wallets creadas por wave en dim_accounts, y las waves del target de cada billing (ids separados por |)', 'Tarjetas de Prioritarias y base inicial por wave'],
];

/** Corre una consulta de un lector. Con las tablas del sheet cargadas, devuelve sus filas (no va a BigQuery). */
function consultaX_(clave) {
  if (FU_.datos && FU_.datos[clave]) return FU_.datos[clave];
  throw new Error('Las tablas del sheet no traen "' + clave + '": revisá las queries de bq_tablero / bq_totales.');
}




/** Refresca todas las tablas bq_* a la vez y espera a que terminen. */
function refrescarTablasSheet_(ss) {
  SpreadsheetApp.enableBigQueryExecution();
  const ts = TABLAS_SHEET.map(([tab]) => { const sh = ss.getSheetByName(tab); return sh && sh.getDataSourceTables()[0]; });
  // syncAllColumns: si la query trae una columna nueva, el extract la suma (si no, el extract sigue solo con las columnas viejas)
  ts.forEach((t) => { if (!t) return; try { t.syncAllColumns(); } catch (e) { console.warn('syncAllColumns: ' + e.message); } t.refreshData(); });
  ts.forEach((t, i) => {
    if (!t) return;
    const st = t.waitForCompletion(300);
    if (String(st.getExecutionState()) !== 'SUCCEEDED') console.warn('Tabla ' + TABLAS_SHEET[i][0] + ': ' + st.getExecutionState() + ' ' + (st.getErrorMessage ? st.getErrorMessage() || '' : ''));
  });
}

/** Lee una solapa del sheet como filas (encabezados en la fila 1). */
function leerTablaSheet_(ss, tab) {
  const sh = ss.getSheetByName(tab);
  if (!sh || sh.getLastRow() < 2) return [];
  const aTexto = (v) => {
    if (v === '' || v === null || v === undefined) return null;
    if (v instanceof Date) {
      const h = Utilities.formatDate(v, CONFIG.TZ, 'HH:mm:ss');
      return Utilities.formatDate(v, CONFIG.TZ, 'yyyy-MM-dd') + (h === '00:00:00' ? '' : 'T' + h);
    }
    return v;
  };
  const v = sh.getDataRange().getValues();
  const head = v[0].map((h) => String(h).trim());
  return v.slice(1).filter((r) => r.some((c) => c !== '')).map((r) => { const o = {}; head.forEach((h, j) => { if (h) o[h] = aTexto(r[j]); }); return o; });
}

/** Si el sheet tiene las tablas bq_*, las refresca y las lee. Devuelve las filas de bq_tablero (null si no están las tablas).
 *  Deja en FU_.datos las filas de cada lector y en FU_.site las sesiones, errores y solicitudes del site. */
function leerTablasSheet_(ss) {
  if (!ss || !ss.getSheetByName('bq_tablero')) return null;
  refrescarTablasSheet_(ss);
  const filas = leerTablaSheet_(ss, 'bq_tablero');
  if (filas.length && !('no_elegible' in filas[0])) console.warn('bq_tablero no trae la columna no_elegible: todos van a salir como Elegibles. Pegá la query nueva en la tabla del sheet.');
  const d = {};
  Object.keys(TABLA_COLS).forEach((k) => {
    const { p, cols } = TABLA_COLS[k];
    d[k] = filas.filter((r) => cols.some((c) => r[p + c] !== null && r[p + c] !== undefined)).map((r) => {
      const o = { billing_id: String(r.billing_id) }; cols.forEach((c) => { o[c] = r[p + c]; }); return o;
    });
  });
  let malos = 0;
  Object.keys(TABLA_JSON).forEach((k) => {
    const col = TABLA_JSON[k].col; const visto = {}; d[k] = [];
    filas.forEach((r) => {
      const v = r[col]; if (!v) return;
      let arr; try { arr = JSON.parse(String(v)); } catch (e) { malos++; return; }
      (arr || []).forEach((o) => { const key = JSON.stringify(o); if (!visto[key]) { visto[key] = 1; d[k].push(o); } });
    });
  });
  if (malos) console.warn('bq_tablero: ' + malos + ' celdas JSON (sp_partners / hc_casos) inválidas (¿cortadas por el límite de 50.000 caracteres?)');
  const tot = leerTablaSheet_(ss, 'bq_totales');
  d.wallets_flow = tot.filter((r) => r.tipo === 'flow').map((r) => ({ flow: r.clave, n: r.n }));
  d.grand_total = tot.filter((r) => r.tipo === 'wave').map((r) => ({ wave: r.clave, n: r.n, ok: r.ok }));
  d.waves_target = [];
  tot.filter((r) => r.tipo === 'waves_target').forEach((r) => String(r.ids || '').split('|').filter(Boolean).forEach((b) => d.waves_target.push({ billing_id: b, waves: r.clave })));
  const site = leerTablaSheet_(ss, 'bq_site');
  const vacio = (r, ks) => { ks.forEach((k) => { if (r[k] === null || r[k] === undefined) r[k] = ''; }); return r; };
  const ses = site.filter((r) => r.tipo === 'sesion');
  const errores = [];
  ses.forEach((r) => { try { (JSON.parse(r.errores || '[]') || []).forEach((x) => errores.push({ paso: x.paso, rule_code: x.rule_code, session_id: r.session_id, veces: Number(x.veces) })); } catch (e) { malos++; } });
  FU_.site = {
    site_sesiones: ses.map((r) => { const o = Object.assign({}, r); ['tipo', 'errores', 'razon_social', 'estado', 'paso'].forEach((k) => delete o[k]); return vacio(o, ['environment', 'case_id', 'cuit', 'origen_regla', 'abandono_paso', 'd_1', 'd_2', 'd_3', 'd_4', 'd_5', 'd_6']); }),
    site_errores: errores,
    site_solicitudes: site.filter((r) => r.tipo === 'solicitud').map((r) => vacio({ case_id: r.case_id, razon_social: r.razon_social, estado: r.estado, paso: r.paso, cuit: r.cuit }, ['razon_social', 'estado', 'paso', 'cuit'])),
    porCuit: {},
  };
  FU_.datos = d;
  console.log('Tablas del sheet: bq_tablero ' + filas.length + ' billings · ' + Object.keys(d).map((k) => k + ' ' + d[k].length).join(' · ') +
    ' · site ' + FU_.site.site_sesiones.length + ' sesiones, ' + FU_.site.site_solicitudes.length + ' solicitudes');
  return filas;
}



// ============================== TRANSFORMACIÓN (fila de la query -> fila del tablero) ==============================
// wallet_status de la query (00-19) -> etapa del diagrama
const ETAPA_DE_STATUS = {
  0: 0, 1: 1, 2: 2,            // Contacto
  3: 3,                        // Flujo web: inició el site y no envió
  4: 4, 5: 5, 6: 6,            // Flujo web: con errores (solo form), completado OK, en cola / Partner Care
  7: 7,                        // Caso creado
  8: 8,                        // Validación de documentación finalizada
  9: 9,                        // Screening iniciado
  10: 9,                       // Escalado a Compliance: sigue en screening (el escalado no es un paso)
  11: 10,                      // Screening finalizado
  12: 12,                      // Caso cerrado fallido
  13: 12.5,                    // Caso cerrado satisfactorio
  14: 13, 15: 13,              // Magic link enviado (onboarding started cuenta como ML)
  16: 14, 17: 15, 18: 16,      // KYC started, KYC completed, onboarding completed
  19: 17,                      // Wallet creada
};
const ETAPAS = {
  0: '00 · No contactado MKT', 1: '01 · Contactado MKT', 2: '02 · Abrió comunicación', 3: '03 · Site: comenzó, sin enviar',
  4: '04 · Último estadio del flujo (con errores)', 5: '05 · Completado OK (sin errores)', 6: '06 · Enviado a Care',
  // Care track (Hero Care / análisis de Care): inicio análisis -> fin PDF -> inicio screening -> fin screening -> inicio carga docs -> fin carga docs = fin de Care
  // (los escalados a Compliance o a Partner / TDV no son un paso: quedan marcados en el billing, cs_escalado_tipo)
  7: '07 · Inicio análisis', 8: '08 · Fin PDF', 9: '09 · Inicio screening', 10: '10 · Fin screening',
  11: '11 · Inicio carga docs', 12: '12 · Fin de Care · fallido', 12.5: '12 · Fin de Care · aprobado',
  13: '14 · Magic link enviado', 14: '15 · KYC started', 15: '16 · KYC completed',
  16: '17 · Onboarding completed', 17: '18 · Wallet creada',
};
const bloque_ = (n) => (n <= 2 ? 'Contacto' : n <= 6 ? 'Flujo web' : n <= 12.5 ? 'Care track' : 'En funnel');
const limpiarWave_ = (w) => (w ? String(w).replace(/\s*\(.*\)/, '').trim().toLowerCase() : '');
const siNo_ = (b) => (b === true || b === 'true' ? 'SI' : 'NO');

function grupo_(wave) {
  for (const g in CONFIG.GRUPOS) if (CONFIG.GRUPOS[g].includes(wave)) return g;
  return 'otros';
}

// Fecha de la query ('2026-11-10T14:23:00', '2026-11-10 14:23:00.123456', '2026-11-10') -> ms. Las dos fechas se leen igual, así la resta es exacta
function fechaMs_(v) {
  const m = String(v).trim().match(/^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?)?/);
  if (!m) return new Date(v).getTime();
  return Date.UTC(+m[1], +m[2] - 1, +m[3], +(m[4] || 0), +(m[5] || 0), +(m[6] || 0));
}

// Fin de Care para el tramo hasta el ML: el cierre satisfactorio; si quedó DESPUÉS del ML
// (el cierre se toma del último hito de CareTrack, que puede actualizarse después), el último hito de Care anterior al ML
function finCareAntesDe_(r, finCare, ml) {
  if (!finCare || !ml) return finCare;
  const tml = fechaMs_(ml);
  if (fechaMs_(finCare) <= tml) return finCare;
  const hitos = ['fecha_11_caretrack_fin_screening', 'fecha_10_caretrack_escalado_compliance', 'fecha_09_caretrack_inicio_screening', 'fecha_08_caretrack_validacion_documentacion', 'fecha_07_caretrack_caso_creado']
    .map((k) => r[k]).filter((v) => v && fechaMs_(v) <= tml);
  return hitos.length ? hitos.reduce((a, b) => (fechaMs_(a) >= fechaMs_(b) ? a : b)) : null;
}

/** Fecha de cada paso del funnel completo (formulario o site), en texto 'aaaa-mm-dd hh:mm'. */
// El site arrancó el jueves 12/11/2026: para quien empezó el site, el contacto que cuenta es el mail de MKT del site
// (canvas 121126_PY_AR_PW_pj_newforms) y, si no está, el contacto de MKT pero nunca antes del 12/11.
// Así el tiempo contacto -> inicio del site no puede ser más largo que lo que lleva el site.
const INICIO_SITE = '2026-11-12 00:00';
function contactoSite_(f, siteIni) {
  if (!siteIni) return f('fecha_01_contactado_mkt');
  const c = (v) => fechaTxt_(v).slice(0, 16);
  const mail = c(f('site_mkt_fecha_envio'));
  if (mail && mail >= INICIO_SITE && mail <= c(siteIni)) return mail;
  const cm = c(f('fecha_01_contactado_mkt'));
  return !cm || cm < INICIO_SITE ? INICIO_SITE : cm;
}

// Fecha a texto 'aaaa-mm-dd hh:mm:ss'. Si el sheet la devuelve como fecha (Date) y no como texto, también la convierte.
function fechaTxt_(v) {
  if (!v) return '';
  if (v instanceof Date) return isNaN(v) ? '' : Utilities.formatDate(v, CONFIG.TZ, 'yyyy-MM-dd HH:mm:ss');
  return String(v).replace('T', ' ').slice(0, 19);
}

function fechasPasos_(f) {
  const c = fechaTxt_;   // 'aaaa-mm-dd hh:mm:ss' (con segundos: el ML se mide contra el fin de Care en segundos)
  const ini = [f('fecha_03_site_iniciado'), f('site_fecha_inicio'), f('fecha_04_formulario_con_errores'), f('fecha_05_formulario_ok')].filter(Boolean)
    .reduce((a, b) => (a ? minFecha_(a, b) : b), null);
  const siteIni = [f('fecha_03_site_iniciado'), f('site_fecha_inicio')].filter(Boolean).reduce((a, b) => (a ? minFecha_(a, b) : b), null);
  const esSite = siteIni && c(siteIni) >= INICIO_SITE && c(siteIni) === c(ini);   // el primer inicio fue por el site
  return {
    fp_contacto: c(f('fecha_01_contactado_mkt')),
    fp_contacto_site: esSite ? c(contactoSite_(f, siteIni)) : '',   // base del tiempo contacto -> inicio del site (no antes del 12/11)
    fp_inicio_site: siteIni && c(siteIni) >= INICIO_SITE ? c(siteIni) : '',   // inicio del site (Funnel por día: solo site)
    fp_mkt_site: c(f('site_mkt_fecha_envio')),   // mail de MKT del nuevo site (canvas 121126_PY_AR_PW_pj_newforms)
    fp_contacto_site2: siteIni && c(siteIni) >= INICIO_SITE ? c(contactoSite_(f, siteIni)) : '',
    fp_abrio: c(f('fecha_02_interactuo_sin_formulario')),   // abrió una comunicación de MKT (para Horas en el estado)
    fp_form_err: c(f('fecha_04_formulario_con_errores')), fp_form_ok: c(f('fecha_05_formulario_ok')),
    fp_inicio: c(ini),                                                                                   // inició el formulario o el site
    fp_envio: c(f('site_fecha_enviada_care') || f('site_fecha_envio') || f('fecha_06_derivado_partner_care')),   // enviado / derivado a Care
    fp_envio_site: c(f('site_fecha_enviada_care') || f('site_fecha_envio')),   // enviado a Care desde el site (sin formulario ni CareTrack)
    fp_caso: c(f('fecha_07_caretrack_caso_creado')),
    fp_valid: c(f('fecha_08_caretrack_validacion_documentacion')),
    fp_analisis_bq: c(f('fecha_caretrack_inicio_analisis')),
    fp_scr_ini: c(f('fecha_09_caretrack_inicio_screening')),
    fp_escalado: c(f('fecha_10_caretrack_escalado_compliance')),
    fp_scr_fin: c(f('fecha_11_caretrack_fin_screening')),
    fp_fallido: c(f('fecha_12_caso_cerrado_fallido')),
    fp_satisf: c(f('fecha_13_caso_cerrado_satisfactorio')),
    fp_cierre: c(f('fecha_13_caso_cerrado_satisfactorio') || f('fecha_12_caso_cerrado_fallido')),
    fp_cierre_ok: f('fecha_13_caso_cerrado_satisfactorio') ? 1 : 0,
    fp_ml: c(f('fecha_14_magic_link')),
    fp_kyc_ini: c(f('fecha_16_kyc_started') || f('fecha_15_onboarding_started')),
    fp_kyc_fin: c(f('fecha_17_kyc_completed')),
    fp_wallet: c(f('fecha_19_wallet_creada')),
  };
}

function minFecha_(a, b) {
  if (!a) return b || null;
  if (!b) return a;
  return fechaMs_(a) <= fechaMs_(b) ? a : b;
}

function dias_(a, b) {
  if (!a || !b) return '';
  const d = (fechaMs_(b) - fechaMs_(a)) / 86400000;
  return isFinite(d) && d >= 0 ? Math.round(d * 1e9) / 1e9 : '';   // 9 decimales de día (ms): alcanza para medir los 2 segundos del ML
}

function amOMedra_(zonas) {
  const z = String(zonas || '').split(',').map((s) => s.trim()).filter(String);
  if (!z.length) return 'AM';
  const ai = z.filter((s) => s === 'AI Agent').length;
  return ai === z.length ? 'Medra' : ai ? 'Mixto (AM + Medra)' : 'AM';
}

// ML desde el 16/11/2026 con la cuenta hoy en INCOMPLETE = invitación al site (no ML de onboarding).
// Cuenta hoy en PENDING (y ninguna en proceso / OK) = el ML de onboarding no salió: vuelve al paso anterior.
// Si la query no trae account_status_hoy: sin caso cerrado satisfactorio ni onboarding / KYC / wallet = invitación.
// Se saca del paso 14 y el billing vuelve al paso más avanzado que tenga con fecha.
function sacarMlInvitacion_(r0) {
  const ml = r0.fecha_14_magic_link;
  if (!ml) return r0;
  const t = ml instanceof Date ? ml.getTime() - 3 * 36e5 : fechaMs_(ml);   // hora de Buenos Aires
  const tieneEstado = 'account_status_hoy' in r0 && String(r0.account_status_hoy || '') !== '';
  // con el estado de la cuenta (stream): INCOMPLETE hoy = no tiene ML de onboarding, sea cual sea la fecha del ML
  if (!tieneEstado && !(t >= Date.UTC(2026, 10, 16))) return r0;
  if (tieneEstado) {
    // query nueva: la cuenta hoy en INCOMPLETE = el ML es la invitación al site · PENDING = el ML de onboarding todavía no salió (Wibond rechazó un dato)
    if (!/\b(INCOMPLETE|PENDING)\b/.test(String(r0.account_status_hoy || '').toUpperCase())) return r0;
    // si otra cuenta del billing ya está en proceso / OK, el ML de onboarding ya salió: no se saca
    if (/\b(IN_PROCESS|IN_PROGRESS|OK)\b/.test(String(r0.account_status_hoy || '').toUpperCase())) return r0;
  } else {
    // query vieja (sin el estado de la cuenta): sin caso aprobado ni onboarding / KYC / wallet = invitación
    const hay = (k) => !!r0[k];
    if (hay('fecha_13_caso_cerrado_satisfactorio') || ['fecha_15_onboarding_started', 'fecha_16_kyc_started', 'fecha_17_kyc_completed', 'fecha_18_onboarding_completed', 'fecha_19_wallet_creada'].some(hay)) return r0;
  }
  const r = Object.assign({}, r0, { fecha_14_magic_link: null, fecha_ml_invitacion_site: r0.fecha_ml_invitacion_site || r0.fecha_14_magic_link });
  // paso anterior con fecha (13 -> 01); sin ninguno, 00
  const prev = Object.keys(r0).filter((k) => /^fecha_(0[1-9]|1[0-3])_/.test(k) && r0[k]).map((k) => Number(k.slice(6, 8))).sort((a, b) => b - a)[0] || 0;
  const cod = (v) => parseInt(String(v || '0').slice(0, 2), 10) || 0;
  const pend = /\bPENDING\b/.test(String(r0.account_status_hoy || '').toUpperCase());
  if (pend) r.fecha_ml_invitacion_site = r0.fecha_ml_invitacion_site || '';   // PENDING: no es invitación, el ML no salió
  if (cod(r0.wallet_status) === 14 || (pend && cod(r0.wallet_status) === 15)) r.wallet_status = String(prev).padStart(2, '0') + (pend ? ' (PENDING: sin magic link)' : ' (ML de invitación al site)');
  if (pend) r.fecha_15_onboarding_started = null;
  if (Number(r0.paso_mas_avanzado) === 14 || (pend && Number(r0.paso_mas_avanzado) === 15)) r.paso_mas_avanzado = prev;
  return r;
}

function transformar_(r) {
  r = sacarMlInvitacion_(r);
  const code = parseInt(String(r.wallet_status || '0').slice(0, 2), 10) || 0;
  const n = ETAPA_DE_STATUS[code] !== undefined ? ETAPA_DE_STATUS[code] : 0;   // 09 CareTrack = inicio screening
  // Paso más avanzado alcanzado (si la query no lo trae, es el mismo que el actual)
  const codeMax = r.paso_mas_avanzado !== null && r.paso_mas_avanzado !== undefined && r.paso_mas_avanzado !== ''
    ? Number(r.paso_mas_avanzado) : code;
  let nMax = ETAPA_DE_STATUS[codeMax] !== undefined ? ETAPA_DE_STATUS[codeMax] : n;
  if (nMax < n) nMax = n;
  const wave = limpiarWave_(r.wave_seguimiento);
  const f = (k) => r[k] || null;
  const inicioForm = f('fecha_04_formulario_con_errores') || f('fecha_05_formulario_ok');
  const finCare = f('fecha_13_caso_cerrado_satisfactorio');
  const siteIni = minFecha_(f('fecha_03_site_iniciado'), f('site_fecha_inicio'));   // entró al site (la primera fecha que haya)
  const siteEnv = f('site_fecha_enviada_care') || f('site_fecha_envio') || (r.site_estado === 'Enviada a Care' ? f('fecha_06_derivado_partner_care') : null);   // envió la solicitud del site (a Care)
  // fechas del funnel 2 en orden; cada una = la más temprana entre ella y las siguientes
  const f2 = ['fecha_14_magic_link', 'fecha_15_onboarding_started', 'fecha_16_kyc_started', 'fecha_17_kyc_completed', 'fecha_18_onboarding_completed', 'fecha_19_wallet_creada'].map(f);
  for (let i = f2.length - 2; i >= 0; i--) f2[i] = f2[i] ? minFecha_(f2[i], f2[i + 1]) : f2[i + 1];
  if (!f('fecha_14_magic_link')) f2[0] = null;   // sin ML no se mide el primer tramo
  const seg = { HO: 'High', LO: 'Medium', Z: 'Zombie' }[r.ho_lo_z] || '';
  // Elegibilidad: no elegible = ningún local en ON_LINE ni RETENTION (columna no_elegible de bq_tablero). Es solo una columna: sigue contando.
  const noEleg = r.no_elegible === true || String(r.no_elegible).toLowerCase() === 'true';
  const ids = String(r.partner_ids || r.partner_id || '').split(',').map((s) => s.trim()).filter(String);
  return {
    billing_id: String(r.billing_id), rut: r.rut ? String(r.rut) : '', razon_social: r.razon_social || '',
    wave: wave, wave_dim_account: r.Wave || '', estado: r.estado || '', no_elegible: noEleg ? 'SI' : 'NO', elegibilidad: noEleg ? 'No elegible' : 'Elegible', grupo: grupo_(wave),
    diagnostico: r.diagnostico || '',
    // onboarding completed sin wallet (cuenta IN_PROCESS): cuándo completó el onboarding y motivo del KYC (journal_activity)
    onb_completed_at: r.onb_completed_at || (f('fecha_18_onboarding_completed') ? String(f('fecha_18_onboarding_completed')).replace('T', ' ').slice(0, 19) : ''),
    kyc_estado: r.kyc_estado || '', kyc_fecha: r.kyc_fecha || '', kyc_motivo: r.kyc_motivo || '', kyc_diag: r.kyc_diag || '',
    rl_dni: r.rl_dni || '', rl_cuit: r.rl_cuit || '', rl_completo: r.rl_completo || '', dni_cuit: r.dni_cuit || '',   // Representante Legal (legal_member)
    wave_target: r.wave_target ? limpiarWave_(r.wave_target) : wave, waves_target: r.waves_target === undefined ? null : String(r.waves_target),   // '' = nunca estuvo en el target · null = no se pudo leer en_dim_pj: r.en_dim_pj === undefined ? 1 : r.en_dim_pj, bulk_error: r.bulk_error || '',
    etapa_num: n, etapa: ETAPAS[n], bloque: bloque_(n), wallet_creada: n === 17 ? 1 : 0,
    etapa_num_max: nMax, etapa_max: ETAPAS[nMax], bloque_max: bloque_(nMax),
    // Volvió atrás = pasó a revisión y después le marcaron error (no cuenta el cerrado fallido sin análisis)
    care_sin_analisis: siNo_(r.care_sin_analisis),
    volvio_atras: nMax > n && !(r.care_sin_analisis === true || r.care_sin_analisis === 'true') ? 'SI' : 'NO',
    money_retention: siNo_(r.en_money_retention),
    fecha_enforcement: r.Fecha_Enforcement ? String(r.Fecha_Enforcement).slice(0, 10) : '',
    account_owner: r.account_owner || '', am_o_medra: amOMedra_(r.partner_zona_account),
    qty_locales: r.qty_locales || 0, gmv_lm: r.gmv_lm || 0, segmento: seg,
    orders_sep: r.ordenes_ultimo_mes_cerrado || 0, orders_oct: r.ordenes_ultimo_mes_cerrado || 0,
    email: r.email_billing || '', telefono: r.priority_main_phone || '',
    partner_principal: r.partner_name || '', partner_id: r.partner_id ? String(r.partner_id) : '', partner_ids: ids.join('|'),
    partner_zona_account: r.partner_zona_account || '', partner_equipo: r.partner_equipo || '', city: r.city || '',
    es_multipartner: siNo_(r.es_multipartner), email_duplicado: siNo_(r.email_duplicado),
    tiene_menu_compartido: siNo_(r.tiene_menu_compartido),
    compliance_estado: r.compliance_estado || '',
    caretrack_case_status: r.caretrack_case_status || '', caretrack_resultado: r.caretrack_resultado_analis_doc || '',
    usa_formulario: (f('fecha_04_formulario_con_errores') || f('fecha_05_formulario_ok') || f('fecha_06_derivado_partner_care')) ? 1 : 0,
    sales_status: '', contacto_sales: 'NO', canal_web: '', site_paso: '', site_case: '',
    wallet_status_q: r.wallet_status || '',
    care_hist: r.care_hist || '',   // análisis de Care del site (pj_care_site)
    // estado de la cuenta hoy (wallet): PENDING = error desde Wibond · IN_PROCESS / OK = bien
    account_status: String(r.account_status_hoy || ''),   // estado de la cuenta hoy (stream), para la lista de seguimiento
    cuenta_estado: (() => { const es = String(r.account_status_hoy || '').split(',').map((x) => x.trim().toUpperCase()).filter((x) => x && x !== 'DISABLED'); return ['OK', 'IN_PROCESS', 'IN_PROGRESS', 'PENDING', 'INCOMPLETE'].find((e) => es.includes(e)) || es[0] || ''; })(),   // el estado más avanzado si hay varias cuentas
    canal_formulario: r.canal_formulario || '', site_paso_q: r.site_paso_actual || '', site_case_q: r.site_case_id ? String(r.site_case_id) : '',
    // Estado del site para las sub-cajas del 03: En curso / Abandonada / Enviada
    site_estado: /abandon/i.test(r.site_estado || '') ? 'Abandonada' : /revisi/i.test(r.site_estado || '') ? 'Revisión' : /en curso/i.test(r.site_estado || '') ? 'En curso' : (r.site_estado ? 'Enviada' : ''),
    // mail de MKT del site (canvas 121126_PY_AR_PW_pj_newforms): para la vista "Site" del estado del contrato
    site_mkt_env: f('site_mkt_fecha_envio') ? 1 : 0,
    site_mkt_abr: f('site_mkt_fecha_apertura') ? 1 : 0,
    abrio_comm: f('fecha_02_interactuo_sin_formulario') ? 1 : 0,
    // AM asignado (tracker_pj_AM_competencia)
    am: r.am_asignado_owner || '', am_competencia: r.account_competencia || '', am_email: r.am_email || '',
    am_fecha: r.am_asignacion_fecha ? String(r.am_asignacion_fecha).replace('T', ' ').slice(0, 16) : '',   // abrió alguna comunicación de MKT (para mover los 04 al 02)
    d_cm_if: dias_(f('fecha_01_contactado_mkt'), inicioForm),
    d_if_ff: dias_(inicioForm, f('fecha_05_formulario_ok')),
    d_ff_ic: dias_(f('fecha_05_formulario_ok'), f('fecha_06_derivado_partner_care')),
    // tiempo en Care track: caso creado (07) -> cierre del caso, satisfactorio (13) o fallido (12)
    d_care: dias_(f('fecha_caretrack_inicio_analisis'), f('fecha_13_caso_cerrado_satisfactorio') || f('fecha_12_caso_cerrado_fallido')),   // Care = inicio análisis -> caso cerrado (satisfactorio o fallido)
    d_ic_fc: dias_(f('fecha_06_derivado_partner_care'), finCare),
    d_fc_ml: dias_(finCareAntesDe_(r, finCare, f('fecha_14_magic_link')), f('fecha_14_magic_link')),
    // tiempos del funnel del site
    d_cm_si: dias_(contactoSite_(f, siteIni), siteIni),   // contacto del site: no antes del 12/11 (arranque del site)
    d_si_se: dias_(siteIni, siteEnv),
    // inicio de Care del site: lo primero entre el envío del site y el caso creado en CareTrack
    // (la fecha del tablero puede ser la última actualización, posterior al cierre, y daba negativo)
    d_se_fc: dias_(minFecha_(siteEnv, f('fecha_07_caretrack_caso_creado')), finCare),
    // tiempos del funnel 2 (ML -> wallet): mismos nombres que usa el HTML.
    // Fecha de cada paso = la más temprana entre ese paso y los siguientes: si un paso no tiene fecha
    // (ej.: onboarding completed vacío) o quedó registrado después del siguiente (onboarding started
    // después de KYC started), el tramo igual se mide y nunca da negativo.
    d_ml_oi: dias_(f2[0], f2[1]),
    d_oi_ki: dias_(f2[1], f2[2]),
    d_ki_kf: dias_(f2[2], f2[3]),
    d_kf_of: dias_(f2[3], f2[4]),
    d_of_w: dias_(f2[4], f2[5]),
    d_ml_ki: dias_(f('fecha_14_magic_link'), f('fecha_16_kyc_started')),
    d_kf_w: dias_(f('fecha_17_kyc_completed'), f('fecha_19_wallet_creada')),
    fecha_wallet: f('fecha_19_wallet_creada') ? String(r.fecha_19_wallet_creada).slice(0, 10) : '',
    // fechas de cada paso (para la solapa Funnel por día): 'aaaa-mm-dd hh:mm'
    ...fechasPasos_(f),
  };
}

// ============================== SHEETS: lectura ==============================




/** Contacto de Sales / AMs desde BigQuery (el sheet de AMs, solapa Base_waveX, cargado como tabla): una fila por partner.
 *  Se lee una sola vez por ejecución. Si falla, se vuelve a leer el sheet en vivo. */
function leerSalesContactsBQ_() {
  if (leerSalesContactsBQ_.filas) return leerSalesContactsBQ_.filas;
  leerSalesContactsBQ_.filas = consultaX_('sales');
  return leerSalesContactsBQ_.filas;
}
const normSalesStatus_ = (s) => {
  const t = String(s || '').trim().toUpperCase();
  if (!t) return 'PENDING';
  if (t.indexOf('CONFIRM') === 0) return 'CONFIRMADO';
  if (t.indexOf('CONTACT') === 0) return 'CONTACTADO';
  if (t.indexOf('NO INTER') === 0) return 'NO INTERESADO';
  if (t.indexOf('PEND') === 0) return 'PENDING';
  return t;
};
const txtBQ_ = (x) => (x === null || x === undefined || String(x) === 'null' ? '' : String(x).trim());

function leerSales_() {
  // Contacto de Sales / AM por partner: bq_tablero (columna sp_partners)
  const f = leerSalesContactsBQ_();
  console.log('Contacto de Sales: bq_tablero (sp_partners) · ' + f.length + ' partners');
  return f.map((r) => ({ partner_id: txtBQ_(r.partner_id), billing_id: txtBQ_(r.billing_id), partner_name: txtBQ_(r.partner_name),
    partner_am: txtBQ_(r.partner_am), partner_equipo: txtBQ_(r.partner_equipo), partner_provincia: txtBQ_(r.partner_provincia),
    sales_comentario: txtBQ_(r.comentarios), tarea_cerrada: '', sales_status: normSalesStatus_(r.status) }));
}


/** Seguimiento de AMs de Wave X: estado de contacto por partner (sheet de AMs, solapa Base_waveX). Se lee en vivo. */

function leerAmStatus_() {
  const out = leerSalesContactsBQ_().filter((r) => txtBQ_(r.billing_id)).map((r) => ({ billing_id: txtBQ_(r.billing_id), partner_id: txtBQ_(r.partner_id), status: normSalesStatus_(r.status), am: txtBQ_(r.am) }));
  out.colAm = 0;   // hay columna de AM
  return out;
}


/** Hero Care (peya-delivery-and-support): casos de la LOB "PI30-PI Wallet PJ" con sus instancias (análisis / PDF, screening, carga de docs)
 *  y el resultado de wallet_existing_pj. Llega con un día de atraso: sirve de doble check del sheet de Care.
 *  Devuelve { b: {billing: análisis}, c: {cuit: análisis} } con el último caso de cada uno, en el mismo formato que careDesdeQuery_. */
function leerHeroCare_() {
  const b = {}; const c = {}; const abiertos = []; const dup = { b: {}, c: {} };
  // Estado del caso (Hero Care): last_status CLOSED / RESOLVED = cerrado; ON HOLD (u otro) = abierto.
  // Cerrado: el resultado sale de CR4 (no del Resultado Global: un escalado no es un error)
  //   pj---satisfactorio → satisfactorio · pj---fallido / pj---fallido---mandate / pj-fallido-dni → fallido
  //   pj---screening-doc-adulterado (u otro CR4 no aprobado) → fallido · CLOSED / RESOLVED es cerrado, más allá del CR4
  //   Abierto (ON HOLD...): sigue en Care; pj---escalado / -partner → marca Partner / TDV · pj---escalado-compliance → marca Compliance
  //   (pj---escalado-screening no es un escalado)
  //   pj--issue-hc / pj--screening-ok / sin CR4 → cerrado con error (alarma: sigue en Care, revisar) · pj-duplicado → se ignora el caso
  const resCr4 = (cr4) => {
    const t = String(cr4 || '').toLowerCase().replace(/\s+/g, '');
    if (/duplicad/.test(t)) return 'duplicado';
    if (/satisfactorio/.test(t)) return 'satisfactorio';
    return 'fallido';   // cerrado y no aprobado: cualquier otro CR4 (fallido, mandate, fallido-dni, doc adulterado, issue-hc, screening-ok) o sin CR4
  };
  consultaX_('hero').forEach((x) => {
    const cerrado = /^(closed|resolved)$/i.test(String(x.last_status || '').trim());
    const cr4 = txtBQ_(x.cr4);
    if (/duplicad/i.test(cr4)) {   // pj-duplicado (abierto o cerrado): vale el caso anterior del billing; se anota por si no aparece
      const dd = { ticket: txtBQ_(x.ticket), fecha: x.creado || '' };
      if (x.billing_id && x.billing_id !== 'null') dup.b[String(x.billing_id)] = dd;
      if (x.cuit) dup.c[String(x.cuit)] = dd;
      return;
    }
    const res = cerrado ? resCr4(cr4) : '';
    // escalado (Resultado Global de wallet_existing_pj): a Compliance o a Partner / TDV
    // escalado: primero el CR4 (pj---escalado-compliance / -screening = Compliance · pj---escalado / -partner = Partner / TDV),
    // si no, el Resultado Global de wallet_existing_pj
    const rg = txtBQ_(x.resultado);
    const c4 = cr4.toLowerCase().replace(/\s+/g, '');
    const escTipo = c4 ? (/escalado/.test(c4) && !/escalado-screening/.test(c4) ? (/escalado-compliance/.test(c4) ? 'Compliance' : 'Partner / TDV') : '')
      : /escal/i.test(rg) ? (/tdv|partner/i.test(rg) ? 'Partner / TDV' : /complian/i.test(rg) ? 'Compliance' : 'Partner / TDV') : '';
    const fechas = [x.creado, x.ini_analisis, x.fin_pdf, x.ini_scr, x.fin_scr, x.ini_docs, x.fin_docs].filter(Boolean).sort();
    const cierre = x.resuelto || x.fin_docs || fechas[fechas.length - 1] || '';
    const r = { fecha: x.creado || '', ticket: x.ticket || '', cr4: cr4, last_status: txtBQ_(x.last_status),
      resultado: cr4 ? cr4.replace(/^pj-+/i, '').replace(/-+/g, ' ').trim() : '', motivos: x.motivos || '',
      ini_analisis: x.ini_analisis || '', fin_pdf: x.fin_pdf || '', ini_scr: x.ini_scr || '', fin_scr: x.fin_scr || '',
      ini_docs: x.ini_docs || '', fin_docs: x.fin_docs || '', escalado: escTipo ? (x.ini_scr || x.ini_analisis || x.creado || '') : '', escalado_tipo: escTipo,
      ultima: cerrado ? cierre : (fechas[fechas.length - 1] || ''), primera: fechas[0] || '',
      estado: res === 'satisfactorio' || res === 'fallido' ? res : '',   // abierto en Hero (ON HOLD...) = sigue en Care, aunque esté escalado
      abierto: !cerrado,
      alarma: res === 'error' ? (cr4 ? 'cerrado con ' + cr4 : 'cerrado sin CR4') : '' };
    if (!cerrado) abiertos.push({ ticket: r.ticket, billing_id: x.billing_id && x.billing_id !== 'null' ? String(x.billing_id) : '', cuit: String(x.cuit || ''), last_status: r.last_status, fecha: r.fecha });
    const guarda = (m, k) => { if (!k) return; const p = m[k]; if (!p || (r.fecha || '') >= (p.fecha || '')) m[k] = r; };
    guarda(b, x.billing_id && x.billing_id !== 'null' ? x.billing_id : ''); guarda(c, x.cuit);
  });
  return { b, c, abiertos, dup };
}

/** Doble check con Hero Care: si un billing no está en el análisis de Care (sheet / query), toma el de Hero Care;
 *  si está pero le falta algún paso (inicio análisis, fin PDF, screening, carga de docs, resultado), lo completa con Hero Care. */
function completarConHero_(care, hero, contratos, porBilling) {
  // Hero Care es la fuente que se sigue actualizando: si el billing tiene un caso en Hero igual o más nuevo que el del análisis
  // de Care (pj_care_site, congelado), manda Hero (estado por CR4). Si no, queda el análisis viejo.
  const info = { agregados: 0, reemplazados: 0 };
  if (!hero || !hero.b) return info;
  contratos.forEach((r) => {
    const cuit = String(r.rut || '').replace(/\D/g, '');
    const h = hero.b[String(r.billing_id)] || hero.c[cuit]; if (!h) return;
    const key = porBilling ? String(r.billing_id) : cuit; if (!key) return;
    const c = care[key];
    if (c && c.fuente !== 'Hero Care' && !h.abierto && (c.fecha || '') > (h.fecha || '')) return;   // el análisis viejo es más nuevo que el caso de Hero (un caso abierto en Hero siempre manda)
    const hist = ((c && c.hist) || []).filter((x) => !x.ticket || String(x.ticket) !== String(h.ticket)).concat(h.estado ? [h] : []);
    care[key] = Object.assign({}, h, { n: hist.length || 1, hist, fuente: 'Hero Care' });
    if (c) info.reemplazados++; else info.agregados++;
  });
  console.log('Hero Care: ' + info.agregados + ' billings agregados · ' + info.reemplazados + ' con el caso de Hero (manda sobre el análisis viejo)');
  return info;
}

/** Análisis de Care desde la query (columna care_hist de pj_care_site): billing -> último análisis + historial de cierres.
 *  care_hist = análisis separados por '|', cada uno: estado~fecha~ultima~ini_analisis~ini_screening~fin_screening~escalado~escalado_tipo~ticket~resultado
 *  (estado: A aprobado, F rechazado / match positivo, O abierto). */
function careDesdeQuery_(rows) {
  const out = {};
  rows.forEach((r) => {
    if (!r.care_hist) return;
    const lista = String(r.care_hist).split('|').filter(Boolean).map((t) => {
      // ultima = fin de Care (Fin carga docs; si no viene, la hora más tarde del análisis)
      const [est, fecha, ultima, ini, iniScr, finScr, esc, escTipo, ticket, resultado, finPdf, escScr, finDocs, iniDocs] = t.split('~');
      const fechas = [fecha, ultima, ini, iniScr, finScr, esc, finPdf, escScr, finDocs, iniDocs].filter(Boolean).sort();
      // escalado: Screening / Compliance -> Compliance · TDV / Partner -> Partner / TDV
      const tipos = String(escTipo || '').split(/,\s*/).filter(Boolean);
      const escNorm = Array.from(new Set(tipos.map((x) => (/tdv|partner/i.test(x) ? 'Partner / TDV' : 'Compliance')))).join(', ');
      return { fecha: fecha || '', ultima: ultima || '', ini_analisis: ini || '', fin_pdf: finPdf || '', ini_scr: iniScr || '', fin_scr: finScr || '',
        ini_docs: iniDocs || '', fin_docs: finDocs || '', esc_scr: escScr || '', escalado: esc || '', escalado_tipo: escNorm, ticket: ticket || '', resultado: resultado || '',
        estado: est === 'A' ? 'satisfactorio' : est === 'F' ? 'fallido' : '', primera: fechas[0] || '' };   // pj_care_site congelado: con resultado = cerrado (aunque falte Fin Carga Docs)
    });
    if (!lista.length) return;
    lista.sort((a, b) => ((a.fecha || a.ultima) < (b.fecha || b.ultima) ? -1 : 1));
    const ult = Object.assign({}, lista[lista.length - 1]);
    ult.n = lista.length; ult.hist = lista.filter((x) => x.estado && x.ultima);
    out[String(r.billing_id)] = ult;
  });
  return out;
}

/** Pasa los tiempos del sheet de Care a cada billing. Si el billing no está en el sheet, quedan las fechas de CareTrack (BigQuery). */
// Etapa del diagrama según el análisis de Care (si va más adelante que la de la query y todavía no hay magic link):
// fin de Care aprobado 12.5 / fallido 12 · inicio carga docs 11 · fin screening 10 · inicio screening 9 · fin PDF 8 · inicio análisis 7
function etapaCare_(r, c) {
  const et = c.estado === 'satisfactorio' ? 12.5 : c.estado === 'fallido' ? 12 : c.ini_docs ? 11 : c.fin_scr ? 10 : c.ini_scr ? 9 : c.fin_pdf ? 8 : c.ini_analisis ? 7 : null;
  const n = Number(r.etapa_num);
  if (et === null || n >= 13 || et <= n) return {};
  const nMax = Math.max(Number(r.etapa_num_max) || 0, et);
  return { etapa_num: et, etapa: ETAPAS[et], bloque: bloque_(et), etapa_num_max: nMax, etapa_max: ETAPAS[nMax], bloque_max: bloque_(nMax) };
}

function agregarCare_(rows, care, porBilling) {
  // tiempo de Care: inicio análisis (sheet de Care; si no, CareTrack) -> caso cerrado satisfactorio o fallido
  const dCare = (ini, r) => { const fin = r.fp_satisf || r.fp_fallido; if (!ini || !fin) return null; const d = (fechaMs_(fin) - fechaMs_(ini)) / 864e5; return d >= 0 ? Math.round(d * 1e9) / 1e9 : null; };
  return rows.map((r0) => {
    // copias viejas del caché sin fp_fallido / fp_satisf: se arman desde fp_cierre (+ fp_cierre_ok)
    const ok = Number(r0.fp_cierre_ok) === 1;
    const r = Object.assign({}, r0, {
      fp_satisf: r0.fp_satisf || (r0.fp_cierre && ok ? r0.fp_cierre : ''),
      fp_fallido: r0.fp_fallido || (r0.fp_cierre && !ok ? r0.fp_cierre : ''),
    });
    const c0 = care[porBilling ? String(r.billing_id) : String(r.rut || '').replace(/\D/g, '')];
    // análisis que vale para el billing: el aprobado / rechazado más próximo al magic link (el último antes del ML;
    // si no hay ninguno antes, el más cercano después). Sin ML: el último análisis del CUIT.
    let c = c0;
    if (c0 && c0.fuente === 'Hero Care' && c0.abierto) {
      c = c0;   // caso abierto en Hero (ON HOLD...): sigue en Care, no se toma un cierre viejo del historial
    } else if (c0 && c0.hist && c0.hist.length && r.fp_ml) {
      const ml = fechaMs_(r.fp_ml);
      const antes = c0.hist.filter((h) => fechaMs_(h.ultima) <= ml).sort((a, b) => fechaMs_(b.ultima) - fechaMs_(a.ultima));
      const cerca = antes.length ? antes[0] : c0.hist.slice().sort((a, b) => Math.abs(fechaMs_(a.ultima) - ml) - Math.abs(fechaMs_(b.ultima) - ml))[0];
      c = Object.assign({}, cerca, { n: c0.n, hist: c0.hist });
    } else if (c0 && !c0.estado && c0.hist && c0.hist.length) {
      // el último análisis está abierto (escalado): se muestra abierto, sin cierre
      c = c0;
    }
    if (!c) return Object.assign({}, r, { fp_analisis: r.fp_analisis_bq || '', fp_care_fuente: 'CareTrack', d_care: dCare(r.fp_analisis_bq, r), d_care_total: dCare(r.fp_envio, r) });
    const ini = c.ini_analisis || r.fp_analisis_bq || '';
    // cierre del caso desde el sheet: Aprobado -> satisfactorio, Rechazado -> fallido, a la última hora de la fila
    const cierre = c.estado && c.ultima ? (c.estado === 'satisfactorio' ? { fp_satisf: c.ultima, fp_fallido: '' } : { fp_fallido: c.ultima, fp_satisf: '' }) : {};
    // sin Fin Carga Docs el análisis sigue abierto: no hay fin de Care (aunque CareTrack o el resultado digan aprobado / rechazado)
    const abierto = !c.estado;
    const r2 = Object.assign({}, r, cierre, abierto ? { fp_satisf: '', fp_fallido: '', fp_cierre: '', fp_cierre_ok: 0 } : {});
    if (abierto && (Number(r.etapa_num) === 12 || Number(r.etapa_num) === 12.5)) {
      const et = c.ini_docs ? 11 : c.fin_scr ? 10 : c.ini_scr ? 9 : c.fin_pdf ? 8 : 7;   // vuelve al último paso de Care con fecha
      Object.assign(r2, { etapa_num: et, etapa: ETAPAS[et], bloque: bloque_(et) });
    }
    if (!r2.fp_caso && c.ini_analisis && c.primera) r2.fp_caso = c.primera;   // tiene inicio de análisis pero no caso creado: la primera fecha de la fila
    return Object.assign(r2, {
      cs_ticket: c.ticket, cs_resultado: c.resultado, cs_escalado_tipo: c.escalado_tipo, cs_analisis_n: c.n, fp_care_fuente: c.fuente === 'Hero Care' ? 'Hero Care' : 'Análisis de Care',
      cs_cr4: c.cr4 || '', cs_alarma: c.alarma || '', cs_last_status: c.last_status || '', cs_hero_abierto: c.fuente === 'Hero Care' && c.abierto ? 'SI' : '',   // last_status de Hero Care (ON HOLD, OPEN...)   // Hero Care: CR4 y caso cerrado con error (issue-hc, screening-ok, sin CR4)
      fp_analisis: ini,
      fp_fin_pdf: c.fin_pdf,
      fp_scr_ini: c.ini_scr || r.fp_scr_ini || '',
      fp_scr_fin: c.fin_scr || r.fp_scr_fin || '',
      fp_docs_ini: c.ini_docs, fp_docs_fin: c.fin_docs, fp_esc_scr: c.esc_scr || '',
      fp_escalado: c.escalado || r.fp_escalado || '',
      fp_fin_analisis: c.fecha,
      cs_cierre: c.estado ? c.ultima : '',
      ...etapaCare_(r2, c),
      // todos los cierres del CUIT (para Funnel por día: un rechazo cuenta el día que pasó aunque después se apruebe)
      cs_cierres: (c0.hist || []).map((h) => (h.estado === 'fallido' ? 'F' : 'A') + ',' + h.ultima + ',' + (h.ini_analisis || '')).join('|'),
      // tramo Finalización care -> ML del funnel de arriba: desde el cierre satisfactorio del sheet (si el ML es posterior)
      // fin de Care -> ML. Si el ML quedó registrado hasta 1 minuto ANTES del fin carga docs (relojes distintos), salió en el momento: 0
      d_fc_ml: (r2.fp_satisf && r2.fp_ml && fechaMs_(r2.fp_ml) >= fechaMs_(r2.fp_satisf) - 60000) ? Math.round(Math.max(0, fechaMs_(r2.fp_ml) - fechaMs_(r2.fp_satisf)) / 864e5 * 1e9) / 1e9 : r.d_fc_ml,
      d_care: dCare(ini, r2),                  // solo el análisis: inicio análisis -> cierre
      d_care_total: dCare(r2.fp_envio, r2),    // espera + análisis: enviado a Care -> cierre
    });
  });
}

/** Solapa "Casos a revisar" (sheet fuente): CUIT -> { error, envio (fecha de envío a Wibond), carga (fecha de carga) }.
 *  Solo la carga del día (la última Fecha de carga). Las columnas se buscan por encabezado. */
/** Contacto de Care para reintentar el onboarding (KYC no rechazado pero sin wallet): tabla contact_care_pending.
 *  Por CUIT (y por número de contrato, si viene): enviado = 'SI' si alguna fila tiene el mail de reintento enviado (true), si no 'NO'. */
function leerContactoCare_() {
  const filas = consultaX_('contacto_care');
  const out = { cuit: {}, contrato: {}, filas: filas.length };
  filas.forEach((r) => {
    const o = { enviado: /^(true|si|sí|1)$/i.test(txtBQ_(r.enviado)) ? 'SI' : 'NO', fecha: txtBQ_(r.fecha), ticket: txtBQ_(r.ticket), motivo: txtBQ_(r.motivo) };
    const pone = (m, k) => { if (!k) return; const p = m[k]; if (!p || (o.enviado === 'SI' && p.enviado !== 'SI')) m[k] = o; };   // si alguna fila dice enviado, queda SI
    pone(out.cuit, cuit_(r.cuit)); pone(out.contrato, txtBQ_(r.contrato));
  });
  return out;
}

/** Casos PENDING (error de Wibond) desde BigQuery: la solapa "Casos a revisar" cargada como tabla. Solo la carga del día
 *  (la última fecha de carga). Devuelve { cuit: { error, envio, carga } }. Si falla, se lee la solapa del sheet. */
function leerCasosRevisar_() {
  // casos PENDING (error de Wibond): bq_tablero, columnas cp_. Solo la carga del día (la última fecha de carga)
  const filas = consultaX_('casos');
  // fechas: 'dd/mm/aaaa' o 'aaaa-mm-dd' → 'aaaa-mm-dd'
  const iso = (t) => { t = txtBQ_(t); const m = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})/); return m ? m[3] + '-' + m[2].padStart(2, '0') + '-' + m[1].padStart(2, '0') : t.slice(0, 10); };
  const fs = filas.map((r) => ({ c: cuit_(r.cuit), carga: iso(r.carga), envio: iso(r.envio),
    error: [txtBQ_(r.categoria), txtBQ_(r.error)].filter(Boolean).join(' · ') })).filter((o) => o.c);
  const dia = fs.map((o) => o.carga).filter((d) => /^\d{4}-\d{2}-\d{2}$/.test(d)).sort().pop() || '';
  const out = {};
  fs.filter((o) => !dia || o.carga === dia).forEach((o) => { if (!out[o.c] || (o.envio || '') >= (out[o.c].envio || '')) out[o.c] = { error: o.error, envio: o.envio, carga: o.carga }; });
  leerCasosRevisar_.dia = dia;
  console.log('Casos PENDING: bq_tablero (cp_) · ' + Object.keys(out).length + ' CUITs de la carga del ' + dia);
  return out;
}


/** Equipo de cada billing (target semanal y equipos de Slack): BigQuery, sales_contacts.partner_equipo
 *  (el equipo más repetido entre los partners del billing). Si la tabla falla o viene vacía, la solapa billing del sheet de AMs. */
function leerEquipos_() {
  // equipo de cada billing: el más repetido entre sus partners (bq_tablero, sp_partners)
  const cnt = {};
  leerSalesContactsBQ_().forEach((r) => {
    const b = (txtBQ_(r.billing_id).match(/^\d+/) || [''])[0]; const e = txtBQ_(r.partner_equipo).toUpperCase();
    if (!b || !e) return;
    const x = cnt[b] || (cnt[b] = {}); x[e] = (x[e] || 0) + 1;
  });
  const m = {};
  Object.keys(cnt).forEach((b) => { const x = cnt[b]; m[b] = Object.keys(x).sort((p, q) => x[q] - x[p])[0]; });
  leerEquipos_.fuente = 'bq_tablero (sp_partners)';
  return m;
}


/** Estado de contacto del AM por billing: el mejor de sus partners, y cuántos partners hay en cada estado. */
function agregarAmStatus_(rows, am) {
  const orden = { CONFIRMADO: 4, CONTACTADO: 3, 'NO INTERESADO': 2, PENDING: 1 };
  const pb = {};
  am.forEach((a) => {
    const x = pb[a.billing_id] || (pb[a.billing_id] = { best: '', am: '', PENDING: 0, CONTACTADO: 0, CONFIRMADO: 0, 'NO INTERESADO': 0 });
    if (a.am && !x.am) x.am = a.am;
    x[a.status] = (x[a.status] || 0) + 1;
    if ((orden[a.status] || 0) > (orden[x.best] || 0)) x.best = a.status;
  });
  return rows.map((r) => {
    const x = pb[String(r.billing_id)];
    const amSheet = x ? { am_sheet: 1, am_competencia: x.am || r.am_competencia || '' } : { am_sheet: 0 };   // el AM sale del sheet de AMs (Base_waveX)
    return Object.assign({}, r, amSheet, x ? {
      am_status: x.best, am_p_pend: x.PENDING, am_p_cont: x.CONTACTADO, am_p_conf: x.CONFIRMADO, am_p_noint: x['NO INTERESADO'],
    } : { am_status: '', am_p_pend: 0, am_p_cont: 0, am_p_conf: 0, am_p_noint: 0 });
  });
}

// Estado de Sales por billing: el mejor de sus partners. Contactado = algún partner CONTACTADO o CONFIRMADO.
function agregarSales_(rows, ps) {
  const orden = { CONFIRMADO: 4, CONTACTADO: 3, 'NO INTERESADO': 2, PENDING: 1 };
  const porBilling = {};
  ps.forEach((p) => {
    const b = p.billing_id;
    if (!porBilling[b]) porBilling[b] = { best: '', ids: [] };
    const cur = porBilling[b];
    if ((orden[p.sales_status] || 0) > (orden[cur.best] || 0)) cur.best = p.sales_status;
    cur.ids.push(p.partner_id);
  });
  return rows.map((r) => {
    const s = porBilling[r.billing_id];
    if (!s) return r;
    const ids = new Set(String(r.partner_ids || '').split('|').filter(String));
    s.ids.forEach((i) => ids.add(i));
    return Object.assign({}, r, {
      sales_status: s.best,
      contacto_sales: orden[s.best] >= 3 ? 'SI' : 'NO',
      partner_ids: Array.from(ids).join('|'),
    });
  });
}

// ============================== SHEET DEL SITE ==============================
const SITE_PASOS = ['Inicio', 'Empresa (CUIT)', 'Representante', 'Documentos', 'Beneficiarios', 'Revisión', 'Enviada'];
const cuit_ = (v) => String(v === null || v === undefined ? '' : v).replace(/\D/g, '');

/**
 * Arma lo que usa la pestaña "Site web":
 *  - site_sesiones: 1 fila por sesión (paso más avanzado 0-6, días entre pasos, N° solicitud, enviada a Care, abandono).
 *  - site_errores: errores mostrados (ERROR_SHOWN) por paso, código y sesión.
 *  - cada sesión lleva su CUIT (vacío = no pasó el paso 1) para filtrar por wave en el tablero.
 *  - site_solicitudes: solicitudes del tablero.
 *  - porCuit: CUIT -> {case, paso} para la columna "Canal web" de la lista.
 */





/** Columna "Canal web" de la lista: Formulario, Site o Formulario + site. */
function agregarSite_(rows, porCuit) {
  return rows.map((r) => {
    // Si la query trae el canal (tablas del site en BigQuery), manda la query; si no, el Sheet del site
    const CQ = { FORM: 'Formulario', SITE: 'Site', AMBOS: 'Formulario + site' };
    const PASO_SES = { COMPANY: 'Empresa (CUIT)', PERSON: 'Representante', DOCUMENTS: 'Documentos', BENEFICIARIES: 'Beneficiarios', REVIEW: 'Revisión', SUBMITTED: 'Enviada' };
    if (CQ[r.canal_formulario]) {
      return Object.assign({}, r, { canal_web: CQ[r.canal_formulario], site_case: r.site_case_q || '', site_paso: PASO_SES[r.site_paso_q] || r.site_paso_q || '' });
    }
    const s = porCuit[cuit_(r.rut)];
    const form = Number(r.usa_formulario) === 1;
    const canal = form && s ? 'Formulario + site' : s ? 'Site' : form ? 'Formulario' : '';
    return Object.assign({}, r, { canal_web: canal, site_case: s ? s.case : '', site_paso: s ? s.paso : '' });
  });
}

// ============================== CACHE EN DRIVE ==============================
/** Para el aviso "Actualización disponible" del tablero: cuándo se actualizaron los datos (rápido, sin armar nada). */
function versionDatos() {
  return (PropertiesService.getScriptProperties().getProperty('DATOS_ACTUALIZADO') || '') + '|' + VERSION_CODIGO;
}

function guardarCache_(obj) {
  const props = PropertiesService.getScriptProperties();
  props.deleteProperty('PAYLOAD_TS');   // el tablero se rearma con los datos nuevos
  if (obj && obj.actualizado) props.setProperty('DATOS_ACTUALIZADO', obj.actualizado);
  const id = props.getProperty('CACHE_FILE_ID');
  const txt = JSON.stringify(obj);
  if (id) {
    try { DriveApp.getFileById(id).setContent(txt); return; } catch (e) { /* se borró: se crea de nuevo */ }
  }
  const file = DriveApp.createFile('cache_seguimiento_wallet_pj.json', txt, MimeType.PLAIN_TEXT);
  props.setProperty('CACHE_FILE_ID', file.getId());
}

function leerCache_() {
  const id = PropertiesService.getScriptProperties().getProperty('CACHE_FILE_ID');
  if (!id) return null;
  try { return JSON.parse(DriveApp.getFileById(id).getBlob().getDataAsString()); } catch (e) { return null; }
}






/** Mail de MKT del nuevo site (Braze, canvas 121126_PY_AR_PW_pj_newforms), por billing:
 *  { billing_id: [primer envío, primera apertura, última apertura] } en hora de Buenos Aires ('aaaa-mm-dd hh:mm:ss'). */
/** Estado de la cuenta HOY por billing, del stream de digital accounts (último estado de cada cuenta).
 *  ml = primera vez que la cuenta pasó a IN_PROCESS / OK (con el ML de onboarding la cuenta sale de PENDING). */

// Bulk setup que no se pueden pre-crear por otro error (no por mail duplicado)
const BULK_OTRO_ERROR = { '91473': 'tiene solo 1 partner online y es un COURIER_BUSINESS', '342519': 'tiene solo 1 partner online y es un DRINKS', '239413': 'tiene solo 1 partner online y es un COURIER_BUSINESS', '384565': 'tiene solo 1 partner online y es un DRINKS', '392565': 'duplica email con 90707 que es otro BULK SETUP' };

/** Wave de cada billing en dim_accounts (la última carga entre las waves de la lista) y si es persona jurídica (CUIT que empieza con 3). */
function leerDimWaves_() {
  const out = {};
  consultaX_('dim_waves').forEach((r) => { out[r.billing_id] = r.wave; });
  return out;
}

/** Billings con wallet creada según dm_digital_accounts.onboarding_live: alguna cuenta con account_status = 'OK'. Devuelve billing -> fecha de creación. */
function leerWalletsDA_() {
  // Wallet creada = alguna cuenta del billing con account_status = 'OK' en onboarding_live (se rearma cada hora de 9 a 18).
  // Fecha = account_created (evento OPERATION_ACCOUNT_CREATED del journal); si viene vacía, el último hito con fecha.
  const out = {};
  consultaX_('wallets_da').forEach((r) => { out[String(r.billing_id)] = r.creada || 'si'; });
  return out;
}

/** Pone / saca la wallet creada (paso 19) según onboarding_live (account_status OK). En la misma fila. */
function aplicarWalletDA_(r, creada) {
  const cod = (v) => parseInt(String(v || '0').slice(0, 2), 10) || 0;
  const c = cod(r.wallet_status);
  if (creada) {
    if (!r.fecha_19_wallet_creada) r.fecha_19_wallet_creada = creada !== 'si' ? creada : (r.fecha_18_onboarding_completed || '');
    if (c < 19) { r.wallet_status = '19 · Wallet creada'; r.paso_mas_avanzado = 19; return 'agregada'; }
    return 'ok';
  }
  if (c === 19 || r.fecha_19_wallet_creada) {
    r.fecha_19_wallet_creada = '';
    const pasos = [[18, 'fecha_18_onboarding_completed', 'Onboarding completed'], [17, 'fecha_17_kyc_completed', 'KYC completed'], [16, 'fecha_16_kyc_started', 'KYC started'], [15, 'fecha_15_onboarding_started', 'Onboarding started'], [14, 'fecha_14_magic_link', 'Magic Link enviado']];
    const p = pasos.find((x) => r[x[1]]);
    if (c === 19) {
      r.wallet_status = p ? (p[0] + ' · ' + p[2]) : '13 · Caso cerrado satisfactorio';
      if (cod(r.paso_mas_avanzado) >= 19 || Number(r.paso_mas_avanzado) >= 19) r.paso_mas_avanzado = p ? p[0] : 13;
    }
    return 'sacada';
  }
  return '';
}

/** Diagnóstico motivo (tu query de diagnóstico), para todos los billings del target y de las waves PJ de dim_accounts. */
/** Onboarding completed sin wallet: cuentas que ya tienen ONBOARDING_CHANGE_STATUS = onboarding_completed y no están OK,
 *  con el último evento de KYC/KYB (ONBOARDING_KYC_KYB_COMPLETED o ONBOARDING_KYC_KYB_UPDATED, recomendación de Ingeniería).
 *  COMPLETED sin dynamic_data = aprobado. Devuelve { billing_id: { onb_completed_at, kyc_estado, kyc_fecha, kyc_motivo, kyc_diag } }. */
function leerOnbSinWallet_() {
  const out = {};
  consultaX_('onb').forEach((r) => {
    if (!r.billing_id) return;
    const prev = out[String(r.billing_id)];
    if (prev && (prev.onb_completed_at || '') > (r.onb_completed_at || '')) return;   // más de una cuenta digital: la más reciente
    out[String(r.billing_id)] = { onb_completed_at: r.onb_completed_at || '', kyc_estado: r.kyc_estado || '', kyc_fecha: r.kyc_fecha || '',
      kyc_diag: r.kyc_diag || '', kyc_motivo: motivoKyc_(r) };
  });
  return out;
}

/** Texto legible del motivo a partir de kyc_dynamic_data: estado del KYC + los campos que explican el rechazo o la revisión. */
function motivoKyc_(r) {
  if (!r.kyc_estado) return 'Onboarding completed sin evento de KYC/KYB: revisar la emisión de la wallet';
  if (!/^(Rejected|ReviewNeeded)$/i.test(r.kyc_estado)) return 'KYC aprobado · pendiente de procesamiento: revisar la emisión de la wallet';
  const pref = /^Rejected$/i.test(r.kyc_estado) ? 'KYC rechazado' : 'KYC en revisión';
  const cod = r.kyc_error_code ? ' (' + r.kyc_error_code + ')' : '';
  r = Object.assign({}, r, { kyc_estado: r.kyc_estado });
  let o = r.kyc_data;
  try { o = JSON.parse(o); if (typeof o === 'string') o = JSON.parse(o); } catch (e) { /* queda como texto */ }
  const txt = (v) => (v === null || v === undefined ? '' : typeof v === 'object' ? (Array.isArray(v) ? v.map(txt).filter(Boolean).join(', ') : Object.keys(v).map((k) => k + ': ' + txt(v[k])).join(', ')) : String(v));
  let det = '';
  // lo más claro: los mensajes de error de cada paso (step_errors[].message), p. ej. "The numero de tramite in DNI ... do not match."
  const msgs = [];
  const busca = (x) => { if (!x || typeof x !== 'object') return; if (Array.isArray(x)) { x.forEach(busca); return; } Object.keys(x).forEach((k) => { if (/^message$/i.test(k) && typeof x[k] === 'string' && x[k].trim()) msgs.push(x[k].trim()); else busca(x[k]); }); };
  busca(o);
  if (!msgs.length && r.kyc_error_message) msgs.push(r.kyc_error_message);
  if (msgs.length) return pref + ': ' + Array.from(new Set(msgs)).join(' · ').slice(0, 400) + cod;
  if (o && typeof o === 'object') {
    const MOT = /reason|motivo|comment|label|reject|message|detail|observ|cause|error|note|check|result/i;
    const hall = [];
    const rec = (x, ruta) => {
      if (!x || typeof x !== 'object') return;
      Object.keys(x).forEach((k) => {
        const v = x[k]; const nom = ruta ? ruta + '.' + k : k;
        if (/^status$/i.test(k) && !ruta) return;
        if (MOT.test(k) && txt(v)) hall.push(k + ': ' + txt(v)); else if (v && typeof v === 'object') rec(v, nom);
      });
    };
    rec(o, '');
    det = hall.length ? hall.join(' · ') : Object.keys(o).filter((k) => !/^status$/i.test(k)).map((k) => k + ': ' + txt(o[k])).join(' · ');
  } else det = String(o || '');
  return pref + (det ? ': ' + det : '').slice(0, 400) + cod;
}

function leerDiagnostico_() {
  // Diagnóstico por billing con el Representante Legal (se carga en SF; cl_billing_2.legal_member, rol LEGAL_REPRESENTATIVE).
  // El tablero lo muestra solo cuando la cuenta está INCOMPLETE después de terminar Care (antes del magic link).
  const out = {};
  consultaX_('diag').forEach((r) => {
    out[String(r.billing_id)] = { diagnostico: r.diagnostico_motivo || '', rl_dni: r.rl_dni || '', rl_cuit: r.rl_cuit || '',
      rl_completo: r.rl_completo === true || r.rl_completo === 'true' ? 'SI' : 'NO', dni_cuit: dniCuit_(r.rl_dni, r.rl_cuit) };
  });
  return out;
}

/** ¿El CUIT/CUIL coincide con el DNI? Un CUIT es XX-DNI-X: los 8 dígitos del medio son el DNI (con ceros a la izquierda).
 *  Ej.: DNI 42663100 y CUIT 23-42663100-9 → SI. Devuelve 'SI', 'NO' o '' si falta alguno de los dos. */
function dniCuit_(dni, cuit) {
  const d = String(dni || '').replace(/\D/g, ''); const c = String(cuit || '').replace(/\D/g, '');
  if (!d || !c) return '';
  if (c.length !== 11) return 'NO';
  return c.slice(2, 10) === d.padStart(8, '0').slice(-8) ? 'SI' : 'NO';
}

/** Waves del target de cada billing (todas las cargas), con el mismo formato que el tablero: 'wave X (v2)' -> 'wave x'. */
function leerWavesTarget_() {
  const out = {};
  consultaX_('waves_target')
    .forEach((r) => { out[String(r.billing_id)] = Array.from(new Set(String(r.waves || '').split('|').map(limpiarWave_).filter(Boolean))).join('|'); });
  return out;
}

/** Grand total por wave: COUNT(DISTINCT billing_id) en dim_accounts (cualquier carga), como la query de dim_accounts.
 *  BULK_SETUP solo persona jurídica (CUIT que empieza con 3). Nombres como el tablero: WAVE_X_PJ -> wave x, BULK_SETUP -> bulk_setup. */
/** Total de wallets creadas de persona jurídica (CUIT que empieza con 3) por flow de digital_account, de TODOS los flows:
 *  también NEWBIE, NEWBIE_WINBACK, WAVE_6_PJ... que no están en el universo del tablero. Wallet creada = OK en onboarding_live. */
/** Wallets PJ por flow para la tarjeta Total wallets creadas. Si el caché de billings no las trae
 *  (Code.gs viejo o falló la query en la última corrida), las cuenta en el momento y las guarda 1 hora. */
function walletsPjFlowSeguro_(cache) {
  const v = cache && cache.wallets_pj_flow;
  if (v && Object.keys(v).length) return v;
  const cs = CacheService.getScriptCache();
  try { const g = cs.get('wallets_pj_flow'); if (g) return JSON.parse(g); } catch (e) { /* sin caché */ }
  try {
    const out = leerWalletsPjPorFlow_();
    if (Object.keys(out).length) { cs.put('wallets_pj_flow', JSON.stringify(out), 3600); if (cache) cache.wallets_pj_flow = out; }
    return out;
  } catch (e) { console.warn('Wallets PJ por flow (en el momento): ' + e.message); return null; }
}

function leerWalletsPjPorFlow_() {
  const out = {};
  consultaX_('wallets_flow').forEach((r) => { if (r.flow) out[r.flow] = Number(r.n || 0); });
  console.log('Wallets PJ por flow (todos): ' + JSON.stringify(out));
  return out;
}

function leerGrandTotal_() {
  const out = {}; const ok = {};
  consultaX_('grand_total').forEach((r) => {
    const sin = String(r.wave).replace(/_PJ$/i, '');
    const w = /^WAVE_/i.test(sin) ? sin.replace(/_/g, ' ').toLowerCase() : sin.toLowerCase();
    out[w] = (out[w] || 0) + Number(r.n || 0);
    ok[w] = (ok[w] || 0) + Number(r.ok || 0);
  });
  leerGrandTotal_.creadas = ok;   // wallets creadas por wave (account_status = 'OK' en esa wave), como tu query
  return out;
}

/** Cuenta en el universo: wave de la lista que no es de salida; en BULK_SETUP además Jurídica. */
function dimCuenta_(w) {
  return !!w;   // leerDimWaves_ ya trae solo los que cuentan
}

/** Activo = cuenta en el universo de dim_accounts. Su wave pasa a ser la de dim_accounts.
 *  La wave del target queda en wave_target (para la base inicial). */
// Waves iniciales que mandan por el target: el billing se queda en esa wave aunque en dim_accounts figure en otra
// (ej.: wave 1 con la wallet creada que en dim_accounts pasó a WAVE_6_PJ sigue siendo wave 1)
const WAVES_POR_TARGET = [];   // ninguna: todas las waves (también wave 1 y 2) salen de dim_accounts

function aplicarDimAccounts_(r0, dim) {
  const r = r0;   // se cambia la misma fila (copiar miles de filas de 100 columnas se queda sin memoria)
  r.wave_target = r0.wave_seguimiento || '';
  if (WAVES_POR_TARGET.indexOf(limpiarWave_(r0.wave_seguimiento)) >= 0) { r.en_dim_pj = 1; return r; }   // wave y estado como en el target
  const d = dim[String(r0.billing_id)];
  r.en_dim_pj = dimCuenta_(d) ? 1 : 0;
  if (r.en_dim_pj) {
    const sin = d.replace(/_PJ$/i, '');
    r.wave_seguimiento = /^WAVE_/i.test(sin) ? sin.replace(/_/g, ' ').toLowerCase() : sin.toLowerCase();
    r.estado = 'activo';
  } else {
    r.estado = 'inactivo';   // no está en dim_accounts con una wave de la lista (o bulk_setup no Jurídica, o wave de salida): no cuenta
  }
  const b = String(r0.billing_id);
  if (BULK_OTRO_ERROR[b]) r.bulk_error = BULK_OTRO_ERROR[b];
  return r;
}

function leerEstadoCuenta_() {
  const out = {};
  consultaX_('estado_cuenta').forEach((r) => { out[String(r.billing_id)] = { est: String(r.account_status || ''), ml: r.ml_ts || '' }; });
  return out;
}

/** Pone el estado del stream en la fila. Si la cuenta está en proceso / OK, ya tiene ML de onboarding:
 *  si la fila no lo trae, se pone (fecha = primera vez en proceso / OK) y el billing pasa al paso 14 (ML enviado). */
function ponerEstadoCuenta_(r0, e) {
  const r = r0; r.account_status_hoy = e.est;   // en la misma fila (sin copiar)
  if (!/\b(IN_PROCESS|IN_PROGRESS|OK)\b/.test(e.est)) return r;
  if (r.fecha_14_magic_link) return r;
  r.fecha_14_magic_link = e.ml || r.fecha_ml_invitacion_site || Utilities.formatDate(new Date(), CONFIG.TZ, 'yyyy-MM-dd HH:mm:ss');
  r._ml_stream = 1;
  const cod = (v) => parseInt(String(v || '0').slice(0, 2), 10) || 0;
  if (cod(r.wallet_status) < 14) r.wallet_status = '14 · Magic Link enviado';
  if (!(Number(r.paso_mas_avanzado) >= 14)) r.paso_mas_avanzado = 14;
  return r;
}

function leerMailSite_() {
  // Comunicaciones de MKT del nuevo site desde el 12/11 (la query de MKT): mails de Braze (newform / wave_x / pj)
  // y Appcues en el Vendor Portal (wave_x / newform / wallet_pj / wave_pj). Por billing:
  //   envio = primer contacto (mail entregado o flow visto) · apertura = primera vez que lo vio (abrió el mail, clic o flow visto)
  const out = {};
  consultaX_('mail_site').forEach((r) => { out[String(r.billing_id)] = [r.envio || '', r.apertura || '', r.ultima_apertura || '', r.dias || '']; });
  return out;
}

/** Pasa el mail del site a las filas del tablero (contacto MKT del site y si lo abrió). Devuelve cuántas filas cruzaron. */
function agregarMailSite_(rows, mail) {
  let n = 0;
  (rows || []).forEach((r) => {
    const m = mail && mail[String(r.billing_id)];
    if (!m) return;
    n++;
    if (m[0] && (!r.fp_mkt_site || m[0] < r.fp_mkt_site)) r.fp_mkt_site = m[0];
    r.site_mkt_env = 1;
    if (m[1]) r.site_mkt_abr = 1;
    r.site_mkt_ultima_apertura = m[2] || '';
    r.mkt_contactos = m[3] || m[0] || '';   // cada día con comunicación de MKT (primer contacto del día)
  });
  return n;
}

/** Diagnóstico de un billing: correr a mano desde el editor (cambiar el número).
 *  Dice si la solapa bq_tablero trae la columna no_elegible, qué valor tiene para el billing y cómo quedó en el tablero. */
const BILLING_A_REVISAR = '105010';
function diagnosticoBilling() {
  const id = String(BILLING_A_REVISAR);
  const ss = SpreadsheetApp.openById(CONFIG.FUENTE_SHEET_ID || PropertiesService.getScriptProperties().getProperty('FUENTE_SHEET_ID'));
  const sh = ss.getSheetByName('bq_tablero');
  if (!sh) { console.log('No existe la solapa bq_tablero'); return; }
  const head = sh.getRange(1, 1, 1, sh.getLastColumn()).getValues()[0].map((h) => String(h).trim());
  const col = head.indexOf('no_elegible');
  console.log('bq_tablero: ' + (sh.getLastRow() - 1) + ' filas · ' + head.length + ' columnas · columna no_elegible: ' + (col >= 0 ? 'SÍ (columna ' + (col + 1) + ')' : 'NO ESTÁ → pegar la query nueva o agregar la columna al extract'));
  const fila = leerTablaSheet_(ss, 'bq_tablero').find((r) => String(r.billing_id) === id);
  if (!fila) { console.log('El billing ' + id + ' no está en bq_tablero'); return; }
  console.log('En el sheet: no_elegible = ' + JSON.stringify(fila.no_elegible) + ' · wave = ' + fila.wave_seguimiento + ' · estado = ' + fila.estado);
  const t = contratosTablero_().find((r) => String(r.billing_id) === id);
  console.log(t ? 'En el tablero: elegibilidad = ' + t.elegibilidad + ' · estado = ' + t.estado + ' · wave = ' + t.wave : 'El billing no está en el tablero (cache)');
}
