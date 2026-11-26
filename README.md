# Proyecto III: Inventarios de Petit Monde

Curso de Bases de Datos (TEC, ATI). Auditoría y rediseño de la base de datos de inventario de la empresa Petit Monde: normalización hasta FNBC, control de acceso por roles (RBAC), seguridad a nivel de fila (RLS), reportes con procedimientos almacenados, rutinas transaccionales (ACID) y un plan teórico de respaldos y recuperación.

Motor: PostgreSQL 18.

## Estado

| Fase | Estado |
|---|---|
| 0. Planificación | Lista ([análisis y plan](docs/01_analisis_y_plan.md)) |
| 1. Esquema normalizado | Lista ([normalización y DER](docs/02_normalizacion.md)) |
| 2. RBAC | Lista ([roles y matriz de permisos](docs/03_rbac.md)) |
| 3. RLS | Lista ([arquitectura y pruebas](docs/04_rls.md)) |
| 4. Reportes | Lista ([reportes y resultados](docs/05_reportes.md)) |
| 5. Transacciones y pruebas | Lista ([rutinas transaccionales](docs/06_transacciones.md) y [pruebas 1 a 15](docs/07_pruebas.md)) |
| 6. Respaldos y recuperación | Lista ([cuadro y cálculos](docs/08_respaldos.md)) |
| 7. Script único e informe | Lista ([script](entrega/Proyecto_III_Petit_Monde.sql) e [informe](informe/Proyecto%20III%20-%20Petit%20Monde.pdf)) |
| 8. Revisión: cumplimiento y funcionamiento | Lista ([pruebas en psql y pgAdmin](docs/07_pruebas.md)) |
| 9. Revisión: detalles y comparación con el Proyecto 2 | Lista ([revisión](docs/09_revision_benchmarking.md)) |
| 10. Revisión con backend-design | Lista ([revisión](docs/09_revision_benchmarking.md)) |
| 11. Revisión cruzada con ChatGPT | Lista ([revisión](docs/09_revision_benchmarking.md)) |
| 12. Entrega final: revisión de Andrés y video | En curso ([guía](docs/11_guia_fase12.md)) |

## Video del recorrido

Pendiente: Andrés agrega aquí el enlace.

## Configuración local (una sola vez)

En PowerShell como administrador, dentro de la carpeta del proyecto:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\configurar_local.ps1
```

Inicia PostgreSQL 18, guarda la contraseña de `postgres` en `%APPDATA%\postgresql\pgpass.conf` y crea la base `petit_monde`.

## Entregable

Un `.zip` con el informe en PDF y el script `.sql`.
