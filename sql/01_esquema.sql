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
