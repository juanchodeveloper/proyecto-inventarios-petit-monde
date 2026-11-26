# Fase 4: reportería con procedimientos almacenados

Código: `sql/05_reportes.sql`. Pruebas: `sql/verificar_fase4.sql`.

En PostgreSQL un procedimiento que devuelve un conjunto de filas se escribe como `FUNCTION ... RETURNS TABLE` y se llama con `SELECT * FROM funcion(...)`, que es la forma que usan los ejemplos del enunciado. Los dos reportes cumplen lo que el enunciado exige para justificar un procedimiento en vez de una vista: parámetros de entrada, tablas temporales, varios pasos de cálculo, lógica condicional y manejo de excepciones.

| Requisito del enunciado | Cómo se cumple |
|---|---|
| Parámetros de entrada | Reporte 1: `p_almacen_id`, `p_margen_alerta`. Reporte 2: `p_fecha_inicio`, `p_fecha_fin`, `p_categoria_id` |
| Tablas temporales y varios pasos | `CREATE TEMP TABLE ... ON COMMIT DROP`, que luego se completa con `UPDATE` en pasos separados |
| Lógica condicional | `IF` para validar parámetros y `CASE` para el estado de criticidad y la clase ABC |
| `TRY...CATCH` | Bloque `BEGIN ... EXCEPTION WHEN OTHERS ... END` alrededor del cálculo |
| `RAISERROR` / `THROW` | `RAISE EXCEPTION ... USING ERRCODE` |
| Montos sin `$` | `NUMERIC(12,2)` y `NUMERIC(14,2)`; el signo se agrega solo al presentar |
| Nulos | `COALESCE` en sumas y unidades pendientes; división protegida cuando no hay salidas |

Las validaciones de parámetros están **fuera** del bloque `EXCEPTION`. Así el usuario recibe el mensaje exacto y el contexto que espera la prueba 14 (`line 6 at RAISE`). Los errores inesperados del cálculo sí se atrapan y se devuelven con un mensaje controlado.

## 1. Reporte 1: `sp_reporte_valoracion_reabastecimiento(p_almacen_id, p_margen_alerta)`

Se usa el nombre de las pruebas 4 y 10 (decisión D2). El enunciado lo titula `sp_ReporteRotacionInventario`, pero su tabla de salida y su ejemplo de error pertenecen al Reporte 2.

**Pasos:**

1. Carga en `tmp_valoracion` las existencias de cada producto por almacén, con las unidades pendientes de las órdenes de compra en estado `PENDIENTE`.
2. Asigna el estado de criticidad y la prioridad.
3. Calcula la cantidad a pedir con la fórmula del enunciado, `stock_optimo − stock_actual`, sin bajar de 0.
4. Calcula el consumo reciente en ese almacén: unidades vendidas y stock promedio diario de los 90 días que terminan en el último movimiento registrado. El enunciado no los pone en la definición del Reporte 1, pero el resultado esperado de la prueba 4 dice que la tabla trae «el valor del inventario, stock promedio, unidades de salida y presupuesto estimado de reposición».
5. Devuelve el resultado con el costo de reposición (`cantidad_a_pedir × costo_unitario`), el valor del stock y el valor total del inventario por almacén (`SUM ... OVER (PARTITION BY almacen)`), ordenado por prioridad de abastecimiento.

| Estado | Regla | Prioridad |
|---|---|---|
| Agotado | `stock_actual = 0` | 1 |
| Crítico | `stock_actual + pendientes < stock_minimo`: ni con lo pedido alcanza, compra urgente | 2 |
| En riesgo | `stock_actual <= stock_minimo × (1 + margen/100)` | 3 |
| Óptimo | el resto | 4 |

Validaciones: margen fuera del rango 0–100 y almacén inexistente.

**Resultado** con `SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0)`, ejecutado como `db_admin` (prueba 4):

| SKU | Actual | Mín. | Ópt. | Stock prom. (90 d) | Salidas (90 d) | Pend. | Estado | A pedir | Costo reposición | Valor stock |
|---|---|---|---|---|---|---|---|---|---|---|
| OFF-202 | 0 | 2 | 8 | 1.0 | 2 | 5 | Agotado | 8 | 1 680.00 | 0.00 |
| ELE-102 | 4 | 10 | 25 | 8.6 | 18 | 10 | En riesgo | 21 | 735.00 | 140.00 |
| ELE-101 | 15 | 5 | 20 | 17.5 | 11 | 0 | Óptimo | 5 | 900.00 | 2 700.00 |
| OFF-201 | 8 | 3 | 10 | 6.7 | 2 | 0 | Óptimo | 2 | 220.00 | 880.00 |
| ELE-105 | 35 | 5 | 40 | 40.1 | 11 | 0 | Óptimo | 5 | 60.00 | 420.00 |

Valor total del inventario del Almacén Central: **4 140.00 USD**. Presupuesto de reposición: **3 595.00 USD**.

La ventana de 90 días termina en el último movimiento registrado. En la operación diaria eso es hoy; con los datos de prueba es el 15/11/2026, así que el resultado es el mismo sin importar el día en que se ejecute. Una versión anterior usaba la fecha del día y esas dos columnas cambiaban entre corridas.

## 2. Reporte 2: `sp_reporte_rotacion_inventario(p_fecha_inicio, p_fecha_fin, p_categoria_id)`

**Pasos:**

1. Carga en `tmp_rotacion` los productos de la categoría con su stock actual.
2. Suma las salidas del rango de fechas y su valor. Usa el precio cobrado en la venta o, en los movimientos de la carga inicial, el precio de venta del producto. Las transferencias no cuentan como salidas porque solo cambian la mercancía de lugar.
3. Calcula el stock promedio como el promedio del saldo al cierre de cada día del periodo (`generate_series` sobre los días).
4. Calcula las métricas derivadas y la clase ABC.
5. Registra la ejecución en `bitacora_reporte`.

| Métrica | Fórmula |
|---|---|
| `promedio_diario_salidas` | `total_salidas / días del periodo` (el primer trimestre de 2026 tiene 90 días) |
| `dias_inventario_restante` | `stock_actual / promedio_diario`; si no hubo salidas queda vacío, porque no se puede estimar |
| `indice_rotacion` | `total_salidas / stock_promedio`. El enunciado dice que se calcula, pero no da fórmula ni lo pone en la salida esperada; va como última columna |
| Clase A / B / C | % acumulado del valor de salidas antes del producto: menos de 80 % → A, menos de 95 % → B, resto → C |

Validaciones: fecha de inicio posterior a la fecha fin (mensaje exacto del enunciado), fechas nulas y categoría inexistente.

**Resultado** con `SELECT * FROM sp_reporte_rotacion_inventario('2026-01-01', '2026-03-31', 2)`, ejecutado como `auditor` (prueba 13):

| SKU | Stock prom. | Salidas | Valor salidas | Prom. diario | Días restantes | Clase | Índice |
|---|---|---|---|---|---|---|---|
| ELE-101 | 18.0 | 45 | 12 600.00 | 0.50 | 30 | Clase A (Alta Rotación) | 2.49 |
| ELE-102 | 12.0 | 28 | 1 820.00 | 0.31 | 13 | Clase B (Rotación Media) | 2.32 |
| ELE-105 | 35.0 | 3 | 75.00 | 0.03 | 1050 | Clase C (Baja Rotación) | 0.09 |

Todo coincide con la salida esperada del enunciado, incluido el stock promedio. El historial de prueba del primer trimestre se armó para eso: ELE-101 empieza con 31 unidades y recibe 30 el 1/3/2026, ELE-102 empieza con 25 y recibe 5, y ELE-105 empieza con 37. Los promedios se recalcularon por separado con Python (18.04, 12.04 y 34.99).

La única diferencia es que **ELE-105 da 1050 días y no 1166**. El ejemplo redondeó el promedio a 0.03 antes de dividir (35 / 0.03 = 1166); el valor exacto es 35 / (3/90) = 1050 (decisión D5).

**Bitácora.** El auditor es de solo lectura y no tiene `INSERT` sobre `bitacora_reporte`. El registro lo hace `fn_registrar_reporte`, una función `SECURITY DEFINER` que solo inserta una fila, tiene `search_path` fijo y solo pueden ejecutarla los roles de reportes. El usuario no se recibe como parámetro, porque se podría falsificar: se toma de la sesión (`current_setting('role')`, o `session_user` si no hubo `SET ROLE`), y la función solo acepta el nombre del Reporte 2. El auditor puede consultar la bitácora, pero no escribir en ella directamente.

## 3. Seguridad de los reportes

**RBAC.** Solo los roles autorizados pueden ejecutar cada reporte:

| Rol | Reporte 1 | Reporte 2 |
|---|---|---|
| `db_admin` | Sí (dueño) | Sí (dueño) |
| `inventory_manager` | Sí | Sí |
| `auditor` | `ERROR: permission denied for function sp_reporte_valoracion_reabastecimiento` | Sí |
| `operador_almacen` | `ERROR: permission denied for function sp_reporte_valoracion_reabastecimiento` (prueba 10) | No |

**RLS.** Las funciones son `SECURITY INVOKER`, así que leen las tablas con el RLS de quien las llama. El gestor de la Bodega Norte:

- con `p_almacen_id = NULL` en el Reporte 1, obtiene solo las 2 filas de su bodega y un valor de inventario de 316.50
- pidiendo el Almacén Central, obtiene 0 filas
- en el Reporte 2, solo ve ACC-301 y ACC-302, y la clase ABC se calcula sobre su bodega (ACC-301 pasa a Clase A)

No puede sacar información financiera de otra sucursal, que es justo lo que pide el enunciado.
