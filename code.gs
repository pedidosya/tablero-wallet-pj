/**
 * Seguimiento Wallet PJ — Apps Script (Code.gs)
 *
 *  - Billings: salen de BigQuery (QUERY_BILLINGS, al final de este archivo). Corre 1 vez al día a las 7 am
 *    y el resultado queda en un archivo de Drive (cache), así el tablero abre rápido.
 *  - Contacto de Sales: sheet wallet_pj_contacto_sales, se lee en vivo cada vez que se abre el tablero.
 *  - Site web: sheet wallet_pj_seguimiento_site (eventos, tablero y sesiones), también en vivo.
 *
 * Puesta en marcha (solo la primera vez):
 *  1. Servicios → + → BigQuery API.
 *  2. Ejecutar actualizarBillings (pide permisos de BigQuery, Sheets y Drive).
 *  3. Ejecutar probarTablero: el registro dice cuánto tarda y cuánto pesa.
 *  4. Ejecutar crearActivadorDiario.
 *  5. Implementar → aplicación web (ejecutar como "Yo", acceso solo usuarios del dominio).
 *     Cada vez que cambies Index.html: Gestionar implementaciones → editar → Nueva versión.
 */

// ============================== CONFIGURACIÓN ==============================
const CONFIG = {
  TZ: 'America/Argentina/Buenos_Aires',
  BQ_PROJECT: 'peya-fraud-and-fintech',

  // Sheet de Sales (wallet_pj_contacto_sales): YA NO SE USA, el contacto sale del sheet de AMs (AM_GID, columna BF)
  SALES_SHEET_ID: '1P3AbbnFm3_fr6S3HcnszQFynxoaPczJkKVSF8KfxLwk',
  SALES_TAB: 'partners',
  SALES_STATUS_COLUMNA: 'AH',          // PENDING / CONTACTADO / CONFIRMADO / NO INTERESADO
  // Encabezados que se buscan (el primero que exista). partner_id y billing_id son obligatorios.
  SALES_COLS: {
    partner_id: ['partner_id'],
    billing_id: ['billing_id'],
    partner_name: ['partner_name'],
    partner_am: ['partner_account_owner', 'account_owner'],
    partner_equipo: ['partner_equipo'],
    partner_provincia: ['partner_provincia'],
    sales_comentario: ['Comentario', 'comentario'],
    tarea_cerrada: ['Cerrada?', 'cerrada'],
  },

  // Sheet del site (wallet_pj_seguimiento_site). Si las pestañas tienen otro nombre, cambialos acá;
  // si no las encuentra por nombre, las busca por sus encabezados.
  SITE: {
    SHEET_ID: '1xsBzFRk_UcR4JUMMP1fCw6-h3GiUEGeHvtIU2JMLj8k',
    TAB_EVENTOS: 'eventos',
    TAB_TABLERO: 'tablero',
    TAB_SESIONES: 'sesiones',
    SOLO_PRODUCCION: true,             // solo producción: descarta los eventos con environment = TEST
  },

  // Sheet de control: copia el resultado crudo de la query. Mientras diga ID-..., no copia nada.
  // Sheet fuente del tablero: a las 7 am la query se vuelca acá y el tablero se arma desde este sheet.
  // Vacío = se crea solo la primera vez que corre actualizarBillings (el link queda en el registro y en el tablero).
  FUENTE_SHEET_ID: '1ws0XdAIfZwegEJ0yqu09Jmp-Wlo2w3kMSFxS4LV7DQI',
  // Solapa del sheet fuente con la query del tablero (conectada a BigQuery, con extract). Si no existe, se usa QUERY_BILLINGS.
  FUENTE_TAB_QUERY: 'Extract 1',
  // true = el tablero corre la query de este Code.gs (QUERY_BILLINGS) directo en BigQuery y no lee Extract 1.
  // Volver a false cuando la query de Extract 1 esté actualizada.
  USAR_QUERY_GS: true,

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
    TABLERO_URL: '',         // link de la app web del tablero (para el pie del mensaje)
    DIAS: ['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY'],   // días en que se postea (lunes a viernes)
    HORA: 9,                 // hora (Argentina); después de la actualización de las 7 am
  },

  // Tiempos de Care: sheet del análisis de Care (una fila por análisis; se cruza con el billing por CUIT)
  CARE_SHEET_ID: '1TFMQjr-7N2N5U12soD2w3Vx2QwSJgk1dQjejDMHubmY',
  CARE_TAB: 'historial',

  // Sheet de asignación de AMs (Wave X)
  AM_SHEET_ID: '1-YplvtR0BBG5LWTk2Busbf2KOhDvDfq9cIgUSUS5_lw',
  // Seguimiento de AMs de Wave X (por partner): solapa y columnas (letras)
  // Es el ÚNICO sheet de contacto: lo actualizan en el día. De acá salen el estado de contacto de Sales y el de los AMs.
  AM_GID: 45372425,          // solapa por gid (la del link); si no la encuentra, usa AM_TAB por nombre
  AM_TAB: 'Base_waveX',
  AM_COLS: { billing_id: 'A', partner_id: 'B', status: 'BF' },   // status (columna BF): PENDING / CONTACTADO / CONFIRMADO / NO INTERESADO
  // Equipo de cada billing para el target semanal (sheet de AMs, solapa billing, columna BE "equipo")
  EQUIPO_TAB: 'billing',
  EQUIPO_COL: 'BE',
  EQUIPO_COL_BILLING: '',   // vacío = se busca el encabezado billing_id (si no está, columna A)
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
    ['peya-datamarts-pro.dm_digital_accounts.onboarding_live', 'Hitos finales del onboarding: magic link, inicio y fin de KYC, onboarding completado.', 'Se rearma completa (TRUNCATE + INSERT) desde dim_accounts, el stream de la cuenta y el journal de actividad.', 'Cada hora, de 9 a 18 h', '5. Data Warehouse core y modelos de BI (Airflow)'],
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

/** Lo llama el tablero al abrir. Para que cargue rápido:
 *  - La respuesta ya está armada (la rearma un activador cada 10 min y actualizarBillings): la visita no espera nada.
 *  - Viaja comprimida (gzip, ~10 veces más chica) y se guarda en CacheService (más rápido que leer Drive).
 *  - Solo si tiene más de PAYLOAD_MAX minutos (el activador no corrió) se rearma en la visita.
 *  crudo = true: sin comprimir (navegadores viejos sin DecompressionStream). */
const VERSION_CODIGO = '2026-11-20g';   // si cambia el código, la respuesta guardada no sirve y se rearma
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

/** Fuerza a rearmar la respuesta del tablero en la próxima visita (después de actualizar datos). */
function invalidarPayload_() { PropertiesService.getScriptProperties().deleteProperty('PAYLOAD_TS'); }

function armarPayload_() {
  const cache = leerCache_();
  if (!cache) throw new Error('Todavía no hay datos de billing: ejecutá actualizarBillings una vez desde el editor de Apps Script.');
  const ps = leerSales_();
  let site = { site_sesiones: [], site_errores: [], site_solicitudes: [], porCuit: {} };
  let siteFuente = 'Sheet (respaldo)';
  if (cache.site) { site = cache.site; siteFuente = 'BigQuery'; }   // producción: tablas del site en BigQuery (se actualizan con los billings)
  else { try { site = leerSite_(); } catch (e) { console.warn('No se pudo leer el sheet del site: ' + e.message); } }
  // Si el cache es de antes de agregar los AMs, se leen de BigQuery (tabla chica) para no esperar a la próxima actualización
  if (cache.rows.length && !cache.rows.some((r) => r.am_competencia)) {   // la query no trajo los AMs (ej.: query vieja en el sheet)
    try { agregarAm_(cache.rows); } catch (e) { console.warn('No se pudieron leer los AMs: ' + e.message); }
  }
  let contratos = agregarSite_(agregarSales_(cache.rows, ps), site.porCuit);
  let amError = '';
  // equipo para el target semanal (sheet de AMs, solapa billing)
  let equipoError = '';
  let equipoInfo = null;
  try {
    const eq = leerEquipos_();
    contratos = contratos.map((r) => (eq[String(r.billing_id)] ? Object.assign({}, r, { equipo_target: eq[String(r.billing_id)] }) : r));
    const enTab = new Set(contratos.map((r) => String(r.billing_id)));
    const ids = Object.keys(eq);
    const fuera = ids.filter((b) => !enTab.has(b));
    const porEq = {}; fuera.forEach((b) => { porEq[eq[b]] = (porEq[eq[b]] || 0) + 1; });
    equipoInfo = { billings: ids.length, fuera: fuera.length, fuera_por_equipo: porEq };
  }
  catch (e) { equipoError = e.message; console.warn('No se pudo leer el equipo: ' + e.message); }
  // tiempos de Care: query pj_care_site (columna care_hist, por billing); si la query de Extract 1 no la trae, el sheet de Care (por CUIT)
  let careError = ''; let careInfo = null;
  try {
    const desdeQuery = contratos.some((r) => r.care_hist);
    const care = desdeQuery ? careDesdeQuery_(contratos) : leerCareSheet_();
    contratos = agregarCare_(contratos, care, desdeQuery);
    careInfo = { fuente: desdeQuery ? 'query pj_care_site' : 'sheet de Care', cuits: Object.keys(care).length,
      cruzados: contratos.filter((r) => r.fp_care_fuente === 'Análisis de Care').length,
      sin_cuit: desdeQuery ? 0 : contratos.filter((r) => !String(r.rut || '').replace(/\D/g, '')).length, billings: contratos.length,
      aprobados: Object.values(care).filter((c) => c.estado === 'satisfactorio').length, rechazados: Object.values(care).filter((c) => c.estado === 'fallido').length,
      cierres_tablero: contratos.filter((r) => r.fp_satisf || r.fp_fallido).length,
      ultimo_cierre: Object.values(care).map((c) => (c.estado ? c.ultima : '')).filter(Boolean).sort().pop() || '' };
  } catch (e) { careError = e.message; console.warn('No se pudo leer el análisis de Care: ' + e.message); contratos = agregarCare_(contratos, {}); }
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
    care_error: careError, care_info: careInfo,
    base_inicial: (cache && cache.base_inicial) || null,
    sin_crear: (cache && cache.sin_crear) || null,   // en el target pero no en dim_accounts, por wave
    grand_total: (cache && cache.grand_total) || null,
    creadas_dim: (cache && cache.creadas_dim) || null,   // wallets creadas por wave en dim_accounts (account_status OK)   // grand total por wave, contado directo en dim_accounts   // base inicial por wave, contada directo del target
    mail_site_dias: (() => { const o = {}; Object.values((cache && cache.mail_site) || {}).forEach((m) => { String(m[3] || m[0] || '').split('|').filter(Boolean).forEach((x) => { const d = x.slice(0, 10); o[d] = (o[d] || 0) + 1; }); }); return o; })(),
    fuente_url: cache.fuente_url || '', fuente_error: cache.fuente_error || '',
  });
}

/** Arma el tablero desde el sheet fuente. Activador diario.
 *  1) Si el sheet tiene la solapa de la query (CONFIG.FUENTE_TAB_QUERY, conectada a BigQuery), la actualiza y la lee.
 *     Si no, corre la query del Code.gs (QUERY_BILLINGS) y la vuelca a la solapa billings.
 *  2) Site y diccionario se vuelcan al sheet; target_semanal se crea una vez y no se pisa.
 *  3) El tablero se arma con lo que quedó en el sheet. */
function actualizarBillings() {
  const cache = { actualizado: Utilities.formatDate(new Date(), CONFIG.TZ, 'd/M/yy HH:mm') };
  let ss = null;
  try { ss = fuenteSS_(); } catch (e) { cache.fuente_error = e.message; console.warn('No se pudo abrir el sheet fuente: ' + e.message); }

  let filas = null;
  if (ss && !CONFIG.USAR_QUERY_GS) {
    try { filas = leerQuerySheet_(ss); if (filas) cache.query_fuente = 'sheet: ' + CONFIG.FUENTE_TAB_QUERY; }
    catch (e) { cache.fuente_error = 'No se pudo actualizar la solapa "' + CONFIG.FUENTE_TAB_QUERY + '": ' + e.message; console.warn(cache.fuente_error); filas = null; }
  }
  // la solapa tiene que traer las columnas que usa el tablero; si no, se usa la query del Code.gs
  if (filas && filas.length) {
    const faltan = ['billing_id', 'wallet_status', 'paso_mas_avanzado', 'wave_seguimiento', 'estado', 'fecha_19_wallet_creada'].filter((c) => !(c in filas[0]));
    if (faltan.length) {
      cache.fuente_error = 'La solapa "' + CONFIG.FUENTE_TAB_QUERY + '" no tiene las columnas del tablero (' + faltan.join(', ') + '): se usó la query del Code.gs.';
      console.warn(cache.fuente_error); filas = null;
    }
  }
  const usaQueryGs = !filas || !filas.length;
  if (usaQueryGs) { filas = correrQuery_(QUERY_BILLINGS); cache.query_fuente = 'Code.gs (QUERY_BILLINGS)'; }

  let siteRaw = null;
  try { siteRaw = leerSiteBQRaw_(); } catch (e) { cache.site_error = e.message; console.warn('No se pudo leer el site de BigQuery (se usa el Sheet): ' + e.message); }
  try { cache.diccionario = leerDiccionario_(cache.actualizado); } catch (e) { console.warn('No se pudo armar el diccionario: ' + e.message); }

  let site = siteRaw;
  if (ss) {
    try {
      if (usaQueryGs) { escribirFuente_(ss, 'billings', filas, filas.tipos); }
      if (siteRaw) {
        escribirFuente_(ss, 'site_eventos', siteRaw.ev);
        escribirFuente_(ss, 'site_solicitudes', siteRaw.tb);
        escribirFuente_(ss, 'site_sesiones', siteRaw.se);
      }
      if (cache.diccionario) escribirFuente_(ss, 'diccionario', cache.diccionario);
      asegurarTarget_(ss);
      escribirLeeme_(ss, cache.actualizado, cache.query_fuente);
      SpreadsheetApp.flush();
      if (usaQueryGs) filas = leerFuente_(ss, 'billings');
      if (siteRaw) site = { ev: leerFuente_(ss, 'site_eventos'), tb: leerFuente_(ss, 'site_solicitudes'), se: leerFuente_(ss, 'site_sesiones') };
      cache.fuente_url = ss.getUrl();
    } catch (e) {
      cache.fuente_error = (cache.fuente_error ? cache.fuente_error + ' · ' : '') + e.message;
      site = siteRaw;
      console.warn('No se pudo escribir el sheet fuente: ' + e.message);
    }
  }
  // estado de la cuenta HOY directo del stream (no depende de que la query de Extract 1 lo traiga)
  try {
    const est = leerEstadoCuenta_();
    let n = 0, nMl = 0;
    filas = filas.map((r) => { const e = est[String(r.billing_id)]; if (!e) return r; n++; const x = ponerEstadoCuenta_(r, e); if (x._ml_stream) nMl++; return x; });
    cache.estado_cuenta = { billings_stream: Object.keys(est).length, cruzados: n, ml_por_stream: nMl };
    console.log('Estado de la cuenta (stream): ' + Object.keys(est).length + ' billings · ' + n + ' en el tablero · ' + nMl + ' con ML agregado por estar en proceso / OK');
  } catch (e) { cache.estado_cuenta_error = e.message; console.warn('No se pudo leer el estado de la cuenta del stream: ' + e.message); }
  // Wallet creada = alguna cuenta del billing en digital_account tiene status = 'OK' (no alcanza con tener fecha de creación)
  try {
    const da = leerWalletsDA_();
    let nOk = 0, nSac = 0, nAgr = 0;
    filas.forEach((r) => { const x = aplicarWalletDA_(r, da[String(r.billing_id)]); if (x === 'ok') nOk++; else if (x === 'sacada') nSac++; else if (x === 'agregada') { nOk++; nAgr++; } });
    cache.wallets_da = { ok: nOk, agregadas: nAgr, sacadas: nSac };
    console.log('Wallets creadas (digital_account status OK): ' + nOk + ' en el tablero · ' + nAgr + ' agregadas · ' + nSac + ' sacadas (tenían fecha de creación pero la cuenta no está OK)');
  } catch (e) { cache.wallets_da_error = e.message; console.warn('No se pudo leer el status de digital_account: ' + e.message); }
  // Diagnóstico motivo por billing (estado de la cuenta, magic link, contacto Owner/UBO en Salesforce, motivo de no creación)
  try {
    const dg = leerDiagnostico_();
    let nD = 0; filas.forEach((r) => { const v = dg[String(r.billing_id)]; if (v) { r.diagnostico = v; nD++; } });
    console.log('Diagnóstico motivo: ' + nD + ' billings');
  } catch (e) { console.warn('No se pudo armar el diagnóstico motivo: ' + e.message); }
  // Universo de HOY = dim_accounts (waves PJ de la lista; BULK_SETUP solo rut_type Jurídica). La base inicial sigue siendo la del target.
  try {
    const dim = leerDimWaves_();
    try {   // control: qué valores tiene flow (la wave) en digital_account
      const fl = correrQuery_('SELECT UPPER(TRIM(wave)) AS flow, COUNT(DISTINCT billing_id) AS billings, COUNT(DISTINCT IF(account_status = \'OK\', billing_id, NULL)) AS ok FROM ' + DA_SRC + ' GROUP BY 1 ORDER BY 2 DESC');
      console.log('digital_account por flow (billings · OK): ' + fl.map((r) => r.flow + ' ' + r.billings + ' · ' + r.ok).join(' | '));
    } catch (e) { console.warn('No se pudieron contar los flows de digital_account: ' + e.message); }
    try {
      cache.grand_total = leerGrandTotal_(); cache.creadas_dim = leerGrandTotal_.creadas || null;
      console.log('Base inicial / grand total (digital_account, flow): ' + JSON.stringify(cache.grand_total));
      console.log('Wallets creadas por wave (digital_account status OK): ' + JSON.stringify(cache.creadas_dim));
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
    cache.base_inicial = cache.grand_total ? Object.assign({}, cache.grand_total) : baseCnt;   // base inicial = dim_accounts (ya no el target)
    // sin pre-crear = en el target pero no en dim_accounts (no vienen en la query): por wave, separando los de "otro error"
    cache.sin_crear = {};
    Object.keys(fueraQuery).forEach((w) => { const l = fueraQuery[w]; const otro = l.filter((b) => BULK_OTRO_ERROR[b]).length; cache.sin_crear[w] = { otro: otro, resto: l.length - otro }; });
    console.log('Base del target (solo referencia, ya no es la base inicial): ' + JSON.stringify(baseCnt));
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
  // si la query (por ejemplo la del sheet) no trae el AM, se completa con tracker_pj_AM_competencia
  if (cache.rows.length && !cache.rows.some((r) => r.am_competencia)) {
    try { agregarAm_(cache.rows); console.log('AMs completados desde tracker_pj_AM_competencia'); } catch (e) { console.warn('No se pudieron leer los AMs: ' + e.message); }
  }
  if (site) { cache.site = procesarSite_(site.ev, site.tb, site.se); cache.site_fuente = 'BigQuery'; }
  // mail de MKT del nuevo site: directo de Braze (no depende de que la query de Extract 1 esté actualizada)
  try {
    cache.mail_site = leerMailSite_();
    const n = agregarMailSite_(cache.rows, cache.mail_site);
    console.log('Comunicaciones de MKT del site (Braze + Appcues): ' + Object.keys(cache.mail_site).length + ' billings · ' + n + ' están en el tablero');
    const ayer = Utilities.formatDate(new Date(Date.now() - 864e5), CONFIG.TZ, 'yyyy-MM-dd');
    const enTab = {}; (cache.rows || []).forEach((r) => { enTab[String(r.billing_id)] = 1; });
    const conAyer = Object.keys(cache.mail_site).filter((b) => String(cache.mail_site[b][3] || '').indexOf(ayer) >= 0);
    console.log('MKT ' + ayer + ': ' + conAyer.length + ' billings con comunicación · ' + conAyer.filter((b) => enTab[b]).length + ' están en el tablero');
  } catch (e) { console.warn('No se pudo leer el mail del site desde Braze: ' + e.message); }
  guardarCache_(cache);
  try { refrescarPayload(); } catch (e) { console.warn('No se pudo rearmar la respuesta del tablero: ' + e.message); }   // la próxima visita ya la encuentra armada
  console.log('actualizarBillings OK · ' + cache.rows.length + ' billings · query: ' + cache.query_fuente + (cache.fuente_url ? ' · fuente: ' + cache.fuente_url : ''));
  return cache;
}

/** Lee la query del tablero desde el sheet fuente (solapa conectada a BigQuery / extract).
 *  Devuelve null si la solapa no existe, para que se use la query del Code.gs. */
function leerQuerySheet_(ss) {
  const nombre = CONFIG.FUENTE_TAB_QUERY;
  if (!nombre) return null;
  const sh = ss.getSheetByName(nombre);
  if (!sh) { console.warn('No existe la solapa "' + nombre + '" en el sheet fuente: se usa la query del Code.gs.'); return null; }
  const aTexto = (v) => {
    if (v === '' || v === null || v === undefined) return null;
    if (v instanceof Date) {
      const hhmmss = Utilities.formatDate(v, CONFIG.TZ, 'HH:mm:ss');
      return Utilities.formatDate(v, CONFIG.TZ, 'yyyy-MM-dd') + (hhmmss === '00:00:00' ? '' : 'T' + hhmmss);
    }
    return v;
  };
  if (sh.getType() === SpreadsheetApp.SheetType.DATASOURCE) {
    // solapa conectada a BigQuery: se actualiza la query y se leen todas las columnas del extract
    SpreadsheetApp.enableBigQueryExecution();
    const ds = sh.asDataSourceSheet();
    ds.refreshData();
    ds.waitForCompletion(540);
    const cols = ds.getColumns().map((c) => c.getDataSourceColumn().getName());
    const vals = cols.map((c) => ds.getSheetValues(c));
    const n = vals.length ? vals[0].length : 0;
    const out = [];
    for (let i = 0; i < n; i++) { const o = {}; cols.forEach((c, j) => { o[c] = aTexto(vals[j][i]); }); out.push(o); }
    console.log('Query del sheet ("' + nombre + '"): ' + out.length + ' filas · ' + cols.length + ' columnas');
    return out;
  }
  // solapa común (por ejemplo, la query pegada como valores): encabezados en la fila 1
  if (sh.getLastRow() < 2) return [];
  const v = sh.getDataRange().getValues();
  const head = v[0].map(String);
  return v.slice(1).filter((r) => r.some((x) => x !== '')).map((r) => { const o = {}; head.forEach((h, j) => { o[h] = aTexto(r[j]); }); return o; });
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

/** Lee una solapa del sheet fuente como objetos; con los tipos de _tipos devuelve números y verdadero/falso como la query. */
function leerFuente_(ss, nombre) {
  const sh = ss.getSheetByName(nombre);
  if (!sh || sh.getLastRow() < 2) return [];
  const vals = sh.getRange(1, 1, sh.getLastRow(), sh.getLastColumn()).getDisplayValues();
  const head = vals[0];
  const tipos = {};
  const t = ss.getSheetByName('_tipos');
  if (t && t.getLastRow() > 1) t.getRange(2, 1, t.getLastRow() - 1, 3).getValues().forEach((x) => { if (x[0] === nombre) tipos[x[1]] = x[2]; });
  const NUM = ['INTEGER', 'INT64', 'FLOAT', 'FLOAT64', 'NUMERIC', 'BIGNUMERIC'];
  const conv = (v, tipo) => {
    if (v === '') return null;
    if (NUM.includes(tipo)) return Number(v);
    if (tipo === 'BOOLEAN' || tipo === 'BOOL') return String(v).toLowerCase() === 'true';
    return v;
  };
  return vals.slice(1).map((r) => { const o = {}; head.forEach((h, i) => { o[h] = conv(r[i], tipos[h]); }); return o; });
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
    const equipos = v[0].slice(3).map(String).filter((e) => e.trim());
    const periodos = v.slice(1).filter((r) => String(r[0]).trim()).map((r) => [String(r[0]), iso(r[1]), iso(r[2]), equipos.map((_, i) => Number(r[3 + i]) || 0)]);
    return { wave: base.wave, equipos: equipos, periodos: periodos, fuente: 'sheet', url: ss.getUrl() + '#gid=' + sh.getSheetId() };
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
    ['De dónde sale la query', queryFuente || ''],
    [CONFIG.FUENTE_TAB_QUERY || 'query tablero', 'Query del tablero conectada a BigQuery (1 fila por billing). La actualiza el tablero todos los días a las 7 am.'],
    ['billings', 'Solo si la solapa de la query no existe: resultado de la query del Code.gs. Se reemplaza todos los días a las 7 am.'],
    ['site_eventos / site_solicitudes / site_sesiones', 'Datos del site web de BigQuery (pj_events, pj_tablero, pj_sesiones). Se reemplazan en cada actualización.'],
    ['diccionario', 'De qué tablas sale cada dato, frecuencia y última actualización. Se reemplaza en cada actualización.'],
    ['target_semanal', 'Target semanal por equipo (Wave X). EDITABLE: no se pisa y el tablero lo lee en vivo.'],
    ['_tipos (oculta)', 'Tipo de cada columna de la query, para leer bien números y verdadero/falso.'],
    ['', ''],
    ['Importante', 'Salvo target_semanal, no edites las solapas: se reemplazan en la próxima actualización.'],
  ];
  sh.getRange(1, 1, d.length, 2).setValues(d);
  sh.getRange(1, 1).setFontWeight('bold').setFontSize(13);
  sh.getRange(4, 1, 1, 2).setFontWeight('bold');
  sh.setColumnWidth(1, 320);
  sh.setColumnWidth(2, 640);
}

/** AM asignado (tracker_pj_AM_competencia) para un cache que todavía no lo trae. */
function agregarAm_(rows) {
  const am = correrQuery_(
    'SELECT CAST(billing_id AS STRING) AS billing_id, partner_account_owner, account_competencia, am_email, ' +
    "FORMAT_DATETIME('%Y-%m-%d %H:%M', DATETIME(_ingestedAt)) AS am_fecha " +
    'FROM `peya-datamarts-pro.dm_digital_accounts.tracker_pj_AM_competencia` ' +
    "WHERE billing_id IS NOT NULL AND NULLIF(TRIM(partner_account_owner), '') IS NOT NULL " +
    'QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_id AS STRING) ORDER BY _ingestedAt DESC) = 1');
  const m = {}; am.forEach((a) => { m[String(a.billing_id)] = a; });
  rows.forEach((r) => {
    const a = m[String(r.billing_id)];
    r.am = a ? a.partner_account_owner || '' : ''; r.am_competencia = a ? a.account_competencia || '' : '';
    r.am_email = a ? a.am_email || '' : ''; r.am_fecha = a ? a.am_fecha || '' : '';
  });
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
  const out = [{ tipo: 'Tablero', dominio: 'Tablero', fuente: 'Este tablero (query de billings)', uso: 'Corre todas las tablas y guarda el resultado', alimenta: 'Apps Script (actualizarBillings) → archivo de cache en Drive', frecuencia: 'Diaria · 7 am', ultima: actualizado, filas: '' }];
  CONFIG.DICCIONARIO.forEach(([t, uso, ali, frec, dom]) => out.push({ tipo: 'BigQuery', dominio: dom || '', fuente: t, uso: uso, alimenta: ali, frecuencia: frec, ultima: 'se completa al correr actualizarBillings', filas: '' }));
  const idF = CONFIG.FUENTE_SHEET_ID || PropertiesService.getScriptProperties().getProperty('FUENTE_SHEET_ID');
  if (idF) out.push({ tipo: 'Sheet', dominio: '6. Sheets que lee el tablero', fuente: 'Sheet fuente del tablero', uso: 'Resultado de la query, site, diccionario y target semanal: el tablero se arma desde acá', alimenta: 'Apps Script (actualizarBillings) a las 7 am', frecuencia: 'Diaria · 7 am (target_semanal en vivo)', ultima: actualizado, filas: '' });
  CONFIG.DICCIONARIO_SHEETS.forEach(([nombre, id, uso, frec]) => out.push({ tipo: 'Sheet', dominio: '6. Sheets que lee el tablero', fuente: nombre, uso: uso, alimenta: 'Google Sheets', frecuencia: frec, ultima: 'se completa al correr actualizarBillings', filas: '' }));
  return out;
}

/** Diccionario de datos: tabla, para qué se usa, frecuencia y última actualización. */
function leerDiccionario_(actualizado) {
  const fmt = (d) => (d ? Utilities.formatDate(d, CONFIG.TZ, 'd/M/yy HH:mm') : '');
  // última modificación de cada tabla, por dataset (__TABLES__); si no hay permiso queda "sin acceso"
  const porDataset = {};
  CONFIG.DICCIONARIO.forEach(([t]) => { const [pr, ds, tb] = t.split('.'); (porDataset[pr + '.' + ds] = porDataset[pr + '.' + ds] || []).push(tb); });
  const ult = {};
  Object.keys(porDataset).forEach((k) => {
    try {
      const safeK = String(k).replace(/[^a-zA-Z0-9_.-]/g, '');
      const safeTables = (porDataset[k] || []).map((t) => "'" + String(t).replace(/[^a-zA-Z0-9_]/g, '') + "'").join(', ');
      const rows = correrQuery_('SELECT table_id, last_modified_time, row_count FROM `' + safeK + '.__TABLES__` WHERE table_id IN (' + safeTables + ')');
      rows.forEach((r) => { ult[safeK + '.' + r.table_id] = { ts: new Date(Number(r.last_modified_time)), filas: r.row_count }; });
    } catch (e) { (porDataset[k] || []).forEach((t) => { ult[k + '.' + t] = { error: 'sin acceso' }; }); }
  });
  const out = [{ tipo: 'Tablero', dominio: 'Tablero', fuente: 'Este tablero (query de billings)', uso: 'Corre todas las tablas y guarda el resultado', alimenta: 'Apps Script (actualizarBillings) → archivo de cache en Drive', frecuencia: 'Diaria · 7 am', ultima: actualizado, filas: '' }];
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
    .filter((t) => ['actualizarBillings', 'refrescarDatosDiarios', 'enviarResumenSlack', 'refrescarPayload'].includes(t.getHandlerFunction()))
    .forEach((t) => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('actualizarBillings').timeBased().everyDays(1).atHour(7)
    .inTimezone(CONFIG.TZ).create();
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
function enviarResumenSlack() {
  const msg = armarResumenSlack_();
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
    console.log('PREVIEW (no se postea' + (hooks.length ? '' : ': falta el webhook') + '):\n\n' + msg);
    return msg;
  }
  hooks.forEach((u) => {
    const r = UrlFetchApp.fetch(u, { method: 'post', contentType: 'application/json', payload: JSON.stringify({ text: msg }), muteHttpExceptions: true });
    if (r.getResponseCode() !== 200) throw new Error('Error de Slack (' + r.getResponseCode() + '): ' + r.getContentText());
  });
  console.log('Resumen posteado en ' + hooks.length + ' canal(es).');
  return msg;
}

/** Texto del resumen (formato mrkdwn de Slack). Usa los mismos datos que el tablero. */
function armarResumenSlack_() {
  const cache = leerCache_();
  if (!cache) throw new Error('Todavía no hay datos: corré actualizarBillings.');
  let rows = cache.rows;
  // mismos agregados que el tablero: equipo (sheet de AMs, solapa billing) y contacto del AM (Base_waveX)
  let eq = {}; try { eq = leerEquipos_(); } catch (e) { console.warn('Equipo: ' + e.message); }
  try { rows = agregarAmStatus_(rows, leerAmStatus_()); } catch (e) { console.warn('AMs: ' + e.message); }
  const cfg = leerTargetSemanal_();
  const n = (x) => Number(x || 0).toLocaleString('es-AR');
  const pct = (a, b) => (b ? Math.round((a / b) * 100) : 0) + '%';
  const fd = (s) => s.slice(8, 10) + '/' + s.slice(5, 7);
  const hoyS = Utilities.formatDate(new Date(), CONFIG.TZ, 'yyyy-MM-dd');
  const dias = (a, b) => Math.round((new Date(b + 'T00:00:00') - new Date(a + 'T00:00:00')) / 86400000) + 1;

  // Universo: billings de la solapa billing (con su equipo); si no se pudo leer, la wave del target
  const conEq = Object.keys(eq).length > 0;
  const todos = conEq ? rows.filter((r) => eq[String(r.billing_id)]) : rows.filter((r) => limpiarWave_(r.wave_seguimiento) === cfg.wave || r.wave === cfg.wave);
  const equipoDe = (r) => String(eq[String(r.billing_id)] || r.partner_equipo || '').trim().toUpperCase();
  const act = todos.filter((r) => r.estado !== 'inactivo');
  const creada = (r) => Number(r.wallet_creada) === 1;
  const creadas = act.filter(creada);
  const pend = act.filter((r) => !creada(r));

  // Dónde están los pendientes (igual que el tablero con los pasos 04 y 05 ocultos)
  const lugar = (r) => {
    const e = Number(r.etapa_num);
    if (e <= 2 || (e === 4 && !r.site_estado)) return 'Contacto';
    if (e <= 6) return 'Flujo web';
    if (e <= 12.5) return 'Care track';
    return 'Magic link / KYC';
  };
  const donde = {}; pend.forEach((r) => { const k = lugar(r); donde[k] = (donde[k] || 0) + 1; });
  const noEnv = pend.filter((r) => Number(r.etapa_num) === 5).length;

  // Target semanal: período actual y el anterior (cerrado)
  const per = cfg.periodos.map(([nombre, desde, hasta, tg]) => {
    const w = act.filter((r) => creada(r) && r.fecha_wallet && r.fecha_wallet >= desde && r.fecha_wallet <= hasta);
    const real = cfg.equipos.map((e) => w.filter((r) => equipoDe(r) === e.toUpperCase()).length);
    const estado = hoyS < desde ? 'futuro' : hoyS > hasta ? 'pasado' : 'actual';
    const frac = estado === 'futuro' ? 0 : estado === 'pasado' ? 1 : dias(desde, hoyS) / dias(desde, hasta);
    return { nombre, desde, hasta, tg, real, tot: w.length, tgTot: tg.reduce((a, b) => a + b, 0), estado, frac };
  });
  const actual = per.find((p) => p.estado === 'actual');
  const previo = per.filter((p) => p.estado === 'pasado').pop();
  const semaforo = (real, esp) => (!esp ? '⚪' : real / esp >= 1 ? '🟢' : real / esp >= 0.8 ? '🟡' : '🔴');

  const L = [];
  L.push(':bar_chart: *Wallet PJ · cómo venimos* — ' + Utilities.formatDate(new Date(), CONFIG.TZ, 'dd/MM'));
  L.push('');
  L.push(':white_check_mark: *Wallets creadas: ' + n(creadas.length) + ' / ' + n(todos.length) + ' (' + pct(creadas.length, todos.length) + ')*' +
    ' · faltan ' + n(pend.length) + (todos.length - act.length ? ' · ' + n(todos.length - act.length) + ' inactivos' : ''));
  cfg.equipos.forEach((e, i) => {
    const tgE = per.reduce((a, p) => a + p.tg[i], 0);
    const cE = creadas.filter((r) => equipoDe(r) === e.toUpperCase()).length;
    L.push('   • ' + e + ': ' + n(cE) + ' / ' + n(tgE) + ' (' + pct(cE, tgE) + ' del target)');
  });
  if (previo) {
    L.push('');
    L.push(':calendar: *' + previo.nombre + ' (' + fd(previo.desde) + ' al ' + fd(previo.hasta) + ')*: ' + semaforo(previo.tot, previo.tgTot) + ' ' + n(previo.tot) + ' / ' + n(previo.tgTot) + ' (' + pct(previo.tot, previo.tgTot) + ')');
    cfg.equipos.forEach((e, i) => L.push('   • ' + e + ': ' + semaforo(previo.real[i], previo.tg[i]) + ' ' + n(previo.real[i]) + ' / ' + n(previo.tg[i])));
  }
  if (actual) {
    const esp = actual.tgTot * actual.frac;
    L.push('');
    L.push(':dart: *' + actual.nombre + ' en curso (' + fd(actual.desde) + ' al ' + fd(actual.hasta) + ')*: ' + semaforo(actual.tot, esp) + ' ' + n(actual.tot) + ' / ' + n(actual.tgTot) + ' · esperado a hoy ' + n(Math.round(esp)));
    cfg.equipos.forEach((e, i) => L.push('   • ' + e + ': ' + semaforo(actual.real[i], actual.tg[i] * actual.frac) + ' ' + n(actual.real[i]) + ' / ' + n(actual.tg[i])));
  }
  L.push('');
  L.push(':hourglass_flowing_sand: *Dónde están los pendientes*: ' + ['Contacto', 'Flujo web', 'Care track', 'Magic link / KYC'].map((k) => k + ' ' + n(donde[k] || 0)).join(' · '));
  if (noEnv) L.push('   :warning: ' + n(noEnv) + ' completaron el formulario OK y no se enviaron a Care (a revisar)');
  const pc = (k) => todos.reduce((a, r) => a + (Number(r[k]) || 0), 0);
  const pTot = pc('am_p_pend') + pc('am_p_cont') + pc('am_p_conf') + pc('am_p_noint');
  if (pTot) {
    L.push('');
    L.push(':busts_in_silhouette: *Contacto de AMs (partners)*: ' + pct(pTot - pc('am_p_pend'), pTot) + ' contactados · Confirmado ' + n(pc('am_p_conf')) + ' · Contactado ' + n(pc('am_p_cont')) + ' · No interesado ' + n(pc('am_p_noint')) + ' · Pending ' + n(pc('am_p_pend')));
  }
  L.push('');
  const links = [];
  if (CONFIG.SLACK.TABLERO_URL) links.push('<' + CONFIG.SLACK.TABLERO_URL + '|Tablero>');
  if (cache.fuente_url) links.push('<' + cache.fuente_url + '|Sheet fuente>');
  L.push(':link: ' + (links.length ? links.join(' · ') + ' · ' : '') + 'datos al ' + cache.actualizado);
  return L.join('\n');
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
function correrQuery_(sql) {
  let res = BigQuery.Jobs.query({ query: sql, useLegacySql: false, timeoutMs: 600000 }, CONFIG.BQ_PROJECT);
  const jobId = res.jobReference.jobId;
  const loc = res.jobReference.location;
  while (!res.jobComplete) {
    Utilities.sleep(3000);
    res = BigQuery.Jobs.getQueryResults(CONFIG.BQ_PROJECT, jobId, { location: loc, timeoutMs: 60000 });
  }
  const fields = res.schema.fields;
  const out = [];
  out.tipos = {}; fields.forEach((f) => { out.tipos[f.name] = f.type; });   // para volver a leer los tipos desde el sheet
  const add = (r) => (r.rows || []).forEach((row) => {
    const o = {};
    row.f.forEach((c, i) => { o[fields[i].name] = valor_(c.v, fields[i].type); });
    out.push(o);
  });
  add(res);
  let token = res.pageToken;
  while (token) {
    const page = BigQuery.Jobs.getQueryResults(CONFIG.BQ_PROJECT, jobId, { location: loc, pageToken: token, maxResults: 10000 });
    add(page);
    token = page.pageToken;
  }
  return out;
}

function valor_(v, type) {
  if (v === null || v === undefined) return null;
  if (type === 'TIMESTAMP') return Utilities.formatDate(new Date(Number(v) * 1000), CONFIG.TZ, "yyyy-MM-dd'T'HH:mm:ss");
  if (type === 'BOOLEAN' || type === 'BOOL') return v === 'true';
  if (['INTEGER', 'INT64', 'FLOAT', 'FLOAT64', 'NUMERIC', 'BIGNUMERIC'].includes(type)) return Number(v);
  return v;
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
  10: 10,                      // Escalado a Compliance (solo los casos que interviene Compliance)
  11: 11,                      // Screening finalizado
  12: 12,                      // Caso cerrado fallido
  13: 12.5,                    // Caso cerrado satisfactorio
  14: 13, 15: 13,              // Magic link enviado (onboarding started cuenta como ML)
  16: 14, 17: 15, 18: 16,      // KYC started, KYC completed, onboarding completed
  19: 17,                      // Wallet creada
};
const ETAPAS = {
  0: '00 · No contactado MKT', 1: '01 · Contactado MKT', 2: '02 · Abrió comunicación', 3: '03 · Site: comenzó, sin enviar',
  4: '04 · Último estadio del flujo (con errores)', 5: '05 · Completado OK (sin errores)', 6: '06 · Enviado a Care',
  // Care track (análisis de Care del site, pj_care_site): inicio análisis -> fin PDF -> inicio screening -> fin screening -> fin de Care (aprobado / fallido)
  7: '07 · Inicio análisis', 8: '08 · Fin PDF', 9: '09 · Inicio screening', 10: '10 · Escalado a Compliance',
  11: '11 · Fin screening', 12: '12 · Fin de Care · fallido', 12.5: '12 · Fin de Care · aprobado',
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
    fp_inicio: c(ini),                                                                                   // inició el formulario o el site
    fp_envio: c(f('site_fecha_enviada_care') || f('site_fecha_envio') || f('fecha_06_derivado_partner_care')),   // enviado / derivado a Care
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
    // query nueva: la cuenta hoy en INCOMPLETE = el ML es la invitación al site
    if (!/\bINCOMPLETE\b/.test(String(r0.account_status_hoy || ''))) return r0;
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
  if (cod(r0.wallet_status) === 14) r.wallet_status = String(prev).padStart(2, '0') + ' (ML de invitación al site)';
  if (Number(r0.paso_mas_avanzado) === 14) r.paso_mas_avanzado = prev;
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
  const ids = String(r.partner_ids || r.partner_id || '').split(',').map((s) => s.trim()).filter(String);
  return {
    billing_id: String(r.billing_id), rut: r.rut ? String(r.rut) : '', razon_social: r.razon_social || '',
    wave: wave, wave_dim_account: r.Wave || '', estado: r.estado || '', grupo: grupo_(wave),
    diagnostico: r.diagnostico || '',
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
/** Lee una pestaña como lista de objetos {encabezado: valor}. Fechas como texto. */
function leerTab_(sheetId, tab) {
  const sh = typeof tab === 'string' ? SpreadsheetApp.openById(sheetId).getSheetByName(tab) : tab;
  if (!sh) throw new Error('No existe la pestaña "' + tab + '"');
  const vals = sh.getDataRange().getValues();
  if (!vals.length) return [];
  const head = vals.shift().map((h) => String(h).trim());
  return vals.filter((v) => v.some((x) => x !== '' && x !== null)).map((v) => {
    const o = {};
    head.forEach((h, i) => { o[h] = celda_(v[i]); });
    return o;
  });
}

function celda_(x) {
  if (x instanceof Date) return Utilities.formatDate(x, CONFIG.TZ, 'yyyy-MM-dd HH:mm:ss');
  if (typeof x === 'number') return Number.isInteger(x) ? String(x) : String(x);
  return x === null || x === undefined ? '' : String(x).trim();
}

/** Busca una pestaña por nombre; si no está, la primera cuyos encabezados incluyan todos los de `pista`. */
function buscarTab_(ss, nombre, pista) {
  const sh = ss.getSheetByName(nombre);
  if (sh) return sh;
  const t = ss.getSheets().find((s) => {
    if (s.getLastRow() < 1 || s.getLastColumn() < 1) return false;
    const head = s.getRange(1, 1, 1, s.getLastColumn()).getValues()[0].map((h) => String(h).trim());
    return pista.every((p) => head.includes(p));
  });
  if (!t) throw new Error('No encuentro la pestaña "' + nombre + '" (ni una con columnas ' + pista.join(', ') + ')');
  return t;
}

// ============================== SHEET DE SALES ==============================
function colIndex_(letra) {
  let n = 0;
  String(letra).toUpperCase().split('').forEach((c) => { n = n * 26 + (c.charCodeAt(0) - 64); });
  return n - 1;
}

function leerSales_() {
  // Estado de contacto: sale del mismo sheet que actualizan en el día (sheet de AMs, solapa del gid, columna BF)
  const sh = hojaContacto_();
  if (!sh) throw new Error('No encuentro la solapa de contacto (gid ' + CONFIG.AM_GID + ' / ' + CONFIG.AM_TAB + ') en el sheet de AMs');
  const vals = sh.getDataRange().getDisplayValues();
  const head = vals.shift().map((h) => String(h).trim());
  const c = CONFIG.AM_COLS;
  const idx = { partner_id: colIndex_(c.partner_id), billing_id: colIndex_(c.billing_id) };
  for (const k in CONFIG.SALES_COLS) {
    if (k === 'partner_id' || k === 'billing_id') continue;
    idx[k] = -1;
    CONFIG.SALES_COLS[k].some((name) => { const i = head.indexOf(name); if (i >= 0) idx[k] = i; return i >= 0; });
  }
  if (idx.partner_am < 0 && CONFIG.AM_COL_NOMBRE) idx.partner_am = colIndex_(CONFIG.AM_COL_NOMBRE);
  const iStatus = colIndex_(c.status);
  const norm = (s) => {
    const t = String(s || '').trim().toUpperCase();
    if (!t) return 'PENDING';
    if (t.indexOf('CONFIRM') === 0) return 'CONFIRMADO';
    if (t.indexOf('CONTACT') === 0) return 'CONTACTADO';
    if (t.indexOf('NO INTER') === 0) return 'NO INTERESADO';
    if (t.indexOf('PEND') === 0) return 'PENDING';
    return t;
  };
  return vals.filter((v) => v[idx.partner_id]).map((v) => {
    const o = {};
    for (const k in idx) o[k] = idx[k] >= 0 ? String(v[idx[k]] || '').trim() : '';
    o.sales_status = norm(v[iStatus]);
    return o;
  });
}

/** Seguimiento de AMs de Wave X: estado de contacto por partner (sheet de AMs, solapa Base_waveX). Se lee en vivo. */
/** Solapa de contacto (sheet de AMs): por gid y, si no, por nombre. */
function hojaContacto_() {
  const ss = SpreadsheetApp.openById(CONFIG.AM_SHEET_ID);
  return (CONFIG.AM_GID && ss.getSheets().find((s) => s.getSheetId() === CONFIG.AM_GID)) || ss.getSheetByName(CONFIG.AM_TAB);
}

function leerAmStatus_() {
  const sh = hojaContacto_();
  if (!sh) throw new Error('No existe la pestaña "' + CONFIG.AM_TAB + '" en el sheet de AMs');
  const c = CONFIG.AM_COLS;
  const iB = colIndex_(c.billing_id); const iP = colIndex_(c.partner_id); const iS = colIndex_(c.status);
  const n = sh.getLastRow() - 1;
  if (n < 1) return [];
  // columna del AM: por letra (CONFIG.AM_COL_NOMBRE) o por encabezado
  let iA = CONFIG.AM_COL_NOMBRE ? colIndex_(CONFIG.AM_COL_NOMBRE) : -1;
  if (iA < 0) {
    const head = sh.getRange(1, 1, 1, sh.getLastColumn()).getDisplayValues()[0].map((h) => String(h).trim().toLowerCase());
    CONFIG.AM_COL_NOMBRE_ENCABEZADOS.some((h) => { const i = head.indexOf(h); if (i >= 0) iA = i; return i >= 0; });
  }
  const vals = sh.getRange(2, 1, n, Math.max(iB, iP, iS, iA) + 1).getDisplayValues();
  const norm = (s) => {
    const t = String(s || '').trim().toUpperCase();
    if (!t) return 'PENDING';
    if (t.indexOf('CONFIRM') === 0) return 'CONFIRMADO';
    if (t.indexOf('CONTACT') === 0) return 'CONTACTADO';
    if (t.indexOf('NO INTER') === 0) return 'NO INTERESADO';
    if (t.indexOf('PEND') === 0) return 'PENDING';
    return t;
  };
  const out = vals.filter((v) => String(v[iB]).trim()).map((v) => ({ billing_id: String(v[iB]).trim(), partner_id: String(v[iP]).trim(), status: norm(v[iS]), am: iA >= 0 ? String(v[iA]).trim() : '' }));
  out.colAm = iA;
  return out;
}

/** Sheet de análisis de Care: CUIT -> último análisis con sus fechas ('aaaa-mm-dd hh:mm'). Se lee en vivo. */
function leerCareSheet_() {
  const ss = SpreadsheetApp.openById(CONFIG.CARE_SHEET_ID);
  const sh = (CONFIG.CARE_TAB && (ss.getSheetByName(CONFIG.CARE_TAB) || ss.getSheets().find((x) => x.getName().trim().toLowerCase() === CONFIG.CARE_TAB.toLowerCase()))) || null;
  if (!sh) throw new Error('No existe la pestaña "' + CONFIG.CARE_TAB + '" en el sheet de Care');
  const nF = sh.getLastRow(); const nC = sh.getLastColumn();
  if (nF < 2) return {};
  const vals = sh.getRange(1, 1, nF, nC).getValues();
  const sinAcento = (t) => String(t || '').trim().toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/\s+/g, ' ');
  const head = vals[0].map(sinAcento);
  const col = (...nombres) => { for (const n of nombres) { const i = head.indexOf(sinAcento(n)); if (i >= 0) return i; } for (const n of nombres) { const i = head.findIndex((h) => h.indexOf(sinAcento(n)) === 0); if (i >= 0) return i; } return -1; };
  const C = {
    fecha: col('Fecha y Hora'), ticket: col('Ticket ID'), cuit: col('CUIT Validado (ARCA)', 'CUIT'), resultado: col('Resultado Global'),
    ini_analisis: col('Inicio Análisis'), fin_pdf: col('Fin PDF'), ini_scr: col('Inicio Screening'), fin_scr: col('Fin Screening'),
    ini_docs: col('Inicio Carga Docs'), fin_docs: col('Fin Carga Docs'),
    esc_scr: col('Escalado Screening'), esc_comp: col('Escalado Compliance'), esc_tdv: col('Escalado TDV'), esc_partner: col('Escalado Partner'),
  };
  if (C.cuit < 0) throw new Error('No encontré la columna "CUIT Validado (ARCA)" en el sheet de Care');
  // fechas: Date del sheet, o texto 'm/d/aaaa hh:mm:ss' (Fecha y Hora) o 'dd/mm/aaaa, hh:mm:ss' (CareTrack).
  // El orden día/mes se detecta por columna: si algún valor tiene el 1er número > 12 es d/m; si el 2do > 12 es m/d.
  const ordenCol = {};
  const ordenDe = (ci) => {
    if (ci < 0) return 'dm';
    if (ordenCol[ci]) return ordenCol[ci];
    let dm = 0; let md = 0;
    for (let k = 1; k < vals.length; k++) {
      const m = String(vals[k][ci] instanceof Date ? '' : vals[k][ci] || '').trim().match(/^(\d{1,2})\/(\d{1,2})\/\d{2,4}/);
      if (!m) continue;
      if (+m[1] > 12) dm++; else if (+m[2] > 12) md++;
    }
    return (ordenCol[ci] = md > dm ? 'md' : 'dm');
  };
  // candidatos de una fecha: 1 si no hay duda; 2 si es 'a/b/aaaa' con a y b <= 12 (puede ser d/m o m/d)
  const fmt = (y, mes, d, h, mi) => y + '-' + String(mes).padStart(2, '0') + '-' + String(d).padStart(2, '0') + ' ' + String(h || 0).padStart(2, '0') + ':' + (mi || '00');
  const candidatos = (v, ci) => {
    if (v instanceof Date && !isNaN(v)) return [Utilities.formatDate(v, CONFIG.TZ, 'yyyy-MM-dd HH:mm')];
    const t = String(v || '').trim(); if (!t) return [];
    let m = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{2,4})(?:[ ,T]+(\d{1,2}):(\d{2}))?/);
    if (m) {
      const y = m[3].length === 2 ? '20' + m[3] : m[3]; const a = +m[1]; const b = +m[2];
      const dm = (b >= 1 && b <= 12 && a >= 1 && a <= 31) ? fmt(y, b, a, m[4], m[5]) : null;   // a = día
      const md = (a >= 1 && a <= 12 && b >= 1 && b <= 31) ? fmt(y, a, b, m[4], m[5]) : null;   // a = mes
      if (dm && md && dm !== md) return ordenDe(ci) === 'md' ? [md, dm] : [dm, md];
      return [dm || md].filter(Boolean);
    }
    m = t.match(/^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2}))?/);
    return m ? [fmt(m[1], +m[2], +m[3], m[4], m[5])] : [];
  };
  const ahora = Utilities.formatDate(new Date(Date.now() + 864e5), CONFIG.TZ, 'yyyy-MM-dd HH:mm');
  // fecha de una celda: si es ambigua, la que queda más cerca de las otras fechas (sin duda) de la misma fila; si no hay, la que no es futura
  const fechaFila = (v) => {
    const cs = {};
    Object.keys(C).forEach((k) => { if (C[k] >= 0 && !['ticket', 'cuit', 'resultado'].includes(k)) cs[k] = candidatos(v[C[k]], C[k]); });
    const refs = Object.values(cs).filter((x) => x.length === 1).map((x) => fechaMs_(x[0])).filter((x) => !isNaN(x));
    const out = {};
    Object.entries(cs).forEach(([k, x]) => {
      if (x.length < 2) { out[k] = x[0] || ''; return; }
      if (refs.length) { out[k] = x.slice().sort((p, q) => Math.min(...refs.map((r) => Math.abs(fechaMs_(p) - r))) - Math.min(...refs.map((r) => Math.abs(fechaMs_(q) - r))))[0]; return; }
      out[k] = x.find((c) => c <= ahora) || x[0];
    });
    return out;
  };
  const g = (v, i) => (i >= 0 ? v[i] : '');
  const out = {};
  vals.slice(1).forEach((v) => {
    const cuit = String(g(v, C.cuit)).replace(/\D/g, ''); if (!cuit) return;
    const F = fechaFila(v);
    const esc = [['esc_scr', 'Screening'], ['esc_comp', 'Compliance'], ['esc_tdv', 'TDV'], ['esc_partner', 'Partner']]
      .map(([k, n]) => [F[k] || '', n, String(g(v, C[k]) || '').trim()]);
    const escFechas = esc.filter((e) => e[0]).sort((a, b) => (a[0] < b[0] ? -1 : 1));
    const r = {
      fecha: (F.fecha || ''), ticket: String(g(v, C.ticket) || '').trim(), resultado: String(g(v, C.resultado) || '').trim(),
      ini_analisis: (F.ini_analisis || ''), fin_pdf: (F.fin_pdf || ''), ini_scr: (F.ini_scr || ''), fin_scr: (F.fin_scr || ''),
      ini_docs: (F.ini_docs || ''), fin_docs: (F.fin_docs || ''),
      escalado: escFechas.length ? escFechas[0][0] : '',
      ultima: '',
      estado: '',
      escalado_tipo: esc.filter((e) => e[0] || (e[2] && !/^(no|false|0|-)$/i.test(e[2]))).map((e) => e[1]).join(', '),
    };
    // última hora de la fila (la más tarde de todas sus fechas) = hora de cierre; Resultado Global dice si fue aprobado o rechazado
    const fechasFila = [r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.fin_docs].concat(esc.map((e) => e[0])).filter(Boolean).sort();
    r.ultima = fechasFila.length ? fechasFila[fechasFila.length - 1] : '';
    r.primera = fechasFila.length ? fechasFila[0] : '';   // primera hora de la fila: caso creado si no viene de CareTrack
    const res = r.resultado.toLowerCase();
    // APROBADO / APROBADO_CON_OBS = satisfactorio · RECHAZADO / Match positivo = fallido · escalados o vacío = caso abierto (sin cierre)
    r.estado = /^aprob/.test(res) ? 'satisfactorio' : res.trim() ? 'fallido' : '';   // escalados (TDV, Compliance...) también cuentan como fallido
    const prev = out[cuit];
    r.n = (prev ? prev.n : 0) + 1;
    const hist = (prev ? prev.hist : []).concat(r.estado && r.ultima ? [r] : []);   // todos los análisis cerrados (aprobado / rechazado) del CUIT
    if (!prev || (r.fecha || '') >= (prev.fecha || '')) { r.hist = hist; out[cuit] = r; } else { prev.n = r.n; prev.hist = hist; }   // el último análisis del CUIT
  });
  return out;
}

/** Análisis de Care desde la query (columna care_hist de pj_care_site): billing -> último análisis + historial de cierres.
 *  care_hist = análisis separados por '|', cada uno: estado~fecha~ultima~ini_analisis~ini_screening~fin_screening~escalado~escalado_tipo~ticket~resultado
 *  (estado: A aprobado, F rechazado / match positivo, O abierto). Mismo formato que leerCareSheet_. */
function careDesdeQuery_(rows) {
  const out = {};
  rows.forEach((r) => {
    if (!r.care_hist) return;
    const lista = String(r.care_hist).split('|').filter(Boolean).map((t) => {
      // ultima = fin de Care (Fin carga docs; si no viene, la hora más tarde del análisis)
      const [est, fecha, ultima, ini, iniScr, finScr, esc, escTipo, ticket, resultado, finPdf, escScr, finDocs] = t.split('~');
      const fechas = [fecha, ultima, ini, iniScr, finScr, esc, finPdf, escScr, finDocs].filter(Boolean).sort();
      return { fecha: fecha || '', ultima: ultima || '', ini_analisis: ini || '', fin_pdf: finPdf || '', ini_scr: iniScr || '', fin_scr: finScr || '',
        ini_docs: '', fin_docs: finDocs || '', esc_scr: escScr || '', escalado: esc || '', escalado_tipo: escTipo || '', ticket: ticket || '', resultado: resultado || '',
        estado: !finDocs ? '' : est === 'A' ? 'satisfactorio' : est === 'F' ? 'fallido' : '', primera: fechas[0] || '' };   // sin Fin Carga Docs sigue en Care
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
// fin de Care aprobado 12.5 / fallido 12 · fin screening 11 · inicio screening 9 · fin PDF 8 · inicio análisis 7
function etapaCare_(r, c) {
  const et = c.estado === 'satisfactorio' ? 12.5 : c.estado === 'fallido' ? 12 : c.fin_scr ? 11 : c.ini_scr ? 9 : c.fin_pdf ? 8 : c.ini_analisis ? 7 : null;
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
    if (c0 && c0.hist && c0.hist.length && r.fp_ml) {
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
      const et = c.fin_scr ? 11 : c.ini_scr ? 9 : c.fin_pdf ? 8 : 7;   // vuelve al último paso de Care con fecha
      Object.assign(r2, { etapa_num: et, etapa: ETAPAS[et], bloque: bloque_(et) });
    }
    if (!r2.fp_caso && c.ini_analisis && c.primera) r2.fp_caso = c.primera;   // tiene inicio de análisis pero no caso creado: la primera fecha de la fila
    return Object.assign(r2, {
      cs_ticket: c.ticket, cs_resultado: c.resultado, cs_escalado_tipo: c.escalado_tipo, cs_analisis_n: c.n, fp_care_fuente: 'Análisis de Care',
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

/** Equipo de cada billing (para el target semanal): sheet de AMs, solapa billing, columna BE "equipo". Se lee en vivo. */
function leerEquipos_() {
  const sh = SpreadsheetApp.openById(CONFIG.AM_SHEET_ID).getSheetByName(CONFIG.EQUIPO_TAB);
  if (!sh) throw new Error('No existe la pestaña "' + CONFIG.EQUIPO_TAB + '" en el sheet de AMs');
  const n = sh.getLastRow() - 1;
  if (n < 1) return {};
  const head = sh.getRange(1, 1, 1, sh.getLastColumn()).getDisplayValues()[0].map((h) => String(h).trim().toLowerCase());
  let iE = colIndex_(CONFIG.EQUIPO_COL);
  if (head[iE] !== 'equipo' && head.indexOf('equipo') >= 0) iE = head.indexOf('equipo');   // si la columna se movió, se busca por nombre
  let iB = CONFIG.EQUIPO_COL_BILLING ? colIndex_(CONFIG.EQUIPO_COL_BILLING) : ['billing_id', 'billing_info_id', 'billing'].map((h) => head.indexOf(h)).find((i) => i >= 0);
  if (iB === undefined || iB < 0) iB = 0;
  const vals = sh.getRange(2, 1, n, Math.max(iB, iE) + 1).getDisplayValues();
  const m = {};
  vals.forEach((v) => { const b = String(v[iB]).trim(); const e = String(v[iE]).trim(); if (b && e && !m[b]) m[b] = e; });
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
const SITE_IDX = { start: 0, resume: 0, COMPANY: 1, PERSON: 2, DOCUMENTS: 3, BENEFICIARIES: 4, REVIEW: 5, SUBMITTED: 6 };
const cuit_ = (v) => String(v === null || v === undefined ? '' : v).replace(/\D/g, '');
const ts_ = (s) => new Date(String(s).replace(' ', 'T')).getTime();

/**
 * Arma lo que usa la pestaña "Site web":
 *  - site_sesiones: 1 fila por sesión (paso más avanzado 0-6, días entre pasos, N° solicitud, enviada a Care, abandono).
 *  - site_errores: errores mostrados (ERROR_SHOWN) por paso, código y sesión.
 *  - cada sesión lleva su CUIT (vacío = no pasó el paso 1) para filtrar por wave en el tablero.
 *  - site_solicitudes: solicitudes del tablero.
 *  - porCuit: CUIT -> {case, paso} para la columna "Canal web" de la lista.
 */
/** Respaldo: lee el site del Sheet (solo si no hay datos de BigQuery en el cache). */
function leerSite_() {
  const ss = SpreadsheetApp.openById(CONFIG.SITE.SHEET_ID);
  let ev = leerTab_(null, buscarTab_(ss, CONFIG.SITE.TAB_EVENTOS, ['session_id', 'event']));
  const tb = leerTab_(null, buscarTab_(ss, CONFIG.SITE.TAB_TABLERO, ['N° solicitud', 'CUIT', 'Estado']));
  let se = [];
  try { se = leerTab_(null, buscarTab_(ss, CONFIG.SITE.TAB_SESIONES, ['Sesión', 'Paso'])); } catch (e) { console.warn(e.message); }
  if (CONFIG.SITE.SOLO_PRODUCCION) ev = ev.filter((e) => String(e.environment).toUpperCase() !== 'TEST');
  return procesarSite_(ev, tb, se);
}

/** Producción: lee el site de BigQuery (pj_events, pj_tablero, pj_sesiones) y lo deja con la forma del Sheet. */
function leerSiteBQRaw_() {
  const DS = '`peya-data-origins-pro.cl_digital_account.';
  // eventos de producción; la tabla se recarga, así que se sacan duplicados
  const evRaw = correrQuery_(
    'SELECT timestamp, session_id, case_id, step, event, result, rule_code, extra, environment FROM ' + DS + "pj_events` WHERE UPPER(IFNULL(environment, '')) NOT IN ('TEST', 'DEV', 'QA', 'STAGING')");
  const visto = {};
  const ev = evRaw.filter((e) => {
    const k = [e.timestamp, e.session_id, e.event, e.step, e.rule_code].join('|');
    if (visto[k]) return false; visto[k] = 1; return true;
  }).map((e) => Object.assign({}, e, { timestamp: String(e.timestamp || '').replace('T', ' ') }));
  // última versión de cada solicitud y de cada sesión (sin sesiones de prueba)
  const tb = correrQuery_(
    'SELECT n_solicitud, estado, paso, cuit, razon_social_source FROM ' + DS + 'pj_tablero` ' +
    'WHERE n_solicitud IS NOT NULL QUALIFY ROW_NUMBER() OVER (PARTITION BY n_solicitud ORDER BY _ingested_at DESC) = 1'
  ).map((t) => ({ 'N° solicitud': t.n_solicitud, 'Estado': t.estado, 'Paso': t.paso, 'CUIT': t.cuit, 'Razón social (Source)': t.razon_social_source }));
  const se = correrQuery_(
    'SELECT codigo_hash, cuit, paso, n_solicitud FROM ' + DS + 'pj_sesiones` ' +
    "WHERE codigo_hash IS NOT NULL AND NULLIF(JSON_VALUE(borrador, '$.testCase'), '') IS NULL " +
    'QUALIFY ROW_NUMBER() OVER (PARTITION BY codigo_hash ORDER BY _ingested_at DESC) = 1'
  ).map((s) => ({ 'Sesión': s.codigo_hash, 'CUIT': s.cuit, 'Paso': s.paso, 'N° solicitud': s.n_solicitud }));
  return { ev: ev, tb: tb, se: se };
}

function leerSiteBQ_() { const s = leerSiteBQRaw_(); return procesarSite_(s.ev, s.tb, s.se); }

/** Arma sesiones, errores y solicitudes para la solapa Site web (misma lógica para BigQuery y Sheet). */
function procesarSite_(ev, tb, se) {
  const enCare = new Set(tb.filter((t) => t['Estado'] === 'Enviada a Care').map((t) => t['N° solicitud']));

  // --- CUIT de cada sesión: por el hash de la sesión (pj_sesiones; el session_id de los eventos son los 16 primeros caracteres)
  //     y, si no, por la solicitud. Sin CUIT = no pasó el paso 1 (Empresa): no se puede asignar a un billing ni a una wave.
  const cuitSes = {}; const cuitCase = {};
  se.forEach((x) => { const c = cuit_(x['CUIT']); if (!c) return; if (x['Sesión']) cuitSes[String(x['Sesión']).slice(0, 16)] = c; if (x['N° solicitud']) cuitCase[String(x['N° solicitud'])] = c; });
  tb.forEach((t) => { const c = cuit_(t['CUIT']); if (c && t['N° solicitud'] && !cuitCase[String(t['N° solicitud'])]) cuitCase[String(t['N° solicitud'])] = c; });

  // --- sesiones
  const porSesion = {};
  ev.forEach((e) => { if (e.session_id) (porSesion[e.session_id] = porSesion[e.session_id] || []).push(e); });
  const site_sesiones = Object.keys(porSesion).map((sid) => {
    const evs = porSesion[sid];
    const first = [null, null, null, null, null, null, null];
    let caseId = ''; let aband = ''; let inicio = null;
    evs.forEach((e) => {
      const t = ts_(e.timestamp);
      if (inicio === null || t < inicio) inicio = t;
      const lv = e.event === 'CASE_SUBMITTED' ? 6 : (SITE_IDX[e.step] !== undefined ? SITE_IDX[e.step] : 0);
      if (first[lv] === null || t < first[lv]) first[lv] = t;
      if (e.case_id) caseId = e.case_id;
      if (e.event === 'SESSION_ABANDONED') {
        let ls = '';
        try { ls = JSON.parse(e.extra || '{}').last_step || ''; } catch (x) { ls = e.step || ''; }
        aband = ls ? SITE_PASOS[SITE_IDX[ls] || 0] : '—';
      }
    });
    let max = 0; first.forEach((v, i) => { if (v !== null) max = i; });
    const at = first.map((_, k) => { const v = first.slice(k).filter((x) => x !== null); return k <= max && v.length ? Math.min.apply(null, v) : null; });
    const o = {
      session_id: sid, environment: evs[0].environment || '',
      inicio: Utilities.formatDate(new Date(inicio), CONFIG.TZ, 'yyyy-MM-dd HH:mm:ss'),
      paso_max: max, case_id: caseId, enviada_care: enCare.has(caseId) ? 1 : 0,
      cuit: cuitSes[String(sid).slice(0, 16)] || (caseId ? cuitCase[String(caseId)] || '' : ''),
      abandono: aband && max < 6 ? 1 : 0, abandono_paso: aband && max < 6 ? aband : '',
    };
    for (let k = 1; k <= 6; k++) o['d_' + k] = at[k] !== null && at[k - 1] !== null && at[k] >= at[k - 1] ? Math.round((at[k] - at[k - 1]) / 864e5 * 1e4) / 1e4 : '';
    return o;
  });

  // --- errores
  const err = {};
  ev.filter((e) => e.event === 'ERROR_SHOWN' && e.rule_code).forEach((e) => {
    const paso = SITE_PASOS[SITE_IDX[e.step] || 0];
    const k = paso + '|' + e.rule_code;
    if (!err[k]) err[k] = { paso: paso, rule_code: e.rule_code, ses: {} };
    err[k].ses[e.session_id] = (err[k].ses[e.session_id] || 0) + 1;
  });
  // 1 fila por error y sesión (el tablero suma según el filtro de waves)
  const site_errores = [];
  Object.keys(err).forEach((k) => Object.keys(err[k].ses).forEach((sid) => site_errores.push({ paso: err[k].paso, rule_code: err[k].rule_code, session_id: sid, veces: err[k].ses[sid] })));
  site_errores.sort((a, b) => SITE_PASOS.indexOf(a.paso) - SITE_PASOS.indexOf(b.paso) || b.veces - a.veces);

  // --- solicitudes
  const site_solicitudes = tb.map((t) => ({ case_id: t['N° solicitud'], razon_social: t['Razón social (Source)'] || t['Razón social'] || '', estado: t['Estado'], paso: t['Paso'], cuit: cuit_(t['CUIT']) }));

  // --- CUIT -> solicitud y paso en el site
  const PASO_SES = { COMPANY: 'Empresa (CUIT)', PERSON: 'Representante', DOCUMENTS: 'Documentos', BENEFICIARIES: 'Beneficiarios', REVIEW: 'Revisión', SUBMITTED: 'Enviada' };
  const porCuit = {};
  se.forEach((s) => { const c = cuit_(s['CUIT']); if (c) porCuit[c] = { case: s['N° solicitud'] || '', paso: PASO_SES[s['Paso']] || s['Paso'] || '' }; });
  tb.forEach((t) => { const c = cuit_(t['CUIT']); if (c && !porCuit[c]) porCuit[c] = { case: t['N° solicitud'], paso: t['Paso'] || '' }; });

  return { site_sesiones: site_sesiones, site_errores: site_errores, site_solicitudes: site_solicitudes, porCuit: porCuit };
}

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

// ============================== QUERY DE BIGQUERY ==============================
// Para cambiar el SQL: editalo acá (cada comilla invertida con barra adelante: \`), guardá y ejecutá actualizarBillings.
const QUERY_BILLINGS = `WITH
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
  FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts\`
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
  FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj\`
  WHERE billing_id IS NOT NULL

  UNION ALL

  SELECT billing_id, wave, enforcement_date, original_wave, CURRENT_DATETIME('America/Argentina/Buenos_Aires') AS _ingestedAt, TRUE AS es_hoy   -- _ingestedAt del target es DATETIME
  FROM target_hoy
  -- solo billings que nunca estuvieron en el target: los que sí estuvieron mantienen su wave inicial
  -- (así Wave X sigue con sus 1107 aunque hoy en dim_accounts figuren en otra wave)
  WHERE billing_id NOT IN (
    SELECT CAST(billing_id AS STRING) FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj\` WHERE billing_id IS NOT NULL
  )
),

-- Último registro de cada billing en el target (para el estado activo / inactivo)
target_ultimo AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    wave AS wave_ultimo_registro,
    DATE(_ingestedAt) = (SELECT MAX(DATE(_ingestedAt)) FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj\`) AS en_ultima_carga
  FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj\`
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
    SELECT DISTINCT CAST(account_id AS STRING) FROM \`peya-data-origins-pro.cl_digital_account.digital_account\` WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
  )
),

-- =====================================================================================
-- 2. COMUNICACIONES DE MARKETING
-- =====================================================================================
partner_info AS (
  SELECT
    dp.partner_id,
    CAST(dp.billingInfo.billing_info_id AS STRING) AS billing_id
  FROM \`peya-bi-tools-pro.il_core.dim_partner\` AS dp
  WHERE dp.billingInfo.billing_info_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY dp.partner_id ORDER BY dp.is_active DESC) = 1
),

vp AS (
  SELECT v.vendor_id, user_id
  FROM \`peya-data-origins-pro.cl_vendor_portal.vp_users\`,
  UNNEST(vendors) v
  WHERE v.role IN ('ADMIN', 'FINANCE')
),

base_partners AS (
  SELECT DISTINCT b.billing_id, pi.partner_id
  FROM base b
  INNER JOIN partner_info pi ON pi.billing_id = b.billing_id
),

templates_email AS (
  SELECT DISTINCT CONCAT(canvas_name, '-', canvas_step_name) AS template_name
  FROM \`peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email\` t
  INNER JOIN base b
    ON REGEXP_REPLACE(t.external_user_id, r'^(DA-|BI-|PJ-)', '') = b.billing_id
  WHERE canvas_name LIKE '%PJ%'
    AND event_type IN ('email_delivered', 'email_open', 'email_click')
    AND DATE(event_received) >= '2026-08-01'
),

templates_wab AS (
  SELECT DISTINCT tw.tag_template AS template_name
  FROM \`peya-data-origins-pro.cl_food.twilio_messages\` tw
  INNER JOIN base_partners bp ON tw.partner_id = bp.partner_id
  WHERE tw.messageStatus IN ('DELIVERED', 'READ')
    AND tw.tag_template LIKE '%PJ%'
    AND DATE(messageTimestamp) >= '2026-08-01'
),

templates_medra AS (
  SELECT DISTINCT
    CAST(fecha_de_la_campana AS DATE) AS fecha_campana,
    tratamiento
  FROM \`peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra\` m
  INNER JOIN base_partners bp
    ON CAST(m.Partner_ID AS STRING) = CAST(bp.partner_id AS STRING)
  WHERE method = 'outbound'
    AND conversacion NOT LIKE '%[supervisor]%'
    AND UPPER(tratamiento) LIKE '%WALLET%'
    AND status_mensaje NOT IN ('failed')
    AND CAST(fecha_de_la_campana AS DATE) >= '2026-08-01'
),

templates_appcues AS (
  SELECT DISTINCT fs.attributes.flowName AS template_name
  FROM \`peya-data-origins-pro.cl_sales_revenue.appcues_flow_started\` fs
  INNER JOIN vp ON fs.user_id = vp.user_id
  INNER JOIN base_partners bp ON CAST(vp.vendor_id AS INT64) = bp.partner_id
  WHERE fs.attributes.flowName LIKE '%PJ%'
    AND DATE(timestamp) >= '2026-08-01'
),

touchpoints AS (
  SELECT
    REGEXP_REPLACE(t.external_user_id, r'^(DA-|BI-|PJ-)', '') AS billing_id,
    'EMAIL' AS canal,
    CONCAT(t.canvas_name, '-', t.canvas_step_name) AS pieza,
    CASE t.event_type
      WHEN 'email_delivered' THEN 'RECIBIDA'
      WHEN 'email_open'      THEN 'ABIERTA'
      WHEN 'email_click'     THEN 'CLICKEADA'
    END AS accion,
    DATE(t.event_received) AS dia,
    MIN(t.event_received) AS ts
  FROM \`peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email\` t
  INNER JOIN templates_email te
    ON CONCAT(t.canvas_name, '-', t.canvas_step_name) = te.template_name
  WHERE t.event_type IN ('email_delivered', 'email_open', 'email_click')
    AND DATE(t.event_received) >= '2026-08-01'
  GROUP BY 1, 2, 3, 4, 5

  UNION ALL

  SELECT
    pi.billing_id,
    'WAB_FINTECH',
    tw.tag_template,
    IF(tw.messageStatus = 'READ', 'ABIERTA', 'RECIBIDA'),
    DATE(tw.messageTimestamp),
    MIN(tw.messageTimestamp)
  FROM \`peya-data-origins-pro.cl_food.twilio_messages\` tw
  INNER JOIN templates_wab tt ON tw.tag_template = tt.template_name
  INNER JOIN partner_info pi ON tw.partner_id = pi.partner_id
  WHERE tw.messageStatus IN ('DELIVERED', 'READ')
    AND DATE(tw.messageTimestamp) >= '2026-08-01'
  GROUP BY 1, 2, 3, 4, 5

  UNION ALL

  SELECT
    pi.billing_id,
    'WAB_MEDRA',
    CONCAT('Medra - ', m.tratamiento),
    'RECIBIDA',
    CAST(m.fecha_de_la_campana AS DATE),
    COALESCE(
      MIN(SAFE_CAST(REGEXP_EXTRACT(m.conversacion,
          r'(\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2}) - \\[user\\]') AS TIMESTAMP)),
      MIN(TIMESTAMP(CAST(m.fecha_de_la_campana AS DATE)))
    )
  FROM \`peya-food-and-groceries.automated_tables_reports.data_cruda_reporting_medra\` m
  INNER JOIN templates_medra tm
    ON CAST(m.fecha_de_la_campana AS DATE) = tm.fecha_campana
    AND m.tratamiento = tm.tratamiento
  INNER JOIN partner_info pi
    ON CAST(m.Partner_ID AS STRING) = CAST(pi.partner_id AS STRING)
  WHERE m.method = 'outbound'
    AND m.conversacion NOT LIKE '%[supervisor]%'
    AND m.status_mensaje NOT IN ('failed')
  GROUP BY 1, 2, 3, 4, 5

  UNION ALL

  SELECT
    pi.billing_id,
    'APPCUES',
    fs.attributes.flowName,
    'RECIBIDA',
    DATE(fs.timestamp),
    MIN(fs.timestamp)
  FROM \`peya-data-origins-pro.cl_sales_revenue.appcues_flow_started\` fs
  INNER JOIN templates_appcues ta ON fs.attributes.flowName = ta.template_name
  INNER JOIN vp ON fs.user_id = vp.user_id
  INNER JOIN partner_info pi ON CAST(vp.vendor_id AS INT64) = pi.partner_id
  WHERE DATE(fs.timestamp) >= '2026-08-01'
  GROUP BY 1, 2, 3, 4, 5
),

detalle AS (
  SELECT
    tp.billing_id,
    tp.canal,
    tp.pieza,
    MIN(tp.ts) AS primer_envio,
    MAX(tp.ts) AS ultimo_envio,
    MIN(IF(tp.accion = 'ABIERTA',   tp.ts, NULL)) AS primera_apertura,
    MIN(IF(tp.accion = 'CLICKEADA', tp.ts, NULL)) AS primer_click,
    MAX(IF(tp.accion IN ('ABIERTA', 'CLICKEADA'), tp.ts, NULL)) AS ultima_interaccion
  FROM touchpoints tp
  INNER JOIN base b ON b.billing_id = tp.billing_id
  GROUP BY 1, 2, 3
),

conteos AS (
  SELECT
    tp.billing_id,
    COUNT(DISTINCT CONCAT(tp.canal, '|', tp.pieza, '|', CAST(tp.dia AS STRING))) AS cantidad_comms_recibidas,
    COUNT(DISTINCT IF(tp.accion IN ('ABIERTA', 'CLICKEADA') OR tp.canal = 'APPCUES',
                      CONCAT(tp.canal, '|', tp.pieza, '|', CAST(tp.dia AS STRING)), NULL)) AS cantidad_comms_abiertas,
    COUNTIF(tp.accion = 'CLICKEADA') AS cantidad_comms_clickeadas
  FROM touchpoints tp
  INNER JOIN base b ON b.billing_id = tp.billing_id
  GROUP BY 1
),

comms AS (
  SELECT
    billing_id,
    MIN(primer_envio) AS primer_contacto,
    MAX(ultimo_envio) AS ultimo_contacto,
    MAX(ultima_interaccion) AS ultima_interaccion,

    DATE(MIN(IF(canal = 'EMAIL',         primer_envio,     NULL))) AS email_fecha_envio,
    DATE(MIN(IF(canal = 'EMAIL',         primera_apertura, NULL))) AS email_fecha_apertura,
    DATE(MIN(IF(canal = 'EMAIL',         primer_click,     NULL))) AS email_fecha_click,
    DATE(MIN(IF(canal = 'WAB_FINTECH',   primer_envio,     NULL))) AS wab_fecha_envio,
    DATE(MIN(IF(canal = 'WAB_FINTECH',   primera_apertura, NULL))) AS wab_fecha_lectura,
    DATE(MIN(IF(canal = 'WAB_MEDRA',     primer_envio,     NULL))) AS medra_fecha_envio,
    DATE(MIN(IF(canal = 'APPCUES',       primer_envio,     NULL))) AS appcues_fecha_vista
  FROM detalle
  GROUP BY billing_id
),

-- Campaña de MKT del site (mails a los que tenían que hacer el site, ej.: form con errores)
-- Mail de MKT del nuevo site (canvas 121126_PY_AR_PW_pj_newforms): a quién se le comunicó el site y si lo abrió.
-- Es el contacto de MKT del site: cuenta como 01 (contactado) y, si lo abrió, como 02 (abrió comunicación).
site_mkt AS (
  -- Comunicaciones de MKT del nuevo site desde el 12/11 (misma lógica que la query de MKT):
  -- mails de Braze (canvas con newform / wave_x / pj) y flows de Appcues en el Vendor Portal (wave_x / newform / wallet_pj / wave_pj).
  -- envio = primer contacto (mail entregado o flow visto) · apertura = primera vez que la vio (abrió el mail, clic o flow visto)
  WITH vp_users_mapped AS (
    SELECT DISTINCT SAFE_CAST(v.vendor_id AS INT64) AS partner_id, vp.user_id
    FROM \`peya-data-origins-pro.cl_vendor_portal.vp_users\` vp, UNNEST(vendors) v
    WHERE SAFE_CAST(v.vendor_id AS INT64) IS NOT NULL
  ),
  partner_info AS (
    SELECT SAFE_CAST(billingInfo.billing_info_id AS INT64) AS billing_id, partner_id
    FROM \`peya-bi-tools-pro.il_core.dim_partner\`
    WHERE country.country_id = 3
    GROUP BY 1, 2
  ),
  mkt_comms AS (
    SELECT CAST(dp.billing_id AS STRING) AS billing_id, fs.timestamp AS ts, 'flow_seen' AS tipo
    FROM \`peya-data-origins-pro.cl_sales_revenue.appcues_flow_started\` fs
    INNER JOIN vp_users_mapped vp ON fs.user_id = vp.user_id
    INNER JOIN partner_info dp ON vp.partner_id = dp.partner_id
    WHERE DATE(fs.timestamp) >= '2026-11-12'
      AND (LOWER(fs.attributes.flowName) LIKE '%wave_x%' OR LOWER(fs.attributes.flowName) LIKE '%newform%'
        OR LOWER(fs.attributes.flowName) LIKE '%wallet_pj%' OR LOWER(fs.attributes.flowName) LIKE '%wave_pj%')
    UNION ALL
    SELECT REGEXP_REPLACE(t.external_user_id, r'^(DA-|BI-|PJ-)', ''), t.event_received, t.event_type
    FROM \`peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email\` t
    WHERE DATE(t.event_received) >= '2026-11-12'
      AND (LOWER(t.canvas_name) LIKE '%newform%' OR LOWER(t.canvas_name) LIKE '%wave_x%' OR LOWER(t.canvas_name) LIKE '%pj%')
  )
  SELECT
    billing_id,
    MIN(IF(tipo IN ('email_delivery', 'email_delivered', 'email_send', 'email_open', 'email_click', 'flow_seen'), ts, NULL)) AS site_mkt_envio_ts,
    MIN(IF(tipo IN ('email_open', 'email_click', 'flow_seen'), ts, NULL)) AS site_mkt_apertura_ts,
    MAX(IF(tipo IN ('email_open', 'email_click', 'flow_seen'), ts, NULL)) AS site_mkt_ultima_apertura_ts
  FROM mkt_comms
  WHERE billing_id IS NOT NULL AND billing_id != ''
  GROUP BY 1
),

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
  FROM \`peya-datamarts-pro.dm_digital_accounts.tracker_pj_tablero\`
  WHERE billing_info_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_info_id AS STRING) ORDER BY iteracion DESC, fecha DESC) = 1
),

tracker_pc AS (
  SELECT
    CAST(billing_info_id AS STRING) AS billing_id,
    MAX(timestamp) AS form_care_completed_ts
  FROM \`peya-datamarts-pro.dm_digital_accounts.tracker_pj_customer_care\`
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
  FROM \`peya-data-origins-pro.raw_digital_account.stream_rr_digital_account\`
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
      FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`
      WHERE day_date = (SELECT MAX(day_date) FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`) AND billing_id IS NOT NULL
      UNION ALL
      SELECT CAST(billing_id AS STRING), account_status
      FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts\`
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
    FROM \`peya-data-origins-pro.raw_digital_account.stream_rr_digital_account\`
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
    JOIN \`peya-data-origins-pro.raw_digital_account.stream_rr_digital_account_journal_activity\` j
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
  FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`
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
    FROM \`peya-datamarts-pro.dm_digital_accounts.onboarding_live\`
    WHERE billing_id IS NOT NULL
    UNION ALL
    SELECT billing_id, creation_timestamp, onboarding_completed,
           kyc_completed, kyc_started, onboarding_started, magic_link_sent,
           -- con la cuenta en INCOMPLETE, el ML (desde el 16/11) es la invitación al site
           NOT (IFNULL(account_status, '') = 'INCOMPLETE' AND IFNULL(magic_link_sent >= TIMESTAMP('2026-11-16', 'America/Argentina/Buenos_Aires'), FALSE)) AS es_onboarding
    FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`
    WHERE day_date = (SELECT MAX(day_date) FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`)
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
  FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`
  WHERE day_date = (SELECT MAX(day_date) FROM \`peya-datamarts-pro.dm_digital_accounts.accounts_daily_detail\`)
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
    CAST(s.codigo_hash AS STRING)                         AS session_hash,   -- hash de 64 caracteres
    REGEXP_REPLACE(CAST(s.cuit AS STRING), r'[^0-9]', '') AS cuit,           -- vacío si no pasó el paso 1
    CAST(s.paso AS STRING)                                AS paso,           -- COMPANY / PERSON / DOCUMENTS / BENEFICIARIES / REVIEW / SUBMITTED
    CAST(s.estado AS STRING)                              AS estado,
    CAST(s.n_solicitud AS STRING)                         AS case_id,
    COALESCE(SAFE_CAST(s.creada AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(s.creada AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(s.creada AS STRING)))) AS creada_ts,
    COALESCE(SAFE_CAST(s.ultima_actividad AS TIMESTAMP), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y %H:%M', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y, %H:%M', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%d/%m/%Y', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING))), SAFE.PARSE_TIMESTAMP('%Y-%m-%dT%H:%M:%S', TRIM(CAST(s.ultima_actividad AS STRING)))) AS ultima_actividad_ts
  FROM \`peya-data-origins-pro.cl_digital_account.pj_sesiones\` s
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
  FROM \`peya-data-origins-pro.cl_digital_account.pj_tablero\` t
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
    FROM \`peya-data-origins-pro.cl_billing_2.account\` a
    WHERE a.country_id = 3
      AND a.is_test = FALSE
      AND a.company_number IS NOT NULL
    UNION ALL
    SELECT
      REGEXP_REPLACE(CAST(dp.billingInfo.rut AS STRING), r'[^0-9]', '') AS cuit,
      CAST(dp.billingInfo.billing_info_id AS STRING) AS billing_id
    FROM \`peya-bi-tools-pro.il_core.dim_partner\` dp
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
  FROM \`peya-data-origins-pro.cl_digital_account.pj_events\` e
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
  LEFT JOIN site_eventos_sesion se ON se.session_id_corto = SUBSTR(s.session_hash, 1, 16)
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
    REGEXP_REPLACE(CAST(c.CUIT_Validado__ARCA_ AS STRING), r'[^0-9]', '') AS cuit,
    REGEXP_REPLACE(CAST(c.Ticket_ID AS STRING), r'[~|]', '') AS ticket,
    UPPER(TRIM(REGEXP_REPLACE(CAST(c.Resultado_Global AS STRING), r'[~|]', ''))) AS resultado,
    SAFE.PARSE_DATETIME('%m/%d/%Y %H:%M:%S', TRIM(CAST(c.Fecha_y_Hora AS STRING))) AS fecha_md,
    SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Fecha_y_Hora AS STRING))) AS fecha_dm,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Inicio_An__lisis AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Inicio_An__lisis AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Inicio_An__lisis AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Inicio_An__lisis AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Inicio_An__lisis AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Inicio_An__lisis AS STRING)))) AS ini_analisis,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Fin_PDF AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Fin_PDF AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Fin_PDF AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Fin_PDF AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Fin_PDF AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Fin_PDF AS STRING)))) AS fin_pdf,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Inicio_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Inicio_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Inicio_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Inicio_Screening AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Inicio_Screening AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Inicio_Screening AS STRING)))) AS ini_scr,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Fin_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Fin_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Fin_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Fin_Screening AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Fin_Screening AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Fin_Screening AS STRING)))) AS fin_scr,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Inicio_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Inicio_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Inicio_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Inicio_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Inicio_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Inicio_Carga_Docs AS STRING)))) AS ini_docs,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Fin_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Fin_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Fin_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Fin_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Fin_Carga_Docs AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Fin_Carga_Docs AS STRING)))) AS fin_docs,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Escalado_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Escalado_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Escalado_Screening AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Escalado_Screening AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Escalado_Screening AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Escalado_Screening AS STRING)))) AS esc_scr,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Escalado_Compliance AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Escalado_Compliance AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Escalado_Compliance AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Escalado_Compliance AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Escalado_Compliance AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Escalado_Compliance AS STRING)))) AS esc_comp,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Escalado_TDV AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Escalado_TDV AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Escalado_TDV AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Escalado_TDV AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Escalado_TDV AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Escalado_TDV AS STRING)))) AS esc_tdv,
    COALESCE(SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M:%S', TRIM(CAST(c.Escalado_Partner AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M:%S', TRIM(CAST(c.Escalado_Partner AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y, %H:%M', TRIM(CAST(c.Escalado_Partner AS STRING))), SAFE.PARSE_DATETIME('%d/%m/%Y %H:%M', TRIM(CAST(c.Escalado_Partner AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', TRIM(CAST(c.Escalado_Partner AS STRING))), SAFE.PARSE_DATETIME('%Y-%m-%dT%H:%M:%S', TRIM(CAST(c.Escalado_Partner AS STRING)))) AS esc_partner
  FROM \`peya-data-origins-pro.raw_digital_account.pj_care_site\` c
),

care_site_filas AS (
  SELECT
    r.*,
    (SELECT MAX(x) FROM UNNEST([r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.fin_docs, r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x) AS ultima,
    (SELECT MIN(x) FROM UNNEST([r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x) AS escalado,
    ARRAY_TO_STRING([IF(r.esc_scr IS NOT NULL, 'Screening', NULL), IF(r.esc_comp IS NOT NULL, 'Compliance', NULL),
                     IF(r.esc_tdv IS NOT NULL, 'TDV', NULL), IF(r.esc_partner IS NOT NULL, 'Partner', NULL)], ', ') AS escalado_tipo,
    -- fin de Care = Fin carga docs (si no viene, la hora más tarde de la fila)
    COALESCE(r.fin_docs, (SELECT MAX(x) FROM UNNEST([r.fecha, r.ini_analisis, r.fin_pdf, r.ini_scr, r.fin_scr, r.ini_docs, r.esc_scr, r.esc_comp, r.esc_tdv, r.esc_partner]) x)) AS cierre,
    CASE
      WHEN r.fin_docs IS NULL THEN 'O'                                -- sin Fin Carga Docs: sigue en Care (todavía no es aprobado ni rechazado)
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
  WHERE r.ini_analisis >= DATETIME '2026-11-12 00:00:00'   -- desde que arrancó el site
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
      IFNULL(FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', f.fin_docs), '')), '|' ORDER BY f.cierre) AS care_hist,
    MIN(f.ini_analisis) AS care_primer_inicio_analisis,
    ARRAY_AGG(f.resultado IGNORE NULLS ORDER BY f.cierre DESC LIMIT 1)[SAFE_OFFSET(0)] AS care_ultimo_resultado,
    MAX(f.cierre) AS care_ultimo_cierre
  FROM care_site_filas f
  INNER JOIN cuit_billing cb ON cb.cuit = f.cuit
  GROUP BY 1
),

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

-- =====================================================================================
-- 4. DATOS COMERCIALES Y ENTIDADES
-- =====================================================================================
ordenes_lm AS (
  SELECT
    o.restaurant.id AS partner_id,
    COUNT(DISTINCT o.order_id) AS orders_lm,
    COALESCE(SUM(o.total_amount + o.shipping_amount + IFNULL(o.serviceFee.service_fee_amount, 0)), 0) AS gmv_lm
  FROM \`peya-bi-tools-pro.il_core.fact_orders\` o
  WHERE o.order_status = 'CONFIRMED'
    AND o.registered_date >= DATE_TRUNC(CURRENT_DATE(), MONTH) - INTERVAL 1 MONTH
    AND o.registered_date < DATE_TRUNC(CURRENT_DATE(), MONTH)
    AND o.country_id = 3
  GROUP BY 1
),

partners_base AS (
  SELECT
    p.partner_id,
    p.partner_name,
    p.salesforce_id AS grid,
    b.billing_id,
    b.wave,
    b.enforcement_date,
    b.original_wave,
    p.billingInfo.rut AS rut,
    p.account_owner,
    a.Legal_Name AS razon_social,
    a.Account_Email AS mail_sf,
    a.Phone AS phone_sf,
    a.BillingAddress.City AS city,                           -- ciudad de facturación del account de Salesforce
    -- AJUSTES COMERCIALES:
    ppa.zona_account AS partner_zona_account,                -- Zona del partner (alimenta 'equipos' agrupado)
    ppa.tipo_account AS partner_equipo,                      -- Tipo de account de Salesforce (TB AMBA, TB INT, GD, etc.)
    ppa.zona_city,
    ci.state.state_name AS provincia,
    p.is_darkstore,
    p.is_active,
    p.partner_status,
    CASE WHEN ppa.zona_account LIKE 'AI Agent' THEN 0 ELSE 1 END AS has_am,
    COALESCE(ol.orders_lm, 0) AS orders_lm,
    COALESCE(ol.gmv_lm, 0) AS gmv_lm
  FROM base b
  LEFT JOIN \`peya-bi-tools-pro.il_core.dim_partner\` p
    ON b.billing_id = CAST(p.billingInfo.billing_info_id AS STRING)
  LEFT JOIN \`peya-data-origins-pro.cl_salesforce.account\` AS a
    ON a.GRID = p.salesforce_id
  LEFT JOIN (
    SELECT partner_id, tipo_account, zona_account, city_id, zona_city
    FROM \`peya-argentina.automated_tables_reports.partners_peya_arg\`
    QUALIFY ROW_NUMBER() OVER (PARTITION BY partner_id) = 1
  ) ppa
    ON p.partner_id = ppa.partner_id
  LEFT JOIN \`peya-bi-tools-pro.il_core.dim_city\` ci
    ON ppa.city_id = ci.city_id
  LEFT JOIN ordenes_lm ol
    ON ol.partner_id = p.partner_id
  -- 1 fila por (billing_id, partner_id); los contratos sin partner quedan con partner_id NULL
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY b.billing_id, p.partner_id
    ORDER BY p.is_active DESC
  ) = 1
),

contratos AS (
  SELECT
    billing_id,
    ANY_VALUE(wave) AS wave,
    ANY_VALUE(enforcement_date) AS enforcement_date,
    ANY_VALUE(original_wave) AS original_wave,
    ANY_VALUE(rut) AS rut,
    ANY_VALUE(razon_social) AS razon_social,
    COUNT(DISTINCT partner_id) AS qty_locales,
    COUNT(DISTINCT IF(is_darkstore, partner_id, NULL)) AS qty_locales_dark,
    COUNT(DISTINCT IF(is_active, partner_id, NULL)) AS qty_locales_activos,
    SUM(orders_lm) AS orders_lm,
    SUM(gmv_lm) AS gmv_lm,
    MAX(has_am) AS has_am,
    STRING_AGG(DISTINCT CAST(partner_id AS STRING), ', ') AS partner_ids,
    MAX(CASE WHEN partner_equipo LIKE '%TOP BRANDS%' THEN 1 ELSE 0 END) AS ranking_equipo,
    -- TRUE solo si TODOS los locales del billing son TOP BRANDS INTERIOR (un equipo NULL cuenta como "no")
    LOGICAL_AND(COALESCE(UPPER(TRIM(partner_equipo)), '') = 'TOP BRANDS INTERIOR') AS todos_top_brands_interior,
    ARRAY_AGG(
      STRUCT(
        partner_id, 
        partner_name, 
        grid, 
        account_owner, 
        partner_equipo, 
        partner_zona_account, 
        zona_city, 
        provincia, 
        phone_sf, 
        mail_sf,
        city
      )
      ORDER BY gmv_lm DESC
      LIMIT 1
    )[OFFSET(0)] AS principal
  FROM partners_base
  GROUP BY 1
),

-- Zonas de los locales de cada billing, primero la de mayor GMV del mes pasado
zonas_contrato AS (
  SELECT
    billing_id,
    STRING_AGG(zona, ', ' ORDER BY gmv DESC, zona) AS equipos
  FROM (
    SELECT billing_id, partner_zona_account AS zona, SUM(gmv_lm) AS gmv
    FROM partners_base
    WHERE partner_zona_account IS NOT NULL
    GROUP BY 1, 2
  )
  GROUP BY 1
),

lending_offers AS (
  SELECT
    CAST(c.external_id AS STRING) AS billing_id,
    TRUE AS flag_oferta_activa,
    MAX(o.max_capital) AS offer_amount
  FROM \`peya-data-origins-pro.cl_financial_services.credits_offer\` o
  INNER JOIN \`peya-data-origins-pro.cl_financial_services.credits_client\` c
    ON c.id = o.client_id
  WHERE c.country_iso = 'AR'
    AND c.client_type = 'CONTRACT'
    AND o.status = 'ACTIVE'
    AND (o.is_delete IS FALSE OR o.is_delete IS NULL)
  GROUP BY 1
),

contacts_by_billing AS (
  SELECT
    CAST(contract_id AS STRING) AS contract_id,
    ANY_VALUE(main_phone) AS main_phone
  FROM \`peya-datamarts-pro.dm_fintech.fintech_priority_contacts\`
  GROUP BY 1
),

-- =====================================================================================
-- 6. INFO ADICIONAL (traída de la query de seguimiento PJ)
-- =====================================================================================
wallet_dim AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    LOGICAL_OR(creation_timestamp IS NOT NULL AND account_status = 'OK') AS has_wallet,
    MAX(CASE WHEN account_status = 'OK' THEN creation_timestamp END) AS wallet_creation_timestamp,
    ARRAY_AGG(account_status IGNORE NULLS ORDER BY creation_timestamp DESC LIMIT 1)[SAFE_OFFSET(0)] AS account_status,
    ARRAY_AGG(enforcement_step IGNORE NULLS ORDER BY creation_timestamp DESC LIMIT 1)[SAFE_OFFSET(0)] AS enforcement_step,
    MIN(DATE(enforcement_date)) AS enforcement_date
  FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts\`
  WHERE is_employee IS FALSE
    AND billing_id IS NOT NULL
  GROUP BY 1
),

-- Email del contrato en billing y emails que se repiten en más de un billing
billing_account AS (
  SELECT
    CAST(a.billing_info_id AS STRING) AS billing_id,
    a.email
  FROM \`peya-data-origins-pro.cl_billing_2.account\` a
  WHERE a.country_id = 3
    AND a.is_test = FALSE
  QUALIFY ROW_NUMBER() OVER (PARTITION BY a.billing_info_id ORDER BY a.last_updated DESC) = 1
),

duplicated_emails AS (
  SELECT email
  FROM \`peya-data-origins-pro.cl_billing_2.account\`
  WHERE country_id = 3
    AND is_test = FALSE
    AND email NOT IN ('pw-winback@pedidosya.com')
  GROUP BY email
  HAVING COUNT(DISTINCT billing_info_id) > 1
),

-- =====================================================================================
-- 7. MENÚ COMPARTIDO (target, BackOffice y Salesforce)
-- =====================================================================================
-- Flag del target PJ: se toma la última carga de cada billing (sirve también para los inactivos)
menu_target AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    ARRAY_AGG(tiene_menu_compartido IGNORE NULLS ORDER BY _ingestedAt DESC LIMIT 1)[SAFE_OFFSET(0)] AS flag_menu_compartido_target
  FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj\`
  WHERE billing_id IS NOT NULL
  GROUP BY 1
),

-- Menús usados por más de un local vigente en AR
menus_compartidos_ar AS (
  SELECT
    menu_id,
    COUNT(DISTINCT partner_id) AS qty_locales_compartiendo
  FROM \`peya-bi-tools-pro.il_core.dim_partner\`
  WHERE country_id = 3
    AND menu_id IS NOT NULL
    AND partner_status IN ('ON_LINE', 'RETENTION', 'PENDING', 'UPDATING')
  GROUP BY menu_id
  HAVING COUNT(DISTINCT partner_id) > 1
),

-- Por billing: si algún local vigente tiene menú compartido en BO o en Salesforce
menu_billing AS (
  SELECT
    CAST(p.billingInfo.billing_info_id AS STRING) AS billing_id,
    COUNT(DISTINCT p.partner_id) AS total_locales_en_filtro,
    STRING_AGG(DISTINCT p.partner_status, ', ' ORDER BY p.partner_status) AS estados_locales,
    LOGICAL_OR(mc.menu_id IS NOT NULL) AS menu_compartido_bo,
    LOGICAL_OR(sf.Shared_Menu IS NOT NULL) AS menu_compartido_sf,
    COUNT(DISTINCT IF(mc.menu_id IS NOT NULL OR sf.Shared_Menu IS NOT NULL, p.partner_id, NULL)) AS qty_locales_menu_compartido,
    STRING_AGG(DISTINCT IF(mc.menu_id IS NOT NULL, CAST(p.menu_id AS STRING), NULL), ', ') AS menu_ids_compartidos
  FROM \`peya-bi-tools-pro.il_core.dim_partner\` p
  LEFT JOIN \`peya-data-origins-pro.cl_salesforce.account\` sf
    ON sf.GRID = p.salesforce_id
  LEFT JOIN menus_compartidos_ar mc
    ON p.menu_id = mc.menu_id
  WHERE p.country_id = 3
    AND p.billingInfo.billing_info_id IS NOT NULL
    AND p.partner_status IN ('ON_LINE', 'RETENTION', 'PENDING', 'UPDATING')
  GROUP BY 1
),

-- Asignación de AM (Wave X, tracker_pj_AM_competencia): última carga con AM por billing
am_competencia AS (
  SELECT
    CAST(billing_id AS STRING) AS billing_id,
    partner_account_owner AS am_asignado_owner,
    account_competencia,
    am_email,
    _ingestedAt AS am_asignacion_ts
  FROM \`peya-datamarts-pro.dm_digital_accounts.tracker_pj_AM_competencia\`
  WHERE billing_id IS NOT NULL
    AND NULLIF(TRIM(partner_account_owner), '') IS NOT NULL   -- una carga posterior vacía no pisa la asignación
  QUALIFY ROW_NUMBER() OVER (PARTITION BY CAST(billing_id AS STRING) ORDER BY _ingestedAt DESC) = 1
),

-- -------------------------------------------------------------------------------------
-- ESTADO NUEVO (igual que el tablero con los pasos 04 y 05 del formulario ocultos)
--   00 No contactado · 01 Contactado · 02 Abrió comunicación · 03 Site comenzó, sin enviar
--   04 En cola / Partner Care (incluye los completados OK no enviados -> enviado_care = FALSE)
--   05 Caso creado · 06 Validación doc · 07 Screening iniciado · 08 Escalado a Compliance
--   09 Screening finalizado · 10 Cerrado fallido / Cerrado satisfactorio
--   11 Magic link (incluye onboarding started) · 12 KYC started · 13 KYC completed
--   14 Onboarding completed · 15 Wallet creada
--   Formulario con errores: si entró al site -> 03; si no -> 02 si abrió una comunicación (o el mail del site), si no 01
--   (wallet_status sigue con la numeración vieja 00-19: la usa el tablero)
-- -------------------------------------------------------------------------------------
funnel_nuevo AS (
  SELECT
    f.billing_id,
    CASE
      WHEN f.paso = 4 AND f.sp_flag THEN 3
      WHEN f.paso = 4 AND (f.f02 IS NOT NULL OR sm.site_mkt_apertura_ts IS NOT NULL) THEN 2
      WHEN f.paso = 4 THEN 1
      WHEN f.paso <= 3 THEN f.paso
      WHEN f.paso IN (5, 6) THEN 4
      WHEN f.paso BETWEEN 7 AND 12 THEN f.paso - 2
      WHEN f.paso = 13 THEN 10
      WHEN f.paso IN (14, 15) THEN 11
      ELSE f.paso - 4                                  -- 16 -> 12 ... 19 -> 15
    END AS paso_nuevo,
    f.paso = 13 AS cerrado_satisfactorio,
    -- llegó a En cola / Care (06+ en la numeración vieja); los completados OK sin derivar quedan en FALSE
    COALESCE(f.paso_mas_avanzado >= 6 AND f.paso <> 5, FALSE) AS enviado_care
  FROM funnel f
  LEFT JOIN site_mkt sm ON sm.billing_id = f.billing_id
)

-- =====================================================================================
-- 5. SELECT FINAL (1 fila por billing)
-- =====================================================================================
SELECT
  c.billing_id AS billing_id,
  c.rut,
  c.razon_social,
  CONCAT(FORMAT('%02d', f.paso), ' - ', [
    'No contactado por MKT',
    'Contactado por MKT',
    'Formulario no completado por el partner',
    'Inició el site web (sin enviar)',
    'Formulario completado por el partner con errores',
    'Formulario completado por partner OK (Para revisión)',
    'En cola / Derivado a Partner Care',
    'CareTrack: Caso Creado',
    'CareTrack: Validación de Documentación Finalizada',
    'CareTrack: Screening Iniciado',
    'CareTrack: Escalado a Compliance',
    'CareTrack: Screening Finalizado',
    'CareTrack: Caso Cerrado Fallido',
    'CareTrack: Caso Cerrado Satisfactorio',
    'Magic Link enviado',
    'Onboarding Started',
    'KYC Started',
    'KYC Completed',
    'Onboarding Completed',
    'Wallet Creada'
  ][OFFSET(f.paso)],
    IF(f.paso = 10 AND f.compliance_estado IS NOT NULL, CONCAT(' (', f.compliance_estado, ')'), '')) AS wallet_status,
  CONCAT(FORMAT('%02d', fn.paso_nuevo), ' - ',
    IF(fn.paso_nuevo = 10,
       IF(fn.cerrado_satisfactorio, 'CareTrack: Caso Cerrado Satisfactorio', 'CareTrack: Caso Cerrado Fallido'),
       ['No contactado por MKT', 'Contactado por MKT', 'Abrió comunicación', 'Inició el site web (sin enviar)',
        'En cola / Derivado a Partner Care', 'CareTrack: Caso Creado', 'CareTrack: Validación de Documentación Finalizada',
        'CareTrack: Screening Iniciado', 'CareTrack: Escalado a Compliance', 'CareTrack: Screening Finalizado', '',
        'Magic Link enviado', 'KYC Started', 'KYC Completed', 'Onboarding Completed', 'Wallet Creada'][OFFSET(fn.paso_nuevo)])) AS wallet_status_nuevo,   -- pasos del tablero (04 y 05 ocultos)
  CONCAT(FORMAT('%02d', f.paso_mas_avanzado), ' - ', [
    'No contactado por MKT',
    'Contactado por MKT',
    'Formulario no completado por el partner',
    'Inició el site web (sin enviar)',
    'Formulario completado por el partner con errores',
    'Formulario completado por partner OK (Para revisión)',
    'En cola / Derivado a Partner Care',
    'CareTrack: Caso Creado',
    'CareTrack: Validación de Documentación Finalizada',
    'CareTrack: Screening Iniciado',
    'CareTrack: Escalado a Compliance',
    'CareTrack: Screening Finalizado',
    'CareTrack: Caso Cerrado Fallido',
    'CareTrack: Caso Cerrado Satisfactorio',
    'Magic Link enviado',
    'Onboarding Started',
    'KYC Started',
    'KYC Completed',
    'Onboarding Completed',
    'Wallet Creada'
  ][OFFSET(f.paso_mas_avanzado)],
    IF(f.paso_mas_avanzado = 10 AND f.compliance_estado IS NOT NULL, CONCAT(' (', f.compliance_estado, ')'), '')) AS wallet_status_max,              -- máximo paso alcanzado (todo lo registrado)
  f.paso_mas_avanzado,
  f.care_sin_analisis,                                  -- TRUE = cerrado fallido sin inicio de análisis: no cuenta como paso por Care

  -- Formulario: canal y detalle del site
  f.canal_formulario,                                   -- FORM / SITE / AMBOS / NINGUNO
  CASE
    WHEN COALESCE(st.site_enviada, FALSE) OR sp.site_enviado_ts IS NOT NULL THEN 'Enviada a Care'
    WHEN COALESCE(st.site_en_curso, sp.site_en_curso, FALSE) THEN 'En curso (sin enviar)'
    WHEN st.billing_id IS NOT NULL OR sp.billing_id IS NOT NULL THEN 'Abandonada'
  END AS site_estado,
  sp.site_paso_actual,                                  -- último paso del site (COMPANY, PERSON, DOCUMENTS...)
  sp.site_sesiones,
  sp.site_cant_errores,                                 -- errores que el site le mostró (y no lo dejó avanzar)
  sp.site_ultimo_error,                                 -- ej.: 'PERSON: ID_EXPIRED'
  COALESCE(st.site_case_id_tablero, sp.site_case_id) AS site_case_id,
  st.site_estado_solicitud,
  IF(TIME(sp.site_inicio_ts) = TIME '00:00:00', DATETIME(sp.site_inicio_ts), DATETIME(sp.site_inicio_ts, 'America/Argentina/Buenos_Aires')) AS site_fecha_inicio,   -- fechas sin hora (00:00) no se pasan a hora AR, igual que fecha_03
  IF(TIME(sp.site_ultima_actividad_ts) = TIME '00:00:00', DATETIME(sp.site_ultima_actividad_ts), DATETIME(sp.site_ultima_actividad_ts, 'America/Argentina/Buenos_Aires')) AS site_fecha_ultima_actividad,
  IF(TIME(COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts)) = TIME '00:00:00', DATETIME(COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts)), DATETIME(COALESCE(sp.site_enviado_ts, st.site_enviada_care_ts), 'America/Argentina/Buenos_Aires')) AS site_fecha_envio,   -- cuando envió (NULL si todavía no envió)
  IF(TIME(st.site_enviada_care_ts) = TIME '00:00:00', DATETIME(st.site_enviada_care_ts), DATETIME(st.site_enviada_care_ts, 'America/Argentina/Buenos_Aires')) AS site_fecha_enviada_care,
  DATETIME(sm.site_mkt_envio_ts, 'America/Argentina/Buenos_Aires')     AS site_mkt_fecha_envio,      -- comunicación de MKT del site desde el 12/11 (Braze + Appcues)
  DATETIME(sm.site_mkt_apertura_ts, 'America/Argentina/Buenos_Aires')  AS site_mkt_fecha_apertura,   -- lo abrió (o hizo clic)

  c.qty_locales,
  c.partner_ids,                                             -- todos los locales del billing (para la vista por partner)
  COALESCE(c.qty_locales_activos, 0) >= 2 AS es_multipartner,      -- 2 o más locales activos en el billing
  c.gmv_lm,
  c.principal.account_owner AS account_owner,
  zc.equipos AS partner_zona_account,                         -- zonas de todos los locales del billing (AI Agent, CAPINOR...)
  c.principal.partner_equipo AS partner_equipo,              -- equipo del account de Salesforce (TOP BRANDS AMBA, GROWTH & DEVELOPMENT...)
  c.principal.city AS city,                                  -- BillingAddress.City de Salesforce (local principal)
  COALESCE(bi.email, c.principal.mail_sf) AS email_billing,
  de.email IS NOT NULL AS email_duplicado,                         -- el email del billing está en otro billing

  -- Menú compartido
  COALESCE(mt.flag_menu_compartido_target, FALSE)
    OR COALESCE(mb.menu_compartido_bo, FALSE)
    OR COALESCE(mb.menu_compartido_sf, FALSE) AS tiene_menu_compartido,   -- TRUE si lo marca cualquiera de las 3 fuentes
  COALESCE(mt.flag_menu_compartido_target, FALSE) AS menu_compartido_target, -- campo tiene_menu_compartido de dim_accounts_target_pj
  COALESCE(mb.menu_compartido_bo, FALSE) AS menu_compartido_bo,         -- otro local vigente en AR usa el mismo menu_id
  COALESCE(mb.menu_compartido_sf, FALSE) AS menu_compartido_sf,         -- Shared_Menu cargado en Salesforce
  COALESCE(mb.qty_locales_menu_compartido, 0) AS qty_locales_menu_compartido,
  mb.menu_ids_compartidos,
  COALESCE(mb.total_locales_en_filtro, 0) AS total_locales_en_filtro, -- locales en ON_LINE, RETENTION, PENDING o UPDATING
  mb.estados_locales,                                                 -- estados de esos locales
  cb.main_phone AS priority_main_phone,
  lo.billing_id IS NOT NULL AS billing_has_lending_offer,
  lo.offer_amount AS billing_offered_amount,
  c.principal.partner_id AS partner_id,
  c.principal.partner_name AS partner_name,
  c.principal.grid AS sf_grid,
  du.wave AS Wave,                                    -- wave tal cual viene en dim_accounts (última carga; NULL = no está en dim_accounts)
  c.enforcement_date AS Fecha_Enforcement,
  c.original_wave AS original_wave,                   -- dato crudo del target: wave anterior antes de moverlo

  -- Wave original y estado (lista inicial de cada wave)
  et.wave_original AS wave_seguimiento,               -- última wave real del billing (lista inicial de esa wave); usar con 'estado'
  -- estado del billing en su wave de seguimiento (sale del target):
  --   inactivo = su último registro en el target es Partners Inactivos / excluidos_sale,
  --              o ya no aparece en la última carga del target
  --   activo   = su último registro sigue en una wave real
  --   billings que nunca estuvieron en el target: inactivo si en dim_accounts están en una wave de salida
  --   (Wave X: 1107 iniciales = 1098 activos + 7 Partners Inactivos + 2 excluidos_sale)
  CASE
    WHEN tu.billing_id IS NOT NULL THEN
      IF(LOWER(TRIM(tu.wave_ultimo_registro)) IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales')
         OR NOT tu.en_ultima_carga, 'inactivo', 'activo')
    WHEN LOWER(TRIM(REGEXP_REPLACE(du.wave, r'(?i)_PJ$', ''))) IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales')
      THEN 'inactivo'
    ELSE 'activo'
  END AS estado,
  COALESCE(cq.cantidad_comms_recibidas, 0)  AS cantidad_comms_recibidas,
  COALESCE(cq.cantidad_comms_abiertas, 0)   AS cantidad_comms_abiertas,
  COALESCE(cq.cantidad_comms_clickeadas, 0) AS cantidad_comms_clickeadas,
  ct.caretrack_resultado_analis_doc,
  ct.caretrack_case_status,
  f.compliance_estado,                                 -- Abierto / Cerrado OK / Cerrado No OK (NULL = no pasó por Compliance)

  -- Ventas del último mes cerrado y clasificación
  c.orders_lm AS ordenes_ultimo_mes_cerrado,
  CASE
    WHEN COALESCE(c.orders_lm, 0) >= 30 THEN 'HO'   -- 30 o más órdenes
    WHEN COALESCE(c.orders_lm, 0) >= 1  THEN 'LO'   -- 1 a 29
    ELSE 'Z'                                        -- sin órdenes
  END AS ho_lo_z,

  -- Money retention (booleano)
  CASE
    WHEN COALESCE(wd.has_wallet, FALSE) OR wd.account_status = 'OK' THEN FALSE
    WHEN wd.enforcement_step = 'RETENTION'
         OR COALESCE(wd.enforcement_date, DATE(c.enforcement_date)) <= CURRENT_DATE() THEN TRUE
    ELSE FALSE
  END AS en_money_retention,

  -- Fechas por paso del funnel, con hora (hora Argentina)
  IF(TIME(f.f01) = TIME '00:00:00', DATETIME(f.f01), DATETIME(f.f01, 'America/Argentina/Buenos_Aires')) AS fecha_01_contactado_mkt,
  IF(TIME(f.f02) = TIME '00:00:00', DATETIME(f.f02), DATETIME(f.f02, 'America/Argentina/Buenos_Aires')) AS fecha_02_interactuo_sin_formulario,
  IF(TIME(f.f03) = TIME '00:00:00', DATETIME(f.f03), DATETIME(f.f03, 'America/Argentina/Buenos_Aires')) AS fecha_03_site_iniciado,
  IF(TIME(f.f04) = TIME '00:00:00', DATETIME(f.f04), DATETIME(f.f04, 'America/Argentina/Buenos_Aires')) AS fecha_04_formulario_con_errores,
  IF(TIME(f.f05) = TIME '00:00:00', DATETIME(f.f05), DATETIME(f.f05, 'America/Argentina/Buenos_Aires')) AS fecha_05_formulario_ok,
  IF(TIME(f.f06) = TIME '00:00:00', DATETIME(f.f06), DATETIME(f.f06, 'America/Argentina/Buenos_Aires')) AS fecha_06_derivado_partner_care,
  DATETIME(f.f07) AS fecha_07_caretrack_caso_creado,
  DATETIME(f.f08) AS fecha_08_caretrack_validacion_documentacion,
  DATETIME(f.f09) AS fecha_09_caretrack_inicio_screening,
  DATETIME(f.f10) AS fecha_10_caretrack_escalado_compliance,
  DATETIME(f.f11) AS fecha_11_caretrack_fin_screening,
  IF(f.es_12 AND NOT f.care_sin_analisis, DATETIME(f.f_cierre), NULL) AS fecha_12_caso_cerrado_fallido,
  IF(f.es_13, DATETIME(f.f_cierre), NULL) AS fecha_13_caso_cerrado_satisfactorio,
  IF(TIME(f.f14) = TIME '00:00:00', DATETIME(f.f14), DATETIME(f.f14, 'America/Argentina/Buenos_Aires')) AS fecha_14_magic_link,
  DATETIME(f.f_ml_inv, 'America/Argentina/Buenos_Aires') AS fecha_ml_invitacion_site,   -- ML de invitación al site (no cuenta como paso 14)
  f.account_status_hoy,   -- estado de la cuenta hoy (INCOMPLETE = todavía no completó el site)
  -- Análisis de Care del site (pj_care_site, desde el 13/11): historial para el tablero
  csb.care_site_analisis,
  DATETIME(csb.care_primer_inicio_analisis) AS care_site_inicio_analisis,
  csb.care_ultimo_resultado AS care_site_resultado,
  DATETIME(csb.care_ultimo_cierre) AS care_site_ultimo_cierre,
  csb.care_hist,
  IF(TIME(f.f15) = TIME '00:00:00', DATETIME(f.f15), DATETIME(f.f15, 'America/Argentina/Buenos_Aires')) AS fecha_15_onboarding_started,
  IF(TIME(f.f16) = TIME '00:00:00', DATETIME(f.f16), DATETIME(f.f16, 'America/Argentina/Buenos_Aires')) AS fecha_16_kyc_started,
  IF(TIME(f.f17) = TIME '00:00:00', DATETIME(f.f17), DATETIME(f.f17, 'America/Argentina/Buenos_Aires')) AS fecha_17_kyc_completed,
  IF(TIME(f.f18) = TIME '00:00:00', DATETIME(f.f18), DATETIME(f.f18, 'America/Argentina/Buenos_Aires')) AS fecha_18_onboarding_completed,
  IF(TIME(f.f19) = TIME '00:00:00', DATETIME(f.f19), DATETIME(f.f19, 'America/Argentina/Buenos_Aires')) AS fecha_19_wallet_creada,

  -- Fechas de CareTrack que ya no son paso del funnel (solo información)
  DATETIME(f.fx_inicio_analisis) AS fecha_caretrack_inicio_analisis,
  DATETIME(f.fx_inicio_carga_docs) AS fecha_caretrack_inicio_carga_docs,
  DATETIME(f.fx_fin_carga_docs) AS fecha_caretrack_fin_carga_docs,
  IF(TIME(f.fx_validacion_pc) = TIME '00:00:00', DATETIME(f.fx_validacion_pc), DATETIME(f.fx_validacion_pc, 'America/Argentina/Buenos_Aires')) AS fecha_validacion_pc,

  -- Fechas por canal de comunicación
  cm.email_fecha_envio,
  cm.email_fecha_apertura,
  cm.email_fecha_click,
  cm.wab_fecha_envio,
  cm.wab_fecha_lectura,
  cm.medra_fecha_envio,
  cm.appcues_fecha_vista,
  ct.caretrack_motivos_de_rechazo,
  -- AM asignado (Wave X, tracker_pj_AM_competencia); NULL si el billing no está asignado
  amc.am_asignado_owner,
  amc.account_competencia,
  amc.am_email,
  DATETIME(amc.am_asignacion_ts, 'America/Argentina/Buenos_Aires') AS am_asignacion_fecha,
  -- Envío a Care: TRUE = se derivó a Care (formulario o site) · FALSE = todavía no (los completados OK sin derivar: FALSE, a revisar)
  fn.enviado_care

FROM base b
INNER JOIN contratos c           ON c.billing_id  = b.billing_id
JOIN funnel f                    ON f.billing_id  = b.billing_id
LEFT JOIN \`peya-bi-tools-pro.il_core.dim_billing_info\` bi
  ON CAST(bi.billing_info_id AS STRING) = c.billing_id
LEFT JOIN lending_offers lo      ON lo.billing_id = c.billing_id
LEFT JOIN zonas_contrato zc      ON zc.billing_id = c.billing_id
LEFT JOIN contacts_by_billing cb ON cb.contract_id = c.billing_id
LEFT JOIN comms cm               ON cm.billing_id = b.billing_id
LEFT JOIN conteos cq             ON cq.billing_id = b.billing_id
LEFT JOIN caretrack ct           ON ct.billing_id = b.billing_id
LEFT JOIN wallet_dim wd          ON wd.billing_id = c.billing_id
LEFT JOIN estado_target et       ON et.billing_id = b.billing_id
LEFT JOIN dim_ult du             ON du.billing_id = b.billing_id
LEFT JOIN target_ultimo tu       ON tu.billing_id = b.billing_id
LEFT JOIN billing_account ba     ON ba.billing_id = c.billing_id
LEFT JOIN duplicated_emails de   ON de.email      = ba.email
LEFT JOIN menu_target mt         ON mt.billing_id = b.billing_id
LEFT JOIN menu_billing mb        ON mb.billing_id = b.billing_id
LEFT JOIN site_por_billing sp    ON sp.billing_id = b.billing_id
LEFT JOIN site_tablero_billing st ON st.billing_id = b.billing_id
LEFT JOIN care_site_billing csb ON csb.billing_id = b.billing_id
LEFT JOIN site_mkt sm             ON sm.billing_id = b.billing_id
LEFT JOIN funnel_nuevo fn         ON fn.billing_id = b.billing_id
LEFT JOIN am_competencia amc      ON amc.billing_id = b.billing_id

-- 1 fila por billing: su ÚLTIMA wave real (Partners Inactivos / excluidos_sale son destinos de salida).
--   Pasó de bulk_setup a wave X           -> wave_original = wave X, activo
--   Estuvo en wave X y hoy está fuera/inactivo -> wave_original = wave X, inactivo
WHERE TRUE
QUALIFY ROW_NUMBER() OVER (
  PARTITION BY b.billing_id
  ORDER BY
    IF(LOWER(TRIM(et.wave_original)) IN ('partners inactivos', 'excluidos_sale', 'excluido sales', 'excluidos sales'), 1, 0),
    et.ultima_carga_en_wave DESC
) = 1
ORDER BY SAFE_CAST(b.billing_id AS INT64), b.billing_id;
`;

/** Diagnóstico del sheet de Care: correr a mano desde el editor y mirar el registro de ejecución. */
function diagnosticoCare() {
  const ss = SpreadsheetApp.openById(CONFIG.CARE_SHEET_ID);
  console.log('Pestañas del sheet de Care: ' + ss.getSheets().map((x) => '"' + x.getName() + '"').join(', '));
  const sh = ss.getSheetByName(CONFIG.CARE_TAB);
  if (!sh) { console.log('❌ No encuentro la pestaña "' + CONFIG.CARE_TAB + '"'); return; }
  const vals = sh.getRange(1, 1, Math.min(sh.getLastRow(), 6), sh.getLastColumn()).getValues();
  console.log('Encabezados: ' + JSON.stringify(vals[0]));
  vals.slice(1).forEach((v, i) => console.log('Fila ' + (i + 2) + ': ' + JSON.stringify(v.map((x) => (x instanceof Date ? 'FECHA:' + x.toISOString() : x)))));
  const care = leerCareSheet_();
  const lista = Object.values(care);
  const cuenta = (fn) => lista.filter(fn).length;
  console.log('CUITs leídos: ' + lista.length + ' · con Resultado Global: ' + cuenta((c) => c.resultado) +
    ' · aprobados: ' + cuenta((c) => c.estado === 'satisfactorio') + ' · rechazados: ' + cuenta((c) => c.estado === 'fallido') +
    ' · con inicio análisis: ' + cuenta((c) => c.ini_analisis) + ' · con última hora: ' + cuenta((c) => c.ultima));
  const resultados = {}; lista.forEach((c) => { resultados[c.resultado || '(vacío)'] = (resultados[c.resultado || '(vacío)'] || 0) + 1; });
  console.log('Valores de Resultado Global: ' + JSON.stringify(resultados));
  console.log('Ejemplo de CUITs del sheet: ' + Object.keys(care).slice(0, 5).join(', '));
  const cache = leerCache_();
  const rows = (cache && cache.rows) || [];
  console.log('Billings en el tablero: ' + rows.length + ' · ejemplo de CUITs: ' + rows.slice(0, 5).map((r) => r.rut).join(', '));
  const cruz = agregarCare_(rows, care);
  console.log('Cruzados por CUIT: ' + cruz.filter((r) => r.cs_ticket || r.fp_care_fuente === 'Sheet de Care').length +
    ' · con cierre satisfactorio: ' + cruz.filter((r) => r.fp_satisf).length + ' · con cierre fallido: ' + cruz.filter((r) => r.fp_fallido).length +
    ' · en el caché venía fp_cierre: ' + rows.filter((r) => r.fp_cierre).length + ' · fp_satisf: ' + rows.filter((r) => r.fp_satisf).length);
}


/** Mail de MKT del nuevo site (Braze, canvas 121126_PY_AR_PW_pj_newforms), por billing:
 *  { billing_id: [primer envío, primera apertura, última apertura] } en hora de Buenos Aires ('aaaa-mm-dd hh:mm:ss'). */
/** Estado de la cuenta HOY por billing, del stream de digital accounts (último estado de cada cuenta).
 *  ml = primera vez que la cuenta pasó a IN_PROCESS / OK (con el ML de onboarding la cuenta sale de PENDING). */
// Fuente de las waves, la base y las wallets creadas: cl_digital_account.digital_account (ya no dim_accounts).
// La tabla guarda un registro por cada cambio: se toma la última versión de cada cuenta (id). wave = flow · billing = account_id.
const DA_SRC = `(
      SELECT CAST(account_id AS STRING) AS billing_id, flow AS wave, status AS account_status,
        date_created AS creation_timestamp, date_created AS _ingestedAt
      FROM \`peya-data-origins-pro.cl_digital_account.digital_account\`
      WHERE account_id IS NOT NULL AND IFNULL(is_test, FALSE) = FALSE
      QUALIFY ROW_NUMBER() OVER (PARTITION BY id ORDER BY message_timestamp DESC, last_modified DESC) = 1
    )`;

// Waves de dim_accounts que forman el universo del tablero; BULK_SETUP solo persona jurídica (CUIT que empieza con 3)
const DIM_WAVES = ['WAVE_3_PJ', 'WAVE_5_PJ', 'BULK_SETUP', 'PARTNERS INACTIVOS_PJ', 'WAVE_X_PJ', 'WAVE_7_PJ', 'NEW_PARTNER_PJ', 'WAVE_1_PJ', 'WAVE_2_PJ', 'EXCLUIDOS_SALE_PJ'];
const DIM_SALIDA = ['PARTNERS INACTIVOS_PJ', 'EXCLUIDOS_SALE_PJ'];
// Bulk setup que no se pueden pre-crear por otro error (no por mail duplicado)
const BULK_OTRO_ERROR = { '91473': 'tiene solo 1 partner online y es un COURIER_BUSINESS', '342519': 'tiene solo 1 partner online y es un DRINKS', '239413': 'tiene solo 1 partner online y es un COURIER_BUSINESS', '384565': 'tiene solo 1 partner online y es un DRINKS', '392565': 'duplica email con 90707 que es otro BULK SETUP' };

/** Wave de cada billing en dim_accounts (la última carga entre las waves de la lista) y si es persona jurídica (CUIT que empieza con 3). */
function leerDimWaves_() {
  const lista = DIM_WAVES.map((w) => "'" + w + "'").join(', ');
  const sql = `
    WITH jur AS (
      -- persona jurídica = CUIT que empieza con 3 (cl_billing_2.account)
      SELECT DISTINCT CAST(billing_info_id AS STRING) AS billing_id
      FROM \`peya-data-origins-pro.cl_billing_2.account\`
      WHERE company_number LIKE '3%' AND billing_info_id IS NOT NULL
    )
    SELECT billing_id, wave FROM (
      SELECT
        CAST(a.billing_id AS STRING) AS billing_id,
        ARRAY_AGG(UPPER(TRIM(a.wave)) ORDER BY a._ingestedAt DESC LIMIT 1)[OFFSET(0)] AS wave,
        LOGICAL_OR(j.billing_id IS NOT NULL) AS juridica
      FROM ${DA_SRC} a
      LEFT JOIN jur j ON j.billing_id = CAST(a.billing_id AS STRING)
      WHERE a.billing_id IS NOT NULL AND UPPER(TRIM(a.wave)) IN (${lista})
      GROUP BY 1
    )
    -- solo los que cuentan (así la respuesta es chica): sin waves de salida y bulk_setup solo Jurídica
    WHERE wave NOT IN (${DIM_SALIDA.map((w) => "'" + w + "'").join(', ')}) AND (wave != 'BULK_SETUP' OR juridica)`;
  const out = {};
  correrQuery_(sql).forEach((r) => { out[r.billing_id] = r.wave; });
  return out;
}

/** Billings con wallet creada según cl_digital_account.digital_account: alguna cuenta con status = 'OK' (última versión). Devuelve billing -> fecha de creación. */
function leerWalletsDA_() {
  const sql = `
    SELECT CAST(billing_id AS STRING) AS billing_id,
      FORMAT_DATETIME('%Y-%m-%d %H:%M:%S', DATETIME(MIN(SAFE_CAST(creation_timestamp AS TIMESTAMP)), 'America/Argentina/Buenos_Aires')) AS creada
    FROM ${DA_SRC}
    WHERE billing_id IS NOT NULL AND account_status = 'OK'
    GROUP BY 1`;
  const out = {};
  correrQuery_(sql).forEach((r) => { out[String(r.billing_id)] = r.creada || 'si'; });
  return out;
}

/** Pone / saca la wallet creada (paso 19) según dim_accounts (account_status OK). En la misma fila. */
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
function leerDiagnostico_() {
  const sql = `
    WITH target_billings AS (
      SELECT DISTINCT SAFE_CAST(billing_id AS INT64) AS billing_id FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj\` WHERE billing_id IS NOT NULL
      UNION DISTINCT
      SELECT DISTINCT SAFE_CAST(billing_id AS INT64) FROM \`peya-datamarts-pro.dm_digital_accounts.dim_accounts\`
      WHERE billing_id IS NOT NULL AND (ENDS_WITH(UPPER(TRIM(wave)), '_PJ') OR UPPER(TRIM(wave)) = 'BULK_SETUP')
    ),
    billing_acc AS (
      SELECT a.billing_info_id AS billing_id,
        IF(LOGICAL_OR(a.company_number LIKE '3%'), 'Persona Jurídica', 'Persona Física') AS tipo_persona
      FROM \`peya-data-origins-pro.cl_billing_2.account\` a
      JOIN target_billings tb ON a.billing_info_id = tb.billing_id
      WHERE a.is_test = FALSE
      GROUP BY 1
    ),
    da_live AS (
      SELECT data.account_id AS billing_id, data.status AS status_cuenta, data.date_created AS da_date_created,
        data.credential.magic_link_code AS magic_link_code
      FROM \`peya-data-origins-pro.raw_digital_account.stream_rr_digital_account\`
      WHERE (_PARTITIONDATE IS NULL OR _PARTITIONDATE >= DATE_SUB(CURRENT_DATE(), INTERVAL 90 DAY))
      QUALIFY ROW_NUMBER() OVER (PARTITION BY data.account_id ORDER BY messageTimestamp DESC) = 1
    ),
    sf_owners AS (
      -- solo el apoderado formal (Owner)
      SELECT p.account_id AS billing_id, c.Name AS contact_name, c.CUIT AS contact_cuit, c.Email AS contact_email,
        c.LastModifiedDate AS contact_last_modified
      FROM \`peya-data-origins-pro.cl_billing_2.partner\` p
      JOIN billing_acc b ON p.account_id = b.billing_id
      JOIN \`peya-bi-tools-pro.il_core.dim_partner\` dp ON p.partner_id = dp.partner_id
      JOIN \`peya-data-origins-pro.cl_salesforce.account\` sa ON dp.salesforce_id = sa.GRID
      JOIN \`peya-data-origins-pro.cl_salesforce.contact\` c ON sa.Id = c.AccountId
      WHERE c.Contact_Role = 'Owner'
      QUALIFY ROW_NUMBER() OVER (
        PARTITION BY p.account_id
        ORDER BY CASE WHEN dp.is_online THEN 1 ELSE 2 END,
                 CASE WHEN c.CUIT IS NOT NULL AND c.Email IS NOT NULL THEN 1 WHEN c.CUIT IS NOT NULL THEN 2 WHEN c.Email IS NOT NULL THEN 3 ELSE 4 END,
                 c.LastModifiedDate DESC) = 1
    )
    SELECT
      CAST(b.billing_id AS STRING) AS billing_id,
      CASE
        WHEN da.status_cuenta = 'OK' THEN 'OK: Cuenta activa y operativa'
        WHEN da.status_cuenta = 'IN_PROCESS' AND da.magic_link_code IS NOT NULL AND da.magic_link_code != ''
          THEN 'EN PROCESO: Magic Link generado vigente'
        WHEN b.tipo_persona = 'Persona Jurídica' AND o.contact_name IS NULL
          THEN 'No tiene contacto con rol Owner en Salesforce'
        WHEN b.tipo_persona = 'Persona Jurídica' AND (o.contact_cuit IS NULL OR TRIM(o.contact_cuit) = '')
          THEN 'Falta CUIT personal del Owner en Salesforce (CUIT NULL)'
        WHEN b.tipo_persona = 'Persona Jurídica' AND o.contact_cuit LIKE '3%'
          THEN 'CUIT inválido. Cargaron el CUIT de la empresa en el Owner (debe ser personal 20/27/23/24)'
        WHEN b.tipo_persona = 'Persona Jurídica' AND (o.contact_email IS NULL OR TRIM(o.contact_email) = '')
          THEN 'El Owner con CUIT tiene Email en NULL en Salesforce'
        WHEN da.status_cuenta = 'INCOMPLETE' AND o.contact_last_modified > da.da_date_created AND o.contact_cuit IS NOT NULL AND o.contact_email IS NOT NULL
          THEN 'PENDIENTE RETRY: Datos del Owner completados recientemente en Salesforce. Requiere reproceso'
        WHEN da.status_cuenta = 'INCOMPLETE' THEN 'INCOMPLETE: Error de emisión en backend'
        ELSE 'NO_CREADA'
      END AS diagnostico_motivo
    FROM billing_acc b
    LEFT JOIN da_live da ON b.billing_id = da.billing_id
    LEFT JOIN sf_owners o ON b.billing_id = o.billing_id`;
  const out = {};
  correrQuery_(sql).forEach((r) => { out[String(r.billing_id)] = r.diagnostico_motivo || ''; });
  return out;
}

/** Waves del target de cada billing (todas las cargas), con el mismo formato que el tablero: 'wave X (v2)' -> 'wave x'. */
function leerWavesTarget_() {
  const out = {};
  correrQuery_("SELECT CAST(billing_id AS STRING) AS billing_id, STRING_AGG(DISTINCT TRIM(wave), '|') AS waves FROM `peya-datamarts-pro.dm_digital_accounts.dim_accounts_target_pj` WHERE billing_id IS NOT NULL AND wave IS NOT NULL GROUP BY 1")
    .forEach((r) => { out[String(r.billing_id)] = Array.from(new Set(String(r.waves || '').split('|').map(limpiarWave_).filter(Boolean))).join('|'); });
  return out;
}

/** Grand total por wave: COUNT(DISTINCT billing_id) en dim_accounts (cualquier carga), como la query de dim_accounts.
 *  BULK_SETUP solo persona jurídica (CUIT que empieza con 3). Nombres como el tablero: WAVE_X_PJ -> wave x, BULK_SETUP -> bulk_setup. */
function leerGrandTotal_() {
  const lista = DIM_WAVES.filter((w) => DIM_SALIDA.indexOf(w) < 0).map((w) => "'" + w + "'").join(', ');
  const sql = `
    WITH jur AS (
      -- persona jurídica = CUIT que empieza con 3 (cl_billing_2.account)
      SELECT DISTINCT CAST(billing_info_id AS STRING) AS billing_id
      FROM \`peya-data-origins-pro.cl_billing_2.account\`
      WHERE company_number LIKE '3%' AND billing_info_id IS NOT NULL
    )
    SELECT UPPER(TRIM(a.wave)) AS wave, COUNT(DISTINCT CAST(a.billing_id AS STRING)) AS n,
      COUNT(DISTINCT IF(a.account_status = 'OK', CAST(a.billing_id AS STRING), NULL)) AS ok
    FROM ${DA_SRC} a
    LEFT JOIN jur j ON j.billing_id = CAST(a.billing_id AS STRING)
    WHERE a.billing_id IS NOT NULL AND UPPER(TRIM(a.wave)) IN (${lista})
      AND (UPPER(TRIM(a.wave)) != 'BULK_SETUP' OR j.billing_id IS NOT NULL)
    GROUP BY 1`;
  const out = {}; const ok = {};
  correrQuery_(sql).forEach((r) => {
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
  const sql = `
    WITH ev AS (
      SELECT
        data.id AS digital_account_id,
        CAST(data.account_id AS STRING) AS billing_id,
        UPPER(CAST(data.status AS STRING)) AS account_status,
        COALESCE(SAFE_CAST(CAST(data.last_updated AS STRING) AS TIMESTAMP),
                 TIMESTAMP_MILLIS(SAFE_CAST(CAST(data.last_updated AS STRING) AS INT64))) AS ts,
        data.last_updated
      FROM \`peya-data-origins-pro.raw_digital_account.stream_rr_digital_account\`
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
      JOIN \`peya-data-origins-pro.raw_digital_account.stream_rr_digital_account_journal_activity\` j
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
    GROUP BY 1`;
  const out = {};
  correrQuery_(sql).forEach((r) => { out[String(r.billing_id)] = { est: String(r.account_status || ''), ml: r.ml_ts || '' }; });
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
  const sql = `
    WITH vp_users_mapped AS (
      SELECT DISTINCT SAFE_CAST(v.vendor_id AS INT64) AS partner_id, vp.user_id
      FROM \`peya-data-origins-pro.cl_vendor_portal.vp_users\` vp, UNNEST(vendors) v
      WHERE SAFE_CAST(v.vendor_id AS INT64) IS NOT NULL
    ),
    partner_info AS (
      SELECT SAFE_CAST(billingInfo.billing_info_id AS INT64) AS billing_id, partner_id
      FROM \`peya-bi-tools-pro.il_core.dim_partner\`
      WHERE country.country_id = 3
      GROUP BY 1, 2
    ),
    appcues_raw AS (
      SELECT dp.billing_id, DATETIME(fs.timestamp, 'America/Argentina/Buenos_Aires') AS event_dt, 'flow_seen' AS tipo_evento
      FROM \`peya-data-origins-pro.cl_sales_revenue.appcues_flow_started\` fs
      INNER JOIN vp_users_mapped vp ON fs.user_id = vp.user_id
      INNER JOIN partner_info dp ON vp.partner_id = dp.partner_id
      WHERE DATE(fs.timestamp) >= '2026-11-12'
        AND (LOWER(fs.attributes.flowName) LIKE '%wave_x%' OR LOWER(fs.attributes.flowName) LIKE '%newform%'
          OR LOWER(fs.attributes.flowName) LIKE '%wallet_pj%' OR LOWER(fs.attributes.flowName) LIKE '%wave_pj%')
    ),
    braze_raw AS (
      SELECT SAFE_CAST(REGEXP_REPLACE(external_user_id, r'^(DA-|BI-|PJ-)', '') AS INT64) AS billing_id,
        DATETIME(event_received, 'America/Argentina/Buenos_Aires') AS event_dt, event_type AS tipo_evento
      FROM \`peya-data-origins-pro.cl_food.braze_currents_restaurant_new_email\`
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
    LEFT JOIN dias d ON d.billing_id = r.billing_id`;
  const out = {};
  correrQuery_(sql).forEach((r) => { out[String(r.billing_id)] = [r.envio || '', r.apertura || '', r.ultima_apertura || '', r.dias || '']; });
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

/** Diagnóstico del mail de MKT del site: correr a mano desde el editor y mirar el registro de ejecución. */
function diagnosticoMailSite() {
  const dia = '2026-11-12';
  const ss = fuenteSS_();
  const sh = ss.getSheetByName(CONFIG.FUENTE_TAB_QUERY);
  if (!sh) { console.log('❌ No existe la pestaña ' + CONFIG.FUENTE_TAB_QUERY); return; }
  let head = [];
  try { head = sh.getType() === SpreadsheetApp.SheetType.DATASOURCE ? sh.asDataSourceSheet().getColumns().map((c) => c.getDataSourceColumn().getName()) : sh.getRange(1, 1, 1, sh.getLastColumn()).getValues()[0]; } catch (e) { console.log('No pude leer los encabezados: ' + e.message); }
  const tiene = head.indexOf('site_mkt_fecha_envio') >= 0;
  console.log((tiene ? '✅' : '❌') + ' Extract 1 ' + (tiene ? 'tiene' : 'NO tiene') + ' la columna site_mkt_fecha_envio' + (tiene ? '' : ' → la query de Extract 1 es vieja: pegá seguimiento_pj_dim_accounts.sql'));
  const cache = leerCache_();
  const rows = (cache && cache.rows) || [];
  const con = rows.filter((r) => r.fp_mkt_site);
  const delDia = con.filter((r) => String(r.fp_mkt_site).slice(0, 10) === dia);
  console.log('Billings en el tablero: ' + rows.length + ' · con mail del site: ' + con.length + ' · con mail del site el ' + dia + ': ' + delDia.length);
  console.log('Ejemplo de fecha del mail en el tablero: ' + (con[0] ? JSON.stringify(con[0].fp_mkt_site) : '(ninguno)'));
  const porGrupo = {}; delDia.forEach((r) => { const k = (r.grupo || '?') + ' · ' + (r.wave || '?'); porGrupo[k] = (porGrupo[k] || 0) + 1; });
  console.log('Del ' + dia + ', por grupo · wave: ' + JSON.stringify(porGrupo));
  if (!con.length && tiene) console.log('⚠️ Extract 1 tiene la columna pero el tablero no la tomó: corré actualizarBillings y volvé a probar.');
}