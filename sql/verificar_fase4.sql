-- Verificación de la Fase 4 (no forma parte del entregable).
SET search_path TO inventario;
\set ON_ERROR_STOP 0

\echo '=== Reporte 1 como db_admin, Almacén Central, margen 10 % ==='
SET ROLE db_admin;
SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);
\echo '=== Reporte 1 como db_admin, toda la empresa ==='
SELECT almacen, sku, estado, cantidad_a_pedir, costo_reposicion_usd, valor_inventario_almacen
FROM sp_reporte_valoracion_reabastecimiento(NULL, 10.0);
RESET ROLE;

\echo '=== Reporte 1 como gestor de Bodega Norte con NULL (RLS: solo su bodega) ==='
SET ROLE usr_gestor_norte;
SELECT almacen, sku, estado, cantidad_a_pedir, costo_reposicion_usd, valor_inventario_almacen
FROM sp_reporte_valoracion_reabastecimiento(NULL, 10.0);
\echo '=== Reporte 1 como gestor de Bodega Norte pidiendo el Almacén Central (0 filas) ==='
SELECT count(*) FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);
RESET ROLE;

\echo '=== Reporte 1: errores de parámetros ==='
SET ROLE db_admin;
SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, -5);       -- DEBE FALLAR
SELECT * FROM sp_reporte_valoracion_reabastecimiento(99, 10);      -- DEBE FALLAR
RESET ROLE;

\echo '=== Reporte 1 por roles sin permiso ==='
SET ROLE usr_cajero_norte;
SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);     -- DEBE FALLAR
RESET ROLE;
SET ROLE auditor;
SELECT * FROM sp_reporte_valoracion_reabastecimiento(1, 10.0);     -- DEBE FALLAR
RESET ROLE;

\echo '=== Reporte 2 como auditor: primer trimestre 2026, Electrónica (ID 2) ==='
SET ROLE auditor;
SELECT * FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, 2);
\echo '=== Reporte 2 como auditor: todas las categorías ==='
SELECT * FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, NULL);
\echo '=== Reporte 2: fechas invertidas ==='
SELECT * FROM sp_reporte_rotacion_inventario('2026-05-01'::DATE, '2026-01-01'::DATE, NULL);  -- DEBE FALLAR
\echo '=== Reporte 2: categoría inexistente ==='
SELECT * FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, 99);    -- DEBE FALLAR
RESET ROLE;

\echo '=== Reporte 2 como gestor de Bodega Norte (solo productos de su bodega) ==='
SET ROLE usr_gestor_norte;
SELECT sku, total_salidas_unidades, dias_inventario_restante, clasificacion_abc
FROM sp_reporte_rotacion_inventario('2026-01-01'::DATE, '2026-03-31'::DATE, NULL);
RESET ROLE;

\echo '=== Bitácora de reportes (vista por el auditor) ==='
SET ROLE auditor;
SELECT reporte, parametros, filas, usuario FROM bitacora_reporte ORDER BY bitacora_id;
INSERT INTO bitacora_reporte (reporte, parametros, filas, usuario)
VALUES ('falso', 'x', 0, 'auditor');                               -- DEBE FALLAR
RESET ROLE;

\set ON_ERROR_STOP 1
