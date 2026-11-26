"""Une los scripts 01 a 07 en el .sql único de la entrega."""
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
SALIDA = RAIZ / "entrega" / "Proyecto_III_Petit_Monde.sql"
CONFIGURACION = [
    ("01_esquema.sql", "1. Esquema normalizado"),
    ("02_datos.sql", "2. Datos de prueba"),
    ("03_rbac.sql", "3. Roles y permisos (RBAC)"),
    ("04_rls.sql", "4. Seguridad a nivel de fila (RLS)"),
    ("05_reportes.sql", "5. Reportes (procedimientos almacenados)"),
    ("06_transacciones.sql", "6. Rutinas transaccionales"),
]
PRUEBAS = ("07_pruebas.sql", "7. Pruebas funcionales 1 a 15")

ENCABEZADO = """\
SET client_encoding = 'UTF8';   -- el archivo está en UTF-8 (tildes y eñes)

-- =====================================================================
-- Instituto Tecnológico de Costa Rica
-- Escuela de Administración de Tecnologías de Información
-- TI-3600 Bases de Datos
-- Proyecto III: Auditoría diagnóstica y análisis de deficiencias en el
-- sistema de gestión de inventarios (Petit Monde)
--
-- Profesora:   Jacqueline Tatiana Solís Céspedes
-- Estudiantes: Andres Belisario Bello Ramirez
--              Juan Pablo Picado Salas
-- Motor:       PostgreSQL 16 o superior (probado en 18.4)
-- =====================================================================
-- Cómo ejecutarlo:
--   1. Crear una base vacía, por ejemplo:  CREATE DATABASE petit_monde;
--   2. Conectado a esa base como postgres (superusuario), ejecutar este
--      archivo completo, de cualquiera de estas dos formas:
--        - psql -U postgres -d petit_monde -f Proyecto_III_Petit_Monde.sql
--        - pgAdmin: abrir el archivo en el Query Tool y ejecutar (F5).
--
--   Las secciones 1 a 6 van dentro de una sola transacción: si algo
--   fallara, no queda nada a medias. El script se puede correr varias
--   veces, porque borra y vuelve a crear el esquema y los roles.
--   Los mensajes de las pruebas salen como NOTICE (en pgAdmin, pestaña
--   Messages). Para ver la tabla de resultado de una prueba en pgAdmin,
--   se selecciona el bloque de esa prueba y se ejecuta solo.
--
-- Contenido:
{indice}
-- =====================================================================
"""


VERSION = """
-- La sintaxis GRANT ... WITH INHERIT FALSE, SET FALSE existe desde PostgreSQL 16
DO $$
BEGIN
    IF current_setting('server_version_num')::INT < 160000 THEN
        RAISE EXCEPTION 'Este script requiere PostgreSQL 16 o superior; este servidor es %.',
            current_setting('server_version');
    END IF;
END $$;
"""


def leer(archivo):
    return (RAIZ / "sql" / archivo).read_text(encoding="utf-8-sig").strip() + "\n"


def main():
    indice = "\n".join(f"--   {titulo}" for _, titulo in CONFIGURACION + [PRUEBAS])
    partes = [ENCABEZADO.format(indice=indice), "\nBEGIN;\n", VERSION]
    for archivo, _ in CONFIGURACION:
        partes.append("\n\n" + leer(archivo))
    partes.append("\n\nCOMMIT;   -- fin de la configuración (secciones 1 a 6)\n")
    partes.append("\n\n" + leer(PRUEBAS[0]))
    SALIDA.parent.mkdir(exist_ok=True)
    SALIDA.write_text("".join(partes), encoding="utf-8", newline="\n")
    lineas = SALIDA.read_text(encoding="utf-8").count("\n")
    print(f"{SALIDA.relative_to(RAIZ)}: {lineas} líneas")


if __name__ == "__main__":
    main()
