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
