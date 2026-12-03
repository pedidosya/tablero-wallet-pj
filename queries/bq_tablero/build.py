#!/usr/bin/env python3
"""Arma la query del tablero a partir de las 5 partes de la carpeta partes/.

Uso:  python3 build.py

Genera:
  bq_tablero.sql        la query completa (la que se pega en la solapa bq_tablero del sheet fuente)
  probar/parte_N.sql    una query que se puede correr en BigQuery para ver el resultado de cada parte:
                        lleva las partes 1 a N y al final un SELECT del CTE que deja la parte N.

Cada parte tiene arriba su explicación y, después de la línea '-- >>> SQL', su SQL.
"""
import pathlib
import re

AQUI = pathlib.Path(__file__).parent
MARCA = '-- >>> SQL'
# CTE que se muestra en cada query de prueba (se puede cambiar por cualquier otro de esa parte)
MOSTRAR = {1: 'base', 2: 'comms', 3: 'funnel', 4: 'tablero'}

partes = []
for f in sorted((AQUI / 'partes').glob('*.sql')):
    texto = f.read_text(encoding='utf-8')
    if MARCA not in texto:
        raise SystemExit(f'{f.name}: falta la línea "{MARCA}"')
    explicacion, sql = texto.split(MARCA, 1)
    titulo = explicacion.strip().splitlines()[0].lstrip('- ').strip()
    partes.append((f.name, titulo, sql.strip('\n')))

def juntar(lista):
    out = []
    for nombre, titulo, sql in lista:
        out.append(f'-- ======== {titulo}  (partes/{nombre})\n{sql}')
    return '\n\n'.join(out)

completa = AQUI / 'bq_tablero.sql'
completa.write_text('-- bq_tablero · una fila por billing. ARCHIVO GENERADO por build.py: no editar acá, editar partes/.\n'
                    + juntar(partes) + '\n', encoding='utf-8')
print(f'{completa.name}: {len(partes)} partes, {completa.read_text().count(chr(10))} líneas')

(AQUI / 'probar').mkdir(exist_ok=True)
for n, cte in MOSTRAR.items():
    sql = juntar(partes[:n]).rstrip()
    sql = re.sub(r',\s*\Z', '', sql)                       # el último CTE no lleva coma
    p = AQUI / 'probar' / f'parte_{n}.sql'
    p.write_text(f'-- Prueba de la parte {n}: partes 1 a {n} + SELECT del CTE "{cte}". ARCHIVO GENERADO por build.py.\n'
                 f'-- Para ver otro CTE de esta parte, cambiar el nombre en la última línea.\n'
                 + sql + f'\n\nSELECT * FROM {cte}\nLIMIT 1000\n', encoding='utf-8')
    print(f'probar/{p.name}: SELECT * FROM {cte}')
print('La parte 5 se prueba con bq_tablero.sql (es la query completa).')
