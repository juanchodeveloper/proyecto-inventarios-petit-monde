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
--   1. Esquema normalizado
--   2. Datos de prueba
--   3. Roles y permisos (RBAC)
--   4. Seguridad a nivel de fila (RLS)
--   5. Reportes (procedimientos almacenados)
--   6. Rutinas transaccionales
--   7. Pruebas funcionales 1 a 15
-- =====================================================================

BEGIN;

-- La sintaxis GRANT ... WITH INHERIT FALSE, SET FALSE existe desde PostgreSQL 16
DO $$
BEGIN
    IF current_setting('server_version_num')::INT < 160000 THEN
        RAISE EXCEPTION 'Este script requiere PostgreSQL 16 o superior; este servidor es %.',
            current_setting('server_version');
    END IF;
END $$;


-- 01_esquema.sql
-- Esquema normalizado (FNBC) de Petit Monde. Montos en NUMERIC(12,2) y fechas
-- en TIMESTAMPTZ; lo que se puede calcular (valor y estado del stock) no se guarda.

SET client_min_messages = warning;   -- oculta los avisos del DROP ... CASCADE
DROP SCHEMA IF EXISTS inventario CASCADE;
RESET client_min_messages;
CREATE SCHEMA inventario;
SET search_path TO inventario;
-- Para que las sesiones nuevas (otra pestaña de pgAdmin, DBeaver) encuentren las
-- tablas y los procedimientos sin escribir el esquema, como en los ejemplos del enunciado
DO $$
BEGIN
    EXECUTE format('ALTER DATABASE %I SET search_path = inventario, public', current_database());
END $$;

-- Catálogos -------------------------------------------------------------

CREATE TABLE categoria (
    categoria_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre        VARCHAR(60) NOT NULL UNIQUE
);

-- "Periféricos" existe en dos categorías: el nombre es único dentro de cada una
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
    telefono      VARCHAR(20)  NOT NULL CHECK (telefono ~ '^\+?[0-9][0-9 -]{5,18}[0-9]$'),
    pais          VARCHAR(60)  NOT NULL
);

-- La ubicación del anexo ("Cartago, Costa Rica") se separa en ciudad y país (1FN)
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

-- Existencias -----------------------------------------------------------

-- Una fila por producto y almacén. Pasillo y estante quedan vacíos si el
-- producto llegó por transferencia y todavía no se ha ubicado.
CREATE TABLE inventario (
    producto_id   INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    almacen_id    INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    pasillo       VARCHAR(5),
    estante       VARCHAR(5),
    cantidad      INT NOT NULL DEFAULT 0 CHECK (cantidad >= 0),
    stock_minimo  INT NOT NULL DEFAULT 0 CHECK (stock_minimo >= 0),
    stock_optimo  INT NOT NULL DEFAULT 0,
    CONSTRAINT pk_inventario PRIMARY KEY (producto_id, almacen_id),
    CONSTRAINT ck_inventario_optimo CHECK (stock_optimo >= stock_minimo),
    CONSTRAINT ck_inventario_ubicacion CHECK ((pasillo IS NULL) = (estante IS NULL))
);
CREATE INDEX ix_inventario_almacen ON inventario (almacen_id);

-- Órdenes de compra (unidades pendientes del Reporte 1) -----------------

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
CREATE INDEX ix_orden_compra_detalle_producto ON orden_compra_detalle (producto_id);

-- Ventas (Rutina 1) -----------------------------------------------------

-- El total no se guarda: sale de sumar el detalle
CREATE TABLE venta (
    venta_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    almacen_id  INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE RESTRICT,
    fecha       TIMESTAMPTZ NOT NULL DEFAULT now(),
    usuario     VARCHAR(63) NOT NULL DEFAULT current_user
);
CREATE INDEX ix_venta_almacen ON venta (almacen_id);

-- precio_unitario es el precio cobrado ese día; el del producto puede cambiar después
CREATE TABLE venta_detalle (
    venta_id         INT NOT NULL REFERENCES venta (venta_id) ON DELETE CASCADE,
    producto_id      INT NOT NULL REFERENCES producto (producto_id) ON DELETE RESTRICT,
    cantidad         INT NOT NULL CHECK (cantidad > 0),
    precio_unitario  NUMERIC(12,2) NOT NULL CHECK (precio_unitario >= 0),
    CONSTRAINT pk_venta_detalle PRIMARY KEY (venta_id, producto_id)
);
CREATE INDEX ix_venta_detalle_producto ON venta_detalle (producto_id);

-- Transferencias entre almacenes (Rutina 2) -----------------------------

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

-- Movimientos de inventario ---------------------------------------------

-- Cada cambio de existencias deja una fila. Puede venir de una venta o de una
-- transferencia, nunca de las dos; la carga inicial no tiene referencia.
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
    CONSTRAINT ck_movimiento_referencia CHECK (num_nonnulls(venta_id, transferencia_id) <= 1),
    CONSTRAINT ck_movimiento_venta_salida CHECK (venta_id IS NULL OR tipo = 'SALIDA')
);
-- los reportes filtran por producto o almacén y por fecha
CREATE INDEX ix_movimiento_producto_fecha ON movimiento_inventario (producto_id, fecha);
CREATE INDEX ix_movimiento_almacen_fecha  ON movimiento_inventario (almacen_id, fecha);
-- un movimiento por producto de cada venta y uno por sentido en cada transferencia
CREATE UNIQUE INDEX uq_movimiento_venta_producto
    ON movimiento_inventario (venta_id, producto_id) WHERE venta_id IS NOT NULL;
CREATE UNIQUE INDEX uq_movimiento_transferencia_tipo
    ON movimiento_inventario (transferencia_id, tipo) WHERE transferencia_id IS NOT NULL;

-- Vista -----------------------------------------------------------------

-- El inventario como en la tabla del anexo, con valor y estado calculados.
-- security_invoker hace que respete el RLS de quien la consulta.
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


-- 04_rls.sql
-- Seguridad a nivel de fila: cada gestor y cajero solo ve y modifica las filas
-- de sus almacenes. El auditor lee todo y db_admin no queda limitado (BYPASSRLS).

SET search_path TO inventario;

-- Almacenes asignados a cada usuario (un gestor regional puede tener varios)
CREATE TABLE usuario_almacen (
    usuario     VARCHAR(63) NOT NULL,
    almacen_id  INT NOT NULL REFERENCES almacen (almacen_id) ON DELETE CASCADE,
    CONSTRAINT pk_usuario_almacen PRIMARY KEY (usuario, almacen_id)
);
CREATE INDEX ix_usuario_almacen_almacen ON usuario_almacen (almacen_id);
ALTER TABLE usuario_almacen OWNER TO db_admin;

INSERT INTO usuario_almacen (usuario, almacen_id) VALUES
    ('usr_gestor_central',  1),
    ('usr_gestor_norte',    2),
    ('usr_gestor_regional', 1),
    ('usr_gestor_regional', 2),
    ('usr_cajero_norte',    2);

-- Cada usuario solo lee su propia asignación
GRANT SELECT ON usuario_almacen TO inventory_manager, operador_almacen;
ALTER TABLE usuario_almacen ENABLE ROW LEVEL SECURITY;
ALTER TABLE usuario_almacen FORCE ROW LEVEL SECURITY;
CREATE POLICY pol_usuario_almacen_propio ON usuario_almacen
    FOR SELECT TO inventory_manager, operador_almacen
    USING (usuario = current_user);

-- Función de seguridad --------------------------------------------------

-- TRUE si el almacén está asignado al usuario de la sesión. Todas las políticas
-- por sucursal la usan. Es SECURITY INVOKER para que current_user sea quien consulta.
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

-- RLS en las tablas operativas ------------------------------------------

-- FORCE lo aplica también al dueño de la tabla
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

-- Políticas por sucursal ------------------------------------------------

-- USING filtra lo que se lee, actualiza o borra; WITH CHECK impide escribir en un
-- almacén ajeno. En ventas, movimientos y transferencias tampoco se puede firmar
-- con otro usuario.

CREATE POLICY pol_inventario_sucursal ON inventario
    FOR ALL TO inventory_manager, operador_almacen
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id));

-- Un movimiento solo puede apuntar a una venta o transferencia de su mismo
-- almacén (las llaves foráneas no pasan por el RLS). El cajero no ve las
-- transferencias, así que sus movimientos no pueden referirlas.
CREATE POLICY pol_movimiento_sucursal ON movimiento_inventario
    FOR ALL TO inventory_manager
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id) AND usuario = current_user
                AND (venta_id IS NULL
                     OR EXISTS (SELECT 1 FROM venta v
                                WHERE v.venta_id = movimiento_inventario.venta_id
                                  AND v.almacen_id = movimiento_inventario.almacen_id))
                AND (transferencia_id IS NULL
                     OR EXISTS (SELECT 1 FROM transferencia t
                                WHERE t.transferencia_id = movimiento_inventario.transferencia_id
                                  AND movimiento_inventario.almacen_id
                                      IN (t.almacen_origen_id, t.almacen_destino_id))));

CREATE POLICY pol_movimiento_cajero ON movimiento_inventario
    FOR ALL TO operador_almacen
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id) AND usuario = current_user
                AND transferencia_id IS NULL
                AND (venta_id IS NULL
                     OR EXISTS (SELECT 1 FROM venta v
                                WHERE v.venta_id = movimiento_inventario.venta_id
                                  AND v.almacen_id = movimiento_inventario.almacen_id)));

CREATE POLICY pol_venta_sucursal ON venta
    FOR ALL TO inventory_manager, operador_almacen
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id) AND usuario = current_user);

CREATE POLICY pol_orden_compra_sucursal ON orden_compra
    FOR ALL TO inventory_manager
    USING      (fn_almacen_autorizado(almacen_id))
    WITH CHECK (fn_almacen_autorizado(almacen_id));

-- Los detalles se ven si su cabecera se ve (la cabecera ya pasa por su RLS)
CREATE POLICY pol_venta_detalle_sucursal ON venta_detalle
    FOR ALL TO inventory_manager, operador_almacen
    USING      (EXISTS (SELECT 1 FROM venta v WHERE v.venta_id = venta_detalle.venta_id))
    WITH CHECK (EXISTS (SELECT 1 FROM venta v WHERE v.venta_id = venta_detalle.venta_id));

CREATE POLICY pol_ocd_sucursal ON orden_compra_detalle
    FOR ALL TO inventory_manager
    USING      (EXISTS (SELECT 1 FROM orden_compra o WHERE o.orden_compra_id = orden_compra_detalle.orden_compra_id))
    WITH CHECK (EXISTS (SELECT 1 FROM orden_compra o WHERE o.orden_compra_id = orden_compra_detalle.orden_compra_id));

-- Una transferencia se ve con el origen o el destino, pero registrarla pide los dos
CREATE POLICY pol_transferencia_ver ON transferencia
    FOR SELECT TO inventory_manager
    USING (fn_almacen_autorizado(almacen_origen_id)
        OR fn_almacen_autorizado(almacen_destino_id));

CREATE POLICY pol_transferencia_registrar ON transferencia
    FOR INSERT TO inventory_manager
    WITH CHECK (fn_almacen_autorizado(almacen_origen_id)
            AND fn_almacen_autorizado(almacen_destino_id)
            AND usuario = current_user);

-- Auditor: lee todas las sucursales -------------------------------------

CREATE POLICY pol_inventario_auditor    ON inventario            FOR SELECT TO auditor USING (true);
CREATE POLICY pol_movimiento_auditor    ON movimiento_inventario FOR SELECT TO auditor USING (true);
CREATE POLICY pol_venta_auditor         ON venta                 FOR SELECT TO auditor USING (true);
CREATE POLICY pol_venta_detalle_auditor ON venta_detalle         FOR SELECT TO auditor USING (true);
CREATE POLICY pol_transferencia_auditor ON transferencia         FOR SELECT TO auditor USING (true);


-- 05_reportes.sql
-- Los dos reportes. En PostgreSQL un procedimiento que devuelve filas es una
-- FUNCTION ... RETURNS TABLE y se llama con SELECT * FROM, como en el enunciado.
-- Son SECURITY INVOKER: el RLS filtra lo que leen según quien los ejecuta.

SET search_path TO inventario;

-- Bitácora de reportes generados ----------------------------------------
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

-- El auditor no tiene INSERT sobre la bitácora: registra a través de esta
-- función SECURITY DEFINER, que solo hace un INSERT. El usuario no se recibe
-- como parámetro (se podría falsificar): se toma de la sesión. Dentro de una
-- función DEFINER, current_user es el dueño; current_setting('role') guarda el
-- rol de SET ROLE, y si no hubo SET ROLE vale 'none' y se usa session_user.
CREATE FUNCTION fn_registrar_reporte(p_reporte TEXT, p_parametros TEXT, p_filas INT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = inventario, pg_temp
AS $$
BEGIN
    IF p_reporte IS DISTINCT FROM 'sp_reporte_rotacion_inventario' THEN
        RAISE EXCEPTION 'Reporte no válido para la bitácora: %', p_reporte;
    END IF;
    INSERT INTO bitacora_reporte (reporte, parametros, filas, usuario)
    VALUES (p_reporte, p_parametros, p_filas,
            CASE WHEN current_setting('role') = 'none' THEN session_user
                 ELSE current_setting('role') END);
END;
$$;
ALTER FUNCTION fn_registrar_reporte(TEXT, TEXT, INT) OWNER TO db_admin;
REVOKE ALL ON FUNCTION fn_registrar_reporte(TEXT, TEXT, INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_registrar_reporte(TEXT, TEXT, INT)
    TO inventory_manager, auditor;


-- Reporte 1: valoración de inventario y reabastecimiento -----------------
-- p_almacen_id: almacén a evaluar, o NULL para toda la empresa.
-- p_margen_alerta: % sobre el mínimo para marcar productos "En riesgo".
-- Estados: Agotado (0 unidades), Crítico (ni con lo pendiente llega al mínimo),
-- En riesgo (debajo del mínimo más el margen) y Óptimo.
-- Cantidad a pedir = stock óptimo - stock actual, como dice el enunciado.
-- Stock promedio y unidades de salida son de los 90 días hasta el último movimiento (prueba 4).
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
SET search_path = inventario, pg_temp
AS $$
#variable_conflict use_column
DECLARE
    v_margen NUMERIC(5,2) := COALESCE(p_margen_alerta, 0);
    -- los 90 días terminan en el último movimiento registrado: en la operación
    -- diaria es hoy, y con los datos de prueba el resultado no cambia según el día
    v_hasta  DATE := COALESCE((SELECT max(m.fecha)::DATE FROM movimiento_inventario m), CURRENT_DATE);
    v_desde  DATE := v_hasta - 89;
BEGIN
    -- las validaciones van fuera del bloque EXCEPTION para que el mensaje llegue tal cual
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
        -- Paso 1: existencias y unidades pendientes (inventario pasa por el RLS)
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

        -- Paso 2: estado y prioridad de compra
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

        -- Paso 3: cantidad a pedir (0 si ya supera el óptimo)
        UPDATE tmp_valoracion t
        SET cantidad_a_pedir = GREATEST(t.stock_optimo - t.stock_actual, 0);

        -- Paso 4: ventas (sin transferencias) y saldo promedio diario de los últimos 90 días
        UPDATE tmp_valoracion t
        SET unidades_salida = COALESCE((
                SELECT SUM(m.cantidad)
                FROM movimiento_inventario m
                WHERE m.producto_id = t.producto_id
                  AND m.almacen_id  = t.almacen_id
                  AND m.tipo = 'SALIDA'
                  AND m.transferencia_id IS NULL
                  AND m.fecha >= v_desde
                  AND m.fecha <  v_hasta + 1
            ), 0),
            stock_promedio = COALESCE((
                SELECT AVG(saldo.cantidad)
                FROM generate_series(v_desde, v_hasta, INTERVAL '1 day') AS dia
                CROSS JOIN LATERAL (
                    SELECT COALESCE(SUM(CASE WHEN m.tipo = 'ENTRADA' THEN m.cantidad
                                             ELSE -m.cantidad END), 0) AS cantidad
                    FROM movimiento_inventario m
                    WHERE m.producto_id = t.producto_id
                      AND m.almacen_id  = t.almacen_id
                      AND m.fecha < dia + INTERVAL '1 day'
                ) saldo
            ), 0);

        -- Paso 5: resultado ordenado por prioridad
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


-- Reporte 2: rotación de inventario en un rango de fechas ---------------
-- Las salidas no cuentan transferencias (solo cambian la mercancía de lugar).
-- Stock promedio = saldo promedio al cierre de cada día del periodo.
-- ABC por % acumulado del valor de salidas: A hasta 80 %, B hasta 95 %, C el resto.
-- Índice de rotación = salidas / stock promedio (veces que se vendió el stock promedio).
-- La validación de fechas está en la línea 6 del cuerpo, como el error de la prueba 14.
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
    clasificacion_abc         VARCHAR,
    indice_rotacion           NUMERIC(10,2)
)
LANGUAGE plpgsql
SET search_path = inventario, pg_temp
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
        -- Paso 1: productos de la categoría con su stock visible para el usuario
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

        -- Paso 2: salidas del periodo, al precio cobrado o al de venta en la carga inicial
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

        -- Paso 3: stock promedio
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

        -- Paso 4: promedio diario, días restantes y clase ABC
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
                END)::VARCHAR,
               -- índice de rotación = salidas / stock promedio (sin stock, no se calcula)
               ROUND(a.salidas / NULLIF(a.stock_promedio, 0), 2)::NUMERIC(10,2)
        FROM abc a
        ORDER BY a.valor_salidas DESC, a.sku;

        GET DIAGNOSTICS v_filas = ROW_COUNT;

        -- Paso 5: bitácora
        PERFORM fn_registrar_reporte(
            'sp_reporte_rotacion_inventario',
            format('inicio=%s, fin=%s, categoria=%s', p_fecha_inicio, p_fecha_fin,
                   COALESCE(p_categoria_id::TEXT, 'todas')),
            v_filas);

    EXCEPTION
        WHEN OTHERS THEN
            RAISE EXCEPTION 'No se pudo generar el reporte de rotación: %', SQLERRM
                USING ERRCODE = SQLSTATE;
    END;
END;
$$;


-- Permisos de ejecución -------------------------------------------------
-- El Reporte 1 maneja costos: solo gestor y administrador. El Reporte 2 también el auditor.
ALTER FUNCTION sp_reporte_valoracion_reabastecimiento(INT, NUMERIC) OWNER TO db_admin;
ALTER FUNCTION sp_reporte_rotacion_inventario(DATE, DATE, INT)       OWNER TO db_admin;

REVOKE ALL ON FUNCTION sp_reporte_valoracion_reabastecimiento(INT, NUMERIC) FROM PUBLIC;
REVOKE ALL ON FUNCTION sp_reporte_rotacion_inventario(DATE, DATE, INT)       FROM PUBLIC;

GRANT EXECUTE ON FUNCTION sp_reporte_valoracion_reabastecimiento(INT, NUMERIC) TO inventory_manager;
GRANT EXECUTE ON FUNCTION sp_reporte_rotacion_inventario(DATE, DATE, INT)       TO inventory_manager, auditor;


-- 06_transacciones.sql
-- Venta y transferencia. Se llaman con CALL dentro de BEGIN ... COMMIT, así que
-- no hacen COMMIT por su cuenta. Si un paso falla, el bloque EXCEPTION deshace
-- todo y relanza el error para que la transacción termine en ROLLBACK.
-- Son SECURITY INVOKER: el RLS decide en qué almacenes pueden actuar.

SET search_path TO inventario;

-- Rutina 1: venta (checkout) --------------------------------------------
-- p_skus y p_cantidades van en el mismo orden; p_venta_id devuelve el número de venta.
-- Ejemplo: CALL sp_procesar_venta(2, ARRAY['ACC-301', 'ACC-302'], ARRAY[2, 1]);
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
    -- validación de parámetros, antes de tocar datos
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
        -- Paso 1: revisar el stock de cada producto. FOR UPDATE bloquea la fila para
        -- que otra venta no gaste las mismas unidades; bloquear siempre en el mismo
        -- orden (producto_id) reduce el riesgo de interbloqueo entre ventas.
        FOR v_linea IN
            SELECT l.sku, l.cantidad, p.producto_id
            FROM unnest(p_skus, p_cantidades) AS l(sku, cantidad)
            LEFT JOIN producto p ON p.sku = l.sku
            ORDER BY p.producto_id
        LOOP
            IF v_linea.producto_id IS NULL THEN
                RAISE EXCEPTION 'El producto % no existe.', v_linea.sku;
            END IF;

            -- si el almacén no es del usuario, el RLS oculta la fila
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

        -- Paso 2: cabecera (fecha y usuario por defecto)
        INSERT INTO venta (almacen_id)
        VALUES (p_almacen_id)
        RETURNING venta_id INTO p_venta_id;

        -- Paso 3: detalle con el precio vigente
        INSERT INTO venta_detalle (venta_id, producto_id, cantidad, precio_unitario)
        SELECT p_venta_id, p.producto_id, l.cantidad, p.precio_venta
        FROM unnest(p_skus, p_cantidades) AS l(sku, cantidad)
        JOIN producto p ON p.sku = l.sku;

        -- Paso 4: descontar existencias; si falta alguna fila, se cancela todo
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

        -- Paso 5: un movimiento SALIDA por producto
        INSERT INTO movimiento_inventario (producto_id, almacen_id, tipo, cantidad, venta_id)
        SELECT d.producto_id, p_almacen_id, 'SALIDA', d.cantidad, p_venta_id
        FROM venta_detalle d
        WHERE d.venta_id = p_venta_id;

        RAISE NOTICE 'Venta % registrada en el almacén % con % producto(s).',
            p_venta_id, p_almacen_id, cardinality(p_skus);
    EXCEPTION
        WHEN OTHERS THEN
            -- lo hecho en el bloque ya se deshizo; se relanza el error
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


-- Rutina 2: transferencia entre almacenes -------------------------------
-- El usuario necesita los dos almacenes: si solo tiene uno, el RLS rechaza el
-- registro y se cancela todo. p_transferencia_id devuelve el número.
-- Ejemplo: CALL sp_transferir_inventario(1, 2, 'ELE-101', 5);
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
    -- validación de parámetros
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
        -- Paso 1: revisar el origen. Se bloquean las dos filas en orden de ID para
        -- que dos traslados opuestos no se queden esperando uno al otro.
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

        -- Paso 2: registro (aquí actúa pol_transferencia_registrar)
        INSERT INTO transferencia (almacen_origen_id, almacen_destino_id, producto_id, cantidad)
        VALUES (p_almacen_origen_id, p_almacen_destino_id, v_producto_id, p_cantidad)
        RETURNING transferencia_id INTO p_transferencia_id;

        -- Paso 3: salida en el origen
        UPDATE inventario
        SET cantidad = cantidad - p_cantidad
        WHERE producto_id = v_producto_id
          AND almacen_id  = p_almacen_origen_id;

        -- Paso 4: entrada en el destino. Si el producto no estaba ahí, se crea la fila
        -- con el mínimo y el óptimo del origen (la ubicación queda pendiente).
        INSERT INTO inventario (producto_id, almacen_id, cantidad, stock_minimo, stock_optimo)
        SELECT v_producto_id, p_almacen_destino_id, p_cantidad, o.stock_minimo, o.stock_optimo
        FROM inventario o
        WHERE o.producto_id = v_producto_id
          AND o.almacen_id  = p_almacen_origen_id
        ON CONFLICT (producto_id, almacen_id)
        DO UPDATE SET cantidad = inventario.cantidad + EXCLUDED.cantidad;

        -- Paso 5: doble movimiento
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
-- solo el gestor (db_admin ya puede por ser el dueño)
GRANT EXECUTE ON PROCEDURE sp_transferir_inventario(INT, INT, VARCHAR, INT, INT)
    TO inventory_manager;


COMMIT;   -- fin de la configuración (secciones 1 a 6)


-- 07_pruebas.sql
-- Pruebas 1 a 15. Cada una cambia a su rol con SET ROLE e imprime su número
-- con RAISE NOTICE antes de la llamada. Cuando lo esperado es un error, la
-- instrucción va en un bloque DO que lo atrapa y lo imprime; así el script
-- no se detiene y llega a la prueba 15 en psql y en pgAdmin.
-- Usuarios: db_admin, usr_gestor_norte (inventory_manager, solo Bodega Norte),
-- usr_cajero_norte (operador_almacen) y auditor. Cada prueba empieza con su
-- SET ROLE; el RESET ROLE va una sola vez al final, así cada bloque termina en
-- su consulta y en pgAdmin se ve su resultado al ejecutarlo por separado.

SET search_path TO inventario;


-- =========================================================================
-- i. Rol db_admin
-- =========================================================================

-- Prueba 1: el administrador controla estructura, usuarios, permisos y reportes ---
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 1 (%): el administrador crea objetos, asigna privilegios y consulta reportes', current_user; END $$;

-- gestión de usuarios
CREATE ROLE usr_prueba_admin LOGIN;
GRANT auditor TO usr_prueba_admin;

-- creación de objetos y GRANT / REVOKE
CREATE TABLE prueba_admin (prueba_id INT PRIMARY KEY, descripcion VARCHAR(50));
GRANT SELECT ON prueba_admin TO auditor;
REVOKE SELECT ON prueba_admin FROM auditor;

-- sin RLS: ve los dos almacenes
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

-- Prueba 2: el gestor no puede crear usuarios ni cambiar la estructura ----
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 2 (%): el gestor de inventario intenta crear un usuario y modificar el esquema', current_user; END $$;

DO $$
BEGIN
    CREATE ROLE usr_intruso LOGIN;                           -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;

DO $$
BEGIN
    ALTER TABLE producto ADD COLUMN descuento NUMERIC(5,2);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;

-- Prueba 3: una venta sin stock suficiente se revierte completa, aun con db_admin ---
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
    v_venta_id INT;   -- recibe el parámetro de salida
BEGIN
    CALL sp_procesar_venta(1, ARRAY['ELE-101', 'ELE-105', 'OFF-201'], ARRAY[2, 1, 50], v_venta_id);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN raise_exception THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;
ROLLBACK;

-- después: el stock sigue igual y no hay ventas
SELECT p.sku, i.cantidad
FROM inventario i JOIN producto p USING (producto_id)
WHERE i.almacen_id = 1 AND p.sku IN ('ELE-101', 'ELE-105', 'OFF-201')
ORDER BY p.sku;
SELECT (SELECT count(*) FROM venta)         AS ventas,
       (SELECT count(*) FROM venta_detalle) AS detalles,
       (SELECT count(*) FROM movimiento_inventario WHERE venta_id IS NOT NULL) AS movimientos_de_venta;

-- Prueba 4: reporte de valoración del Almacén Central con margen de 10 % ---
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 4 (%): reporte de valoración y reabastecimiento del almacén 1 con margen de 10 %%', current_user; END $$;

SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);

-- Prueba 5: transferencia de 5 unidades del almacén 1 al 2 ----------------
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

-- Prueba 6: transferencia de 5000 unidades (más de lo que hay) ------------
SET ROLE db_admin;
DO $$ BEGIN RAISE NOTICE 'Prueba 6 (%): intento de transferir 5000 unidades de ELE-101 del almacén 1 al almacén 2', current_user; END $$;

BEGIN;
-- Intento de traslado con sobrecupo
DO $$
DECLARE
    v_transferencia_id INT;
BEGIN
    CALL sp_transferir_inventario(1, 2, 'ELE-101', 5000, v_transferencia_id);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN raise_exception THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;
ROLLBACK;

-- los dos almacenes quedan como después de la prueba 5
SELECT a.nombre AS almacen, i.cantidad
FROM inventario i JOIN almacen a USING (almacen_id)
WHERE i.producto_id = (SELECT producto_id FROM producto WHERE sku = 'ELE-101')
ORDER BY i.almacen_id;
SELECT count(*) AS transferencias_registradas FROM transferencia;


-- =========================================================================
-- ii. Rol inventory_manager
-- =========================================================================

-- Prueba 7: el RLS solo muestra las existencias de la sucursal asignada ---
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 7 (%): consulta de existencias de un gestor asignado al Almacén Norte (ID 2)', current_user; END $$;

-- la consulta no tiene WHERE; el filtro lo pone el RLS
SELECT i.almacen_id, p.sku, p.nombre, i.cantidad, i.stock_minimo
FROM inventario i JOIN producto p USING (producto_id)
ORDER BY i.almacen_id, p.sku;

-- Prueba 8: el gestor no ve ni modifica otra bodega -----------------------
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 8 (%): el gestor del Almacén Norte intenta consultar y actualizar el Almacén Central (ID 1)', current_user; END $$;

SELECT * FROM inventario WHERE almacen_id = 1;             -- 0 filas
-- dentro de una transacción que se revierte, por si el RLS fallara
BEGIN;
UPDATE inventario SET cantidad = 0 WHERE almacen_id = 1;   -- UPDATE 0
ROLLBACK;

-- Prueba 9: venta de 2 unidades en la sucursal del gestor -----------------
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

-- Prueba 10: un rol operativo no puede ejecutar los reportes --------------
-- Corre con el cajero (operador_almacen): el enunciado da a inventory_manager
-- acceso a los reportes (decisión D3 del informe).
SET ROLE usr_cajero_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 10 (%): un rol operativo sin permisos analíticos intenta ejecutar el reporte de valoración', current_user; END $$;

DO $$
BEGIN
    PERFORM * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;


-- =========================================================================
-- iii. Rol auditor
-- =========================================================================

-- Prueba 11: el auditor no puede insertar productos -----------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 11 (%): el auditor intenta insertar un producto', current_user; END $$;

DO $$
BEGIN
    INSERT INTO producto (sku, nombre, subcategoria_id, proveedor_id, costo_unitario, precio_venta)
    VALUES ('ELE-999', 'Producto de prueba', 1, 1, 10.00, 20.00);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;

-- Prueba 12: el auditor consulta los movimientos --------------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 12 (%): consulta de los movimientos de inventario', current_user; END $$;

-- resumen por almacén y tipo
SELECT a.nombre AS almacen, m.tipo, count(*) AS movimientos, sum(m.cantidad) AS unidades
FROM movimiento_inventario m JOIN almacen a USING (almacen_id)
GROUP BY a.nombre, m.tipo
ORDER BY a.nombre, m.tipo;

-- últimos movimientos (incluye los de las pruebas 5 y 9)
SELECT m.movimiento_id, m.fecha, a.nombre AS almacen, p.sku, m.tipo, m.cantidad,
       m.usuario, m.venta_id, m.transferencia_id
FROM movimiento_inventario m
JOIN almacen a  USING (almacen_id)
JOIN producto p USING (producto_id)
ORDER BY m.movimiento_id DESC
LIMIT 5;

-- Prueba 13: el auditor ejecuta el reporte de rotación --------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 13 (%): reporte de rotación de Electrónica en el primer trimestre de 2026', current_user; END $$;

SELECT * FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, 2);

-- Prueba 14: el reporte de rotación rechaza fechas al revés ---------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 14 (%): reporte de rotación con la fecha de inicio posterior a la fecha fin', current_user; END $$;

-- también se imprime la línea del CONTEXT con la función y el número de línea
DO $$
DECLARE
    v_contexto TEXT;
BEGIN
    PERFORM * FROM sp_reporte_rotacion_inventario('2026-05-01'::DATE, '2026-01-01'::DATE, NULL);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_contexto = PG_EXCEPTION_CONTEXT;
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
        RAISE NOTICE 'CONTEXT: %', split_part(v_contexto, E'\n', 1);
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;

-- Prueba 15: el auditor no puede vender ni transferir ---------------------
SET ROLE auditor;
DO $$ BEGIN RAISE NOTICE 'Prueba 15 (%): el auditor intenta procesar una venta y una transferencia', current_user; END $$;

DO $$
DECLARE
    v_venta_id INT;
BEGIN
    CALL sp_procesar_venta(2, ARRAY['ACC-301'], ARRAY[1], v_venta_id);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;

DO $$
DECLARE
    v_transferencia_id INT;
BEGIN
    CALL sp_transferir_inventario(1, 2, 'ELE-101', 1, v_transferencia_id);  -- debe fallar
    RAISE NOTICE 'Resultado inesperado: la operación se permitió.';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
    WHEN OTHERS THEN
        RAISE NOTICE 'ERROR inesperado: %', SQLERRM;
END $$;
RESET ROLE;
