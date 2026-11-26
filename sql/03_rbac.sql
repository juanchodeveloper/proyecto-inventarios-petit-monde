-- 03_rbac.sql
-- Roles y permisos con mínimo privilegio. Se corre como postgres.
--   db_admin           administrador: dueño de la estructura, crea usuarios, no lo limita el RLS
--   inventory_manager  gestor: lee, inserta y actualiza productos y stock; vende, transfiere y ve reportes
--   auditor            solo lectura
--   operador_almacen   cajero: solo vende (es el rol de la prueba 10)

SET search_path TO inventario;

-- Roles de grupo y usuarios -----------------------------------------------

-- Los roles son de todo el servidor y otro proyecto puede usar los mismos nombres
-- del enunciado. Por eso no se borran ni se les quitan permisos (DROP OWNED también
-- tocaría otras bases): se avisa cuáles ya existen, se crean los que faltan y
-- después se fijan sus atributos y membresías. Los objetos de esta base ya se
-- borraron con el DROP SCHEMA de 01.
DROP ROLE IF EXISTS usr_prueba_admin;   -- lo crea y lo borra la prueba 1
DO $$
DECLARE
    r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['db_admin', 'inventory_manager', 'auditor', 'operador_almacen',
                             'usr_admin', 'usr_gestor_central', 'usr_gestor_norte',
                             'usr_gestor_regional', 'usr_cajero_norte']
    LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            RAISE NOTICE 'El rol % ya existe en el servidor; se reutiliza.', r;
        ELSE
            EXECUTE format('CREATE ROLE %I', r);
        END IF;
    END LOOP;
END $$;

-- CREATEROLE y BYPASSRLS no se heredan: se usan con SET ROLE db_admin
ALTER ROLE db_admin          NOLOGIN CREATEROLE BYPASSRLS;
ALTER ROLE inventory_manager NOLOGIN;
ALTER ROLE auditor           NOLOGIN;
ALTER ROLE operador_almacen  NOLOGIN;

-- Usuarios de prueba; la contraseña no se deja en el script
ALTER ROLE usr_admin           LOGIN;
ALTER ROLE usr_gestor_central  LOGIN;
ALTER ROLE usr_gestor_norte    LOGIN;
ALTER ROLE usr_gestor_regional LOGIN;
ALTER ROLE usr_cajero_norte    LOGIN;
GRANT db_admin          TO usr_admin;
GRANT inventory_manager TO usr_gestor_central, usr_gestor_norte, usr_gestor_regional;
GRANT operador_almacen  TO usr_cajero_norte;

-- Desde PostgreSQL 16, CREATEROLE necesita ADMIN OPTION para administrar un rol.
-- db_admin puede manejar estos roles sin heredar sus permisos.
GRANT inventory_manager, auditor, operador_almacen,
      usr_gestor_central, usr_gestor_norte, usr_gestor_regional, usr_cajero_norte
    TO db_admin WITH ADMIN TRUE, INHERIT FALSE, SET FALSE;

-- Denegar por defecto -----------------------------------------------------

-- PUBLIC puede conectarse a una base nueva y ejecutar funciones; se le quita todo.
-- current_database() deja correr el script en una base con otro nombre.
DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
END $$;
REVOKE ALL ON SCHEMA inventario FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA inventario FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES IN SCHEMA inventario FROM PUBLIC;
-- también para las rutinas que se creen después
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON ROUTINES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE db_admin REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

-- db_admin: dueño del esquema, las tablas y la vista ----------------------

ALTER SCHEMA inventario OWNER TO db_admin;

DO $$
DECLARE
    t RECORD;
BEGIN
    FOR t IN SELECT c.relname
             FROM pg_class c
             WHERE c.relnamespace = 'inventario'::regnamespace
               AND c.relkind IN ('r', 'v')
    LOOP
        EXECUTE format('ALTER TABLE inventario.%I OWNER TO db_admin', t.relname);
    END LOOP;
END $$;

DO $$
BEGIN
    EXECUTE format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO db_admin', current_database());
END $$;

-- Acceso a la base y al esquema -------------------------------------------

-- TEMPORARY es para las tablas temporales de los reportes; el operador no los usa
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO inventory_manager, auditor',
                   current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO operador_almacen', current_database());
END $$;
GRANT USAGE ON SCHEMA inventario TO inventory_manager, auditor, operador_almacen;

-- inventory_manager -------------------------------------------------------

GRANT SELECT ON categoria, subcategoria, proveedor, almacen TO inventory_manager;
GRANT SELECT, INSERT, UPDATE ON producto, inventario TO inventory_manager;
-- las órdenes de compra solo se consultan (Reporte 1)
GRANT SELECT ON orden_compra, orden_compra_detalle TO inventory_manager;
-- ventas, transferencias y movimientos se registran, nunca se modifican
GRANT SELECT, INSERT ON venta, venta_detalle, transferencia, movimiento_inventario
    TO inventory_manager;
GRANT SELECT ON v_inventario_valorizado TO inventory_manager;

-- auditor -----------------------------------------------------------------

-- Solo lectura sobre lo que usan el Reporte 2 y el historial de movimientos
-- (Fase 2: "solo lectura sobre reportes y movimientos"). No ve costos, proveedores
-- ni compras: el Reporte 1 se le niega justamente porque maneja costos.
GRANT SELECT ON categoria, subcategoria, almacen, inventario,
                venta, venta_detalle, transferencia, movimiento_inventario
    TO auditor;
GRANT SELECT (producto_id, sku, nombre, subcategoria_id, precio_venta)
    ON producto TO auditor;

-- operador_almacen --------------------------------------------------------

-- Ve productos sin el costo y solo puede cambiar la cantidad del stock
GRANT SELECT ON categoria, subcategoria, almacen, inventario TO operador_almacen;
GRANT SELECT (producto_id, sku, nombre, subcategoria_id, precio_venta)
    ON producto TO operador_almacen;
GRANT UPDATE (cantidad) ON inventario TO operador_almacen;
GRANT SELECT, INSERT ON venta, venta_detalle, movimiento_inventario TO operador_almacen;

-- El EXECUTE de reportes y rutinas se da en 05 y 06, donde se crean.
