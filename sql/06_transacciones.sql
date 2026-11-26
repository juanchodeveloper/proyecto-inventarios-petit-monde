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
