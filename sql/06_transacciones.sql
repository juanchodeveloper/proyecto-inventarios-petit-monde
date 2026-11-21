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
