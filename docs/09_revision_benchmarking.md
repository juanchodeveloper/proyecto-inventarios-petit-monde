# Fase 9: revisión de detalles y comparación con el Proyecto 2

Como referencia de calidad se revisó el Proyecto 2 del curso (licitación del ecosistema digital de cines IMAX, repositorio `andresbbr/proyecto_imax`), que obtuvo 100. Los enunciados son distintos: IMAX pedía una aplicación web, carga masiva y concurrencia; este proyecto pide un script `.sql` y un informe. La comparación se hizo para tomar buenas prácticas, no para copiar contenido.

## 1. Qué se comparó

| Aspecto | Proyecto 2 (IMAX) | Proyecto III, antes de esta fase | Acción |
|---|---|---|---|
| Comentarios del SQL | Encabezado de dos o tres líneas por archivo, separadores cortos por sección y comentarios de una línea | Bloques largos con tono de explicación paso a paso | Se recortaron a lo necesario (de 1476 a 1221 líneas en los scripts 01 a 07), con el código idéntico |
| Versión de PostgreSQL | El README declara la versión requerida (16) | No se declaraba; el script usa sintaxis de PostgreSQL 16 | Se declara «PostgreSQL 16 o superior» y el script lo verifica al inicio con un mensaje claro |
| Convención de nombres | `snake_case`, tablas en singular, prefijos `ck_`, `ix_`, `v_`, funciones con verbo | `snake_case`, tablas en singular, prefijos `ck_`, `ix_`, `pk_`, `uq_`, `pol_`, `v_`, `sp_`, `fn_` | Se mantiene; coincide con el enunciado (`sp_reporte_rotacion_inventario`, `inventory_manager`) |
| Pruebas | Scripts con resultado esperado contra obtenido | Pruebas 1 a 15 por rol, con `RAISE NOTICE` y el error del motor impreso | Se mantiene: es la forma que pide el enunciado |
| Correspondencia con la pauta | `pauta_revision.md`: cada punto con su demostración y su evidencia | Un documento por fase, sin una lista única | Se agrega la lista de la sección 3 |
| Evidencias | Salidas reales guardadas con fecha | `docs/salida_pruebas.txt` | Se regenera con la versión final |
| Docker | `docker-compose.yml` opcional, para equipos sin PostgreSQL | No aplica | No se agrega: el enunciado pide un `.sql` que corre en el PostgreSQL de quien lo revisa |
| Aplicación web | Requisito de ese enunciado | No la pide este enunciado | No aplica |

Lo que este proyecto ya hacía mejor que la referencia y se conserva: el script corre completo en psql y en pgAdmin (comprobado), las matrices de permisos se leen del catálogo, el RLS usa una función de seguridad y cada decisión que se aparta del enunciado está justificada en el informe.

## 2. Cómo se comprobó que nada empeoró

1. `scripts/comparar_codigo.py` compara cada script con su versión anterior en git, sin comentarios ni espacios: los siete dieron «código igual».
2. Se corrió el `.sql` de entrega sobre una base vacía, dos veces seguidas, en psql y como lo ejecuta pgAdmin.
3. La salida se comparó línea por línea con la corrida anterior (`docs/salida_pruebas.txt`). Las pruebas dieron lo mismo: 15 avisos de prueba, los mismos 10 errores esperados y la prueba 14 con `line 6 at RAISE`. Solo cambiaron 16 líneas, todas explicadas:
   - una línea `DO` nueva, del chequeo de versión;
   - el stock promedio de 90 días del Reporte 1 (por ejemplo, ELE-101 pasó de 17.4 a 17.3), porque la corrida anterior fue el 22/11 y esta el 24/11;
   - el ancho de las columnas de fecha, que depende de los milisegundos de cada corrida.

El segundo punto confirma algo que ya estaba identificado: esas dos columnas del Reporte 1 dependen del día en que se ejecuta. Se revisa en la fase siguiente.

## 3. Lista de cumplimiento del enunciado

| Requisito del enunciado | Dónde se cumple | Cómo se demuestra |
|---|---|---|
| Auditoría de anomalías (actualización, inserción, borrado) | Informe 2.1 | Ejemplos tomados del Anexo 1 |
| Esquema en 3FNBC con PK, FK, CHECK, UNIQUE, NOT NULL y tipos | `01_esquema.sql`, informe 2.2 a 2.5 | `verificar_fase1.sql`: el anexo se reconstruye y las restricciones rechazan 6 casos inválidos |
| DER implementado en el motor | Informe, Figura 1 | Generado con la herramienta ERD de pgAdmin |
| Roles `db_admin`, `inventory_manager`, `auditor` | `03_rbac.sql`, informe 3.1 | Pruebas 1, 2, 11 y 15 |
| GRANT/REVOKE en esquema, tablas, vistas y procedimientos, con denegación por defecto | `03_rbac.sql`, `05`, `06`, informe 3.2 a 3.4 | Matrices leídas del catálogo |
| RLS por sucursal con funciones y políticas | `04_rls.sql`, informe 4 | Pruebas 7 y 8, Tabla 10 del informe |
| Reporte 1 con parámetros, tablas temporales, condicionales, cantidad a pedir y presupuesto | `05_reportes.sql` | Pruebas 4 y 10 |
| Reporte 2 con validación de fechas, agregaciones, métricas derivadas y bitácora | `05_reportes.sql` | Pruebas 13 y 14 (mensaje exacto con `line 6 at RAISE`) |
| Manejo de excepciones (TRY...CATCH) | Bloques `EXCEPTION` en 05 y 06 | Pruebas 3 y 6 |
| Montos con NUMERIC y manejo de nulos con COALESCE | 01, 05 | Revisión del código |
| Rutina 1: venta con BEGIN, COMMIT y ROLLBACK | `06_transacciones.sql` | Pruebas 3 y 9 |
| Rutina 2: transferencia con doble movimiento | `06_transacciones.sql` | Pruebas 5 y 6 |
| Pruebas por rol, con `RAISE NOTICE` del número antes de cada llamada | `07_pruebas.sql` | Salida: 15 avisos «Prueba N» |
| Plan de respaldos con el cuadro completo | Informe 5 | Cálculos en `scripts/calculos_respaldos.py` |
| Entrega: `.zip` con el PDF y el `.sql` | `entrega/` | El `.sql` del `.zip` es idéntico al probado |
