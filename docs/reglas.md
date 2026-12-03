# Reglas de negocio

## Pasos del funnel

Números internos del Code.gs (la página puede mostrarlos renumerados, el orden es el mismo):

| Bloque | Pasos | De dónde sale |
| --- | --- | --- |
| Contacto | 00 No contactado MKT · 01 Contactado MKT · 02 Abrió comunicación | Braze, Appcues, WhatsApp, mail del site |
| Flujo web | 03 Site: comenzó, sin enviar · 04 Form con errores · 05 Completado OK · 06 Enviado a Care | Formulario viejo y site |
| Care track | 07 Inicio análisis · 08 Fin PDF · 09 Inicio screening · 10 Fin screening · 11 Inicio carga docs · 12 Fin de Care (aprobado o fallido) | Hero Care (manda) y pj_care_site |
| En funnel | 14 Magic link enviado · 15 KYC started · 16 KYC completed · 17 Onboarding completed · 18 Wallet creada | Stream de la cuenta, onboarding_live |

**Paso actual** (query, parte 3):
- Entre 04 y 05 manda el último movimiento (empate → 05).
- Si pasó al site después del formulario viejo y no tiene caso en Care, manda el site (03 o 06).
- Desde 07 en adelante, el paso más avanzado.
- Cerrado fallido sin inicio de análisis: nunca pasó por Care, queda en el paso anterior.

**Horas en el estado:** para todos los pasos menos Wallet creada.

**Elegibilidad:** un billing con al menos un local en ON_LINE o RETENTION (`dim_partner.partner_status`) es **Elegible**;
sin ninguno, **No elegible**. La query trae la columna `no_elegible` (parte 4) y la Lista de seguimiento la muestra en la
columna Elegibilidad (también en el Excel) y se puede filtrar con los botones Elegibles / No elegibles. Es solo informativa: los no elegibles siguen contando en el tablero.

La regla es **por billing**, mirando todos sus locales:

| Locales del billing (`dim_partner.partner_status`) | Elegibilidad |
| --- | --- |
| Todos en `CLOSED` (o cualquier estado que no sea ON_LINE ni RETENTION) | No elegible |
| Al menos uno en `ON_LINE` o `RETENTION`, aunque otros estén en `CLOSED` | Elegible |
| Ningún local en `dim_partner` | No elegible |

Para revisar todos: `queries/consultas/elegibilidad_detalle.sql` (billing por local) y `elegibilidad_resumen.sql` (conteo por wave). Para un billing:

```sql
SELECT billingInfo.billing_info_id AS billing_id, partner_id, partner_name, partner_status
FROM `peya-bi-tools-pro.il_core.dim_partner`
WHERE CAST(billingInfo.billing_info_id AS STRING) = '82114'   -- cambiar por el billing
```

## Care: cómo se lee Hero Care

Hero Care manda sobre el análisis viejo (pj_care_site). Instancias: Inicio_Análisis, Fin_PDF, Inicio_Screening,
Fin_Screening, Inicio_Carga_Docs, Fin_Carga_Docs.

| Situación en Hero | Cómo queda en el tablero |
| --- | --- |
| CLOSED o RESOLVED y CR4 `pj---satisfactorio` | Fin de Care aprobado |
| CLOSED o RESOLVED con cualquier otro CR4 o sin CR4 (`pj--issue-hc`, `pj--screening-ok`, `pj---screening-doc-adulterado`, `pj---escalado-screening`...) | Fin de Care fallido. Cerrado es cerrado: **sin alerta** |
| ON HOLD con `pj---escalado` o `pj---escalado-partner` | Sigue en Care, en su último paso, marcado **Partner / TDV** |
| ON HOLD con `pj---escalado-compliance` | Sigue en Care, marcado **Compliance** |
| ON HOLD sin escalado (incluye `pj---escalado-screening`) | Sigue en Care, sin marca |
| `pj-duplicado` | Se ignora y se usa el caso anterior del mismo CUIT; sin caso anterior, queda para revisar |

- Los escalados solo existen mientras el caso está ON HOLD.
- **Un caso abierto en Hero manda:** si el billing tiene un caso abierto (ON HOLD u otro que no sea CLOSED / RESOLVED),
  sigue en Care aunque tenga análisis viejos cerrados (pj_care_site o casos anteriores) con fallido o aprobado.
- **Caso en gestión:** la instancia en la que está ahora (cola de su última interacción) no tiene fecha de fin.
  Un caso que hoy está en screening queda en 09, no en 10. Esta regla está en la query (parte 5d).
- **Botón de abiertos en Care** (Estado del contrato): billings en Care sin Fin de Care, filtrables por abiertos,
  Compliance y Partner / TDV, con una nota que concilia contra el total de ON HOLD de Hero.

## Alertas

Son las de **hoy** (lo que muestra el tablero a la hora del Slack). Las de Care llevan la etiqueta Care.

| Alerta | Cuándo salta | Care |
| --- | --- | --- |
| Enviados a Care sin inicio de análisis | Más de 48 h desde el envío, medidas hasta la última carga de Care (11-12 h, día vencido) | Sí |
| Aprobados por Care sin magic link | Más de 24 h desde la aprobación | Sí |
| Onboarding completed sin wallet creada | Cualquier billing en ese paso | No |

## Slack

Lunes a viernes a las 9. Las alertas son las de hoy ("Alertas de hoy, tablero de las HH:mm"); el resto (avance,
plan vs. real) es el cierre de ayer. El Target Plan sale de `bot_diario`; si no está, se prorratea el target semanal.
