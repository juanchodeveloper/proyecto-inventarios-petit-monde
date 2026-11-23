-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 07. Pruebas funcionales 1 a 15
-- =====================================================================
-- Se ejecuta conectado como postgres, sobre la base recién cargada con
-- los scripts 01 a 06. Cada prueba cambia al rol que le corresponde con
-- SET ROLE e imprime su número con RAISE NOTICE antes de la llamada. El
-- NOTICE muestra también current_user, para que se vea con qué usuario
-- corre cada prueba.
--
-- Usuarios de prueba (creados en 03_rbac.sql):
--   db_admin            rol de administración
--   usr_gestor_norte    miembro de inventory_manager, asignado solo a la
--                       Bodega Norte (ID 2)
--   usr_cajero_norte    miembro de operador_almacen (prueba 10)
--   auditor             rol de auditoría
--
-- En las pruebas 2, 3, 6, 10, 11, 14 y 15 el resultado esperado es un
-- error. La instrucción que debe fallar va dentro de un bloque DO con
-- EXCEPTION, que imprime el mensaje del motor como "ERROR obtenido: ...".
-- Así el script no se detiene en el primer error esperado y llega hasta
-- la prueba 15, tanto en psql como en pgAdmin.
-- =====================================================================

SET search_path TO inventario;


-- =====================================================================
-- i. Rol db_admin
-- =====================================================================

-- ---------------------------------------------------------------------
-- Prueba 1: control total del administrador sobre la estructura, los
-- usuarios, los privilegios y los reportes
-- ---------------------------------------------------------------------
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 1 (%): el administrador crea objetos, asigna privilegios y consulta reportes', current_user; END $$;

-- gestión de usuarios
CREATE ROLE usr_prueba_admin LOGIN;
GRANT auditor TO usr_prueba_admin;

-- creación de objetos y GRANT / REVOKE
CREATE TABLE prueba_admin (prueba_id INT PRIMARY KEY, descripcion VARCHAR(50));
GRANT SELECT ON prueba_admin TO auditor;
REVOKE SELECT ON prueba_admin FROM auditor;

-- sin restricciones de RLS: ve las existencias de los dos almacenes
SELECT a.nombre AS almacen, count(*) AS productos, sum(i.cantidad) AS unidades
FROM inventario i JOIN almacen a USING (almacen_id)
GROUP BY a.nombre ORDER BY a.nombre;

-- reportes de toda la empresa
SELECT almacen, sku, estado, cantidad_a_pedir, costo_reposicion_usd
FROM sp_reporte_valoracion_reabastecimiento(NULL, 10.0);
SELECT sku, categoria, total_salidas_unidades, clasificacion_abc
FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, NULL);

-- se eliminan los objetos de la prueba
DROP TABLE prueba_admin;
DROP ROLE usr_prueba_admin;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 2: el gestor de inventario no puede crear usuarios ni cambiar
-- la estructura
-- ---------------------------------------------------------------------
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 2 (%): el gestor de inventario intenta crear un usuario y modificar el esquema', current_user; END $$;

DO $$
BEGIN
    CREATE ROLE usr_intruso LOGIN;                           -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;

DO $$
BEGIN
    ALTER TABLE producto ADD COLUMN descuento NUMERIC(5,2);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 3: una venta que supera las existencias se revierte completa,
-- aunque la ejecute el administrador
-- ---------------------------------------------------------------------
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 3 (%): venta de 3 productos donde el tercero supera la existencia física', current_user; END $$;

-- existencias antes del intento
SELECT p.sku, i.cantidad
FROM inventario i JOIN producto p USING (producto_id)
WHERE i.almacen_id = 1 AND p.sku IN ('ELE-101', 'ELE-105', 'OFF-201')
ORDER BY p.sku;

BEGIN;
DO $$
DECLARE
    v_venta_id INT;   -- recibe el parámetro de salida del procedimiento
BEGIN
    CALL sp_procesar_venta(1, ARRAY['ELE-101', 'ELE-105', 'OFF-201'], ARRAY[2, 1, 50], v_venta_id);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
ROLLBACK;

-- existencias después: no cambió nada y no quedó ninguna venta
SELECT p.sku, i.cantidad
FROM inventario i JOIN producto p USING (producto_id)
WHERE i.almacen_id = 1 AND p.sku IN ('ELE-101', 'ELE-105', 'OFF-201')
ORDER BY p.sku;
SELECT count(*) AS ventas_registradas FROM venta;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 4: reporte de valoración y presupuesto de compra del Almacén
-- Central con un margen de alerta del 10 %
-- ---------------------------------------------------------------------
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 4 (%): reporte de valoración y reabastecimiento del almacén 1 con margen de 10 %%', current_user; END $$;

SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 5: transferencia de 5 unidades del almacén 1 al almacén 2
-- ---------------------------------------------------------------------
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 5 (%): transferencia de 5 unidades de ELE-101 del almacén 1 al almacén 2', current_user; END $$;

BEGIN;
CALL sp_transferir_inventario(1, 2, 'ELE-101', 5);
COMMIT;

-- el stock bajó en el origen y apareció en el destino
SELECT a.nombre AS almacen, i.cantidad
FROM inventario i JOIN almacen a USING (almacen_id)
WHERE i.producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101')
ORDER BY i.almacen_id;

-- la transferencia y sus dos movimientos
SELECT t.transferencia_id, t.almacen_origen_id, t.almacen_destino_id, t.cantidad, t.fecha, t.usuario
FROM transferencia t;
SELECT m.movimiento_id, m.almacen_id, m.tipo, m.cantidad, m.transferencia_id
FROM movimiento_inventario m
WHERE m.transferencia_id IS NOT NULL
ORDER BY m.movimiento_id;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 6: transferencia de 5000 unidades (más de lo que hay)
-- ---------------------------------------------------------------------
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 6 (%): intento de transferir 5000 unidades de ELE-101 del almacén 1 al almacén 2', current_user; END $$;

BEGIN;
-- Intento de traslado con sobrecupo
DO $$
DECLARE
    v_transferencia_id INT;
BEGIN
    CALL sp_transferir_inventario(1, 2, 'ELE-101', 5000, v_transferencia_id);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
ROLLBACK;

-- los dos almacenes quedan igual que después de la prueba 5
SELECT a.nombre AS almacen, i.cantidad
FROM inventario i JOIN almacen a USING (almacen_id)
WHERE i.producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101')
ORDER BY i.almacen_id;
SELECT count(*) AS transferencias_registradas FROM transferencia;
RESET ROLE;


-- =====================================================================
-- ii. Rol inventory_manager
-- =====================================================================

-- ---------------------------------------------------------------------
-- Prueba 7: el RLS solo deja ver las existencias de la sucursal asignada
-- ---------------------------------------------------------------------
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 7 (%): consulta de existencias de un gestor asignado al Almacén Norte (ID 2)', current_user; END $$;

-- la consulta no tiene WHERE; el filtro lo pone el RLS
SELECT i.almacen_id, p.sku, p.nombre, i.cantidad, i.stock_minimo
FROM inventario i JOIN producto p USING (producto_id)
ORDER BY i.almacen_id, p.sku;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 8: el gestor no puede ver ni modificar registros de otra bodega
-- ---------------------------------------------------------------------
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 8 (%): el gestor del Almacén Norte intenta consultar y actualizar el Almacén Central (ID 1)', current_user; END $$;

SELECT * FROM inventario WHERE almacen_id = 1;             -- 0 filas
UPDATE inventario SET cantidad = 0 WHERE almacen_id = 1;   -- UPDATE 0
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 9: venta de 2 unidades en la sucursal del gestor
-- ---------------------------------------------------------------------
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 9 (%): venta de 2 unidades de ACC-301 en el almacén 2', current_user; END $$;

BEGIN;
CALL sp_procesar_venta(2, ARRAY['ACC-301'], ARRAY[2]);
COMMIT;

-- la venta, el stock descontado y el movimiento SALIDA
SELECT v.venta_id, v.almacen_id, v.fecha, v.usuario, d.cantidad, d.precio_unitario
FROM venta v JOIN venta_detalle d USING (venta_id);
SELECT p.sku, i.cantidad
FROM inventario i JOIN producto p USING (producto_id)
WHERE p.sku = 'ACC-301';
SELECT m.movimiento_id, m.almacen_id, m.tipo, m.cantidad, m.venta_id, m.usuario
FROM movimiento_inventario m
WHERE m.venta_id IS NOT NULL;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 10: un rol operativo no puede ejecutar los reportes
-- ---------------------------------------------------------------------
-- El enunciado también dice que inventory_manager sí puede usar los
-- reportes de gestión. Por eso esta prueba corre con operador_almacen,
-- el rol operativo de los cajeros (decisión D3 del informe).
SET ROLE usr_cajero_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 10 (%): un rol operativo sin permisos analíticos intenta ejecutar el reporte de valoración', current_user; END $$;

DO $$
BEGIN
    PERFORM * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
RESET ROLE;


-- =====================================================================
-- iii. Rol auditor
-- =====================================================================

-- ---------------------------------------------------------------------
-- Prueba 11: el auditor no puede insertar en la tabla de productos
-- ---------------------------------------------------------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 11 (%): el auditor intenta insertar un producto', current_user; END $$;

DO $$
BEGIN
    INSERT INTO producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
    VALUES ('ELE-999', 'Producto de prueba', 1, 1, 10.00, 20.00);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 12: el auditor consulta el historial de movimientos
-- ---------------------------------------------------------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 12 (%): consulta de los movimientos de inventario', current_user; END $$;

-- resumen por almacén y tipo (ve las dos sucursales)
SELECT a.nombre AS almacen, m.tipo, count(*) AS movimientos, sum(m.cantidad) AS unidades
FROM movimiento_inventario m JOIN almacen a USING (almacen_id)
GROUP BY a.nombre, m.tipo
ORDER BY a.nombre, m.tipo;

-- los últimos movimientos, incluidos los de las pruebas 5 y 9
SELECT m.movimiento_id, m.fecha, a.nombre AS almacen, p.sku, m.tipo, m.cantidad,
       m.usuario, m.venta_id, m.transferencia_id
FROM movimiento_inventario m
JOIN almacen a  USING (almacen_id)
JOIN producto p USING (producto_id)
ORDER BY m.movimiento_id DESC
LIMIT 5;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 13: el auditor ejecuta el reporte de rotación
-- ---------------------------------------------------------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 13 (%): reporte de rotación de Electrónica en el primer trimestre de 2026', current_user; END $$;

SELECT * FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, 2);
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 14: el reporte de rotación rechaza un rango de fechas ilógico
-- ---------------------------------------------------------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 14 (%): reporte de rotación con la fecha de inicio posterior a la fecha fin', current_user; END $$;

-- Se imprime también la primera línea del CONTEXT, donde PostgreSQL
-- indica la función y la línea del RAISE.
DO $$
DECLARE
    v_contexto TEXT;
BEGIN
    PERFORM * FROM sp_reporte_rotacion_inventario('2026-05-01'::DATE, '2026-01-01'::DATE, NULL);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_contexto = PG_EXCEPTION_CONTEXT;
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    RAISE NOTICE 'CONTEXT: %', split_part(v_contexto, E'\n', 1);
END $$;
RESET ROLE;

-- ---------------------------------------------------------------------
-- Prueba 15: el auditor no puede ejecutar rutinas de venta ni de
-- transferencia
-- ---------------------------------------------------------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 15 (%): el auditor intenta procesar una venta y una transferencia', current_user; END $$;

DO $$
DECLARE
    v_venta_id INT;
BEGIN
    CALL sp_procesar_venta(2, ARRAY['ACC-301'], ARRAY[1], v_venta_id);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;

DO $$
DECLARE
    v_transferencia_id INT;
BEGIN
    CALL sp_transferir_inventario(1, 2, 'ELE-101', 1, v_transferencia_id);  -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
RESET ROLE;
