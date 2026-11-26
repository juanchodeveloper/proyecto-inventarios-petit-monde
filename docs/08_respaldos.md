# Fase 6: plan de recuperación ante fallos y gestión de respaldos

Propuesta teórica. Los cálculos están en `scripts/calculos_respaldos.py` y su salida en `docs/salida_calculos_respaldos.txt`. Las opciones de PostgreSQL se revisaron en la documentación oficial de la versión 18.

**Metas del negocio:** RPO de 15 minutos (pérdida máxima de datos) y RTO de 2 horas (tiempo máximo para volver a operar).

## 1. Supuestos

El enunciado no da estos datos, así que se fijan para poder calcular:

| Supuesto | Valor |
|---|---|
| Horario de operación (16 h diarias) | 6:00 a 22:00. La ventana de mantenimiento es de 22:00 a 6:00 (8 h) |
| Ubicación del servidor de base de datos | Sede central (Cartago), junto al servidor de respaldos |
| Copia fuera de sitio | Un servidor con disco de al menos 1 TB en la Bodega Norte (San José), con PostgreSQL instalado para usarlo como reemplazo |
| Versión en producción | PostgreSQL 17 o superior, porque los respaldos incrementales existen desde esa versión |
| Discos | RAID con caché protegida por batería (o caché de escritura desactivada), para que `fsync` sea confiable con apagones |
| Velocidad de disco al restaurar | 100 MB/s sostenidos |
| Temporada alta | Se dimensiona con el peor caso, ×3.5 (decisión D7: «un incremento de hasta un 250 %») |
| Tamaño de un respaldo completo | 1.6 GB (1.2 GB de tablas + 0.4 GB de índices) + 4 GB por mes |

**Volumen de WAL.** 15 000 a 20 000 transacciones de 2 a 5 KB dan entre 30 y 100 MB por día. El enunciado declara entre 100 y 150 MB, que además incluye las imágenes de página completa y los índices. Se usa el valor declarado, que es el mayor.

## 2. Cálculos principales

**WAL.** En temporada alta el WAL real llega a 525 MB por día, unos 33 MB por hora de operación, así que un segmento de 16 MB tarda unos 29 minutos en llenarse. Si se esperara a que se llenara solo, el RPO de 15 minutos no se cumpliría. Por eso se usa `archive_timeout = 5 min`, que cierra y archiva el segmento cada 5 minutos aunque no esté lleno. El costo es que cada segmento se archiva con sus 16 MB completos: en el peor caso son 288 segmentos al día, 4.61 GB diarios y 96.8 GB en 21 días. Se guardan 21 días para que el WAL alcance a llevar al presente el más viejo de los tres completos semanales.

**Ocupación del servidor de respaldos (1 TB), peor caso y sin contar la compresión:**

| Mes | Completo | 3 semanales | 6 mensuales | Incrementales (14 días) | WAL (21 días) | Total | % de 1 TB |
|---|---|---|---|---|---|---|---|
| 0 | 1.6 | 4.8 | 1.6 | 8.4 | 96.8 | 111.6 | 11.2 % |
| 6 | 25.6 | 76.8 | 93.6 | 134.4 | 96.8 | 401.6 | 40.2 % |
| 12 | 49.6 | 148.8 | 237.6 | 260.4 | 96.8 | 743.6 | 74.4 % |
| 18 | 73.6 | 220.8 | 381.6 | 386.4 | 96.8 | 1 085.6 | 108.6 % |

Cifras en GB. Los incrementales salen del dato del enunciado: 14 días de incrementales ocupan 1.5 veces un respaldo completo. En temporada alta se multiplican por 3.5.

La tabla no cuenta la compresión zstd, que el plan sí usa, para quedarse en el peor caso. Así, el disco llegaría al 80 % en el mes 13 y se llenaría en el mes 17. Ninguna retención fija aguanta indefinidamente, porque cada respaldo completo crece 4 GB al mes. Para seguir bajo el 80 % hasta el mes 24, la compresión tiene que lograr al menos 1.78:1. Si al medirla da menos, hay que ampliar el disco antes del mes 13. Por eso el plan incluye alertas y purga automática.

**Tiempo de restauración.** En el peor día, un viernes, hay que combinar el completo del fin de semana con seis incrementales y reproducir hasta un día de WAL. Con el disco a 100 MB/s, la lectura y escritura toma unos 36 minutos en el mes 12 y unos 70 minutos en el mes 24. A eso se suman la detección de la falla, la extracción de los archivos `tar` y la reproducción del WAL. Desglose del mes 12: 15 minutos para detectar la falla y decidir, 15 para preparar el servidor y extraer los archivos, 36 de lectura y escritura, 10 para reproducir el WAL y 5 para validar y reabrir. Son unos 80 minutos en el mes 12 y unos 115 en el mes 24, dentro del RTO de 2 horas.

**Presupuesto del RPO.** Hasta 5 minutos para que se cierre el segmento (`archive_timeout`) y 10 para archivarlo, copiarlo a la Bodega Norte (unos 427 kbps de promedio) y confirmar la copia. El retraso real se mide en un cierre de mes, que es cuando más WAL se genera.

**Ancho de banda nocturno.** Copiar un respaldo completo en la ventana de 8 horas requiere 13.8 Mbps en el mes 12 y 27.1 Mbps en el mes 24.

## 3. Cuadro de la propuesta

| Componente técnico | Justificación operativa de la variable | Frecuencia sugerida / configuración teórica | Ventana de ejecución (horario) | Retención | Vinculación con la matriz de riesgos (RPO / RTO) | Justificación de la configuración (y cómo respeta las restricciones técnicas impuestas) |
|---|---|---|---|---|---|---|
| **Política de respaldos completos (Full)** | Establece el punto base de restauración física de catálogos e información histórica. | **Semanal.** `pg_basebackup -Ft --compress=server-zstd --max-rate=<límite>` con `-X stream` (incluye el WAL necesario para que el respaldo sea consistente). El completo del primer fin de semana después del segundo día hábil del mes se conserva como **respaldo mensual**. | Sábado de 22:00 a domingo 6:00 (8 h), después del pico del sábado en la mañana y fuera de los días hábiles de cierre. | 3 semanales (21 días) en la sede central, más 6 mensuales. | **Mitiga R-01:** es la base de cualquier restauración tras una corrupción física. Los mensuales también apoyan **R-03** (auditoría de un estado pasado). | En el mes 12, los semanales ocupan 148.8 GB y los mensuales 237.6 GB. `--max-rate` limita el uso del canal de subida y `server-zstd` comprime antes de transmitir. Un completo de 49.6 GB cabe en la ventana de 8 h con 13.8 Mbps, sin afectar las 16 horas de operación. |
| **Política de respaldos incrementales** | Captura las modificaciones diarias optimizando el espacio de almacenamiento. | **Diario.** `pg_basebackup --incremental=<manifiesto del respaldo anterior>` con `summarize_wal = on` (PostgreSQL 17 o superior). Para restaurar se usa `pg_combinebackup`, que arma un respaldo completo sintético. | Domingo a viernes a las 23:00, después del cierre de operaciones (22:00) y sin chocar con el completo del sábado. | 14 días. | **Mitiga R-05:** la cadena nunca supera seis incrementales, lo que acorta la restauración y protege el RTO de 2 h. | Ocupa 1.5 veces un completo cada 14 días; en temporada alta (×3.5) son 260.4 GB en el mes 12. La restauración del peor día queda en unos 80 minutos (mes 12), dentro del RTO. Cada incremental copia solo los bloques que cambiaron, así que se transfiere mucho menos que un completo. |
| **Bitácoras de transacción (WAL)** | Permite aplicar el protocolo de recuperación puntual (PITR) garantizando atomicidad ACID. | **Continuo.** `wal_level = replica`, `archive_mode = on`, `archive_command` hacia el servidor de respaldos (con compresión) y `archive_timeout = 300` (5 min). Se mantienen `fsync = on` y `synchronous_commit = on`, sus valores por defecto. | 24 horas, todos los días. El volumen es pequeño (unos 427 kbps de promedio), así que no compite con la operación. | 21 días, para cubrir el completo semanal más viejo; así siempre hay al menos 14 días de PITR (hasta 20, según el día de la semana). | **Mitiga R-02:** el WAL sale del servidor cada 5 minutos como máximo, por debajo del RPO de 15. También apoya **R-03**, porque con `recovery_target_time` se puede volver al minuto anterior a un error humano. | Un segmento tarda unos 29 minutos en llenarse en temporada alta; sin `archive_timeout` no se cumpliría el RPO. El costo es de 4.61 GB diarios (96.8 GB en 21 días). Si un apagón deja el disco intacto, la recuperación de PostgreSQL conserva las transacciones confirmadas. Una transferencia se confirma en un solo `COMMIT`, así que un PITR la recupera completa o no la recupera. |
| **Ubicación y retención** | Previene la pérdida total de los respaldos ante fallos físicos del servidor principal. | **Tres copias sin nube**: el servidor principal, el servidor de respaldos de la sede central (1 TB, con RAID) y una copia fuera de sitio en la Bodega Norte, que recibe el WAL de forma continua y los respaldos cada noche, con límite de ancho de banda. Alertas cuando el disco de respaldos llega al 80 % (800 GB) y cuando el archivado del WAL falla (`pg_stat_archiver`: fallos nuevos o más de 10 minutos sin archivar), además de purga automática de lo vencido. | Envío de respaldos de 22:00 a 6:00; el WAL, continuo. Prueba de restauración mensual en la Bodega Norte, el fin de semana del respaldo mensual. | En la Bodega Norte, lo necesario para recuperar 21 días: 3 completos, los incrementales y el WAL (506.0 GB en el mes 12). Los mensuales quedan solo en la sede central. | **Mitiga R-04:** si se pierde el servidor de respaldos o toda la sede central, queda otra copia en otra ciudad. La prueba mensual mide cuánto tarda la Bodega Norte en restablecer el servicio y permite comprobar el RTO (**R-05**). | El negocio prohíbe la nube, así que la copia externa va a la otra sede de la empresa. Si se pierde la sede central, se restaura en el servidor de la Bodega Norte con la copia local, sin pasar 50 GB por el canal limitado. La alerta del archivado evita que el WAL se acumule en el servidor principal hasta llenarlo si el disco de respaldos o la red fallan. La purga respeta las dependencias: un completo no se borra mientras algún incremental lo necesite. |

## 4. Relación con las demás restricciones

- **Picos de venta** (12:00–14:00, 17:00–19:00 y sábados en la mañana). Ningún respaldo pesado corre en esas horas. Solo el WAL corre de día, y su volumen es mínimo.
- **Cierres de mes**, cuando gerencia y auditoría ejecutan los reportes masivos durante 4 días hábiles. Los completos van en la noche del sábado y los incrementales a las 23:00, así que no compiten con los reportes. El respaldo mensual se toma después del segundo día hábil del mes, cuando los datos del mes ya están cerrados.
- **Apagones en época lluviosa** (mayo a noviembre). Con `fsync` y `synchronous_commit` activos y la caché del RAID protegida, un apagón no corrompe las transacciones confirmadas. Se recomienda una UPS en el servidor principal y en el de respaldos para que el archivado del WAL no se interrumpa.
- **Mercancía en tránsito.** El `COMMIT` registra el traslado contable. Si una recuperación coincide con un traslado físico en curso, se coteja el estado recuperado con el registro de despacho. Modelar un estado «en tránsito» sería un cambio al esquema que el enunciado no pide.

## 5. Procedimiento de recuperación (resumen)

1. Se elige la cadena (completo e incrementales) anterior al momento al que se quiere volver, en la sede central o en la Bodega Norte según el desastre, y se extraen sus archivos `tar`.
2. `pg_combinebackup` arma un respaldo completo sintético en el directorio de datos.
3. Se configuran `restore_command` (para leer el WAL archivado) y, si se quiere volver a un minuto específico, `recovery_target_time`; luego se crea el archivo `recovery.signal`.
4. Se arranca PostgreSQL. Reproduce el WAL hasta el objetivo y queda en pausa para revisar los datos (`recovery_target_action = pause`, el valor por defecto).
5. Si los datos están bien, se termina la recuperación con `pg_wal_replay_resume()` y se habilita la aplicación. Si no, se apaga, se cambia el objetivo y se vuelve a arrancar.
