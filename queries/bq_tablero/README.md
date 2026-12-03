# bq_tablero

La query del tablero: **una fila por billing**. Es la más larga, así que está partida en 5 partes que siguen
el orden en que se arma:

| Parte | Qué hace |
| --- | --- |
| `partes/1_lista_de_billings.sql` | Define quién entra al tablero (activos + base inicial de cada wave) |
| `partes/2_fechas_de_cada_paso.sql` | Busca cuándo pasó cada billing por cada etapa: MKT, formulario / cuenta / KYC, site, Care site |
| `partes/3_paso_actual.sql` | Decide en qué paso está cada billing |
| `partes/4_fila_por_billing.sql` | Suma los datos del partner y arma una fila por billing |
| `partes/5_datos_de_contexto.sql` | Agrega cuenta, wallet, RL, PENDING, AMs y Hero Care, y hace el SELECT final |

Cada parte tiene arriba su explicación y, dentro, una explicación por sección.

## Archivos generados (no editar a mano)

- `bq_tablero.sql`: la query completa. Es la que se pega en la solapa `bq_tablero` del sheet fuente.
- `probar/parte_1.sql` a `parte_4.sql`: llevan las partes 1 a N y al final `SELECT * FROM <CTE de esa parte>`.
  Se pueden correr en BigQuery para ver qué deja cada parte. Para ver otro CTE, cambiar el nombre en la última línea.
  (La parte 5 se prueba con `bq_tablero.sql`.)

## Cambiar algo

1. Editar la parte que corresponda (ver [docs/queries.md](../../docs/queries.md)).
2. `python3 build.py`
3. Probar en BigQuery: `probar/parte_N.sql` y después `bq_tablero.sql`.
4. Pegar `bq_tablero.sql` en el sheet fuente (clic en la tabla → Editar la conexión) y commitear.
