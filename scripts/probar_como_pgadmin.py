"""Ejecuta el .sql de la entrega como lo hace el Query Tool de pgAdmin 4.

pgAdmin manda el archivo completo en un solo cursor.execute() de psycopg 3
con autocommit (web/pgadmin/utils/driver/psycopg3/connection.py,
execute_async). Este script repite esa llamada con el psycopg que trae
pgAdmin y muestra los NOTICE, igual que la pestaña Messages.

Uso (con el Python de pgAdmin y su libpq en el PATH):
  python probar_como_pgadmin.py <archivo.sql> <base>
"""
import sys
import psycopg

archivo, base = sys.argv[1], sys.argv[2]
sql = open(archivo, encoding="utf-8").read()

with psycopg.connect(host="localhost", user="postgres", dbname=base, autocommit=True) as conn:
    avisos = []
    conn.add_notice_handler(lambda d: avisos.append(f"{d.severity}: {d.message_primary}"))
    try:
        with conn.cursor() as cur:
            cur.execute(sql.encode("utf-8"))
        resultado = "terminó sin errores"
    except psycopg.Error as e:
        resultado = f"SE DETUVO: {e.diag.severity}: {e.diag.message_primary}"

for a in avisos:
    print(a)
print("==>", resultado)
