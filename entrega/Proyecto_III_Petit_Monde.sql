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
-- Motor:       PostgreSQL 18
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
--   1. Esquema normalizado
--   2. Datos de prueba
--   3. Roles y permisos (RBAC)
--   4. Seguridad a nivel de fila (RLS)
--   5. Reportes (procedimientos almacenados)
--   6. Rutinas transaccionales
--   7. Pruebas funcionales 1 a 15
-- =====================================================================

BEGIN;


-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 01. Esquema normalizado (FNBC)
-- Motor: PostgreSQL 18. Se ejecuta conectado a la base del proyecto
-- (por ejemplo, petit_monde).
-- =====================================================================
-- Todas las tablas viven en el esquema "inventario" para poder dar y
-- quitar permisos a nivel de esquema en la fase de RBAC.
-- Los montos se guardan como NUMERIC(12,2) (sin el signo $) y las fechas
-- de eventos como TIMESTAMPTZ. Los valores que se pueden calcular
-- (valor total del stock, estado del stock, última entrada) no se guardan.
-- =====================================================================

SET client_min_messages = warning;   -- oculta los avisos del DROP ... CASCADE
DROP SCHEMA IF EXISTS inventario CASCADE;
RESET client_min_messages;
CREATE SCHEMA inventario;
SET search_path TO inventario;

-- ---------------------------------------------------------------------
-- Catálogos
-- ---------------------------------------------------------------------

CREATE TABLE categoria (
    categoria_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre        VARCHAR(60) NOT NULL UNIQUE
);

-- La subcategoría depende de su categoría: "Periféricos" existe en
-- Electrónica y en Accesorios, por eso el nombre es único solo dentro
-- de cada categoría.
CREATE TABLE subcategoria (
    subcategoria_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    categoria_id     INT NOT NULL REFERENCES categoria (categoria_id) ON DELETE RESTRICT,
    nombre           VARCHAR(60) NOT NULL,
    CONSTRAINT uq_subcategoria UNIQUE (categoria_id, nombre)
);

CREATE TABLE proveedor (
    proveedor_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre        VARCHAR(100) NOT NULL UNIQUE,
    contacto      VARCHAR(100) NOT NULL,
    telefono      VARCHAR(20)  NOT NULL CHECK (telefono ~ '^\+?[0-9 -]{7,20}$'),
    pais          VARCHAR(60)  NOT NULL
);

-- La "ubicación" del anexo (ej. "Cartago, Costa Rica") se separa en
-- ciudad y país para que cada columna tenga un solo valor (1FN).
CREATE TABLE almacen (
    almacen_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre      VARCHAR(60) NOT NULL UNIQUE,
    ciudad      VARCHAR(60) NOT NULL,
    pais        VARCHAR(60) NOT NULL
);

CREATE TABLE producto (
    producto_id      INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sku              VARCHAR(20)  NOT NULL UNIQUE CHECK (sku ~ '^[A-Z]{3}-[0-9]{3}$'),
    nombre           VARCHAR(150) NOT NULL,
    subcategoria_id  INT NOT NULL REFERENCES subcategoria (subcategoria_id) ON DELETE RESTRICT,
    proveedor_id     INT NOT NULL REFERENCES proveedor (proveedor_id) ON DELETE RESTRICT,
    costo_unitario   NUMERIC(12,2) NOT NULL CHECK (costo_unitario >= 0),
    precio_venta     NUMERIC(12,2) NOT NULL CHECK (precio_venta >= 0),
    CONSTRAINT ck_producto_precio CHECK (precio_venta >= costo_unitario)
);
CREATE INDEX ix_producto_subcategoria ON producto (subcategoria_id);
CREATE INDEX ix_producto_proveedor    ON producto (proveedor_id);

-- ---------------------------------------------------------------------
-- Existencias por producto y almacén
-- ---------------------------------------------------------------------
-- Una fila por cada producto en cada almacén. La clave es compuesta
-- (producto, almacén). El pasillo y el estante pueden quedar vacíos
-- cuando un producto llega a un almacén por transferencia y aún no se
-- ha ubicado.
CREATE TABLE inventario (
    producto_id   INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    almacen_id    INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    pasillo       VARCHAR(5),
    estante       VARCHAR(5),
    cantidad      INT NOT NULL DEFAULT 0 CHECK (cantidad >= 0),
    stock_minimo  INT NOT NULL DEFAULT 0 CHECK (stock_minimo >= 0),
    stock_optimo  INT NOT NULL DEFAULT 0,
    CONSTRAINT pk_inventario PRIMARY KEY (producto_id, almacen_id),
    CONSTRAINT ck_inventario_optimo CHECK (stock_optimo >= stock_minimo)
);
CREATE INDEX ix_inventario_almacen ON inventario (almacen_id);

-- ---------------------------------------------------------------------
-- Órdenes de compra (para las "unidades pendientes" del Reporte 1)
-- ---------------------------------------------------------------------
CREATE TABLE orden_compra (
    orden_compra_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    proveedor_id     INT  NOT NULL REFERENCES proveedor (proveedor_id) ON DELETE RESTRICT,
    almacen_id       INT  NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    fecha            DATE NOT NULL DEFAULT CURRENT_DATE,
    estado           VARCHAR(10) NOT NULL DEFAULT 'PENDIENTE'
                     CHECK (estado IN ('PENDIENTE', 'RECIBIDA', 'ANULADA'))
);
CREATE INDEX ix_orden_compra_proveedor ON orden_compra (proveedor_id);
CREATE INDEX ix_orden_compra_almacen   ON orden_compra (almacen_id);

CREATE TABLE orden_compra_detalle (
    orden_compra_id  INT NOT NULL REFERENCES orden_compra (orden_compra_id) ON DELETE CASCADE,
    producto_id      INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    cantidad         INT NOT NULL CHECK (cantidad > 0),
    CONSTRAINT pk_orden_compra_detalle PRIMARY KEY (orden_compra_id, producto_id)
);
CREATE INDEX ix_ocd_producto ON orden_compra_detalle (producto_id);

-- ---------------------------------------------------------------------
-- Ventas (Rutina 1: checkout)
-- ---------------------------------------------------------------------
-- El total de la venta no se guarda: se calcula sumando el detalle.
CREATE TABLE venta (
    venta_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    almacen_id  INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    fecha       TIMESTAMPTZ NOT NULL DEFAULT now(),
    usuario     VARCHAR(63) NOT NULL DEFAULT current_user
);
CREATE INDEX ix_venta_almacen ON venta (almacen_id);

-- precio_unitario guarda el precio cobrado en ese momento; no es un dato
-- repetido del producto, porque el precio del producto puede cambiar
-- después y la venta debe conservar lo que realmente se cobró.
CREATE TABLE venta_detalle (
    venta_id         INT NOT NULL REFERENCES venta (venta_id) ON DELETE CASCADE,
    producto_id      INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    cantidad         INT NOT NULL CHECK (cantidad > 0),
    precio_unitario  NUMERIC(12,2) NOT NULL CHECK (precio_unitario >= 0),
    CONSTRAINT pk_venta_detalle PRIMARY KEY (venta_id, producto_id)
);
CREATE INDEX ix_venta_detalle_producto ON venta_detalle (producto_id);

-- ---------------------------------------------------------------------
-- Transferencias entre almacenes (Rutina 2)
-- ---------------------------------------------------------------------
CREATE TABLE transferencia (
    transferencia_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    almacen_origen_id   INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    almacen_destino_id  INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    producto_id         INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    cantidad            INT NOT NULL CHECK (cantidad > 0),
    fecha               TIMESTAMPTZ NOT NULL DEFAULT now(),
    usuario             VARCHAR(63) NOT NULL DEFAULT current_user,
    CONSTRAINT ck_transferencia_almacenes CHECK (almacen_origen_id <> almacen_destino_id)
);
CREATE INDEX ix_transferencia_origen   ON transferencia (almacen_origen_id);
CREATE INDEX ix_transferencia_destino  ON transferencia (almacen_destino_id);
CREATE INDEX ix_transferencia_producto ON transferencia (producto_id);

-- ---------------------------------------------------------------------
-- Movimientos de inventario (bitácora de entradas y salidas)
-- ---------------------------------------------------------------------
-- Cada cambio de existencias deja una fila aquí. Si el movimiento viene
-- de una venta o de una transferencia, se guarda la referencia (como
-- máximo una de las dos). Los movimientos de la carga inicial no tienen
-- referencia.
CREATE TABLE movimiento_inventario (
    movimiento_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    producto_id       INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    almacen_id        INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    tipo              VARCHAR(7) NOT NULL CHECK (tipo IN ('ENTRADA', 'SALIDA')),
    cantidad          INT NOT NULL CHECK (cantidad > 0),
    fecha             TIMESTAMPTZ NOT NULL DEFAULT now(),
    usuario           VARCHAR(63) NOT NULL DEFAULT current_user,
    venta_id          INT REFERENCES venta (venta_id) ON DELETE RESTRICT,
    transferencia_id  INT REFERENCES transferencia (transferencia_id) ON DELETE RESTRICT,
    CONSTRAINT ck_movimiento_referencia CHECK (num_nonnulls(venta_id, transferencia_id) <= 1)
);
-- los reportes filtran por producto o almacén y por rango de fechas
CREATE INDEX ix_movimiento_producto_fecha ON movimiento_inventario (producto_id, fecha);
CREATE INDEX ix_movimiento_almacen_fecha  ON movimiento_inventario (almacen_id, fecha);
CREATE INDEX ix_movimiento_venta          ON movimiento_inventario (venta_id);
CREATE INDEX ix_movimiento_transferencia  ON movimiento_inventario (transferencia_id);

-- ---------------------------------------------------------------------
-- Vista de consulta
-- ---------------------------------------------------------------------
-- Muestra el inventario como lo veía el cliente en su tabla plana, pero
-- calculando en el momento el valor total y el estado del stock.
-- security_invoker = true hace que la vista se consulte con los permisos
-- y las políticas RLS de quien la usa, no con las del dueño de la vista.
CREATE VIEW v_inventario_valorizado WITH (security_invoker = true) AS
SELECT i.almacen_id,
       a.nombre                         AS almacen,
       p.sku,
       p.nombre                         AS producto,
       c.nombre                         AS categoria,
       s.nombre                         AS subcategoria,
       i.cantidad,
       i.stock_minimo,
       i.stock_optimo,
       p.costo_unitario,
       i.cantidad * p.costo_unitario    AS valor_total_stock,
       CASE WHEN i.cantidad = 0 THEN 'Agotado'
            WHEN i.cantidad < i.stock_minimo THEN 'Reordenar'
            ELSE 'En Stock' END         AS estado_stock
FROM inventario i
JOIN producto p     ON p.producto_id = i.producto_id
JOIN subcategoria s ON s.subcategoria_id = p.subcategoria_id
JOIN categoria c    ON c.categoria_id = s.categoria_id
JOIN almacen a      ON a.almacen_id = i.almacen_id;


-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 02. Datos de prueba
-- =====================================================================
-- Salen del Anexo 1, ya separados en sus tablas. Lo que no estaba en el
-- anexo y hace falta para los reportes se marca como SUPUESTO:
--   * el stock óptimo de cada producto,
--   * el producto ELE-105 (aparece en la salida esperada del Reporte 2),
--   * las órdenes de compra pendientes,
--   * el historial de movimientos de 2026.
-- El historial se armó para que, al final, las existencias y la última
-- entrada de cada producto coincidan exactamente con el anexo.
-- =====================================================================

SET search_path TO inventario;

-- Categorías en orden alfabético: Electrónica queda con el ID 2, que es
-- el que usa el ejemplo del Reporte 2.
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

-- Almacén Central queda con el ID 1 y Bodega Norte con el ID 2, como en
-- las pruebas del enunciado.
INSERT INTO almacen (nombre, ciudad, pais) VALUES
    ('Almacén Central', 'Cartago',  'Costa Rica'),   -- 1
    ('Bodega Norte',    'San José', 'Costa Rica');   -- 2

-- Productos. Se busca la subcategoría por categoría + nombre porque
-- "Periféricos" y "Cables" existen en dos categorías.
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

-- Existencias actuales (iguales al anexo). stock_optimo es SUPUESTO.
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

-- Órdenes de compra (SUPUESTO): dos pendientes y una ya recibida.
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

-- ---------------------------------------------------------------------
-- Historial de movimientos 2026 (SUPUESTO)
-- ---------------------------------------------------------------------
-- Para cada producto:
--   1. entrada inicial el 20/12/2025,
--   2. ventas unitarias repartidas en el primer trimestre de 2026
--      (ELE-101: 45, ELE-102: 28, ELE-105: 3, como en el Reporte 2),
--   3. en ELE-101 y ELE-102, un reabastecimiento el 1/3/2026,
--   4. la última entrada del anexo, con su fecha y cantidad,
--   5. ventas unitarias después de esa entrada hasta el 15/11/2026.
-- Las cantidades del primer trimestre se eligieron para que el stock
-- promedio del Reporte 2 dé 18.0, 12.0 y 35.0, como la salida esperada.
-- Cuadre: inicial - ventas T1 + reabastecimiento + última entrada
--         - ventas posteriores = cantidad actual del anexo.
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
    -- 1. entrada inicial
    SELECT producto_id, almacen_id, 'ENTRADA' AS tipo, inicial AS cantidad,
           TIMESTAMPTZ '2025-12-20 09:00' AS fecha
    FROM ids
    UNION ALL
    -- 2. ventas del primer trimestre, una unidad por movimiento,
    --    repartidas entre el 1/1 y el 31/3 de 2026
    SELECT producto_id, almacen_id, 'SALIDA', 1,
           TIMESTAMPTZ '2026-01-01 10:00'
             + (g - 1) * (INTERVAL '89 days' / ventas_t1)
    FROM ids, generate_series(1, ventas_t1) AS g
    UNION ALL
    -- 3. reabastecimiento del primer trimestre
    SELECT producto_id, almacen_id, 'ENTRADA', reabast_t1,
           TIMESTAMPTZ '2026-03-01 08:00'
    FROM ids
    WHERE reabast_t1 > 0
    UNION ALL
    -- 4. última entrada del anexo
    SELECT producto_id, almacen_id, 'ENTRADA', cant_ultima,
           fecha_ultima + TIME '08:00'
    FROM ids
    UNION ALL
    -- 5. ventas posteriores a la última entrada
    SELECT producto_id, almacen_id, 'SALIDA', 1,
           (fecha_ultima + 1 + TIME '11:00')
             + (g - 1) * ((DATE '2026-11-15' - fecha_ultima - 1) * INTERVAL '1 day' / ventas_post)
    FROM ids, generate_series(1, ventas_post) AS g
)
INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad, fecha, usuario)
SELECT producto_id, almacen_id, tipo, cantidad, fecha, 'carga_inicial'
FROM movs
ORDER BY fecha;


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


-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 04. Seguridad a nivel de fila (RLS)
-- =====================================================================
-- Cada usuario operativo solo ve y modifica las filas de los almacenes
-- que tiene asignados en la tabla usuario_almacen. El filtro lo aplica
-- PostgreSQL solo, sin cambiar las consultas de la aplicación.
--   - inventory_manager y operador_almacen: solo sus almacenes.
--   - auditor: ve todo, pero solo lectura.
--   - db_admin: no lo limita el RLS (tiene BYPASSRLS).
-- =====================================================================

SET search_path TO inventario;

-- Asignación de usuarios a almacenes. Un usuario puede tener más de un
-- almacén (por ejemplo un gerente regional).
CREATE TABLE usuario_almacen (
    usuario     VARCHAR(63) NOT NULL,
    almacen_id  INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE CASCADE,
    CONSTRAINT pk_usuario_almacen PRIMARY KEY (usuario, almacen_id)
);
ALTER TABLE usuario_almacen OWNER TO db_admin;

INSERT INTO usuario_almacen (usuario, almacen_id) VALUES
    ('usr_gestor_central',  1),
    ('usr_gestor_norte',    2),
    ('usr_gestor_regional', 1),
    ('usr_gestor_regional', 2),
    ('usr_cajero_norte',    2);

-- Cada usuario solo puede leer su propia asignación.
GRANT SELECT ON usuario_almacen TO inventory_manager, operador_almacen;
ALTER TABLE usuario_almacen ENABLE ROW LEVEL SECURITY;
ALTER TABLE usuario_almacen FORCE ROW LEVEL SECURITY;
CREATE POLICY pol_usuario_almacen_propio ON usuario_almacen
    FOR SELECT TO inventory_manager, operador_almacen
    USING (usuario = current_user);

-- ---------------------------------------------------------------------
-- Función de seguridad (predicado de las políticas)
-- ---------------------------------------------------------------------
-- Devuelve TRUE si el almacén está asignado al usuario de la sesión.
-- Todas las políticas por sucursal la usan, así la regla vive en un solo
-- lugar. Es SECURITY INVOKER (por defecto) para que current_user sea el
-- usuario que consulta y no el dueño de la función.
CREATE FUNCTION fn_almacen_autorizado(p_almacen_id INT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SET search_path = inventario, pg_temp
AS $$
    SELECT EXISTS (SELECT 1
                   FROM usuario_almacen ua
                   WHERE ua.usuario = current_user
                     AND ua.almacen_id = p_almacen_id);
$$;
ALTER FUNCTION fn_almacen_autorizado(INT) OWNER TO db_admin;
REVOKE ALL ON FUNCTION fn_almacen_autorizado(INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_almacen_autorizado(INT) TO inventory_manager, operador_almacen;

-- ---------------------------------------------------------------------
-- Activar RLS en las tablas operativas
-- ---------------------------------------------------------------------
-- FORCE hace que el RLS aplique incluso al dueño de la tabla; db_admin
-- igual queda libre porque tiene BYPASSRLS.
ALTER TABLE inventario            ENABLE ROW LEVEL SECURITY;
ALTER TABLE movimiento_inventario ENABLE ROW LEVEL SECURITY;
ALTER TABLE venta                 ENABLE ROW LEVEL SECURITY;
ALTER TABLE venta_detalle         ENABLE ROW LEVEL SECURITY;
ALTER TABLE transferencia         ENABLE ROW LEVEL SECURITY;
ALTER TABLE orden_compra          ENABLE ROW LEVEL SECURITY;
ALTER TABLE orden_compra_detalle  ENABLE ROW LEVEL SECURITY;

ALTER TABLE inventario            FORCE ROW LEVEL SECURITY;
ALTER TABLE movimiento_inventario FORCE ROW LEVEL SECURITY;
ALTER TABLE venta                 FORCE ROW LEVEL SECURITY;
ALTER TABLE venta_detalle         FORCE ROW LEVEL SECURITY;
ALTER TABLE transferencia         FORCE ROW LEVEL SECURITY;
ALTER TABLE orden_compra          FORCE ROW LEVEL SECURITY;
ALTER TABLE orden_compra_detalle  FORCE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------
-- Políticas por sucursal
-- ---------------------------------------------------------------------
-- La condición es la misma en todas: el almacén de la fila tiene que
-- estar asignado al usuario de la sesión (fn_almacen_autorizado).
-- USING filtra lo que se puede leer, actualizar o borrar; WITH CHECK
-- impide insertar o dejar una fila en un almacén ajeno. En ventas,
-- movimientos y transferencias, WITH CHECK también exige que la columna
-- usuario sea el usuario real de la sesión (no se puede firmar por otro).

CREATE POLICY pol_inventario_sucursal ON inventario
    FOR ALL TO inventory_manager, operador_almacen
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id));

CREATE POLICY pol_movimiento_sucursal ON movimiento_inventario
    FOR ALL TO inventory_manager, operador_almacen
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id) AND usuario = current_user);

CREATE POLICY pol_venta_sucursal ON venta
    FOR ALL TO inventory_manager, operador_almacen
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id) AND usuario = current_user);

CREATE POLICY pol_orden_compra_sucursal ON orden_compra
    FOR ALL TO inventory_manager
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id));

-- Los detalles no tienen almacén propio: se ven si su cabecera se ve
-- (la consulta a la cabecera ya pasa por el RLS de esa tabla).
CREATE POLICY pol_venta_detalle_sucursal ON venta_detalle
    FOR ALL TO inventory_manager, operador_almacen
    USING      (EXISTS (SELECT 1 FROM venta v WHERE v.venta_id = venta_detalle.venta_id))
    WITH CHECK (EXISTS (SELECT 1 FROM venta v WHERE v.venta_id = venta_detalle.venta_id));

CREATE POLICY pol_ocd_sucursal ON orden_compra_detalle
    FOR ALL TO inventory_manager
    USING      (EXISTS (SELECT 1 FROM orden_compra o WHERE o.orden_compra_id = orden_compra_detalle.orden_compra_id))
    WITH CHECK (EXISTS (SELECT 1 FROM orden_compra o WHERE o.orden_compra_id = orden_compra_detalle.orden_compra_id));

-- Una transferencia toca dos almacenes. Se puede ver si el usuario tiene
-- el origen o el destino, pero para registrarla necesita los dos.
CREATE POLICY pol_transferencia_ver ON transferencia
    FOR SELECT TO inventory_manager
    USING (fn_almacen_autorizado(almacen_origen_id)
        OR fn_almacen_autorizado(almacen_destino_id));

CREATE POLICY pol_transferencia_registrar ON transferencia
    FOR INSERT TO inventory_manager
    WITH CHECK (fn_almacen_autorizado(almacen_origen_id)
            AND fn_almacen_autorizado(almacen_destino_id)
            AND usuario = current_user);

-- ---------------------------------------------------------------------
-- Auditor: lectura de todas las sucursales
-- ---------------------------------------------------------------------
CREATE POLICY pol_inventario_auditor    ON inventario            FOR SELECT TO auditor USING (true);
CREATE POLICY pol_movimiento_auditor    ON movimiento_inventario FOR SELECT TO auditor USING (true);
CREATE POLICY pol_venta_auditor         ON venta                 FOR SELECT TO auditor USING (true);
CREATE POLICY pol_venta_detalle_auditor ON venta_detalle         FOR SELECT TO auditor USING (true);
CREATE POLICY pol_transferencia_auditor ON transferencia         FOR SELECT TO auditor USING (true);
CREATE POLICY pol_orden_compra_auditor  ON orden_compra          FOR SELECT TO auditor USING (true);
CREATE POLICY pol_ocd_auditor           ON orden_compra_detalle  FOR SELECT TO auditor USING (true);


-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 05. Reportería (procedimientos almacenados)
-- =====================================================================
-- En PostgreSQL un "stored procedure" que devuelve filas se escribe como
-- FUNCTION ... RETURNS TABLE y se invoca con SELECT * FROM funcion(...),
-- tal como aparece en los ejemplos del enunciado.
--
-- Las dos funciones son SECURITY INVOKER (el valor por defecto): se
-- ejecutan con los permisos de quien las llama, así que el RLS filtra
-- automáticamente las tablas que leen. Un gestor de la Bodega Norte solo
-- obtiene datos de su bodega aunque pase NULL como almacén.
-- =====================================================================

SET search_path TO inventario;

-- ---------------------------------------------------------------------
-- Bitácora de reportes generados (trazabilidad gerencial)
-- ---------------------------------------------------------------------
CREATE TABLE bitacora_reporte (
    bitacora_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reporte       VARCHAR(60) NOT NULL,
    parametros    VARCHAR(200) NOT NULL,
    filas         INT NOT NULL CHECK (filas >= 0),
    usuario       VARCHAR(63) NOT NULL,
    fecha         TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ix_bitacora_reporte_fecha ON bitacora_reporte (fecha);
ALTER TABLE bitacora_reporte OWNER TO db_admin;
REVOKE ALL ON bitacora_reporte FROM PUBLIC;
GRANT SELECT ON bitacora_reporte TO auditor;

-- El auditor es de solo lectura, así que no recibe INSERT sobre la
-- bitácora. El registro lo hace esta función SECURITY DEFINER, que corre
-- con los permisos de su dueño y solo sabe hacer un INSERT. El
-- search_path fijo (con pg_temp al final) evita que alguien la engañe
-- con una tabla temporal del mismo nombre.
CREATE FUNCTION fn_registrar_reporte(p_reporte TEXT, p_parametros TEXT,
                                     p_filas INT, p_usuario TEXT)
RETURNS VOID
LANGUAGE sql
SECURITY DEFINER
SET search_path = inventario, pg_temp
AS $$
    INSERT INTO bitacora_reporte (reporte, parametros, filas, usuario)
    VALUES (p_reporte, p_parametros, p_filas, p_usuario);
$$;
ALTER FUNCTION fn_registrar_reporte(TEXT, TEXT, INT, TEXT) OWNER TO db_admin;
REVOKE ALL ON FUNCTION fn_registrar_reporte(TEXT, TEXT, INT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_registrar_reporte(TEXT, TEXT, INT, TEXT)
    TO inventory_manager, auditor;


-- =====================================================================
-- REPORTE 1: Balance de valoración de inventario con proyección de
-- reabastecimiento y costos
-- =====================================================================
-- Parámetros:
--   p_almacen_id     almacén a evaluar, o NULL para toda la empresa.
--   p_margen_alerta  % adicional sobre el mínimo para marcar productos
--                    "En riesgo" (opcional, 0 por defecto).
-- Estados de criticidad:
--   Agotado    sin unidades en el almacén.
--   Crítico    ni sumando lo pendiente de compra llega al mínimo
--              (requiere orden de compra urgente).
--   En riesgo  el stock actual está por debajo del mínimo más el margen,
--              pero lo pendiente alcanza para cubrir el mínimo.
--   Óptimo     el stock actual supera el mínimo más el margen.
-- Cantidad a pedir = stock óptimo - stock actual (fórmula del enunciado),
-- y presupuesto = cantidad a pedir x costo unitario.
-- Para apoyar la decisión de compra, el reporte también muestra el
-- consumo reciente del almacén: unidades vendidas y stock promedio
-- diario de los últimos 90 días (lo que pide el resultado de la prueba 4).
-- ---------------------------------------------------------------------
CREATE FUNCTION sp_reporte_valoracion_reabastecimiento(
    p_almacen_id    INT           DEFAULT NULL,
    p_margen_alerta NUMERIC(5,2)  DEFAULT 0
)
RETURNS TABLE (
    almacen                   VARCHAR,
    sku                       VARCHAR,
    producto                  VARCHAR,
    categoria                 VARCHAR,
    stock_actual              INT,
    stock_minimo              INT,
    stock_optimo              INT,
    stock_promedio            NUMERIC(10,1),
    unidades_salida           INT,
    unidades_pendientes       INT,
    estado                    VARCHAR,
    cantidad_a_pedir          INT,
    costo_unitario            NUMERIC(12,2),
    costo_reposicion_usd      NUMERIC(14,2),
    valor_stock_usd           NUMERIC(14,2),
    valor_inventario_almacen  NUMERIC(14,2)
)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
    v_margen NUMERIC(5,2) := COALESCE(p_margen_alerta, 0);
    v_desde  DATE := CURRENT_DATE - 89;   -- ventana de 90 días para el consumo
BEGIN
    -- Validación de parámetros (fuera del bloque de excepciones para que
    -- el mensaje llegue tal cual al usuario)
    IF v_margen < 0 OR v_margen > 100 THEN
        RAISE EXCEPTION 'El margen de alerta (%) debe estar entre 0 y 100. Operación cancelada.', v_margen
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    IF p_almacen_id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM almacen a WHERE a.almacen_id = p_almacen_id) THEN
        RAISE EXCEPTION 'El almacén con ID % no existe. Operación cancelada.', p_almacen_id
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    BEGIN
        -- Paso 1: existencias y unidades pendientes por producto y almacén.
        -- La tabla inventario pasa por el RLS de quien ejecuta el reporte.
        -- si el reporte ya se corrió en esta misma transacción, se borra la anterior
        IF to_regclass('pg_temp.tmp_valoracion') IS NOT NULL THEN
            DROP TABLE tmp_valoracion;
        END IF;
        CREATE TEMP TABLE tmp_valoracion ON COMMIT DROP AS
        SELECT a.nombre                  AS almacen,
               i.almacen_id,
               i.producto_id,
               p.sku,
               p.nombre                  AS producto,
               c.nombre                  AS categoria,
               i.cantidad                AS stock_actual,
               i.stock_minimo,
               i.stock_optimo,
               0::NUMERIC                AS stock_promedio,
               0                         AS unidades_salida,
               COALESCE(pend.unidades, 0)::INT AS unidades_pendientes,
               p.costo_unitario,
               NULL::VARCHAR             AS estado,
               0                         AS prioridad,
               0                         AS cantidad_a_pedir
        FROM inventario i
        JOIN producto p      ON p.producto_id = i.producto_id
        JOIN subcategoria s  ON s.subcategoria_id = p.subcategoria_id
        JOIN categoria c     ON c.categoria_id = s.categoria_id
        JOIN almacen a       ON a.almacen_id = i.almacen_id
        LEFT JOIN (
            SELECT oc.almacen_id, d.producto_id, SUM(d.cantidad) AS unidades
            FROM orden_compra oc
            JOIN orden_compra_detalle d ON d.orden_compra_id = oc.orden_compra_id
            WHERE oc.estado = 'PENDIENTE'
            GROUP BY oc.almacen_id, d.producto_id
        ) pend ON pend.almacen_id = i.almacen_id AND pend.producto_id = i.producto_id
        WHERE p_almacen_id IS NULL OR i.almacen_id = p_almacen_id;

        -- Paso 2: estado de criticidad y prioridad de abastecimiento
        UPDATE tmp_valoracion t
        SET estado = CASE
                WHEN t.stock_actual = 0 THEN 'Agotado'
                WHEN t.stock_actual + t.unidades_pendientes < t.stock_minimo THEN 'Crítico'
                WHEN t.stock_actual <= t.stock_minimo * (1 + v_margen / 100) THEN 'En riesgo'
                ELSE 'Óptimo'
            END,
            prioridad = CASE
                WHEN t.stock_actual = 0 THEN 1
                WHEN t.stock_actual + t.unidades_pendientes < t.stock_minimo THEN 2
                WHEN t.stock_actual <= t.stock_minimo * (1 + v_margen / 100) THEN 3
                ELSE 4
            END;

        -- Paso 3: cantidad exacta a pedir para llegar al stock óptimo
        -- (si el stock ya supera el óptimo, no se pide nada)
        UPDATE tmp_valoracion t
        SET cantidad_a_pedir = GREATEST(t.stock_optimo - t.stock_actual, 0);

        -- Paso 4: consumo de los últimos 90 días en ese almacén: unidades
        -- vendidas (sin transferencias) y promedio del saldo al cierre de
        -- cada día
        UPDATE tmp_valoracion t
        SET unidades_salida = COALESCE((
                SELECT SUM(m.cantidad)
                FROM movimiento_inventario m
                WHERE m.producto_id = t.producto_id
                  AND m.almacen_id  = t.almacen_id
                  AND m.tipo = 'SALIDA'
                  AND m.transferencia_id IS NULL
                  AND m.fecha >= v_desde
            ), 0),
            stock_promedio = COALESCE((
                SELECT AVG(saldo.cantidad)
                FROM generate_series(v_desde, CURRENT_DATE, INTERVAL '1 day') AS dia
                CROSS JOIN LATERAL (
                    SELECT COALESCE(SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad
                                             ELSE -m.cantidad END), 0) AS cantidad
                    FROM movimiento_inventario m
                    WHERE m.producto_id = t.producto_id
                      AND m.almacen_id  = t.almacen_id
                      AND m.fecha < dia + INTERVAL '1 day'
                ) saldo
            ), 0);

        -- Paso 5: resultado con costos y valor total por almacén
        RETURN QUERY
        SELECT t.almacen,
               t.sku,
               t.producto,
               t.categoria,
               t.stock_actual,
               t.stock_minimo,
               t.stock_optimo,
               t.stock_promedio::NUMERIC(10,1),
               t.unidades_salida,
               t.unidades_pendientes,
               t.estado,
               t.cantidad_a_pedir,
               t.costo_unitario,
               (t.cantidad_a_pedir * t.costo_unitario)::NUMERIC(14,2),
               (t.stock_actual * t.costo_unitario)::NUMERIC(14,2),
               (SUM(t.stock_actual * t.costo_unitario) OVER (PARTITION BY t.almacen))::NUMERIC(14,2)
        FROM tmp_valoracion t
        ORDER BY t.prioridad, t.cantidad_a_pedir * t.costo_unitario DESC, t.sku;

    EXCEPTION
        WHEN OTHERS THEN
            RAISE EXCEPTION 'No se pudo generar el reporte de valoración: %', SQLERRM
                USING ERRCODE = SQLSTATE;
    END;
END;
$$;


-- =====================================================================
-- REPORTE 2: Auditoría de rotación de inventario y análisis de salidas
-- en un rango de fechas
-- =====================================================================
-- Parámetros: p_fecha_inicio, p_fecha_fin, p_categoria_id (NULL = todas).
-- Cálculos:
--   total_salidas_unidades   salidas a clientes del periodo (no cuenta
--                            las transferencias, que solo cambian de lugar
--                            la mercancía).
--   valor_total_salidas_usd  unidades x precio cobrado (o el precio de
--                            venta del producto si el movimiento viene de
--                            la carga inicial).
--   stock_promedio           promedio del stock al cierre de cada día.
--   promedio_diario_salidas  total de salidas / días del periodo.
--   dias_inventario_restante stock actual / promedio diario.
--   clasificacion_abc        según el % acumulado del valor de salidas:
--                            A hasta 80 %, B hasta 95 %, C el resto.
-- ---------------------------------------------------------------------
CREATE FUNCTION sp_reporte_rotacion_inventario(
    p_fecha_inicio  DATE,
    p_fecha_fin     DATE,
    p_categoria_id  INT DEFAULT NULL
)
RETURNS TABLE (
    sku                       VARCHAR,
    producto                  VARCHAR,
    categoria                 VARCHAR,
    stock_promedio            NUMERIC(10,1),
    total_salidas_unidades    INT,
    valor_total_salidas_usd   NUMERIC(14,2),
    promedio_diario_salidas   NUMERIC(10,2),
    dias_inventario_restante  INT,
    clasificacion_abc         VARCHAR
)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE v_dias INT; v_filas INT;
BEGIN
    IF p_fecha_inicio > p_fecha_fin THEN
        RAISE EXCEPTION 'La fecha de inicio (%) no puede ser posterior a la fecha fin (%). Operación cancelada.', p_fecha_inicio, p_fecha_fin;
    END IF;

    IF p_fecha_inicio IS NULL OR p_fecha_fin IS NULL THEN
        RAISE EXCEPTION 'Las fechas de inicio y fin son obligatorias. Operación cancelada.'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    IF p_categoria_id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM categoria c WHERE c.categoria_id = p_categoria_id) THEN
        RAISE EXCEPTION 'La categoría con ID % no existe. Operación cancelada.', p_categoria_id
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    v_dias := p_fecha_fin - p_fecha_inicio + 1;

    BEGIN
        -- Paso 1: productos de la categoría con su stock actual visible
        -- (el RLS de inventario deja solo los almacenes del usuario)
        -- si el reporte ya se corrió en esta misma transacción, se borra la anterior
        IF to_regclass('pg_temp.tmp_rotacion') IS NOT NULL THEN
            DROP TABLE tmp_rotacion;
        END IF;
        CREATE TEMP TABLE tmp_rotacion ON COMMIT DROP AS
        SELECT p.producto_id,
               p.sku,
               p.nombre        AS producto,
               c.nombre        AS categoria,
               p.precio_venta,
               SUM(i.cantidad)::INT AS stock_actual,
               0::NUMERIC      AS stock_promedio,
               0               AS salidas,
               0::NUMERIC      AS valor_salidas
        FROM inventario i
        JOIN producto p     ON p.producto_id = i.producto_id
        JOIN subcategoria s ON s.subcategoria_id = p.subcategoria_id
        JOIN categoria c    ON c.categoria_id = s.categoria_id
        WHERE p_categoria_id IS NULL OR c.categoria_id = p_categoria_id
        GROUP BY p.producto_id, p.sku, p.nombre, c.nombre, p.precio_venta;

        -- Paso 2: salidas a clientes dentro del rango de fechas
        UPDATE tmp_rotacion t
        SET salidas       = COALESCE(s.unidades, 0),
            valor_salidas = COALESCE(s.valor, 0)
        FROM (
            SELECT m.producto_id,
                   SUM(m.cantidad) AS unidades,
                   SUM(m.cantidad * COALESCE(vd.precio_unitario, p.precio_venta)) AS valor
            FROM movimiento_inventario m
            JOIN producto p ON p.producto_id = m.producto_id
            LEFT JOIN venta_detalle vd
                   ON vd.venta_id = m.venta_id AND vd.producto_id = m.producto_id
            WHERE m.tipo = 'SALIDA'
              AND m.transferencia_id IS NULL
              AND m.fecha >= p_fecha_inicio
              AND m.fecha <  p_fecha_fin + 1
            GROUP BY m.producto_id
        ) s
        WHERE s.producto_id = t.producto_id;

        -- Paso 3: stock promedio = promedio del saldo al cierre de cada día
        UPDATE tmp_rotacion t
        SET stock_promedio = COALESCE((
            SELECT AVG(saldo.cantidad)
            FROM generate_series(p_fecha_inicio, p_fecha_fin, INTERVAL '1 day') AS dia
            CROSS JOIN LATERAL (
                SELECT COALESCE(SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad
                                         ELSE -m.cantidad END), 0) AS cantidad
                FROM movimiento_inventario m
                WHERE m.producto_id = t.producto_id
                  AND m.fecha < dia + INTERVAL '1 day'
            ) saldo
        ), 0);

        -- Paso 4: métricas derivadas y clasificación ABC
        RETURN QUERY
        WITH abc AS (
            SELECT t.*,
                   COALESCE(SUM(t.valor_salidas) OVER (ORDER BY t.valor_salidas DESC, t.sku
                                ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0)
                   / NULLIF(SUM(t.valor_salidas) OVER (), 0) * 100 AS pct_acumulado_previo
            FROM tmp_rotacion t
        )
        SELECT a.sku,
               a.producto,
               a.categoria,
               ROUND(a.stock_promedio, 1)::NUMERIC(10,1),
               a.salidas,
               a.valor_salidas::NUMERIC(14,2),
               ROUND(a.salidas::NUMERIC / v_dias, 2)::NUMERIC(10,2),
               -- sin salidas no se puede estimar la duración del stock
               CASE WHEN a.salidas = 0 THEN NULL
                    ELSE ROUND(a.stock_actual / (a.salidas::NUMERIC / v_dias))::INT END,
               (CASE
                    WHEN a.salidas = 0                       THEN 'Clase C (Sin Rotación)'
                    WHEN COALESCE(a.pct_acumulado_previo, 0) < 80 THEN 'Clase A (Alta Rotación)'
                    WHEN a.pct_acumulado_previo < 95         THEN 'Clase B (Rotación Media)'
                    ELSE 'Clase C (Baja Rotación)'
                END)::VARCHAR
        FROM abc a
        ORDER BY a.valor_salidas DESC, a.sku;

        GET DIAGNOSTICS v_filas = ROW_COUNT;

        -- Paso 5: dejar constancia en la bitácora
        PERFORM fn_registrar_reporte(
            'sp_reporte_rotacion_inventario',
            format('inicio=%s, fin=%s, categoria=%s', p_fecha_inicio, p_fecha_fin,
                   COALESCE(p_categoria_id::TEXT, 'todas')),
            v_filas,
            current_user);

    EXCEPTION
        WHEN OTHERS THEN
            RAISE EXCEPTION 'No se pudo generar el reporte de rotación: %', SQLERRM
                USING ERRCODE = SQLSTATE;
    END;
END;
$$;


-- ---------------------------------------------------------------------
-- Permisos de ejecución (RBAC)
-- ---------------------------------------------------------------------
-- Reporte 1: maneja costos y presupuestos, solo gerencia y administración.
-- Reporte 2: además lo puede ejecutar el auditor.
ALTER FUNCTION sp_reporte_valoracion_reabastecimiento(INT, NUMERIC) OWNER TO db_admin;
ALTER FUNCTION sp_reporte_rotacion_inventario(DATE, DATE, INT)       OWNER TO db_admin;

REVOKE ALL ON FUNCTION sp_reporte_valoracion_reabastecimiento(INT, NUMERIC) FROM PUBLIC;
REVOKE ALL ON FUNCTION sp_reporte_rotacion_inventario(DATE, DATE, INT)       FROM PUBLIC;

GRANT EXECUTE ON FUNCTION sp_reporte_valoracion_reabastecimiento(INT, NUMERIC) TO inventory_manager;
GRANT EXECUTE ON FUNCTION sp_reporte_rotacion_inventario(DATE, DATE, INT)       TO inventory_manager, auditor;


-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 06. Rutinas transaccionales (venta y transferencia)
-- =====================================================================
-- Las dos rutinas son PROCEDURE y se invocan con CALL dentro de un
-- bloque BEGIN ... COMMIT (o ROLLBACK), como en las pruebas del
-- enunciado. Por eso no hacen COMMIT por su cuenta: la transacción la
-- abre y la cierra quien las llama.
--
-- El cuerpo de cada rutina está dentro de un bloque BEGIN ... EXCEPTION
-- (el TRY...CATCH de PostgreSQL). Si cualquier paso falla, PostgreSQL
-- deshace todo lo que se hizo dentro del bloque y la rutina vuelve a
-- lanzar el error, así la transacción de quien llamó también queda
-- cancelada y solo puede terminar en ROLLBACK.
--
-- Son SECURITY INVOKER (el valor por defecto): corren con los permisos
-- de quien las llama, así que el RLS decide sobre qué almacenes pueden
-- actuar.
-- =====================================================================

SET search_path TO inventario;

-- =====================================================================
-- RUTINA 1: Procesamiento de venta y despacho de inventario (checkout)
-- =====================================================================
-- Parámetros:
--   p_almacen_id   almacén que despacha el pedido.
--   p_skus         productos del pedido, por SKU.
--   p_cantidades   unidades de cada producto, en el mismo orden.
--   p_venta_id     (salida) número de la venta registrada.
-- Ejemplo: CALL sp_procesar_venta(2, ARRAY['ACC-301', 'ACC-302'], ARRAY[2, 1]);
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_procesar_venta(
    p_almacen_id    INT,
    p_skus          VARCHAR[],
    p_cantidades    INT[],
    INOUT p_venta_id INT DEFAULT NULL
)
LANGUAGE plpgsql
SET search_path = inventario, pg_temp
AS $$
DECLARE
    v_linea       RECORD;
    v_disponible  INT;
    v_filas       INT;
BEGIN
    -- Validación de los parámetros (todavía no se ha tocado ningún dato)
    IF p_almacen_id IS NULL OR p_skus IS NULL OR p_cantidades IS NULL THEN
        RAISE EXCEPTION 'El almacén, los productos y las cantidades son obligatorios.';
    END IF;
    IF cardinality(p_skus) = 0 OR cardinality(p_skus) <> cardinality(p_cantidades) THEN
        RAISE EXCEPTION 'El pedido debe traer al menos un producto y una cantidad por cada producto.';
    END IF;
    IF array_position(p_skus, NULL) IS NOT NULL
       OR EXISTS (SELECT 1 FROM unnest(p_cantidades) AS c WHERE c IS NULL OR c <= 0) THEN
        RAISE EXCEPTION 'Cada línea del pedido necesita un SKU y una cantidad mayor que cero.';
    END IF;
    IF (SELECT count(DISTINCT s) FROM unnest(p_skus) AS s) <> cardinality(p_skus) THEN
        RAISE EXCEPTION 'Un mismo producto no puede aparecer dos veces en el pedido.';
    END IF;

    BEGIN
        -- Paso 1: validación previa del stock, producto por producto.
        -- FOR UPDATE bloquea la fila del inventario hasta el final de la
        -- transacción, para que otra venta no gaste esas mismas unidades
        -- mientras tanto. Las filas se recorren por producto_id para que
        -- dos ventas simultáneas las bloqueen siempre en el mismo orden.
        FOR v_linea IN
            SELECT l.sku, l.cantidad, p.producto_id
            FROM unnest(p_skus, p_cantidades) AS l(sku, cantidad)
            LEFT JOIN producto p ON p.sku = l.sku
            ORDER BY p.producto_id
        LOOP
            IF v_linea.producto_id IS NULL THEN
                RAISE EXCEPTION 'El producto % no existe.', v_linea.sku;
            END IF;

            -- Si el almacén no es del usuario, el RLS oculta la fila y
            -- la consulta no encuentra nada.
            SELECT i.cantidad INTO v_disponible
            FROM inventario i
            WHERE i.producto_id = v_linea.producto_id
              AND i.almacen_id  = p_almacen_id
            FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'El producto % no está registrado en el almacén % o no tiene acceso a ese almacén.',
                    v_linea.sku, p_almacen_id;
            END IF;
            IF v_disponible < v_linea.cantidad THEN
                RAISE EXCEPTION 'Stock insuficiente de % en el almacén %: hay % unidades y se piden %.',
                    v_linea.sku, p_almacen_id, v_disponible, v_linea.cantidad;
            END IF;
        END LOOP;

        -- Paso 2: cabecera de la venta (fecha y usuario por defecto)
        INSERT INTO venta (almacen_id)
        VALUES (p_almacen_id)
        RETURNING venta_id INTO p_venta_id;

        -- Paso 3: detalle, con el precio de venta vigente de cada producto
        INSERT INTO venta_detalle (venta_id, producto_id, cantidad, precio_unitario)
        SELECT p_venta_id, p.producto_id, l.cantidad, p.precio_venta
        FROM unnest(p_skus, p_cantidades) AS l(sku, cantidad)
        JOIN producto p ON p.sku = l.sku;

        -- Paso 4: descuento de existencias. Si alguna fila no se pudiera
        -- actualizar, la venta no debe quedar a medias.
        UPDATE inventario i
        SET cantidad = i.cantidad - d.cantidad
        FROM venta_detalle d
        WHERE d.venta_id    = p_venta_id
          AND i.producto_id = d.producto_id
          AND i.almacen_id  = p_almacen_id;

        GET DIAGNOSTICS v_filas = ROW_COUNT;
        IF v_filas <> cardinality(p_skus) THEN
            RAISE EXCEPTION 'Solo se pudo descontar el stock de % de los % productos.',
                v_filas, cardinality(p_skus);
        END IF;

        -- Paso 5: un movimiento SALIDA por cada producto vendido
        INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad, venta_id)
        SELECT d.producto_id, p_almacen_id, 'SALIDA', d.cantidad, p_venta_id
        FROM venta_detalle d
        WHERE d.venta_id = p_venta_id;

        RAISE NOTICE 'Venta % registrada en el almacén % con % producto(s).',
            p_venta_id, p_almacen_id, cardinality(p_skus);
    EXCEPTION
        WHEN OTHERS THEN
            -- Lo hecho dentro del bloque ya se deshizo; se relanza el
            -- error para que la transacción completa termine en ROLLBACK.
            RAISE EXCEPTION 'Venta cancelada, no se guardó ningún cambio: %', SQLERRM
                USING ERRCODE = SQLSTATE;
    END;
END;
$$;

ALTER PROCEDURE sp_procesar_venta(INT, VARCHAR[], INT[], INT) OWNER TO db_admin;
REVOKE ALL ON PROCEDURE sp_procesar_venta(INT, VARCHAR[], INT[], INT) FROM PUBLIC;
-- vender es tarea del gestor y del cajero; el auditor queda fuera
GRANT EXECUTE ON PROCEDURE sp_procesar_venta(INT, VARCHAR[], INT[], INT)
    TO inventory_manager, operador_almacen;


-- =====================================================================
-- RUTINA 2: Transferencia de inventario entre almacenes
-- =====================================================================
-- Parámetros:
--   p_almacen_origen_id   almacén que envía.
--   p_almacen_destino_id  almacén que recibe.
--   p_sku                 producto que se traslada.
--   p_cantidad            unidades a trasladar.
--   p_transferencia_id    (salida) número de la transferencia registrada.
-- Ejemplo: CALL sp_transferir_inventario(1, 2, 'ELE-101', 5);
--
-- El usuario necesita autoridad sobre los dos almacenes. El RLS lo
-- revisa al registrar la transferencia: si solo tiene uno de los dos,
-- el INSERT se rechaza y la rutina se cancela entera.
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_transferir_inventario(
    p_almacen_origen_id   INT,
    p_almacen_destino_id  INT,
    p_sku                 VARCHAR,
    p_cantidad            INT,
    INOUT p_transferencia_id INT DEFAULT NULL
)
LANGUAGE plpgsql
SET search_path = inventario, pg_temp
AS $$
DECLARE
    v_producto_id  INT;
    v_disponible   INT;
BEGIN
    -- Validación de los parámetros
    IF p_almacen_origen_id IS NULL OR p_almacen_destino_id IS NULL
       OR p_sku IS NULL OR p_cantidad IS NULL THEN
        RAISE EXCEPTION 'El origen, el destino, el producto y la cantidad son obligatorios.';
    END IF;
    IF p_cantidad <= 0 THEN
        RAISE EXCEPTION 'La cantidad a trasladar debe ser mayor que cero.';
    END IF;
    IF p_almacen_origen_id = p_almacen_destino_id THEN
        RAISE EXCEPTION 'El almacén de origen y el de destino deben ser distintos.';
    END IF;

    SELECT producto_id INTO v_producto_id FROM producto WHERE sku = p_sku;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto % no existe.', p_sku;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM almacen WHERE almacen_id = p_almacen_destino_id) THEN
        RAISE EXCEPTION 'El almacén destino % no existe.', p_almacen_destino_id;
    END IF;

    BEGIN
        -- Paso 1: validación de origen. Se bloquean las filas de los dos
        -- almacenes, siempre en orden de ID, para que dos traslados
        -- opuestos (1→2 y 2→1) no se queden esperando uno al otro.
        PERFORM 1
        FROM inventario
        WHERE producto_id = v_producto_id
          AND almacen_id IN (p_almacen_origen_id, p_almacen_destino_id)
        ORDER BY almacen_id
        FOR UPDATE;

        SELECT cantidad INTO v_disponible
        FROM inventario
        WHERE producto_id = v_producto_id
          AND almacen_id  = p_almacen_origen_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'El producto % no está registrado en el almacén % o no tiene acceso a ese almacén.',
                p_sku, p_almacen_origen_id;
        END IF;
        IF v_disponible < p_cantidad THEN
            RAISE EXCEPTION 'Stock insuficiente de % en el almacén %: hay % unidades y se quieren trasladar %.',
                p_sku, p_almacen_origen_id, v_disponible, p_cantidad;
        END IF;

        -- Paso 2: registro de la transferencia (fecha y usuario por
        -- defecto). Aquí actúa la política pol_transferencia_registrar.
        INSERT INTO transferencia (almacen_origen_id, almacen_destino_id, producto_id, cantidad)
        VALUES (p_almacen_origen_id, p_almacen_destino_id, v_producto_id, p_cantidad)
        RETURNING transferencia_id INTO p_transferencia_id;

        -- Paso 3: salida en el origen
        UPDATE inventario
        SET cantidad = cantidad - p_cantidad
        WHERE producto_id = v_producto_id
          AND almacen_id  = p_almacen_origen_id;

        -- Paso 4: entrada en el destino. Si el producto todavía no existe
        -- en ese almacén, se crea la fila con las unidades recibidas.
        INSERT INTO inventario (producto_id, almacen_id, cantidad)
        VALUES (v_producto_id, p_almacen_destino_id, p_cantidad)
        ON CONFLICT (producto_id, almacen_id)
        DO UPDATE SET cantidad = inventario.cantidad + EXCLUDED.cantidad;

        -- Paso 5: doble movimiento, salida en el origen y entrada en el destino
        INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad, transferencia_id)
        VALUES (v_producto_id, p_almacen_origen_id,  'SALIDA',  p_cantidad, p_transferencia_id),
               (v_producto_id, p_almacen_destino_id, 'ENTRADA', p_cantidad, p_transferencia_id);

        RAISE NOTICE 'Transferencia % registrada: % unidades de % del almacén % al almacén %.',
            p_transferencia_id, p_cantidad, p_sku, p_almacen_origen_id, p_almacen_destino_id;
    EXCEPTION
        WHEN OTHERS THEN
            RAISE EXCEPTION 'Transferencia cancelada, el inventario quedó intacto: %', SQLERRM
                USING ERRCODE = SQLSTATE;
    END;
END;
$$;

ALTER PROCEDURE sp_transferir_inventario(INT, INT, VARCHAR, INT, INT) OWNER TO db_admin;
REVOKE ALL ON PROCEDURE sp_transferir_inventario(INT, INT, VARCHAR, INT, INT) FROM PUBLIC;
-- solo el gestor de inventario (y db_admin, que es el dueño)
GRANT EXECUTE ON PROCEDURE sp_transferir_inventario(INT, INT, VARCHAR, INT, INT)
    TO inventory_manager;


COMMIT;   -- fin de la configuración (secciones 1 a 6)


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
