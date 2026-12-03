#!/usr/bin/env python3
"""Arma bq_tablero.sql juntando los bloques de la carpeta bloques/ en orden (01, 02, ... 15).

Uso:  python3 build.py
Cada bloque tiene arriba su explicación (comentarios) y, después de la línea '-- >>> SQL', su parte de la query.
La query completa lleva solo una línea de título por bloque, así queda más corta.
"""
import pathlib

AQUI = pathlib.Path(__file__).parent
MARCA = '-- >>> SQL'

partes = []
for f in sorted((AQUI / 'bloques').glob('*.sql')):
    texto = f.read_text(encoding='utf-8')
    if MARCA not in texto:
        raise SystemExit(f'{f.name}: falta la línea "{MARCA}"')
    explicacion, sql = texto.split(MARCA, 1)
    titulo = explicacion.strip().splitlines()[0].lstrip('- ').strip()
    sql = sql.strip('\n')
    # el bloque 01 empieza con WITH: el título va después
    if sql.startswith('WITH'):
        partes.append('WITH\n-- ##### ' + titulo + '  (bloques/' + f.name + ')\n' + sql[4:].lstrip('\n'))
    else:
        partes.append('-- ##### ' + titulo + '  (bloques/' + f.name + ')\n' + sql)

salida = AQUI / 'bq_tablero.sql'
salida.write_text(
    '-- bq_tablero · una fila por billing. ARCHIVO GENERADO por build.py: no editar acá, editar los bloques.\n'
    + '\n\n'.join(partes) + '\n', encoding='utf-8')
print(f'{salida.name}: {len(partes)} bloques, {salida.read_text().count(chr(10))} líneas')
