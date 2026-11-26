# Fase 12: guía para la revisión final y el video

Andrés, esto es lo que queda. Las fases 0 a 11 están listas en `main` y la entrega se puede subir tal como está. Lo tuyo es revisarla con ojos frescos, grabar el recorrido del sistema y cerrar la entrega antes del 29/11.

Todo se trabaja en la rama `fase-12/entrega-final`.

## 1. Preparar

1. Aceptá la invitación al repositorio (te llega al correo de GitHub).
2. Cloná y cambiá a la rama:

   ```powershell
   git clone https://github.com/juanchodeveloper/proyecto-inventarios-petit-monde.git
   cd proyecto-inventarios-petit-monde
   git checkout fase-12/entrega-final
   ```

3. Necesitás PostgreSQL 16 o superior (lo probamos en 18.4). Creá una base vacía, por ejemplo `petit_monde`.

## 2. Correr el sistema

El único archivo que se entrega es `entrega/Proyecto_III_Petit_Monde.sql`. Se corre completo, conectado como `postgres`:

- **pgAdmin:** clic derecho en `petit_monde` → Query Tool → abrir el archivo → F5. Los avisos salen en la pestaña Messages.
- **psql:** `psql -U postgres -d petit_monde -f entrega/Proyecto_III_Petit_Monde.sql`

Debería salir esto:

- 15 avisos `Prueba N (usuario): ...`
- 9 avisos `ERROR obtenido: ...`, que son los errores que el enunciado espera
- ningún `ERROR inesperado` ni `Resultado inesperado`

`docs/salida_pruebas.txt` tiene la salida completa de nuestra última corrida, para comparar. El script se puede correr dos veces seguidas y da lo mismo.

## 3. Revisión

- [ ] El script corre en tu máquina sin errores (pgAdmin y, si podés, DBeaver con Alt+X).
- [ ] Las 15 pruebas dan lo que pide el enunciado (tabla de `docs/07_pruebas.md`).
- [ ] Leer el informe completo (`informe/Proyecto III - Petit Monde.pdf`).
- [ ] Tu nombre en la portada: está como «Andres Belisario Bello Ramirez», sin tildes. Si lleva, hay que corregirlo.
- [ ] Si la profe publicó una rúbrica, revisar punto por punto.

Si encontrás algo:

- **En el SQL:** se corrige en `sql/0X_*.sql`, se arma de nuevo el script con `python scripts/armar_entrega.py` y se vuelve a correr completo.
- **En el informe:** se edita `informe/Proyecto III - Petit Monde.docx` en Word, se actualiza el índice (clic derecho → Actualizar campos → toda la tabla) y se exporta a PDF con el mismo nombre. Anotá el cambio en el PR, porque `informe.json` queda con el texto anterior.

## 4. Video del recorrido

El enunciado no pide video, así que no va dentro del `.zip` ni del PDF. Sugerencia de orden, unos 10 minutos:

1. El problema: la tabla plana del Anexo 1 y el DER (Figura 1 del informe).
2. Correr el script completo en pgAdmin y mostrar los 15 avisos.
3. RBAC: pruebas 1, 2, 11 y 15 (quién puede y quién no).
4. RLS: pruebas 7 y 8. La misma consulta con `db_admin` y con `usr_gestor_norte` da filas distintas.
5. Transacciones: prueba 3 (venta que se revierte), 5 y 6 (transferencia), 9 (venta que sí se guarda).
6. Reportes: pruebas 4, 10, 13 y 14.
7. Plan de respaldos: el cuadro de la sección 5 del informe.

Subilo a YouTube como «no listado» o a Google Drive con acceso «cualquier persona con el enlace». No lo subás al repositorio: GitHub no acepta archivos de más de 100 MB.

Pegá el enlace en la sección **Video del recorrido** del `README.md`. Si la profe lo pide en la entrega, va en el comentario de la tarea en TEC Digital.

## 5. Entregar

1. Si cambiaste el PDF o el `.sql`, copiá el PDF a `entrega/` y armá de nuevo el `.zip`:

   ```powershell
   Compress-Archive -Force -Path "entrega\Proyecto III - Petit Monde.pdf","entrega\Proyecto_III_Petit_Monde.sql" -DestinationPath entrega\Proyecto_III_Petit_Monde.zip
   ```

2. Subí `entrega/Proyecto_III_Petit_Monde.zip` a TEC Digital antes del 29/11.
3. Commit y push a la rama, y abrí el PR «Fase 12: entrega final» hacia `main`:

   ```powershell
   git add -A
   git commit -m "Fase 12: revisión final y enlace del video"
   git push
   ```

4. En el `README.md`, marcá la fase 12 como «Lista».
