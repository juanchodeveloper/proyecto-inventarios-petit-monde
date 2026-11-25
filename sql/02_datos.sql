-- 02_datos.sql
-- Datos del Anexo 1 separados en sus tablas. Lo que el anexo no trae y los
-- reportes necesitan va marcado como SUPUESTO.

SET search_path TO inventario;

-- En orden alfabético, Electrónica queda con el ID 2 (el del ejemplo del Reporte 2)
INSERT INTO categoria (nombre) VALUES
    ('Accesorios'),     -- 1
    ('Electrónica'),    -- 2
    ('Muebles');        -- 3

INSERT INTO subcategoria (categoria_id, nombre) VALUES
    ((SELECT categoria_id FROM categoria WHERE nombre = 'Electrónica'), 'Monitores'),
    ((SELECT categoria_id FROM categoria WHERE nombre = 'Electrónica'), 'Periféricos'),
    ((SELECT categoria_id FROM categoria WHERE nombre = 'Electrónica'), 'Cables'),   -- SUPUESTO (ELE-105)
    ((SELECT categoria_id FROM categoria WHERE nombre = 'Muebles'),     'Oficina'),
    ((SELECT categoria_id FROM categoria WHERE nombre = 'Accesorios'),  'Periféricos'),
    ((SELECT categoria_id FROM categoria WHERE nombre = 'Accesorios'),  'Cables');

INSERT INTO proveedor (nombre, contacto, telefono, pais) VALUES
    ('Tech Supplies Co.',  'Carlos Ruiz', '+506 8888-1111', 'Costa Rica'),
    ('Muebles & Confort',  'Ana Gómez',   '+506 8888-2222', 'Costa Rica'),
    ('Importadora Global', 'Luis Mora',   '+506 8888-3333', 'Costa Rica');

-- Central = 1 y Norte = 2, como en las pruebas del enunciado
INSERT INTO almacen (nombre, ciudad, pais) VALUES
    ('Almacén Central', 'Cartago',  'Costa Rica'),   -- 1
    ('Bodega Norte',    'San José', 'Costa Rica');   -- 2

-- La subcategoría se busca por categoría y nombre: "Periféricos" y "Cables" se repiten
INSERT INTO producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
SELECT p.sku, p.nombre, s.subcategoria_id, pr.proveedor_id, p.costo, p.precio
FROM (VALUES
    ('ELE-101', 'Monitor Gamer 27" 144Hz',        'Electrónica', 'Monitores',   'Tech Supplies Co.',  180.00, 280.00),
    ('ELE-102', 'Teclado Mecánico RGB',           'Electrónica', 'Periféricos', 'Tech Supplies Co.',   35.00,  65.00),
    ('ELE-105', 'Cable DisplayPort 1.4',          'Electrónica', 'Cables',      'Tech Supplies Co.',   12.00,  25.00), -- SUPUESTO
    ('OFF-201', 'Silla Ergonómica Ejecutiva',     'Muebles',     'Oficina',     'Muebles & Confort',  110.00, 195.00),
    ('OFF-202', 'Escritorio Ajustable de Pie',    'Muebles',     'Oficina',     'Muebles & Confort',  210.00, 350.00),
    ('ACC-301', 'Mousepad XL Antideslizante',     'Accesorios',  'Periféricos', 'Importadora Global',   6.50,  15.00),
    ('ACC-302', 'Cable HDMI 2.1 2m',              'Accesorios',  'Cables',      'Importadora Global',   3.00,   8.00)
) AS p (sku, nombre, categoria, subcategoria, proveedor, costo, precio)
JOIN categoria    c  ON c.nombre = p.categoria
JOIN subcategoria s  ON s.categoria_id = c.categoria_id AND s.nombre = p.subcategoria
JOIN proveedor    pr ON pr.nombre = p.proveedor
ORDER BY p.sku;   -- IDs fijos: ACC-301 = 1, ACC-302 = 2, ELE-101 = 3, ...

-- Existencias del anexo; stock_optimo es SUPUESTO
INSERT INTO inventario (producto_id, almacen_id, pasillo, estante, cantidad, stock_minimo, stock_optimo)
SELECT pr.producto_id, a.almacen_id, i.pasillo, i.estante, i.cantidad, i.minimo, i.optimo
FROM (VALUES
    ('ELE-101', 'Almacén Central', 'A', '01', 15,  5, 20),
    ('ELE-102', 'Almacén Central', 'A', '02',  4, 10, 25),
    ('ELE-105', 'Almacén Central', 'A', '03', 35,  5, 40),   -- SUPUESTO
    ('OFF-201', 'Almacén Central', 'B', '05',  8,  3, 10),
    ('OFF-202', 'Almacén Central', 'B', '06',  0,  2,  8),
    ('ACC-301', 'Bodega Norte',    'C', '01', 45, 15, 60),
    ('ACC-302', 'Bodega Norte',    'C', '03',  8, 12, 40)
) AS i (sku, almacen, pasillo, estante, cantidad, minimo, optimo)
JOIN producto pr ON pr.sku = i.sku
JOIN almacen  a  ON a.nombre = i.almacen;

-- Órdenes de compra (SUPUESTO): dos pendientes y una recibida
INSERT INTO orden_compra (proveedor_id, almacen_id, fecha, estado)
SELECT pr.proveedor_id, a.almacen_id, o.fecha, o.estado
FROM (VALUES
    ('Tech Supplies Co.',  'Almacén Central', DATE '2026-11-10', 'PENDIENTE'),  -- 1
    ('Muebles & Confort',  'Almacén Central', DATE '2026-11-12', 'PENDIENTE'),  -- 2
    ('Importadora Global', 'Bodega Norte',    DATE '2026-09-01', 'RECIBIDA')    -- 3
) AS o (proveedor, almacen, fecha, estado)
JOIN proveedor pr ON pr.nombre = o.proveedor
JOIN almacen   a  ON a.nombre = o.almacen;

INSERT INTO orden_compra_detalle (orden_compra_id, producto_id, cantidad)
SELECT d.orden, pr.producto_id, d.cantidad
FROM (VALUES
    (1, 'ELE-102', 10),
    (2, 'OFF-202',  5),
    (3, 'ACC-302', 30)
) AS d (orden, sku, cantidad)
JOIN producto pr ON pr.sku = d.sku;

-- Historial de movimientos 2026 (SUPUESTO) ------------------------------

-- Las cantidades del primer trimestre dan las salidas (45, 28 y 3) y el stock
-- promedio (18.0, 12.0 y 35.0) de la salida esperada del Reporte 2.
-- Cuadre: inicial - ventas T1 + reabastecimiento + última entrada
--         - ventas posteriores = cantidad actual del anexo
WITH plan (sku, almacen, inicial, ventas_t1, reabast_t1, fecha_ultima, cant_ultima, ventas_post) AS (
    VALUES
    ('ELE-101', 'Almacén Central', 31, 45, 30, DATE '2026-10-15', 10, 11),
    ('ELE-102', 'Almacén Central', 25, 28,  5, DATE '2026-09-20', 20, 18),
    ('ELE-105', 'Almacén Central', 37,  3,  0, DATE '2026-06-10', 20, 19),
    ('OFF-201', 'Almacén Central', 11,  6,  0, DATE '2026-10-01',  5,  2),
    ('OFF-202', 'Almacén Central',  5,  4,  0, DATE '2026-08-10',  2,  3),
    ('ACC-301', 'Bodega Norte',    70, 60,  0, DATE '2026-10-18', 50, 15),
    ('ACC-302', 'Bodega Norte',    24, 20,  0, DATE '2026-09-05', 30, 26)
),
ids AS (
    SELECT pl.*, pr.producto_id, a.almacen_id
    FROM plan pl
    JOIN producto pr ON pr.sku = pl.sku
    JOIN almacen  a  ON a.nombre = pl.almacen
),
movs AS (
    -- entrada inicial (20/12/2025)
    SELECT producto_id, almacen_id, 'ENTRADA' AS tipo, inicial AS cantidad,
           TIMESTAMPTZ '2025-12-20 09:00' AS fecha
    FROM ids
    UNION ALL
    -- ventas de una unidad repartidas en el primer trimestre
    SELECT producto_id, almacen_id, 'SALIDA', 1,
           TIMESTAMPTZ '2026-01-01 10:00'
             + (g - 1) * (INTERVAL '89 days' / ventas_t1)
    FROM ids, generate_series(1, ventas_t1) AS g
    UNION ALL
    -- reabastecimiento del 1/3/2026 (ELE-101 y ELE-102)
    SELECT producto_id, almacen_id, 'ENTRADA', reabast_t1,
           TIMESTAMPTZ '2026-03-01 08:00'
    FROM ids
    WHERE reabast_t1 > 0
    UNION ALL
    -- última entrada del anexo
    SELECT producto_id, almacen_id, 'ENTRADA', cant_ultima,
           fecha_ultima + TIME '08:00'
    FROM ids
    UNION ALL
    -- ventas posteriores, hasta el 15/11/2026
    SELECT producto_id, almacen_id, 'SALIDA', 1,
           (fecha_ultima + 1 + TIME '11:00')
             + (g - 1) * ((DATE '2026-11-15' - fecha_ultima - 1) * INTERVAL '1 day' / ventas_post)
    FROM ids, generate_series(1, ventas_post) AS g
)
INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad, fecha, usuario)
SELECT producto_id, almacen_id, tipo, cantidad, fecha, 'carga_inicial'
FROM movs
ORDER BY fecha;
