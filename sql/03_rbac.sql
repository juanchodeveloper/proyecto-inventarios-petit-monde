-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 03. Control de acceso basado en roles (RBAC)
-- =====================================================================
-- Se ejecuta como superusuario (postgres), después de 01 y 02.
--
-- Roles de grupo (no inician sesión; agrupan permisos):
--   db_admin           administrador general: dueño de la estructura,
--                      gestiona usuarios y no queda limitado por RLS.
--   inventory_manager  gestor de inventario: lee, inserta y actualiza
--                      productos y stock; vende, transfiere y ve reportes.
--   auditor            solo lectura sobre movimientos, ventas y reportes.
--   operador_almacen   cajero o empleado operativo: solo registra ventas.
--                      Es el rol "sin permisos gerenciales" de la prueba 10.
--
-- Usuarios de ejemplo (sí inician sesión y heredan los permisos de su
-- grupo). Su almacén asignado se define en la fase de RLS:
--   usr_admin           -> db_admin
--   usr_gestor_central  -> inventory_manager  (Almacén Central)
--   usr_gestor_norte    -> inventory_manager  (Bodega Norte)
--   usr_gestor_regional -> inventory_manager  (los dos almacenes)
--   usr_cajero_norte    -> operador_almacen   (Bodega Norte)
--
-- Principio de mínimo privilegio: nadie tiene nada por defecto; cada
-- permiso se otorga de forma explícita y ningún rol operativo puede
-- borrar (DELETE) datos.
-- =====================================================================

SET search_path TO inventario;

-- ---------------------------------------------------------------------
-- 1. Limpieza para poder volver a ejecutar el script
-- ---------------------------------------------------------------------
-- Los roles existen en todo el servidor, no solo en esta base. Si ya
-- existen, sus objetos pasan a postgres (REASSIGN, para no borrar las
-- tablas), se les quitan los permisos (DROP OWNED) y se eliminan.
DO $$
DECLARE
    r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['usr_prueba_admin', 'usr_admin', 'usr_gestor_central', 'usr_gestor_norte',
                             'usr_gestor_regional', 'usr_cajero_norte',
                             'operador_almacen', 'auditor', 'inventory_manager', 'db_admin']
    LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('REASSIGN OWNED BY %I TO CURRENT_USER', r);
            EXECUTE format('DROP OWNED BY %I', r);
            EXECUTE format('DROP ROLE %I', r);
        END IF;
    END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 2. Roles de grupo y usuarios
-- ---------------------------------------------------------------------
-- CREATEROLE y BYPASSRLS son atributos que no se heredan: para usarlos
-- hay que hacer SET ROLE db_admin.
CREATE ROLE db_admin          NOLOGIN CREATEROLE BYPASSRLS;
CREATE ROLE inventory_manager NOLOGIN;
CREATE ROLE auditor           NOLOGIN;
CREATE ROLE operador_almacen  NOLOGIN;

-- En producción cada usuario recibiría su contraseña con
-- ALTER ROLE ... PASSWORD; aquí no se define para no dejarla en el script.
CREATE ROLE usr_admin           LOGIN IN ROLE db_admin;
CREATE ROLE usr_gestor_central  LOGIN IN ROLE inventory_manager;
CREATE ROLE usr_gestor_norte    LOGIN IN ROLE inventory_manager;
CREATE ROLE usr_gestor_regional LOGIN IN ROLE inventory_manager;
CREATE ROLE usr_cajero_norte    LOGIN IN ROLE operador_almacen;

-- Desde PostgreSQL 16, CREATEROLE solo deja administrar los roles sobre
-- los que se tiene ADMIN OPTION. Con esto db_admin puede agregar o quitar
-- miembros y modificar estos roles, sin heredar sus permisos.
GRANT inventory_manager, auditor, operador_almacen,
      usr_gestor_central, usr_gestor_norte, usr_gestor_regional, usr_cajero_norte
    TO db_admin WITH ADMIN TRUE, INHERIT FALSE, SET FALSE;

-- ---------------------------------------------------------------------
-- 3. Denegar por defecto
-- ---------------------------------------------------------------------
-- PostgreSQL deja que cualquiera (PUBLIC) se conecte a una base nueva y
-- ejecute las funciones nuevas. Se quita todo eso.
-- current_database() permite correr el script en una base con otro nombre.
DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
END $$;
REVOKE ALL ON SCHEMA inventario FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA inventario FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES IN SCHEMA inventario FROM PUBLIC;
-- también para las funciones y procedimientos que se creen después
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON ROUTINES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE db_admin REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

-- ---------------------------------------------------------------------
-- 4. db_admin: control total de la estructura
-- ---------------------------------------------------------------------
-- Pasa a ser dueño del esquema y de todas sus tablas y vistas, así que
-- puede crear, modificar, borrar y dar o quitar permisos sobre ellas.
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

-- ---------------------------------------------------------------------
-- 5. Acceso a la base y al esquema para los demás roles
-- ---------------------------------------------------------------------
-- TEMPORARY permite crear tablas temporales, que usan los reportes.
-- El operador no ejecuta reportes, por eso no lo recibe.
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO inventory_manager, auditor',
                   current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO operador_almacen', current_database());
END $$;
GRANT USAGE ON SCHEMA inventario TO inventory_manager, auditor, operador_almacen;

-- ---------------------------------------------------------------------
-- 6. inventory_manager
-- ---------------------------------------------------------------------
GRANT SELECT ON categoria, subcategoria, proveedor, almacen TO inventory_manager;
-- productos y stock: leer, insertar y actualizar (lo que pide el enunciado)
GRANT SELECT, INSERT, UPDATE ON producto, inventario TO inventory_manager;
-- las órdenes de compra solo se consultan (unidades pendientes del Reporte 1)
GRANT SELECT ON orden_compra, orden_compra_detalle TO inventory_manager;
-- ventas, transferencias y bitácora: se registran, nunca se modifican
GRANT SELECT, INSERT ON venta, venta_detalle, transferencia, movimiento_inventario
    TO inventory_manager;
GRANT SELECT ON v_inventario_valorizado TO inventory_manager;

-- ---------------------------------------------------------------------
-- 7. auditor: solo lectura
-- ---------------------------------------------------------------------
GRANT SELECT ON categoria, subcategoria, proveedor, almacen, producto, inventario,
                orden_compra, orden_compra_detalle, venta, venta_detalle,
                transferencia, movimiento_inventario, v_inventario_valorizado
    TO auditor;

-- ---------------------------------------------------------------------
-- 8. operador_almacen: solo lo necesario para vender
-- ---------------------------------------------------------------------
-- Ve productos y existencias sin costos, registra la venta y su
-- movimiento, y solo puede cambiar la columna "cantidad" del stock.
GRANT SELECT ON categoria, subcategoria, almacen, inventario TO operador_almacen;
GRANT SELECT (producto_id, sku, nombre, subcategoria_id, precio_venta)
    ON producto TO operador_almacen;
GRANT UPDATE (cantidad) ON inventario TO operador_almacen;
GRANT SELECT, INSERT ON venta, venta_detalle, movimiento_inventario TO operador_almacen;

-- Los permisos de EXECUTE sobre los reportes y las rutinas se otorgan en
-- los scripts donde se crean (05 y 06).
