# Fase 3: seguridad a nivel de fila (RLS)

Código: `sql/04_rls.sql`. Pruebas: `sql/verificar_fase3.sql`.

## 1. Arquitectura

El filtro se basa en el usuario de la sesión (`current_user`) y en una tabla de asignación:

```
usuario_almacen (usuario, almacen_id)
  usr_gestor_central  -> 1 (Almacén Central)
  usr_gestor_norte    -> 2 (Bodega Norte)
  usr_gestor_regional -> 1 y 2 (los dos almacenes)
  usr_cajero_norte    -> 2 (Bodega Norte)
```

La regla vive en una función de seguridad, `fn_almacen_autorizado(almacen_id)`, que devuelve `TRUE` si el almacén está asignado al usuario de la sesión. El enunciado pide «desarrollar funciones y políticas de seguridad integradas», y en SQL Server el filtro también se escribe como una función predicado que usa la política:

```sql
CREATE FUNCTION fn_almacen_autorizado(p_almacen_id INT) RETURNS BOOLEAN
LANGUAGE sql STABLE
AS $$
    SELECT EXISTS (SELECT 1 FROM usuario_almacen ua
                   WHERE ua.usuario = current_user AND ua.almacen_id = p_almacen_id);
$$;
```

Es `SECURITY INVOKER`, el valor por defecto, para que `current_user` sea quien consulta y no el dueño de la función. Las tablas operativas tienen RLS activado y una política que la llama, por ejemplo `USING (fn_almacen_autorizado(almacen_id))`.

PostgreSQL agrega esa condición por su cuenta a cada consulta del usuario, así que la aplicación sigue ejecutando el mismo `SELECT * FROM inventario` y recibe solo sus filas. Es lo que pide el enunciado: filtrar «sin alterar el código de la aplicación cliente». `CREATE SECURITY POLICY`, que menciona el enunciado, es la sintaxis de SQL Server; en PostgreSQL lo mismo se hace con `ENABLE ROW LEVEL SECURITY` y `CREATE POLICY`.

| Rol | Qué filas ve | Cómo |
|---|---|---|
| `db_admin` | Todas | Atributo `BYPASSRLS` (bypass autorizado, como dice la prueba 1) |
| `auditor` | Todas, solo lectura | Política `FOR SELECT ... USING (true)`; RBAC no le da permisos de escritura |
| `inventory_manager` | Las de sus almacenes | Política por sucursal |
| `operador_almacen` | Las de sus almacenes | Política por sucursal |

## 2. Tablas y políticas

| Tabla | Política operativa | Detalle |
|---|---|---|
| `inventario` | por `almacen_id` | `USING` y `WITH CHECK` |
| `movimiento_inventario` | por `almacen_id` | Además, un movimiento solo puede apuntar a una venta o transferencia de su mismo almacén, porque las llaves foráneas no pasan por el RLS. El cajero tiene su propia política y no puede referir transferencias |
| `venta` | por `almacen_id` | igual |
| `orden_compra` | por `almacen_id` | solo `inventory_manager` |
| `venta_detalle` | si su venta es visible | `EXISTS` sobre `venta`, que a su vez pasa por su RLS |
| `orden_compra_detalle` | si su orden es visible | `EXISTS` sobre `orden_compra` |

El auditor tiene políticas de lectura sobre `inventario`, `movimiento_inventario`, `venta`, `venta_detalle` y `transferencia`; no lee órdenes de compra.
| `transferencia` | ver: origen **o** destino propio; registrar: origen **y** destino propios | dos políticas separadas |
| `usuario_almacen` | cada usuario ve solo su fila | `usuario = current_user` |

Los catálogos (`producto`, `categoria`, `proveedor`, `almacen`) no tienen RLS: son los mismos para toda la empresa.

- **`USING`** decide qué filas existen para el usuario al leer, actualizar o borrar. Si la fila no cumple, simplemente no aparece y no se produce error.
- **`WITH CHECK`** decide qué filas puede insertar o dejar después de un `UPDATE`. Si no cumple, PostgreSQL rechaza la operación con `new row violates row-level security policy`.
- **La columna `usuario` no se puede falsificar.** En ventas, movimientos y transferencias, el `WITH CHECK` también exige `usuario = current_user`. Sin esa condición, un gestor podría registrar un movimiento a nombre de otra persona y ensuciar la bitácora que revisa el auditor.
- **`FORCE ROW LEVEL SECURITY`** hace que el RLS aplique también al dueño de la tabla. El administrador sigue libre por `BYPASSRLS`, que es un permiso explícito y no depende de quién sea el dueño.

### El caso de las transferencias

El enunciado señala que una transferencia «involucra dos almacenes distintos» y que la base «evaluará si la sesión tiene visibilidad tanto del origen como del destino». Por eso hay dos políticas:

- **Ver:** el gestor de la Bodega Norte ve las transferencias que salen de su bodega o llegan a ella.
- **Registrar:** solo puede crear una transferencia si tiene asignados los dos almacenes. Además, sumar stock en el destino choca con la política de `inventario`, así que la operación falla completa.

En la práctica, un gestor de una sola sucursal no puede mover mercancía a otra. Esa operación queda para `db_admin` o para un gestor con ambos almacenes asignados, como `usr_gestor_regional`. La prueba 5 del enunciado dice justamente «el administrador (o gestor autorizado)».

## 3. Prueba de funcionamiento

`sql/verificar_fase3.sql` se ejecutó en PostgreSQL 18.4. La misma consulta sobre `inventario`, con cuatro usuarios:

```sql
SELECT almacen_id, count(*) AS productos, sum(cantidad) AS unidades
FROM inventario GROUP BY almacen_id;
```

| Usuario | Almacén Central | Bodega Norte |
|---|---|---|
| `db_admin` | 5 productos, 62 unidades | 2 productos, 53 unidades |
| `auditor` | 5 productos, 62 unidades | 2 productos, 53 unidades |
| `usr_gestor_central` | 5 productos, 62 unidades | (no aparece) |
| `usr_gestor_norte` | (no aparece) | 2 productos, 53 unidades |

Antes se usaba la vista valorizada, pero el auditor ya no la ve porque muestra costos (ver Fase 2).

Movimientos visibles: el auditor ve 151 del Central y 125 de la Norte (276 en total); el gestor y el cajero de la Norte ven solo los 125 de su bodega.

El gestor de la Bodega Norte intentando tocar el Almacén Central:

| Acción | Resultado |
|---|---|
| `SELECT * FROM inventario WHERE almacen_id = 1` | 0 filas (resultado esperado de la prueba 8) |
| `UPDATE inventario SET cantidad = 999 WHERE almacen_id = 1` | `UPDATE 0`: no modifica nada |
| `INSERT` de un movimiento en el almacén 1 | `ERROR: new row violates row-level security policy for table "movimiento_inventario"` |
| `INSERT` de una transferencia de la Norte al Central | `ERROR: new row violates row-level security policy for table "transferencia"` |
| `INSERT` de un movimiento propio firmado como `usr_gestor_central` | `ERROR: new row violates row-level security policy for table "movimiento_inventario"` |

Otros casos comprobados:

- `usr_gestor_regional`, con los dos almacenes, sí puede registrar una transferencia del Central a la Norte.
- `usr_cajero_norte` puede leer el SKU, el nombre y el precio de los productos, pero `SELECT costo_unitario FROM producto` da `ERROR: permission denied for table producto`.

Después de esos intentos, `db_admin` confirma que las existencias del Almacén Central siguen iguales. La vista respeta el RLS porque se creó con `security_invoker = true`; sin esa opción, se ejecutaría con los permisos de su dueño y mostraría todo.
