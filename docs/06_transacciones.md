# Fase 5: gestión de transacciones

Código: `sql/06_transacciones.sql`. Pruebas: `sql/verificar_fase5.sql`.

Las dos rutinas son `PROCEDURE` y se llaman con `CALL` dentro de un bloque `BEGIN ... COMMIT`, igual que en las pruebas del enunciado. No hacen `COMMIT` por su cuenta. La transacción la abre y la cierra quien llama, y la rutina se encarga de que nada quede a medias.

| Concepto del enunciado | Cómo se implementa en PostgreSQL |
|---|---|
| Bloque ACID con `BEGIN`, `COMMIT` y `ROLLBACK` | `BEGIN; CALL ...; COMMIT;` y `ROLLBACK;` cuando la rutina falla |
| `TRY...CATCH` | Bloque `BEGIN ... EXCEPTION WHEN OTHERS ... END` alrededor de todos los pasos |
| Reversión automática | Al entrar al `EXCEPTION`, PostgreSQL deshace todo lo hecho dentro del bloque. La rutina vuelve a lanzar el error, así que la transacción de quien llamó queda cancelada y solo puede terminar en `ROLLBACK` |
| Validación procedural | Ciclo `FOR ... LOOP` con `IF` y `RAISE EXCEPTION` antes de modificar datos |
| RLS en la operación | Las rutinas son `SECURITY INVOKER`: leen y escriben con los permisos y el RLS de quien las llama |

Cada rutina valida primero los parámetros, antes de tocar cualquier dato. Por eso esos errores no llevan el prefijo de cancelación.

## 1. Rutina 1: `sp_procesar_venta(p_almacen_id, p_skus, p_cantidades)`

El pedido llega como dos arreglos del mismo tamaño: los SKU y las cantidades. Ejemplo:

```sql
BEGIN;
CALL sp_procesar_venta(2, ARRAY['ACC-301', 'ACC-302'], ARRAY[2, 1]);
COMMIT;
```

| Paso del enunciado | Implementación |
|---|---|
| 1. Validación previa | Ciclo por cada producto: `SELECT ... FOR UPDATE` de su fila en `inventario` y comparación con la cantidad pedida. `FOR UPDATE` bloquea la fila hasta el final de la transacción, así otra venta no puede gastar esas mismas unidades. Las filas se recorren por `producto_id` para que dos ventas simultáneas las bloqueen siempre en el mismo orden |
| 2. Cabecera | `INSERT INTO venta`. La fecha y el usuario se llenan por defecto con `now()` y `current_user` |
| 3. Detalle | `INSERT INTO venta_detalle` con el precio de venta vigente de cada producto |
| 4. Descuento de existencias | Un `UPDATE` de `inventario`. Si no se actualizan todas las filas esperadas, la venta se cancela |
| 5. Auditoría | Un movimiento `SALIDA` por producto, con el `venta_id` de la venta |

Validaciones de parámetros: datos obligatorios, arreglos del mismo tamaño, cantidades mayores que cero y productos no repetidos.

**Demostración del ROLLBACK.** Un pedido de 3 productos al Almacén Central donde el tercero no alcanza:

```
CALL sp_procesar_venta(1, ARRAY['ELE-101', 'ELE-105', 'OFF-201'], ARRAY[2, 1, 50]);
ERROR:  Venta cancelada, no se guardó ningún cambio: Stock insuficiente de OFF-201 en el almacén 1: hay 8 unidades y se piden 50.
```

Después del `ROLLBACK`, la tabla `venta` tiene las mismas filas que antes y el stock de los tres productos no cambió (15, 35 y 8). En este caso la validación detecta el problema antes de escribir nada. La transacción protege el otro caso: que un paso falle después de las primeras escrituras, por ejemplo si otra venta gastó el stock entre la revisión y el descuento.

## 2. Rutina 2: `sp_transferir_inventario(p_origen, p_destino, p_sku, p_cantidad)`

```sql
BEGIN;
CALL sp_transferir_inventario(1, 2, 'ELE-101', 5);
COMMIT;
```

| Paso del enunciado | Implementación |
|---|---|
| 1. Validación de origen | Se bloquean con `FOR UPDATE` las filas del producto en los dos almacenes, siempre en orden de ID para que dos traslados opuestos no se queden esperando uno al otro. Si el origen no tiene la cantidad pedida, se lanza la excepción |
| 2. Registro | `INSERT INTO transferencia` con origen, destino, producto y cantidad. La fecha y el usuario se llenan por defecto |
| 3. Salida en origen | `UPDATE` que resta las unidades |
| 4. Entrada en destino | `INSERT ... ON CONFLICT DO UPDATE`: si el producto ya existe en el destino, suma las unidades; si no existe, crea la fila |
| 5. Doble movimiento | Un `SALIDA` en el origen y un `ENTRADA` en el destino, los dos con el mismo `transferencia_id` |

Validaciones de parámetros: datos obligatorios, cantidad mayor que cero, almacenes distintos, producto existente y almacén destino existente.

**Resultados verificados:**

| Caso | Resultado |
|---|---|
| `db_admin` traslada 5 unidades de ELE-101 del almacén 1 al 2. ELE-101 no existía en Bodega Norte | `COMMIT`. Central queda con 10, Bodega Norte con 5 (fila nueva, con el mínimo y el óptimo del origen), y hay dos movimientos con `transferencia_id = 1` |
| `db_admin` intenta trasladar 5000 unidades | `ERROR: Transferencia cancelada, el inventario quedó intacto: Stock insuficiente de ELE-101 en el almacén 1: hay 10 unidades y se quieren trasladar 5000.` Tras el `ROLLBACK` siguen 10 y 5 |
| `usr_gestor_regional` (almacenes 1 y 2) traslada 2 unidades de vuelta | `COMMIT`. Como la fila ya existía en el destino, solo se suman las unidades |

## 3. El conflicto de RLS en las transferencias

El enunciado advierte que una transferencia toca dos almacenes. Si el usuario solo tiene permiso sobre uno, el RLS genera un conflicto. Aquí la política `pol_transferencia_registrar` exige que el usuario tenga asignados **los dos** almacenes para poder registrar la transferencia.

El gestor de Bodega Norte solo tiene el almacén 2. Si intenta enviar mercancía al Almacén Central:

```
CALL sp_transferir_inventario(2, 1, 'ACC-301', 3);
ERROR:  Transferencia cancelada, el inventario quedó intacto: new row violates row-level security policy for table "transferencia"
```

El origen sí era suyo y tenía stock suficiente, pero el motor rechazó el registro y el stock de ACC-301 no cambió. El gestor regional, que tiene los dos almacenes, sí puede hacer la operación.

La venta también respeta el RLS. Si el gestor de Bodega Norte intenta vender desde el Almacén Central, la fila del inventario le queda oculta y la rutina responde: `El producto ELE-101 no está registrado en el almacén 1 o no tiene acceso a ese almacén.`

## 4. Permisos de ejecución (RBAC)

| Rol | `sp_procesar_venta` | `sp_transferir_inventario` |
|---|---|---|
| `db_admin` | Sí (dueño) | Sí (dueño) |
| `inventory_manager` | Sí | Sí |
| `operador_almacen` (cajero) | Sí | `ERROR: permission denied for procedure sp_transferir_inventario` |
| `auditor` | `ERROR: permission denied for procedure sp_procesar_venta` | `ERROR: permission denied for procedure sp_transferir_inventario` |

Las dos rutinas tienen el `EXECUTE` revocado a `PUBLIC`, así que ningún otro usuario puede llamarlas.

## 5. Cuadre final

Después de todas las pruebas, la suma de movimientos (`ENTRADA` menos `SALIDA`) de cada producto en cada almacén coincide con su `cantidad` en `inventario`: la consulta de diferencias devuelve 0 filas. El Reporte 2 sigue dando los mismos valores del enunciado, porque las transferencias no cuentan como salidas y no cambian el stock total de la empresa.

Una transferencia fallida no deja filas, pero sí gasta un número de la secuencia. Por eso la transferencia del gestor regional quedó con el ID 3 y no con el 2. Es el comportamiento normal de PostgreSQL: los valores de una secuencia no se devuelven con el `ROLLBACK`.
