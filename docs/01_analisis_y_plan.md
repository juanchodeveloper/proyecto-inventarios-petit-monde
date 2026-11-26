# Fase 0: análisis del enunciado y plan de trabajo

Proyecto III, Bases de Datos (TEC, ATI). Caso: empresa Petit Monde.
Insumo leído: `Proyecto III - Inventarios (1).pdf` (22 páginas, incluye el Anexo 1). No vino rúbrica.

## 1. Qué piden

| # | Requisito | Fuente en el enunciado |
|---|---|---|
| R1 | Documentar las anomalías de actualización, inserción y borrado de la tabla plana | Fase 1 |
| R2 | Descomponer la tabla hasta FNBC, con PK, FK, CHECK, UNIQUE, NOT NULL y tipos adecuados | Fase 1 |
| R3 | Diagrama entidad-relación definitivo, implementado en el motor | Fase 1 |
| R4 | Roles `db_admin`, `inventory_manager` y `auditor` como mínimo | Fase 2 |
| R5 | GRANT/REVOKE granular sobre esquemas, tablas, vistas y procedimientos, con mínimo privilegio | Fase 2 |
| R6 | RLS por almacén según el contexto de sesión, transparente para la aplicación | Fase 3 |
| R7 | Reporte 1: valoración de inventario y presupuesto de reposición (`sp_reporte_valoracion_reabastecimiento`) | Fase 4 |
| R8 | Reporte 2: rotación de inventario en un rango de fechas (`sp_reporte_rotacion_inventario`) | Fase 4 |
| R9 | Rutina 1: checkout de venta con varios productos, transaccional | Fase 5 |
| R10 | Rutina 2: transferencia entre almacenes, transaccional y con doble movimiento | Fase 5 |
| R11 | Plan de recuperación (teórico): completar el cuadro de 4 componentes respetando RPO 15 min, RTO 2 h y las restricciones | Fase 6 |
| R12 | Script .sql comentado y ejecutable en orden: esquema, datos de prueba, roles y RLS, procedimientos, pruebas | Entrega, punto 1 |
| R13 | Pruebas 1 a 15, cada una con el rol que corresponde y con `RAISE NOTICE` del número de prueba antes de la llamada | Entrega, punto 1 |
| R14 | Informe formal: normalización, matriz RBAC, arquitectura y pruebas de RLS, cuadro de respaldos | Entrega, punto 2 |

Detalles que el enunciado evalúa de forma explícita en el código: tipos monetarios `NUMERIC`, manejo de nulos con `COALESCE`, manejo de excepciones dentro de los procedimientos y el `$` sin guardar en la base.

## 2. Entregables

Un `.zip` con el informe en PDF y el script `.sql`. El informe se arma con la plantilla del TEC (portada, encabezado «ati» desde la página 2) y se convierte a PDF con Word.

## 3. Motor de base de datos

El enunciado mezcla sintaxis de SQL Server (`@parametro`, `RAISERROR`, `TRY...CATCH`, `CREATE SECURITY POLICY`, `EXEC`) con PostgreSQL (`SELECT * FROM sp(...)`, `::DATE`, `RAISE NOTICE`, mensajes `CONTEXT: PL/pgSQL function ...`). Todos los resultados esperados de las pruebas son mensajes de PostgreSQL, así que **se recomienda PostgreSQL 18** (ya está instalado en `D:\PostgreSQL`). Equivalencias:

| Pide (SQL Server) | Se implementa (PostgreSQL) |
|---|---|
| Stored procedure que devuelve filas | `FUNCTION ... RETURNS TABLE` (así se invoca en el enunciado) |
| Rutina transaccional | `PROCEDURE` invocado con `CALL` dentro de `BEGIN ... COMMIT` |
| `TRY...CATCH` | bloque `BEGIN ... EXCEPTION WHEN ... END` |
| `RAISERROR` / `THROW` | `RAISE EXCEPTION ... USING ERRCODE` |
| `CREATE SECURITY POLICY` | `ALTER TABLE ... ENABLE ROW LEVEL SECURITY` + `CREATE POLICY` |
| Tabla temporal / variable tabla | `CREATE TEMP TABLE ... ON COMMIT DROP` |

## 4. Análisis preliminar del Anexo 1

Clave natural de cada fila: (SKU, almacén). `ID Registro` es un sustituto sin significado.

- **1FN:** `Ubicación` junta ciudad y país en un solo texto; los montos traen `$` y formato de texto.
- **2FN:** los datos del producto (nombre, categoría, costo, precio, proveedor) dependen solo del SKU, y los del almacén (nombre, ubicación) solo del almacén. Son dependencias parciales de la clave compuesta.
- **3FN:** proveedor → contacto, teléfono, país (transitiva vía SKU → proveedor).
- **Atributos derivados:** `Valor Total Stock` = cantidad × costo (se verificó con código: coincide en las 6 filas) y `Estado Stock` sale de comparar la cantidad con el mínimo. No se guardan; se calculan.
- **Último movimiento:** `Fecha/Cantidad Última Entrada` es historia que pertenece a una tabla de movimientos, no al producto.
- **Hallazgo:** la subcategoría «Periféricos» aparece en dos categorías (Electrónica en ELE-102 y Accesorios en ACC-301). La subcategoría no determina la categoría, por lo que su unicidad debe ser (categoría, nombre).

Anomalías con ejemplos del propio anexo:

- **Actualización:** el teléfono de Tech Supplies Co. está repetido en las filas 1001 y 1002; si cambia, hay que editar ambas.
- **Inserción:** no se puede registrar un proveedor o un almacén nuevo sin inventar una fila de producto.
- **Borrado:** si se eliminan ACC-301 y ACC-302, desaparecen por completo Importadora Global y la Bodega Norte.

### Modelo propuesto (borrador, se afina en desarrollo)

`categoria`, `subcategoria`, `proveedor`, `almacen`, `producto`, `inventario` (stock por producto y almacén, con pasillo, estante, mínimo y óptimo), `movimiento_inventario`, `venta` y `venta_detalle`, `transferencia`, `usuario_almacen` (asignación de usuarios a almacenes para RLS) y `bitacora_reporte`. Según la decisión D4, también `orden_compra` y `orden_compra_detalle`.

## 5. Contradicciones del enunciado y decisión tomada

Las diez decisiones quedaron aprobadas el 19/11/2026.

| # | Problema | Decisión |
|---|---|---|
| D1 | Motor mezclado (sección 3) | PostgreSQL 18 |
| D2 | El Reporte 1 se titula `sp_ReporteRotacionInventario`, pero las pruebas 4 y 10 llaman a `sp_reporte_valoracion_reabastecimiento(1, 10.0)`. Su tabla de salida y su ejemplo de error (fechas) están copiados del Reporte 2 | Usar `sp_reporte_valoracion_reabastecimiento(almacen_id, margen_alerta)`. Salida propia: valor del inventario, estado (Agotado/Crítico/En riesgo/Óptimo), cantidad a pedir y costo de reposición. Validaciones propias: margen negativo y almacén inexistente |
| D3 | La prueba 10 está en la sección de `inventory_manager` y espera *permission denied* en el Reporte 1, pero el mismo enunciado dice que `inventory_manager` sí debe poder ejecutarlo | Crear un cuarto rol, `operador_almacen` (el enunciado menciona «cajeros/ventas» y «empleado operativo»): puede vender, pero no ver reportes. La prueba 10 se corre con ese rol y se explica en el informe |
| D4 | El Reporte 1 usa «stock óptimo» y «unidades pendientes», que no existen en el anexo | Agregar `stock_optimo` a `inventario` y una tabla pequeña de órdenes de compra con estado `PENDIENTE`/`RECIBIDA` para que las unidades pendientes sean datos reales |
| D5 | En el ejemplo del Reporte 2, ELE-105 da 1166 días porque redondearon el promedio a 0.03 antes de dividir; el valor correcto es 35 / (3/90) = 1050 | Calcular con el valor exacto y redondear solo al mostrar. Se aclara en el informe |
| D6 | ELE-105 (Cable DisplayPort) aparece en la salida esperada, pero no está en el anexo | Agregarlo en los datos de prueba, junto con movimientos del primer trimestre de 2026 que reproduzcan la salida esperada |
| D7 | «Incremento de hasta un 250 %» en temporada alta puede leerse como ×2.5 o como ×3.5 | Dimensionar con el peor caso (×3.5) y decirlo en el cuadro |
| D8 | La prueba 14 espera `line 6 at RAISE` | Ubicar la validación en la línea 6 del cuerpo de la función para que el mensaje coincida |
| D9 | El reporte 2 inserta en una bitácora, pero el auditor es de solo lectura | La inserción en la bitácora se hace con una función `SECURITY DEFINER` mínima; el auditor sigue sin permiso de escritura sobre ninguna tabla |
| D10 | Un `inventory_manager` restringido a un almacén no puede tocar el destino de una transferencia por RLS | Es el «conflicto interesante» que menciona el enunciado: se demuestra y se documenta. La prueba 5 se corre como `db_admin` |

## 6. Datos que faltan

- Rúbrica y fecha de entrega.
- Si es individual o en grupo, nombres de los integrantes, nombre del profesor y grupo, para la portada.

## 7. Entorno

| Elemento | Estado |
|---|---|
| PostgreSQL 18.4 (`D:\PostgreSQL`) | Instalado. El servicio está detenido y hay que iniciarlo |
| Acceso a la base para pruebas | Pendiente: un script de configuración que corre una sola vez con la contraseña de `postgres`, crea la base y los roles y guarda las credenciales de desarrollo en un archivo fuera de Git |
| Git + repositorio privado en GitHub | Listo |
| Python 3.14 + python-docx | Listo (para generar el informe con la plantilla del TEC) |
| Microsoft Word | Instalado (para convertir el informe a PDF) |
| pgAdmin 4 | No instalado. Recomendado para generar el DER desde el motor (ERD Tool), como pide la Fase 1 |
| GitHub CLI (`gh`) | No instalado. No hace falta: la conexión a GitHub ya funciona |

## 8. Herramientas por fase

| Fase | Skills y herramientas |
|---|---|
| Planificación | trabajos-universitarios, Context7 (documentación de PostgreSQL 18) |
| Desarrollo | postgresql-table-design, supabase-postgres-best-practices (RLS y funciones), backend-design (modelado, seguridad y consultas), Context7 |
| Pruebas | psql contra la base local, verification-before-completion, systematic-debugging si algo falla |
| Informe | script de formato TEC, humanizer (obligatorio), docx, pdf |
| Revisión y auditoría | agentes schema-reviewer y security-reviewer, code-review, factcheck para el plan de respaldos |

No hace falta instalar plugins ni MCP adicionales.

## 9. Plan, calendario y estructura del repositorio

Entrega: **29/11/2026**. Se trabaja un poco cada día; cada fase va en su propia rama y se une a `main` con un pull request. Criterio general: lo más simple que cumpla exactamente lo pedido.

| Fecha | Rama | Trabajo del día |
|---|---|---|
| 19/11 | `fase-0/planificacion` | Análisis, decisiones y configuración local de PostgreSQL |
| 20/11 | `fase-1/esquema` | Tablas normalizadas, restricciones y datos de prueba |
| 21/11 | `fase-1/esquema` | DER en pgAdmin y documento de normalización y anomalías |
| 22/11 | `fase-2/rbac` | Roles, GRANT/REVOKE y matriz de permisos |
| 23/11 | `fase-3/rls` | Políticas RLS por almacén y su demostración |
| 24/11 | `fase-4/reportes` | Reportes 1 y 2 |
| 25/11 | `fase-5/transacciones` | Rutinas de venta y transferencia |
| 26/11 | `fase-5/pruebas` + `fase-6/respaldos` | Pruebas 1 a 15 por rol y cálculos del cuadro de respaldos |
| 27/11 | `fase-7/entrega-informe` | Script .sql único y documento técnico con la plantilla del TEC |
| 28/11 | `fase-8/revision-cumplimiento` | Revisión contra el enunciado y funcionamiento del script en psql y pgAdmin |
| 24/11 | `fase-9/revision-detalles` | Revisión de detalles y comparación con el Proyecto 2 |
| 26/11 | `fase-10/revision-backend` | Revisión con los agentes de backend-design y correcciones |
| 27/11 | `fase-11/revision-chatgpt` | Revisión cruzada con ChatGPT |
| 29/11 | `fase-12/entrega` | .zip final y entrega |

```
sql/        scripts por partes (se unen en un solo .sql para la entrega)
scripts/    configuración local y armado del entregable
docs/       análisis y notas de diseño
informe/    documento técnico (.docx y .pdf)
entrega/    .zip final
```
