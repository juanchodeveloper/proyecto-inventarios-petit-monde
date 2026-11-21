-- Verificación de la Fase 2 (no forma parte del entregable).
-- Cada bloque cambia de rol con SET ROLE y comprueba qué puede y qué no.
-- Las líneas marcadas "DEBE FALLAR" tienen que dar un error de permisos.
SET search_path TO inventario;
\set ON_ERROR_STOP 0

\echo '=== db_admin ==='
SET ROLE db_admin;
SELECT current_user;
CREATE TABLE prueba_admin (id INT);                            -- crea estructura
GRANT SELECT ON prueba_admin TO auditor;                       -- da permisos
REVOKE SELECT ON prueba_admin FROM auditor;                    -- los quita
DROP TABLE prueba_admin;
CREATE ROLE usr_temporal LOGIN;                                -- gestiona usuarios
DROP ROLE usr_temporal;
SELECT count(*) AS filas_inventario FROM inventario;
RESET ROLE;

\echo '=== inventory_manager ==='
SET ROLE usr_gestor_norte;
SELECT current_user;
CREATE ROLE usr_intruso LOGIN;                                 -- DEBE FALLAR
CREATE TABLE inventario.tabla_intrusa (id INT);                -- DEBE FALLAR
DROP TABLE inventario.producto;                                -- DEBE FALLAR
DELETE FROM inventario.movimiento_inventario;                  -- DEBE FALLAR
BEGIN;
UPDATE inventario.producto SET precio_venta = precio_venta WHERE sku = 'ACC-301';   -- permitido
INSERT INTO inventario.producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
VALUES ('ACC-399', 'Producto de prueba', 5, 3, 1, 2);                               -- permitido
ROLLBACK;
RESET ROLE;

\echo '=== auditor ==='
SET ROLE auditor;
SELECT current_user;
SELECT count(*) AS movimientos FROM inventario.movimiento_inventario;   -- permitido
SELECT sku, valor_total_stock, estado_stock FROM inventario.v_inventario_valorizado ORDER BY sku LIMIT 3;
INSERT INTO inventario.producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
VALUES ('ACC-398', 'Intento auditor', 5, 3, 1, 2);             -- DEBE FALLAR
UPDATE inventario.inventario SET cantidad = 0;                 -- DEBE FALLAR
RESET ROLE;

\echo '=== operador_almacen ==='
SET ROLE usr_cajero_norte;
SELECT current_user;
SELECT count(*) AS productos FROM inventario.producto;         -- permitido
SELECT * FROM inventario.v_inventario_valorizado;              -- DEBE FALLAR (costos)
UPDATE inventario.inventario SET stock_minimo = 0;             -- DEBE FALLAR (solo cantidad)
UPDATE inventario.producto SET precio_venta = 1;               -- DEBE FALLAR
RESET ROLE;

\echo '=== usuario sin rol (PUBLIC) ==='
CREATE ROLE usr_sin_permisos LOGIN;
SET ROLE usr_sin_permisos;
SELECT count(*) FROM inventario.producto;                      -- DEBE FALLAR
RESET ROLE;
DROP ROLE usr_sin_permisos;

\set ON_ERROR_STOP 1
