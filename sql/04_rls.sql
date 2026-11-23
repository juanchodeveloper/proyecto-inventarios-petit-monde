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
