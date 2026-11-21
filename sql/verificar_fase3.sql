-- Verificación de la Fase 3 (no forma parte del entregable).
-- La misma consulta, ejecutada por distintos roles, devuelve filas distintas.
SET search_path TO inventario;
\set ON_ERROR_STOP 0

\echo '=== 1. Misma consulta, distintos roles ==='
SET ROLE db_admin;
SELECT current_user, almacen, count(*) AS productos, sum(valor_total_stock) AS valor
FROM v_inventario_valorizado GROUP BY almacen ORDER BY almacen;
RESET ROLE;

SET ROLE usr_gestor_central;
SELECT current_user, almacen, count(*) AS productos, sum(valor_total_stock) AS valor
FROM v_inventario_valorizado GROUP BY almacen ORDER BY almacen;
RESET ROLE;

SET ROLE usr_gestor_norte;
SELECT current_user, almacen, count(*) AS productos, sum(valor_total_stock) AS valor
FROM v_inventario_valorizado GROUP BY almacen ORDER BY almacen;
RESET ROLE;

SET ROLE auditor;
SELECT current_user, almacen, count(*) AS productos, sum(valor_total_stock) AS valor
FROM v_inventario_valorizado GROUP BY almacen ORDER BY almacen;
RESET ROLE;

\echo '=== 2. Movimientos visibles por rol ==='
SET ROLE usr_gestor_norte;
SELECT current_user, almacen_id, count(*) FROM movimiento_inventario GROUP BY almacen_id;
RESET ROLE;
SET ROLE usr_cajero_norte;
SELECT current_user, almacen_id, count(*) FROM movimiento_inventario GROUP BY almacen_id;
RESET ROLE;
SET ROLE auditor;
SELECT current_user, almacen_id, count(*) FROM movimiento_inventario GROUP BY almacen_id ORDER BY 2;
RESET ROLE;

\echo '=== 3. Gestor de Bodega Norte intenta tocar el Almacén Central ==='
SET ROLE usr_gestor_norte;
-- ELE-101 existe en el Almacén Central (ID 1): para este usuario no existe
SELECT * FROM inventario WHERE almacen_id = 1;                        -- 0 filas
UPDATE inventario SET cantidad = 999 WHERE almacen_id = 1;            -- UPDATE 0
INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad)
VALUES (3, 1, 'SALIDA', 1);                                           -- DEBE FALLAR (RLS)
INSERT INTO transferencia (almacen_origen_id, almacen_destino_id, producto_id, cantidad)
VALUES (2, 1, 1, 1);                                                  -- DEBE FALLAR (destino ajeno)
RESET ROLE;

\echo '=== 4. El dato sigue intacto (visto por db_admin) ==='
SET ROLE db_admin;
SELECT p.sku, i.almacen_id, i.cantidad
FROM inventario i JOIN producto p USING (producto_id)
WHERE i.almacen_id = 1 ORDER BY p.sku;
RESET ROLE;

\echo '=== 5. No se puede firmar un movimiento con otro usuario ==='
SET ROLE usr_gestor_norte;
INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad, usuario)
VALUES (1, 2, 'SALIDA', 1, 'usr_gestor_central');                    -- DEBE FALLAR (RLS)
RESET ROLE;

\echo '=== 6. El gestor regional (almacenes 1 y 2) sí puede registrar una transferencia ==='
SET ROLE usr_gestor_regional;
BEGIN;
INSERT INTO transferencia (almacen_origen_id, almacen_destino_id, producto_id, cantidad)
VALUES (1, 2, 3, 1);                                                  -- permitido
ROLLBACK;
RESET ROLE;

\echo '=== 7. El cajero no ve el costo de los productos ==='
SET ROLE usr_cajero_norte;
SELECT sku, nombre, precio_venta FROM producto ORDER BY sku LIMIT 2;  -- permitido
SELECT sku, costo_unitario FROM producto;                             -- DEBE FALLAR
RESET ROLE;

\echo '=== 8. Cada usuario solo ve su propia asignación ==='
SET ROLE usr_gestor_norte;
SELECT * FROM usuario_almacen;
RESET ROLE;

\set ON_ERROR_STOP 1
