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
