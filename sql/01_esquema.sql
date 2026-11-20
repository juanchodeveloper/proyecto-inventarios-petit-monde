-- =====================================================================
-- Proyecto III - Inventarios de Petit Monde
-- 01. Esquema normalizado (FNBC)
-- Motor: PostgreSQL 18. Se ejecuta conectado a la base petit_monde.
-- =====================================================================
-- Todas las tablas viven en el esquema "inventario" para poder dar y
-- quitar permisos a nivel de esquema en la fase de RBAC.
-- Los montos se guardan como NUMERIC(12,2) (sin el signo $) y las fechas
-- de eventos como TIMESTAMPTZ. Los valores que se pueden calcular
-- (valor total del stock, estado del stock, última entrada) no se guardan.
-- =====================================================================

DROP SCHEMA IF EXISTS inventario CASCADE;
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
