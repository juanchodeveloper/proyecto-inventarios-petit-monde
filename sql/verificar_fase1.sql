-- Verificación de la Fase 1 (no forma parte del entregable).
-- Reconstruye la tabla plana del Anexo 1 a partir del esquema normalizado
-- y revisa que el historial de movimientos cuadre con las existencias.
SET search_path TO inventario;

\echo '--- 1. Tabla del anexo reconstruida con JOIN (debe coincidir con el Anexo 1) ---'
SELECT p.sku, p.nombre AS producto, c.nombre AS categoria, s.nombre AS subcategoria,
       a.nombre AS almacen, a.ciudad || ', ' || a.pais AS ubicacion,
       i.pasillo, i.estante, i.cantidad, i.stock_minimo,
       p.costo_unitario, p.precio_venta,
       i.cantidad * p.costo_unitario AS valor_total_stock,
       pr.nombre AS proveedor, pr.contacto, pr.telefono, pr.pais AS pais_proveedor,
       ue.fecha::date AS fecha_ultima_entrada, ue.cantidad AS cantidad_ultima_entrada,
       CASE WHEN i.cantidad = 0 THEN 'Agotado'
            WHEN i.cantidad < i.stock_minimo THEN 'Reordenar'
            ELSE 'En Stock' END AS estado_stock
FROM inventario i
JOIN producto p      ON p.producto_id = i.producto_id
JOIN subcategoria s  ON s.subcategoria_id = p.subcategoria_id
JOIN categoria c     ON c.categoria_id = s.categoria_id
JOIN almacen a       ON a.almacen_id = i.almacen_id
JOIN proveedor pr    ON pr.proveedor_id = p.proveedor_id
LEFT JOIN LATERAL (
    SELECT m.fecha, m.cantidad
    FROM movimiento_inventario m
    WHERE m.producto_id = i.producto_id AND m.almacen_id = i.almacen_id AND m.tipo = 'ENTRADA'
    ORDER BY m.fecha DESC
    LIMIT 1
) ue ON true
ORDER BY p.sku;

\echo '--- 2. Cuadre: entradas - salidas = cantidad actual (diferencia debe ser 0) ---'
SELECT p.sku, i.cantidad,
       SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad ELSE -m.cantidad END) AS saldo_movimientos,
       i.cantidad - SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad ELSE -m.cantidad END) AS diferencia
FROM inventario i
JOIN producto p ON p.producto_id = i.producto_id
JOIN movimiento_inventario m ON m.producto_id = i.producto_id AND m.almacen_id = i.almacen_id
GROUP BY p.sku, i.cantidad
ORDER BY p.sku;

\echo '--- 3. Saldo nunca negativo en ningún momento del historial (debe dar 0 filas) ---'
SELECT sku, fecha, saldo
FROM (
    SELECT p.sku, m.fecha,
           SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad ELSE -m.cantidad END)
               OVER (PARTITION BY m.producto_id, m.almacen_id ORDER BY m.fecha, m.movimiento_id) AS saldo
    FROM movimiento_inventario m
    JOIN producto p ON p.producto_id = m.producto_id
) t
WHERE saldo < 0;

\echo '--- 4. Salidas del primer trimestre 2026 (ELE-101 = 45, ELE-102 = 28, ELE-105 = 3) ---'
SELECT p.sku, SUM(m.cantidad) AS salidas_t1
FROM movimiento_inventario m
JOIN producto p ON p.producto_id = m.producto_id
WHERE m.tipo = 'SALIDA' AND m.fecha >= '2026-01-01' AND m.fecha < '2026-04-01'
GROUP BY p.sku
ORDER BY p.sku;

\echo '--- 5. Restricciones: cada intento debe fallar ---'
\set ON_ERROR_STOP 0
INSERT INTO inventario (producto_id, almacen_id, pasillo, estante, cantidad, stock_minimo, stock_optimo)
VALUES (1, 1, 'Z', '99', 5, 10, 3);                                                     -- óptimo menor que mínimo
UPDATE inventario SET cantidad = -1
WHERE producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101');           -- CHECK cantidad >= 0
INSERT INTO producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
VALUES ('ELE-101', 'Duplicado', 1, 1, 10, 20);                                          -- SKU repetido
INSERT INTO producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
VALUES ('XYZ-999', 'Precio bajo', 1, 1, 50, 20);                                        -- precio < costo
INSERT INTO transferencia (almacen_origen_id, almacen_destino_id, producto_id, cantidad)
VALUES (1, 1, 1, 5);                                                                    -- mismo almacén
DELETE FROM proveedor WHERE nombre = 'Tech Supplies Co.';                               -- tiene productos
\set ON_ERROR_STOP 1

\echo '--- 6. Anomalías resueltas: proveedor y almacén sin productos sí se pueden registrar ---'
BEGIN;
INSERT INTO proveedor (nombre, contacto, telefono, pais) VALUES ('Proveedor Nuevo', 'Contacto', '+506 8888-9999', 'Costa Rica');
INSERT INTO almacen (nombre, ciudad, pais) VALUES ('Bodega Sur', 'Pérez Zeledón', 'Costa Rica');
SELECT (SELECT count(*) FROM proveedor) AS proveedores, (SELECT count(*) FROM almacen) AS almacenes;
ROLLBACK;
