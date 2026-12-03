# bq_tablero

La query del tablero: **una fila por billing**. Es la más larga, así que está partida en 15 bloques.

- `bloques/NN_nombre.sql`: cada bloque con su explicación arriba (qué resuelve, de qué tablas lee, qué CTEs deja,
  reglas) y su SQL abajo de la línea `-- >>> SQL`.
- `build.py`: junta los bloques en orden y genera `bq_tablero.sql`.
- `bq_tablero.sql`: **generada**, es la que se pega en la solapa `bq_tablero` del sheet fuente. No editarla a mano.

## Cambiar algo

1. Editar el bloque que corresponda (ver la tabla en [docs/queries.md](../../docs/queries.md)).
2. `python3 build.py`
3. Probar `bq_tablero.sql` en BigQuery.
4. Pegarla en el sheet fuente (clic en la tabla → Editar la conexión) y commitear los dos archivos.

Los bloques no corren sueltos: usan CTEs de los anteriores. Para ver un CTE intermedio, correr la query completa
cambiando el SELECT final por `SELECT * FROM <cte>`.
