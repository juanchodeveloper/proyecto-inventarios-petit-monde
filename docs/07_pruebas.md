# Pruebas funcionales 1 a 15

Código: `sql/07_pruebas.sql`. Salida completa de la última corrida: `docs/salida_pruebas.txt`.

El script corre conectado como `postgres`, sobre la base recién cargada con los scripts 01 a 06, con psql o con el Query Tool de pgAdmin. Cada prueba sigue el mismo orden:

1. `SET ROLE` al usuario que le corresponde.
2. `RAISE NOTICE` con el número de prueba y `current_user`, **antes** de la llamada, como exige el enunciado.
3. La llamada o las consultas de la prueba.
4. `RESET ROLE`.

```sql
SET ROLE usr_gestor_norte;
DO $$ BEGIN RAISE NOTICE 'Prueba 9 (%): venta de 2 unidades de ACC-301 en el almacén 2', current_user; END $$;
BEGIN;
CALL sp_procesar_venta(2, ARRAY['ACC-301'], ARRAY[2]);
COMMIT;
```

`RAISE NOTICE` solo existe dentro de PL/pgSQL, por eso va en un bloque `DO`. El `SET ROLE` va antes del `BEGIN`, porque un `ROLLBACK` también desharía el cambio de rol. El `RESET ROLE` va una sola vez al final, así cada prueba termina en su consulta y en pgAdmin se ve su resultado al ejecutarla sola.

## Pruebas que deben fallar

En las pruebas 2, 3, 6, 10, 11, 14 y 15 el resultado esperado es un error del motor. La instrucción que debe fallar va dentro de un bloque `DO` con `EXCEPTION`, que imprime el mensaje original de PostgreSQL:

```sql
DO $$
BEGIN
    CREATE ROLE usr_intruso LOGIN;                           -- debe fallar
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR obtenido: %', SQLERRM;
END $$;
```

Sin ese bloque, el script solo funcionaba completo en psql, que muestra el error y sigue. pgAdmin ejecuta el archivo entero en una sola llamada (`cursor.execute`): ante el primer error se detiene y deshace lo anterior. Se comprobó con el mismo psycopg que trae pgAdmin: la versión anterior se detenía en la prueba 2 y dejaba la base sin tablas. La versión actual llega hasta la prueba 15 en psql y en pgAdmin, y se puede correr dos veces seguidas con el mismo resultado.

Cada bloque atrapa solo el error esperado (`insufficient_privilege` en las pruebas de permisos y `raise_exception` en las de negocio); si apareciera otro, se imprime como «ERROR inesperado». Y si la instrucción que debía fallar se ejecuta, el bloque imprime «Resultado inesperado: la operación se permitió.» En la prueba 14 se imprime además la primera línea del `CONTEXT`, porque el enunciado también espera `line 6 at RAISE`.

| Rol del enunciado | Usuario usado | Por qué |
|---|---|---|
| `db_admin` | `db_admin` | El rol de administración, con `CREATEROLE` y `BYPASSRLS` |
| `inventory_manager` | `usr_gestor_norte` | Miembro de `inventory_manager` asignado solo a la Bodega Norte (ID 2). Las pruebas 7 y 8 piden un gestor restringido a esa sucursal |
| `inventory_manager` (prueba 10) | `usr_cajero_norte` | Miembro de `operador_almacen` (decisión D3): el enunciado también dice que `inventory_manager` **sí** puede usar los reportes, así que la prueba 10 corre con el rol operativo de los cajeros |
| `auditor` | `auditor` | El rol de auditoría |

## Resultados

| # | Usuario | Llamada | Resultado obtenido | ¿Coincide? |
|---|---|---|---|---|
| 1 | `db_admin` | `CREATE ROLE`, `GRANT`, `CREATE TABLE`, `REVOKE`, consulta de los dos almacenes y los dos reportes | Todo se ejecuta. Ve los 2 almacenes (el RLS no lo limita) y los reportes de toda la empresa | Sí |
| 2 | `usr_gestor_norte` | `CREATE ROLE usr_intruso` y `ALTER TABLE producto ADD COLUMN` | `ERROR obtenido: permission denied to create role` y `ERROR obtenido: must be owner of table producto` | Sí |
| 3 | `db_admin` | Venta de ELE-101 ×2, ELE-105 ×1 y OFF-201 ×50 (hay 8) | `ERROR obtenido: Venta cancelada, no se guardó ningún cambio: Stock insuficiente de OFF-201 en el almacén 1: hay 8 unidades y se piden 50.` Tras el `ROLLBACK` el stock sigue en 15, 35 y 8, y hay 0 ventas, 0 detalles y 0 movimientos de venta | Sí |
| 4 | `db_admin` | `sp_reporte_valoracion_reabastecimiento(1, 10.0)` | 5 filas con el valor del inventario (4 140.00), stock promedio, unidades de salida, estado y presupuesto de reposición (3 595.00) | Sí |
| 5 | `db_admin` | Transferencia de 5 unidades de ELE-101, almacén 1 → 2 | `COMMIT`. Central baja de 15 a 10, Bodega Norte recibe 5 (fila nueva), y se registran un `SALIDA` y un `ENTRADA` con `transferencia_id = 1` | Sí |
| 6 | `db_admin` | Transferencia de 5000 unidades, almacén 1 → 2 | `ERROR obtenido: Transferencia cancelada, el inventario quedó intacto: Stock insuficiente de ELE-101 en el almacén 1: hay 10 unidades y se quieren trasladar 5000.` Tras el `ROLLBACK` siguen 10 y 5, y sigue habiendo una sola transferencia | Sí |
| 7 | `usr_gestor_norte` | `SELECT` de `inventario` sin `WHERE` | Solo 3 filas, todas del almacén 2 (ACC-301, ACC-302 y el ELE-101 recibido en la prueba 5) | Sí |
| 8 | `usr_gestor_norte` | `SELECT ... WHERE almacen_id = 1` y `UPDATE ... WHERE almacen_id = 1` | `0 filas` y `UPDATE 0` (dentro de una transacción que se revierte). El stock del Almacén Central no cambió | Sí |
| 9 | `usr_gestor_norte` | Venta de 2 unidades de ACC-301 en el almacén 2 | `COMMIT`. Venta 1 registrada, ACC-301 baja de 45 a 43 y se registra el movimiento `SALIDA` con `venta_id = 1` | Sí |
| 10 | `usr_cajero_norte` | `sp_reporte_valoracion_reabastecimiento(1, 10.0)` | `ERROR obtenido: permission denied for function sp_reporte_valoracion_reabastecimiento` | Sí |
| 11 | `auditor` | `INSERT INTO producto` | `ERROR obtenido: permission denied for table producto` | Sí (la tabla se llama `producto`, en singular) |
| 12 | `auditor` | Resumen y últimos movimientos | Ve los movimientos de las dos sucursales, incluidos los de las pruebas 5 y 9 | Sí |
| 13 | `auditor` | `sp_reporte_rotacion_inventario('2026-01-01', '2026-03-31', 2)` | ELE-101: 18.0, 45, 0.50, 30, Clase A. ELE-102: 12.0, 28, 0.31, 13, Clase B. ELE-105: 35.0, 3, 0.03, 1050, Clase C. Índice de rotación: 2.49, 2.32 y 0.09 | Sí (1050 días en vez de 1166, decisión D5) |
| 14 | `auditor` | `sp_reporte_rotacion_inventario('2026-05-01', '2026-01-01', NULL)` | `ERROR obtenido: La fecha de inicio (2026-05-01) no puede ser posterior a la fecha fin (2026-01-01). Operación cancelada.` y `CONTEXT: PL/pgSQL function sp_reporte_rotacion_inventario(date,date,integer) line 6 at RAISE` | Sí, texto exacto |
| 15 | `auditor` | `CALL sp_procesar_venta(...)` y `CALL sp_transferir_inventario(...)` | `ERROR obtenido: permission denied for procedure sp_procesar_venta` y `ERROR obtenido: permission denied for procedure sp_transferir_inventario` | Sí |

## Observaciones

- **Orden de las pruebas.** Cada prueba usa el estado que dejó la anterior. Por ejemplo, la prueba 7 muestra el ELE-101 que llegó a la Bodega Norte en la prueba 5. Por eso el script se corre completo y en orden, sobre datos recién cargados.
- **Prueba 1 sin rastro.** El usuario y la tabla que crea el administrador se eliminan al final de la misma prueba.
