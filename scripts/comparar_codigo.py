"""Comprueba que un cambio en los .sql solo tocó comentarios.

Compara cada archivo de sql/ con su versión en un commit de git (HEAD por
defecto), quitando comentarios de línea (--), espacios repetidos y líneas
vacías. Si el código que queda es igual, el cambio fue solo de comentarios.

Uso: python scripts/comparar_codigo.py [commit]
"""
import re
import subprocess
import sys
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
commit = sys.argv[1] if len(sys.argv) > 1 else "HEAD"


def solo_codigo(texto):
    lineas = []
    for linea in texto.splitlines():
        linea = re.sub(r"--.*$", "", linea).strip()   # ningún literal del proyecto contiene "--"
        linea = re.sub(r"\s+", " ", linea)
        if linea:
            lineas.append(linea)
    return lineas


iguales = True
for archivo in sorted((RAIZ / "sql").glob("0*.sql")):
    ruta = f"sql/{archivo.name}"
    antes = subprocess.run(["git", "show", f"{commit}:{ruta}"], cwd=RAIZ,
                           capture_output=True).stdout.decode("utf-8")
    despues = archivo.read_text(encoding="utf-8")
    a, b = solo_codigo(antes), solo_codigo(despues)
    estado = "igual" if a == b else "DISTINTO"
    if a != b:
        iguales = False
    print(f"{archivo.name:22} código {estado}  "
          f"(líneas: {len(antes.splitlines())} -> {len(despues.splitlines())})")
print("Solo cambiaron comentarios." if iguales else "OJO: cambió código.")
