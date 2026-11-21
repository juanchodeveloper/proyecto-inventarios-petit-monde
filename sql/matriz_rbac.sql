-- Matriz de permisos RBAC leída del catálogo de PostgreSQL (no forma
-- parte del entregable; su salida se usa en el informe).
-- S = SELECT, I = INSERT, U = UPDATE, D = DELETE, U(cantidad) = UPDATE solo de esa columna.
WITH roles(rol) AS (
    VALUES ('db_admin'), ('inventory_manager'), ('auditor'), ('operador_almacen')
),
objetos AS (
    SELECT c.oid, c.relname,
           CASE c.relkind WHEN 'v' THEN 'vista' ELSE 'tabla' END AS tipo,
           EXISTS (SELECT 1 FROM pg_attribute a
                   WHERE a.attrelid = c.oid AND a.attname = 'cantidad') AS tiene_cantidad
    FROM pg_class c
    WHERE c.relnamespace = 'inventario'::regnamespace AND c.relkind IN ('r', 'v')
)
SELECT o.relname AS objeto, o.tipo, r.rol,
       concat_ws(', ',
           CASE WHEN has_table_privilege(r.rol, o.oid, 'SELECT') THEN 'S'
                WHEN has_any_column_privilege(r.rol, o.oid, 'SELECT') THEN 'S(sin costos)' END,
           CASE WHEN has_table_privilege(r.rol, o.oid, 'INSERT') THEN 'I' END,
           CASE WHEN has_table_privilege(r.rol, o.oid, 'UPDATE') THEN 'U'
                WHEN o.tiene_cantidad THEN
                     CASE WHEN has_column_privilege(r.rol, o.oid, 'cantidad', 'UPDATE')
                          THEN 'U(cantidad)' END END,
           CASE WHEN has_table_privilege(r.rol, o.oid, 'DELETE') THEN 'D' END
       ) AS permisos
FROM objetos o CROSS JOIN roles r
ORDER BY o.tipo, o.relname, r.rol;
