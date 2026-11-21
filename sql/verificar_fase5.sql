-- Verificación de la Fase 5 (no forma parte del entregable).
-- Correr sobre una base recién cargada con los scripts 01 a 06.
SET search_path TO inventario;
\set ON_ERROR_STOP 0

\echo '=== Stock inicial ==='
SELECT a.nombre AS almacen, p.sku, i.cantidad
FROM inventario i JOIN producto p USING (producto_id) JOIN almacen a USING (almacen_id)
ORDER BY a.almacen_id, p.sku;

\echo '=== 1. Venta correcta del gestor de Bodega Norte (2 productos) ==='
SET ROLE usr_gestor_norte;
BEGIN;
CALL sp_procesar_venta(2, ARRAY['ACC-301', 'ACC-302'], ARRAY[2, 1]);
COMMIT;
SELECT v.venta_id, v.almacen_id, v.usuario, d.producto_id, d.cantidad, d.precio_unitario
FROM venta v JOIN venta_detalle d USING (venta_id)
WHERE v.usuario = 'usr_gestor_norte';
SELECT producto_id, almacen_id, tipo, cantidad, venta_id, usuario
FROM movimiento_inventario WHERE usuario = 'usr_gestor_norte' ORDER BY movimiento_id;
RESET ROLE;

\echo '=== 2. Pedido de 3 productos donde el tercero no alcanza: ROLLBACK total ==='
SET ROLE db_admin;
SELECT count(*) AS ventas_antes FROM venta;
BEGIN;
CALL sp_procesar_venta(1, ARRAY['ELE-101', 'ELE-105', 'OFF-201'], ARRAY[2, 1, 50]);  -- DEBE FALLAR
ROLLBACK;
SELECT count(*) AS ventas_despues FROM venta;
SELECT p.sku, i.cantidad FROM inventario i JOIN producto p USING (producto_id)
WHERE i.almacen_id = 1 AND p.sku IN ('ELE-101', 'ELE-105', 'OFF-201') ORDER BY p.sku;
RESET ROLE;

\echo '=== 3. Validaciones de parámetros de la venta ==='
SET ROLE db_admin;
CALL sp_procesar_venta(1, ARRAY['ELE-101', 'ELE-101'], ARRAY[1, 1]);   -- DEBE FALLAR (repetido)
CALL sp_procesar_venta(1, ARRAY['ELE-101'], ARRAY[0]);                 -- DEBE FALLAR (cantidad)
CALL sp_procesar_venta(1, ARRAY['XXX-999'], ARRAY[1]);                 -- DEBE FALLAR (no existe)
CALL sp_procesar_venta(1, ARRAY['ELE-101', 'OFF-201'], ARRAY[1]);      -- DEBE FALLAR (largos)
RESET ROLE;

\echo '=== 4. El gestor de Bodega Norte intenta vender desde el Almacén Central (RLS) ==='
SET ROLE usr_gestor_norte;
CALL sp_procesar_venta(1, ARRAY['ELE-101'], ARRAY[1]);                 -- DEBE FALLAR
RESET ROLE;

\echo '=== 5. El cajero de Bodega Norte vende, pero no puede transferir ==='
SET ROLE usr_cajero_norte;
BEGIN;
CALL sp_procesar_venta(2, ARRAY['ACC-301'], ARRAY[1]);
COMMIT;
CALL sp_transferir_inventario(2, 1, 'ACC-301', 1);                     -- DEBE FALLAR
RESET ROLE;

\echo '=== 6. El auditor no puede vender ni transferir ==='
SET ROLE auditor;
CALL sp_procesar_venta(2, ARRAY['ACC-301'], ARRAY[1]);                 -- DEBE FALLAR
CALL sp_transferir_inventario(1, 2, 'ELE-101', 1);                     -- DEBE FALLAR
RESET ROLE;

\echo '=== 7. Transferencia de db_admin: ELE-101 no existe en Bodega Norte y se crea ==='
SET ROLE db_admin;
BEGIN;
CALL sp_transferir_inventario(1, 2, 'ELE-101', 5);
COMMIT;
SELECT almacen_id, cantidad, stock_minimo, stock_optimo FROM inventario
WHERE producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101') ORDER BY almacen_id;
SELECT transferencia_id, almacen_origen_id, almacen_destino_id, cantidad, usuario FROM transferencia;
SELECT almacen_id, tipo, cantidad, transferencia_id FROM movimiento_inventario
WHERE transferencia_id IS NOT NULL ORDER BY movimiento_id;
RESET ROLE;

\echo '=== 8. Transferencia con sobrecupo (5000 unidades): ROLLBACK ==='
SET ROLE db_admin;
BEGIN;
CALL sp_transferir_inventario(1, 2, 'ELE-101', 5000);                  -- DEBE FALLAR
ROLLBACK;
SELECT almacen_id, cantidad FROM inventario
WHERE producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101') ORDER BY almacen_id;
SELECT count(*) AS transferencias FROM transferencia;
RESET ROLE;

\echo '=== 9. Conflicto de RLS: el gestor de Bodega Norte quiere enviar al Almacén Central ==='
SET ROLE usr_gestor_norte;
BEGIN;
CALL sp_transferir_inventario(2, 1, 'ACC-301', 3);                     -- DEBE FALLAR
ROLLBACK;
SELECT cantidad AS acc301_norte FROM inventario
WHERE almacen_id = 2 AND producto_id = (SELECT producto_id FROM producto WHERE sku = 'ACC-301');
RESET ROLE;

\echo '=== 10. El gestor regional (almacenes 1 y 2) sí puede transferir; el producto ya existe en destino ==='
SET ROLE usr_gestor_regional;
BEGIN;
CALL sp_transferir_inventario(2, 1, 'ELE-101', 2);
COMMIT;
SELECT almacen_id, cantidad FROM inventario
WHERE producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101') ORDER BY almacen_id;
RESET ROLE;

\echo '=== 11. Validaciones de la transferencia ==='
SET ROLE db_admin;
CALL sp_transferir_inventario(1, 1, 'ELE-101', 1);                     -- DEBE FALLAR (mismo almacén)
CALL sp_transferir_inventario(1, 2, 'ELE-101', 0);                     -- DEBE FALLAR (cantidad)
CALL sp_transferir_inventario(1, 9, 'ELE-101', 1);                     -- DEBE FALLAR (destino)
CALL sp_transferir_inventario(2, 1, 'OFF-202', 1);                     -- DEBE FALLAR (no está en origen)
RESET ROLE;

\echo '=== 12. Los reportes siguen dando lo mismo (prueba 13 del enunciado) ==='
SET ROLE auditor;
SELECT sku, stock_promedio, total_salidas_unidades, dias_inventario_restante, clasificacion_abc
FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, 2);
RESET ROLE;

\echo '=== 13. Cuadre: la suma de movimientos coincide con el stock de cada fila ==='
SELECT p.sku, i.almacen_id, i.cantidad,
       COALESCE(SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad ELSE -m.cantidad END), 0) AS saldo_movimientos
FROM inventario i
JOIN producto p USING (producto_id)
LEFT JOIN movimiento_inventario m ON m.producto_id = i.producto_id AND m.almacen_id = i.almacen_id
GROUP BY p.sku, i.almacen_id, i.cantidad
HAVING i.cantidad <> COALESCE(SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad ELSE -m.cantidad END), 0);

\set ON_ERROR_STOP 1
