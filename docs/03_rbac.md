# Fase 2: control de acceso basado en roles (RBAC)

Código: `sql/03_rbac.sql`. Pruebas: `sql/verificar_fase2.sql`. Matriz: `sql/matriz_rbac.sql`.

## 1. Roles

El enunciado pide como mínimo `db_admin`, `inventory_manager` y `auditor`. Se agregó `operador_almacen` por la decisión D3: la prueba 10 necesita un «rol operativo sin permisos gerenciales» que no pueda ejecutar el Reporte 1, y el enunciado dice en otra parte que `inventory_manager` sí debe poder hacerlo. El propio enunciado menciona a los «cajeros/ventas» y al «empleado operativo», que corresponden a este rol.

| Rol | Tipo | Para qué existe |
|---|---|---|
| `db_admin` | grupo (`NOLOGIN`, `CREATEROLE`, `BYPASSRLS`) | Administrador general: dueño del esquema y de las tablas, crea usuarios y no queda limitado por RLS |
| `inventory_manager` | grupo | Gestor de inventario: lee, inserta y actualiza productos y stock; vende, transfiere y ve reportes de su sucursal |
| `auditor` | grupo | Fiscalización: solo lectura sobre movimientos, ventas, existencias y reportes |
| `operador_almacen` | grupo | Cajero: registra ventas en su sucursal; no ve costos ni reportes |
| `usr_admin` | usuario (`LOGIN`) | Miembro de `db_admin`; hace `SET ROLE db_admin` para administrar |
| `usr_gestor_central` | usuario (`LOGIN`) | Miembro de `inventory_manager`, asignado al Almacén Central |
| `usr_gestor_norte` | usuario (`LOGIN`) | Miembro de `inventory_manager`, asignado a la Bodega Norte |
| `usr_gestor_regional` | usuario (`LOGIN`) | Miembro de `inventory_manager`, asignado a los dos almacenes (es el «gestor autorizado» de la prueba 5) |
| `usr_cajero_norte` | usuario (`LOGIN`) | Miembro de `operador_almacen`, asignado a la Bodega Norte |

Los permisos se dan a los roles de grupo y los usuarios los heredan. Para agregar un empleado basta con `CREATE ROLE ... LOGIN IN ROLE inventory_manager`, sin repetir ningún `GRANT`.

Desde PostgreSQL 16, `CREATEROLE` solo permite administrar los roles sobre los que se tiene `ADMIN OPTION`. Por eso el script le da a `db_admin` esa opción sobre los demás roles (`WITH ADMIN TRUE, INHERIT FALSE, SET FALSE`): puede agregar o quitar miembros y modificarlos, pero no hereda sus permisos.

`CREATEROLE` y `BYPASSRLS` son atributos que PostgreSQL **no hereda** por pertenecer a un rol: hay que hacer `SET ROLE db_admin` para usarlos (documentación de PostgreSQL 18, *Role Membership*). Por eso las pruebas del administrador cambian a ese rol directamente.

## 2. Denegar por defecto

PostgreSQL otorga a `PUBLIC` (cualquier usuario) el permiso de conectarse a una base nueva y de ejecutar toda función o procedimiento que se cree. El script revoca todo eso antes de dar permisos:

```sql
REVOKE ALL ON DATABASE petit_monde FROM PUBLIC;
REVOKE ALL ON SCHEMA inventario FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA inventario FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES IN SCHEMA inventario FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON ROUTINES FROM PUBLIC;
```

La última línea aplica también a los reportes y rutinas que se crean después. Un usuario sin rol asignado recibe `permission denied for schema inventario` en cualquier consulta.

## 3. Matriz de permisos sobre tablas y vistas

La matriz se generó consultando el catálogo de PostgreSQL con `has_table_privilege` y `has_column_privilege` (`sql/matriz_rbac.sql`). Refleja lo que está aplicado en la base, no lo que se pretendía aplicar.

S = SELECT, I = INSERT, U = UPDATE, D = DELETE, U(cantidad) = UPDATE solo de la columna `cantidad`, S(sin costos) = SELECT de todas las columnas menos `costo_unitario`, — = sin acceso.

| Objeto | Tipo | `db_admin` | `inventory_manager` | `auditor` | `operador_almacen` |
|---|---|---|---|---|---|
| `almacen` | tabla | S, I, U, D | S | S | S |
| `categoria` | tabla | S, I, U, D | S | S | S |
| `inventario` | tabla | S, I, U, D | S, I, U | S | S, U(cantidad) |
| `movimiento_inventario` | tabla | S, I, U, D | S, I | S | S, I |
| `orden_compra` | tabla | S, I, U, D | S | — | — |
| `orden_compra_detalle` | tabla | S, I, U, D | S | — | — |
| `producto` | tabla | S, I, U, D | S, I, U | S(sin costos) | S(sin costos) |
| `proveedor` | tabla | S, I, U, D | S | — | — |
| `subcategoria` | tabla | S, I, U, D | S | S | S |
| `transferencia` | tabla | S, I, U, D | S, I | S | — |
| `usuario_almacen` | tabla | S, I, U, D | S | — | S |
| `venta` | tabla | S, I, U, D | S, I | S | S, I |
| `venta_detalle` | tabla | S, I, U, D | S, I | S | S, I |
| `v_inventario_valorizado` | vista | S, I, U, D | S | — | — |

En la vista, los permisos de `db_admin` son los del dueño; como tiene `JOIN`, no se puede modificar a través de ella.

Decisiones detrás de la matriz:

- **Nadie fuera de `db_admin` puede borrar.** Las ventas, transferencias y movimientos son historia: se registran y no se modifican. Si hay un error, se corrige con un movimiento nuevo, lo que mantiene la trazabilidad que pide el caso.
- **`inventory_manager` lee, inserta y actualiza productos y stock**, que es exactamente lo que pide el enunciado. Las órdenes de compra solo las consulta, porque el Reporte 1 necesita las unidades pendientes y nada más.
- **`operador_almacen` solo puede cambiar la columna `cantidad`** del stock (permiso a nivel de columna). Puede descontar existencias al vender, pero no tocar el mínimo, el óptimo ni la ubicación.
- **`auditor` solo lee lo que usa el Reporte 2 y el historial de movimientos.** La Fase 2 lo define con «permisos estrictos de solo lectura sobre reportes y movimientos». No ve costos, proveedores ni órdenes de compra: el Reporte 1 se le niega justamente porque maneja costos, así que tampoco tiene la vista valorizada ni `costo_unitario`.
- **`operador_almacen` tampoco ve costos**: no tiene acceso a la vista de valorización ni a los proveedores, y en `producto` puede leer todas las columnas menos `costo_unitario`.
- **`usuario_almacen`** solo la leen los roles que tienen RLS por sucursal, y cada usuario ve únicamente su propia fila (ver Fase 3).
- **El cajero tiene permisos directos sobre ventas y stock.** Las rutinas se ejecutan con los permisos de quien las llama (`SECURITY INVOKER`), para que el RLS limite la operación a su sucursal. El enunciado prohíbe las inserciones directas solo al auditor y a usuarios genéricos, no a los roles operativos.
- **La vista `v_inventario_valorizado` usa `security_invoker = true`**: se consulta con los permisos y las políticas RLS de quien la usa. Sin esa opción, una vista se ejecuta con los permisos de su dueño y se saltaría el RLS.

## 4. Permisos sobre la base y el esquema

| Permiso | `db_admin` | `inventory_manager` | `auditor` | `operador_almacen` |
|---|---|---|---|---|
| `CONNECT` a `petit_monde` | Sí | Sí | Sí | Sí |
| `TEMPORARY` (tablas temporales) | Sí | Sí | Sí | No |
| Esquema `inventario` | Dueño | `USAGE` | `USAGE` | `USAGE` |
| Crear tablas en el esquema | Sí | No | No | No |
| Crear roles | Sí (`CREATEROLE`) | No | No | No |

`TEMPORARY` se da solo a quienes ejecutan reportes, porque los procedimientos de la Fase 4 usan tablas temporales.

## 5. Permisos sobre funciones y procedimientos

Tabla leída del catálogo con `has_function_privilege`, con todas las rutinas ya creadas. Ninguna se puede ejecutar desde `PUBLIC`.

| Rutina | `db_admin` | `inventory_manager` | `auditor` | `operador_almacen` |
|---|---|---|---|---|
| `sp_reporte_valoracion_reabastecimiento` | Sí | Sí | No | No |
| `sp_reporte_rotacion_inventario` | Sí | Sí | Sí | No |
| `sp_procesar_venta` (Rutina 1) | Sí | Sí | No | Sí |
| `sp_transferir_inventario` (Rutina 2) | Sí | Sí | No | No |
| `fn_registrar_reporte` (bitácora de reportes) | Sí | Sí | Sí | No |
| `fn_almacen_autorizado` (predicado del RLS) | Sí | Sí | No | Sí |

Los permisos de los reportes y las rutinas salen de las secciones de seguridad de cada uno en el enunciado. `fn_almacen_autorizado` la ejecutan los roles que tienen políticas por sucursal, porque PostgreSQL evalúa la política con los permisos de quien hace la consulta.

## 6. Comprobación

`sql/verificar_fase2.sql` se ejecutó en PostgreSQL 18.4. Resultados:

| Rol | Acción | Resultado |
|---|---|---|
| `db_admin` | `CREATE TABLE`, `GRANT`, `REVOKE`, `DROP TABLE`, `CREATE ROLE` | Todo permitido |
| `inventory_manager` | `CREATE ROLE` | `ERROR: permission denied to create role` (resultado esperado de la prueba 2) |
| `inventory_manager` | `CREATE TABLE` en el esquema | `ERROR: permission denied for schema inventario` |
| `inventory_manager` | `DROP TABLE producto` | `ERROR: must be owner of table producto` |
| `inventory_manager` | `DELETE` en movimientos | `ERROR: permission denied for table movimiento_inventario` |
| `inventory_manager` | `UPDATE` e `INSERT` en `producto` | Permitido |
| `auditor` | Consultar movimientos y `sku`, `nombre`, `precio_venta` de `producto` | Permitido (276 movimientos) |
| `auditor` | Consultar `costo_unitario` o la vista valorizada | `ERROR: permission denied for table producto` y `ERROR: permission denied for view v_inventario_valorizado` |
| `auditor` | `INSERT` en `producto` | `ERROR: permission denied for table producto` (resultado esperado de la prueba 11) |
| `operador_almacen` | Consultar la vista de valorización | `ERROR: permission denied for view v_inventario_valorizado` |
| `operador_almacen` | Cambiar `stock_minimo` | `ERROR: permission denied for table inventario` |
| Usuario sin rol | Cualquier consulta | `ERROR: permission denied for schema inventario` |
