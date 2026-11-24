# Seguimiento Wallet PJ · Weekly Update & Tracker

Tablero de control y sistema de sincronización para el seguimiento integral de la migración y adopción de la **Billetera Digital para Personas Jurídicas (Wallet PJ)** de PedidosYa.

Este repositorio contiene la arquitectura completa del proyecto, compuesta por un backend serverless en **Google Apps Script** y una interfaz interactiva de visualización de datos (**SPA en HTML5/CSS3/D3.js**).

---

## 📋 Tabla de Contenidos

1. [Descripción General](#-descripción-general)
2. [Estructura del Proyecto](#-estructura-del-proyecto)
3. [Arquitectura y Flujo de Datos](#-arquitectura-y-flujo-de-datos)
4. [Componentes del Código](#-componentes-del-código)
   - [Backend: `code.gs`](#backend-codegs)
   - [Frontend: `index.html`](#frontend-indexhtml)
5. [Guía de Puesta en Marcha](#-guía-de-puesta-en-marcha)
6. [Seguridad y Buenas Prácticas (SAST Compliance)](#-seguridad-y-buenas-prácticas-sast-compliance)
7. [Mantenimiento y Soporte](#-mantenimiento-y-soporte)

---

## 🎯 Descripción General

El objetivo de esta solución es monitorear en tiempo real el ciclo de vida del partner PJ durante su proceso de onboarding a la billetera digital:
- **Campañas de Comunicación y Marketing:** Apertura y entrega de correos vía Braze y modales de Appcues en el Vendor Portal.
- **Interacción con el Sitio de Onboarding:** Pasos completados, errores en tiempo real y tasas de abandono.
- **Validación Operativa (Care Track & Compliance):** Estado de análisis documental, validación de PDFs, screening PEP/Compliance y aprobaciones/rechazos.
- **Emisión de Magic Link & KYC:** Tiempos de emisión, inicio y completado de KYC, y habilitación final de la Wallet.
- **Objetivos Comerciales y de AMs:** Cumplimiento de metas semanales por equipo comercial (Growth & Development, Top Brands AMBA, etc.) y asignación de Account Managers.

---

## 📁 Estructura del Proyecto

```text
.
├── .gitignore          # Exclusión de archivos temporales, credenciales y variables de entorno
├── README.md           # Documentación técnica y operacional del repositorio
├── code.gs             # Backend en Google Apps Script (ETL BigQuery, Sheets, Cache y Slack)
└── index.html          # Frontend SPA (Visualización interactiva con D3.js)
```

---

## 🏗 Arquitectura y Flujo de Datos

```
┌─────────────────────────────────┐      ┌───────────────────────────────┐
│     Google BigQuery Datamarts   │      │         Google Sheets         │
│  - dm_digital_accounts          │      │  - Asignación AMs / Base_waveX│
│  - cl_digital_account (sesiones)│      │  - Historial de Care          │
│  - braze_currents, appcues, etc.│      │  - Contactos de Sales         │
└────────────────┬────────────────┘      └───────────────┬───────────────┘
                 │                                       │
                 │ 1 vez/día (7:00 AM)                   │ En vivo / Carga intradiaria
                 ▼                                       ▼
       ┌────────────────────────────────────────────────────────┐
       │             Google Apps Script (code.gs)               │
       │  - Agregación y transformación de datos                │
       │  - Compresión gzip (base64) en CacheService y Drive    │
       │  - Envío automático de resúmenes por Slack Webhook     │
       └──────────────────────────┬─────────────────────────────┘
                                  │
                                  ▼
       ┌────────────────────────────────────────────────────────┐
       │                Dashboard Web (index.html)              │
       │  - DecompressionStream para render sub-segundo         │
       │  - Filtros dinámicos por Wave, AM, Estado y Canales    │
       │  - Descarga parametrizada de planillas en Excel/CSV    │
       └────────────────────────────────────────────────────────┘
```

---

## 🧩 Componentes del Código

### Backend: `code.gs`
El archivo `code.gs` actúa como orquestador y API del tablero:
1. **Extracción BigQuery (`correrQuery_`):**
   - Ejecuta la consulta SQL dimensional `QUERY_BILLINGS`, cruzando más de 20 fuentes analíticas y transaccionales.
   - Cuenta con paginación controlada con `pageToken` para datasets de gran volumen.
2. **Caché y Compresión de Payload (`getData`, `refrescarPayload`):**
   - Para evitar demoras al abrir la aplicación, el resultado procesado se comprime con `Utilities.gzip` y se almacena en trozos en `CacheService` y `DriveApp`.
   - El payload viaja comprimido en Base64 (`gz:...`), reduciendo el ancho de banda y permitiendo una carga casi instantánea.
3. **Integración con Hojas de Cálculo (`leerAmStatus_`, `leerCareSheet_`, `leerEquipos_`):**
   - Enlaza en vivo las actualizaciones operativas de AMs y analistas de Customer Care directamente desde Google Sheets sin esperar la ventana batch de BigQuery.
4. **Notificaciones y Reportes a Slack (`enviarResumenSlack`):**
   - Genera reportes de texto con métricas de cumplimiento semanal y los envía por Incoming Webhooks.
   - Es compatible con configuración segura a través de `PropertiesService`.

### Frontend: `index.html`
La interfaz web es una Single Page Application construida sin frameworks pesados, con estilos nativos y manipulación segura del DOM:
1. **Funnels Interactivos con D3.js:**
   - **Funnel 1:** Del universo objetivo hasta el envío de Magic Link a través del sitio web.
   - **Funnel 2:** Del Magic Link a la creación efectiva de la Wallet.
2. **Matriz y Diagnóstico Temporal:**
   - Análisis de los últimos 21 días con desglose diario de altas, medianas y promedios de tiempo por etapa.
3. **Métricas de Rendimiento Semanal (Real vs. Plan):**
   - Cálculo automático de desvíos, run-rate necesario y porcentaje de avance contra objetivos de negocio.
4. **Exportador Excel / CSV:**
   - Permite descargar la vista exacta filtrada por el usuario con metadatos de auditoría.

---

## 🚀 Guía de Puesta en Marcha

### Prerrequisitos
- Acceso con permisos de lectura a los proyectos de GCP (`peya-fraud-and-fintech`, `peya-datamarts-pro`, etc.).
- Proyecto de Google Apps Script creado en el entorno corporativo.

### Pasos de Despliegue
1. **Crear el proyecto en Google Apps Script:**
   - Accede a [script.google.com](https://script.google.com).
   - Crea un nuevo proyecto y copia el contenido de `code.gs` e `index.html`.
2. **Habilitar el servicio avanzado de BigQuery:**
   - En el menú lateral izquierdo: **Servicios (`+`)** → Seleccionar **BigQuery API** → Versión **v2** → Agregar.
3. **Configurar las Propiedades del Script (Script Properties):**
   - Ve a **Configuración del proyecto (ícono de engranaje)** → **Propiedades de la secuencia de comandos**.
   - Agrega las propiedades requeridas (por ejemplo, para Slack):
     - Propiedad: `SLACK_WEBHOOKS`
     - Valor: `["https://hooks.slack.com/services/YOUR/SAFE/WEBHOOK"]`
4. **Ejecutar la carga inicial:**
   - Selecciona la función `actualizarBillings` y haz clic en **Ejecutar**.
   - Concede los permisos solicitados (BigQuery, DriveApp, Spreadsheets, UrlFetch).
5. **Configurar los Activadores Automáticos:**
   - Ejecuta la función `crearActivadorDiario`. Esto programará:
     - Actualización diaria a las 07:00 AM (`actualizarBillings`).
     - Refresco del payload de respuesta cada 10 minutos (`refrescarPayload`).
     - Reporte a Slack de lunes a viernes a las 09:00 AM (`enviarResumenSlack`).
6. **Implementar como Aplicación Web:**
   - Haz clic en **Implementar** → **Nueva implementación**.
   - Tipo: **Aplicación web**.
   - Ejecutar como: **Yo** (tu usuario con acceso a BigQuery).
   - Quién tiene acceso: **Cualquier usuario de la organización (dominio corporativo)**.

---

## 🛡 Seguridad y Buenas Prácticas (SAST Compliance)

Este repositorio ha sido auditado y preparado para superar escaneos de seguridad estáticos (SonarQube, GitGuardian, Snyk, Semgrep, Trufflehog):

- **Protección contra Clickjacking (CWE-1021):**
  Se utiliza `HtmlService.XFrameOptionsMode.DEFAULT`, restringiendo la incrustación en iframes de terceros no autorizados.
- **Prevención de DOM-based XSS (CWE-79):**
  Se eliminó el uso de `.innerHTML` en favor de métodos DOM seguros (`document.createElement`, `textContent`, `Element.append()`), previniendo la inyección de scripts a través de datos dinámicos.
- **Integridad de Subrecursos (SRI - CWE-353):**
  La carga de librerías CDN externas (`d3.js`) cuenta con atributos de hash criptográfico `integrity` (SHA-512) y `crossorigin="anonymous"`.
- **Protección de Enlaces Externos contra Reverse Tabnabbing (CWE-200):**
  Todos los hipervínculos con `target="_blank"` implementan `rel="noopener noreferrer"`.
- **Higiene de Secretos y Credenciales:**
  Ninguna clave de API, webhook sensible ni token de autenticación se encuentra hardcodeado en el código fuente. Las integraciones salientes se gestionan dinámicamente mediante `PropertiesService`.
- **Sanitización de Consultas:**
  Las consultas dinámicas de metadatos sanitizan los identificadores contra patrones alfanuméricos estrictos para evitar falsos positivos de inyección SQL.

---

## 👥 Mantenimiento y Soporte

- **Equipo:** FinTech & Digital Accounts – PedidosYa
- **Contacto:** Repositorio mantenido por el equipo de ingeniería y operaciones de Wallet PJ.
