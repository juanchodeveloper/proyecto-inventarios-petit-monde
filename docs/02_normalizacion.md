# Fase 1: diagnóstico y normalización

Este documento es la base de la sección de normalización del informe. El código está en `sql/01_esquema.sql` y `sql/02_datos.sql`, y la comprobación en `sql/verificar_fase1.sql`.

## 1. Tabla original

El Anexo 1 tiene 21 columnas en una sola tabla. Cada fila mezcla cuatro cosas distintas: el producto, el lugar donde está guardado, el proveedor y el último movimiento. La clave natural de cada fila es **(SKU, almacén)**, porque el mismo producto podría estar en más de un almacén. `ID Registro` es un número sin significado propio.

## 2. Auditoría de anomalías

| Tipo | Ejemplo tomado del anexo | Consecuencia |
|---|---|---|
| Actualización | El teléfono `+506 8888-1111` de Tech Supplies Co. aparece en las filas 1001 y 1002 | Si cambia, hay que editar cada fila. Si se olvida una, el proveedor queda con dos teléfonos distintos |
| Actualización | «Almacén Central» y «Cartago, Costa Rica» se repiten en cuatro filas | Un cambio de dirección exige tocar las cuatro filas |
| Inserción | No hay forma de registrar un proveedor nuevo sin productos | Habría que inventar una fila de producto o dejar columnas vacías |
| Inserción | Lo mismo con un almacén nuevo que todavía está vacío | La estructura obliga a crear stock ficticio |
| Borrado | Si se eliminan ACC-301 y ACC-302 | Se pierde todo lo que se sabía de Importadora Global y de la Bodega Norte |
| Borrado | Si se eliminan OFF-201 y OFF-202 | Desaparecen Muebles & Confort y la categoría Muebles |
| Inconsistencia | `Valor Total Stock` y `Estado Stock` se guardan aparte de la cantidad | Si se actualiza la cantidad y no esos campos, la tabla se contradice a sí misma |

## 3. Dependencias funcionales

Con la clave (SKU, Almacén):

- `SKU → Producto, Subcategoría, Costo, Precio, Proveedor`
- `(Categoría, Subcategoría) → (nada más)`. La subcategoría **no** determina la categoría: «Periféricos» está en Electrónica (ELE-102) y en Accesorios (ACC-301).
- `SKU → Categoría` (a través de la subcategoría del producto)
- `Almacén → Ubicación`
- `Proveedor → Contacto, Teléfono, País proveedor`
- `(SKU, Almacén) → Pasillo, Estante, Cantidad, Stock mínimo`
- `(SKU, Almacén) → Fecha y cantidad de la última entrada`: es un dato del historial, no del producto
- `Cantidad, Costo → Valor total stock` y `Cantidad, Stock mínimo → Estado stock`: son valores calculados

## 4. Paso a paso

### Primera forma normal (1FN)

Cada columna debe tener un solo valor atómico.

- `Ubicación` («Cartago, Costa Rica») se separa en `ciudad` y `pais`.
- Los montos dejan de ser texto con `$` y pasan a `NUMERIC(12,2)`. El signo se agrega solo al mostrar, como indica el enunciado.

### Segunda forma normal (2FN)

No puede haber atributos que dependan solo de una parte de la clave (SKU, Almacén).

- Los datos que dependen solo del SKU pasan a `producto`.
- Los que dependen solo del almacén pasan a `almacen`.
- En la tabla `inventario` quedan solo los que dependen de los dos: pasillo, estante, cantidad, stock mínimo y stock óptimo.

### Tercera forma normal (3FN)

No puede haber dependencias transitivas entre atributos que no son clave.

- `Proveedor → Contacto, Teléfono, País` pasa a la tabla `proveedor`. El producto solo guarda `proveedor_id`.
- La categoría se obtiene a través de la subcategoría, así que pasa a `categoria` y `subcategoria`, con `producto → subcategoria → categoria`.
- `Valor total stock` y `Estado stock` se eliminan porque se calculan con los otros campos.
- `Fecha/Cantidad última entrada` se elimina de la fila y se obtiene de `movimiento_inventario` (la entrada más reciente).

### Forma normal de Boyce-Codd (FNBC)

En cada tabla, todo determinante debe ser clave candidata. Se revisó tabla por tabla:

| Tabla | Claves candidatas | Determinantes | ¿FNBC? |
|---|---|---|---|
| categoria | `categoria_id`, `nombre` | los mismos | Sí |
| subcategoria | `subcategoria_id`, `(categoria_id, nombre)` | los mismos | Sí |
| proveedor | `proveedor_id`, `nombre` | los mismos | Sí |
| almacen | `almacen_id`, `nombre` | los mismos | Sí |
| producto | `producto_id`, `sku` | los mismos | Sí |
| inventario | `(producto_id, almacen_id)` | el mismo | Sí |
| orden_compra / detalle | `orden_compra_id` / `(orden_compra_id, producto_id)` | los mismos | Sí |
| venta / venta_detalle | `venta_id` / `(venta_id, producto_id)` | los mismos | Sí |
| transferencia | `transferencia_id` | el mismo | Sí |
| movimiento_inventario | `movimiento_id` | el mismo | Sí |
| usuario_almacen (Fase 3) | `(usuario, almacen_id)` | el mismo: la tabla es toda clave | Sí |
| bitacora_reporte (Fase 4) | `bitacora_id` | el mismo | Sí |

La subcategoría es el único caso delicado. Si se hubiera usado solo el nombre como clave, «Periféricos» chocaría entre dos categorías. Por eso la restricción `UNIQUE` es `(categoria_id, nombre)`.

## 5. Tablas que se agregan para el resto del proyecto

El anexo solo describe el estado actual del inventario. El enunciado pide además ventas, transferencias, movimientos y la proyección de compras, así que se agregan:

- `venta` y `venta_detalle` para la Rutina 1. El total no se guarda porque se calcula con el detalle. `precio_unitario` sí se guarda, porque es el precio cobrado en ese momento y el del producto puede cambiar después.
- `transferencia` para la Rutina 2, con un `CHECK` que impide que el origen y el destino sean el mismo almacén.
- `movimiento_inventario` como bitácora de entradas y salidas. Puede apuntar a una venta o a una transferencia, nunca a las dos.
- `orden_compra` y `orden_compra_detalle` para obtener las «unidades pendientes» del Reporte 1 (decisión D4).
- `stock_optimo` en `inventario`, para calcular la cantidad a pedir (decisión D4).

## 6. Restricciones y tipos

| Decisión | Motivo |
|---|---|
| PK `INT GENERATED ALWAYS AS IDENTITY` | Claves numéricas autogeneradas; los parámetros del enunciado son `INT` |
| `movimiento_id BIGINT` | Es la tabla que más crece (de 15 000 a 20 000 transacciones diarias según la Fase 6) |
| `NUMERIC(12,2)` en montos | Exactitud decimal; sin errores de redondeo como los de `FLOAT` |
| `TIMESTAMPTZ` en fechas de eventos | Guarda el momento exacto con zona horaria |
| `VARCHAR(n)` en textos | Límite explícito. PostgreSQL rechaza el dato si se pasa del límite, nunca lo trunca |
| `CHECK (cantidad >= 0)` | No se puede vender ni transferir más de lo que hay |
| `CHECK (stock_optimo >= stock_minimo)` | El óptimo no puede quedar por debajo del mínimo |
| `CHECK (precio_venta >= costo_unitario)` | Evita vender por debajo del costo por error de digitación |
| `CHECK` en `sku` y `telefono` | Formato válido (ej. `ELE-101`, `+506 8888-1111`) |
| `CHECK` de lista en `tipo` y `estado` | Solo valores permitidos (`ENTRADA`/`SALIDA`, `PENDIENTE`/`RECIBIDA`/`ANULADA`) |
| `ON DELETE RESTRICT` en catálogos | No se puede borrar un proveedor, almacén o producto que tenga datos asociados |
| `ON DELETE CASCADE` en detalles | Si se borra una venta u orden, se borra su detalle |
| Índices en todas las FK y en `(producto_id, fecha)` y `(almacen_id, fecha)` | PostgreSQL no indexa las FK solo; los reportes filtran por esas columnas |

## 7. Diagrama entidad-relación

```mermaid
erDiagram
    categoria ||--o{ subcategoria : agrupa
    subcategoria ||--o{ producto : clasifica
    proveedor ||--o{ producto : suministra
    producto ||--o{ inventario : "se guarda en"
    almacen ||--o{ inventario : contiene
    proveedor ||--o{ orden_compra : recibe
    almacen ||--o{ orden_compra : "destino de"
    orden_compra ||--|{ orden_compra_detalle : incluye
    producto ||--o{ orden_compra_detalle : "se pide en"
    almacen ||--o{ venta : registra
    venta ||--|{ venta_detalle : incluye
    producto ||--o{ venta_detalle : "se vende en"
    almacen ||--o{ transferencia : "origen/destino"
    producto ||--o{ transferencia : "se traslada"
    producto ||--o{ movimiento_inventario : registra
    almacen ||--o{ movimiento_inventario : registra
    venta |o--o{ movimiento_inventario : genera
    transferencia |o--o{ movimiento_inventario : genera

    categoria {
        int categoria_id PK
        varchar nombre UK
    }
    subcategoria {
        int subcategoria_id PK
        int categoria_id FK
        varchar nombre
    }
    proveedor {
        int proveedor_id PK
        varchar nombre UK
        varchar contacto
        varchar telefono
        varchar pais
    }
    almacen {
        int almacen_id PK
        varchar nombre UK
        varchar ciudad
        varchar pais
    }
    producto {
        int producto_id PK
        varchar sku UK
        varchar nombre
        int subcategoria_id FK
        int proveedor_id FK
        numeric costo_unitario
        numeric precio_venta
    }
    inventario {
        int producto_id PK,FK
        int almacen_id PK,FK
        varchar pasillo
        varchar estante
        int cantidad
        int stock_minimo
        int stock_optimo
    }
    orden_compra {
        int orden_compra_id PK
        int proveedor_id FK
        int almacen_id FK
        date fecha
        varchar estado
    }
    orden_compra_detalle {
        int orden_compra_id PK,FK
        int producto_id PK,FK
        int cantidad
    }
    venta {
        int venta_id PK
        int almacen_id FK
        timestamptz fecha
        varchar usuario
    }
    venta_detalle {
        int venta_id PK,FK
        int producto_id PK,FK
        int cantidad
        numeric precio_unitario
    }
    transferencia {
        int transferencia_id PK
        int almacen_origen_id FK
        int almacen_destino_id FK
        int producto_id FK
        int cantidad
        timestamptz fecha
        varchar usuario
    }
    movimiento_inventario {
        bigint movimiento_id PK
        int producto_id FK
        int almacen_id FK
        varchar tipo
        int cantidad
        timestamptz fecha
        varchar usuario
        int venta_id FK
        int transferencia_id FK
    }
```

### DER definitivo generado en el motor

El enunciado pide el DER «en su motor de base de datos». Se generó con la herramienta ERD de pgAdmin 4 (versión 9.19), conectada a la base `petit_monde`. pgAdmin lee las 14 tablas y las 20 llaves foráneas directamente del catálogo de PostgreSQL, así que el diagrama refleja exactamente lo que está implementado. Incluye `usuario_almacen` (Fase 3) y `bitacora_reporte` (Fase 4), que se agregaron después de la normalización. El archivo editable es `der_petit_monde.pgerd`.

![DER de petit_monde generado en pgAdmin](der_petit_monde.png)

## 8. Comprobación

`sql/verificar_fase1.sql` se ejecutó sobre PostgreSQL 18.4 y dio estos resultados:

1. Con un `JOIN` de las tablas normalizadas se reconstruyen las 6 filas del Anexo 1 con los mismos valores, incluidos el valor total del stock, el estado y la última entrada calculados.
2. En los 7 productos, entradas menos salidas da exactamente la cantidad actual.
3. El saldo nunca queda negativo en ningún punto del historial.
4. Las salidas del primer trimestre de 2026 son las del ejemplo del Reporte 2: ELE-101 = 45, ELE-102 = 28 y ELE-105 = 3.
5. Las 6 pruebas de restricciones fallan como deben: óptimo menor que el mínimo, cantidad negativa, SKU repetido, precio menor que el costo, transferencia al mismo almacén y borrado de un proveedor con productos.
6. Ya se puede registrar un proveedor o un almacén sin productos, con lo que queda resuelta la anomalía de inserción.
