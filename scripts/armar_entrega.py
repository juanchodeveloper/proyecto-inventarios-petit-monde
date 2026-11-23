"""Une los scripts 01 a 07 en el .sql único de la entrega."""
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
SALIDA = RAIZ / "entrega" / "Proyecto_III_Petit_Monde.sql"
PARTES = [
    ("01_esquema.sql", "1. Esquema normalizado"),
    ("02_datos.sql", "2. Datos de prueba"),
    ("03_rbac.sql", "3. Roles y permisos (RBAC)"),
    ("04_rls.sql", "4. Seguridad a nivel de fila (RLS)"),
    ("05_reportes.sql", "5. Reportes (procedimientos almacenados)"),
    ("06_transacciones.sql", "6. Rutinas transaccionales"),
    ("07_pruebas.sql", "7. Pruebas funcionales 1 a 15"),
]

ENCABEZADO = """\
-- =====================================================================
-- Instituto Tecnológico de Costa Rica
-- Escuela de Administración de Tecnologías de Información
-- Bases de Datos
-- Proyecto III: Auditoría diagnóstica y análisis de deficiencias en el
-- sistema de gestión de inventarios (Petit Monde)
--
-- Profesora:   Jacqueline Tatiana Solís Céspedes
-- Estudiantes: Andres Belisario Bello Ramirez
--              Juan Pablo Picado Salas
-- Motor:       PostgreSQL 18
-- =====================================================================
-- Cómo ejecutarlo:
--   1. Crear la base una sola vez:  CREATE DATABASE petit_monde;
--   2. Correr este archivo completo con psql, conectado como postgres:
--        psql -U postgres -d petit_monde -f Proyecto_III_Petit_Monde.sql
--
--   El script se puede correr varias veces: borra y vuelve a crear el
--   esquema y los roles. Las pruebas de la sección 7 incluyen errores
--   esperados; psql los muestra y continúa con la prueba siguiente.
--
-- Contenido:
{indice}
-- =====================================================================
"""


def main():
    indice = "\n".join(f"--   {titulo}" for _, titulo in PARTES)
    bloques = [ENCABEZADO.format(indice=indice)]
    for archivo, _ in PARTES:
        texto = (RAIZ / "sql" / archivo).read_text(encoding="utf-8-sig")
        bloques.append("\n\n" + texto.strip() + "\n")
    SALIDA.parent.mkdir(exist_ok=True)
    SALIDA.write_text("".join(bloques), encoding="utf-8", newline="\n")
    print(f"{SALIDA.relative_to(RAIZ)}: {sum(1 for _ in SALIDA.open(encoding='utf-8'))} líneas")


if __name__ == "__main__":
    main()
