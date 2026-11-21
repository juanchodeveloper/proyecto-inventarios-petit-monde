# Fase 6: plan de recuperación ante fallos y gestión de respaldos

Propuesta teórica. Los cálculos están en `scripts/calculos_respaldos.py` y su salida en `docs/salida_calculos_respaldos.txt`. Las opciones de PostgreSQL se revisaron en la documentación oficial de la versión 18.

**Metas del negocio:** RPO de 15 minutos (pérdida máxima de datos) y RTO de 2 horas (tiempo máximo para volver a operar).

## 1. Supuestos

El enunciado no da estos datos, así que se fijan para poder calcular:

| Supuesto | Valor |
|---|---|
| Horario de operación (16 h diarias) | 6:00 a 22:00. La ventana de mantenimiento es de 22:00 a 6:00 (8 h) |
| Ubicación del servidor de base de datos | Sede central (Cartago), junto al servidor de respaldos |
| Copia fuera de sitio | Un disco o NAS de al menos 1 TB en la Bodega Norte (San José) |
| Velocidad de disco al restaurar | 100 MB/s sostenidos |
| Temporada alta | Se dimensiona con el peor caso, ×3.5 (decisión D7: «un incremento de hasta un 250 %») |
| Tamaño de un respaldo completo | 1.6 GB (1.2 GB de tablas + 0.4 GB de índices) + 4 GB por mes, sin contar la compresión |

**Una inconsistencia del enunciado.** 15 000 a 20 000 transacciones de 2 a 5 KB generan entre 30 y 100 MB de WAL al día, pero el enunciado declara entre 100 y 150 MB. Se usa el valor declarado, que es el mayor.

## 2. Cálculos principales

**WAL.** En temporada alta el WAL real llega a 525 MB por día, unos 33 MB por hora de operación, así que un segmento de 16 MB tarda unos 29 minutos en llenarse. Si se esperara a que se llenara solo, el RPO de 15 minutos no se cumpliría. Por eso se usa `archive_timeout = 5 min`, que cierra y archiva el segmento cada 5 minutos aunque no esté lleno. El costo es que cada segmento se archiva con sus 16 MB completos. En el peor caso eso da 288 segmentos al día, es decir 4.61 GB diarios y 64.5 GB en 14 días.

**Ocupación del servidor de respaldos (1 TB), peor caso y sin compresión:**

| Mes | Completo | 3 semanales | 6 mensuales | Incrementales (14 días) | WAL (14 días) | Total | % de 1 TB |
|---|---|---|---|---|---|---|---|
| 0 | 1.6 | 4.8 | 1.6 | 8.4 | 64.5 | 79.3 | 7.9 % |
| 6 | 25.6 | 76.8 | 93.6 | 134.4 | 64.5 | 369.3 | 36.9 % |
| 12 | 49.6 | 148.8 | 237.6 | 260.4 | 64.5 | 711.3 | 71.1 % |
| 18 | 73.6 | 220.8 | 381.6 | 386.4 | 64.5 | 1 053.3 | 105.3 % |

Cifras en GB. Los incrementales salen del dato del enunciado: 14 días de incrementales ocupan 1.5 veces un respaldo completo. En temporada alta se multiplican por 3.5.

Sin compresión, el disco llega al 80 % en el mes 14 y se llena en el mes 18. Ninguna retención fija aguanta indefinidamente, porque cada respaldo completo crece 4 GB al mes. Por eso el plan incluye alertas, purga automática y compresión. Con una compresión de 1.74:1, el disco se mantiene bajo el 80 % hasta el mes 24.

**Tiempo de restauración.** En el peor día, un sábado, hay que combinar el completo del domingo con seis incrementales y después reproducir hasta un día de WAL. Con el disco a 100 MB/s, la entrada y salida toma unos 36 minutos en el mes 12 y unos 70 minutos en el mes 24. Las dos cifras dejan margen dentro del RTO de 2 horas.

**Ancho de banda nocturno.** Copiar un respaldo completo en 8 horas requiere 13.8 Mbps en el mes 12 y 27.1 Mbps en el mes 24. El WAL continuo necesita solo unos 427 kbps de promedio.

## 3. Cuadro de la propuesta

| Componente técnico | Justificación operativa de la variable | Frecuencia sugerida / configuración teórica | Ventana de ejecución (horario) | Retención | Vinculación con la matriz de riesgos (RPO / RTO) | Justificación de la configuración (y cómo respeta las restricciones técnicas impuestas) |
|---|---|---|---|---|---|---|
| **Política de respaldos completos (Full)** | Establece el punto base de restauración física de catálogos e información histórica. | **Semanal.** `pg_basebackup -Ft --compress=server-zstd --max-rate=<límite>` con `-X stream` (incluye el WAL necesario para que el respaldo sea consistente). El primer completo después del cierre de mes se conserva como **respaldo mensual**. | Domingo de 00:00 a 6:00. Queda después del pico del sábado en la mañana y fuera de los días hábiles de cierre de mes. | 3 semanales (21 días) en la sede central, más 6 mensuales. | **Mitiga R-01:** es la base de cualquier restauración tras una corrupción física. Los mensuales también apoyan **R-03** (auditoría de un estado pasado). | En el mes 12, los semanales ocupan 148.8 GB y los mensuales 237.6 GB. `--max-rate` limita el uso del canal de subida y `server-zstd` comprime antes de transmitir. Un respaldo completo de 49.6 GB cabe en la ventana nocturna con 13.8 Mbps, sin afectar las 16 horas de operación. |
| **Política de respaldos incrementales** | Captura las modificaciones diarias optimizando el espacio de almacenamiento. | **Diario.** `pg_basebackup --incremental=<manifiesto del respaldo anterior>` con `summarize_wal = on`, requisito de los respaldos incrementales que PostgreSQL trae desde la versión 17. Para restaurar se usa `pg_combinebackup`, que arma un respaldo completo sintético. | Lunes a sábado a las 23:00, después del cierre de operaciones (22:00). | 14 días. | **Mitiga R-05:** la cadena nunca supera seis incrementales, lo que acorta la restauración y protege el RTO de 2 h. | Ocupa 1.5 veces un completo cada 14 días. En temporada alta (×3.5) son 260.4 GB en el mes 12. La restauración del peor día toma unos 36 minutos de E/S (mes 12), dentro del RTO. Como cada incremental copia solo los bloques cambiados, la transferencia nocturna es mucho menor que la de un completo. |
| **Bitácoras de transacción (WAL)** | Permite aplicar el protocolo de recuperación puntual (PITR) garantizando atomicidad ACID. | **Continuo.** `wal_level = replica`, `archive_mode = on`, `archive_command` hacia el servidor de respaldos (con compresión) y `archive_timeout = 300` (5 min). Se mantienen `fsync = on` y `synchronous_commit = on`, sus valores por defecto. | 24 horas, todos los días. El volumen es pequeño (unos 427 kbps de promedio), así que no compite con la operación. | 14 días: es la ventana para recuperar a cualquier minuto (PITR). | **Mitiga R-02:** el WAL sale del servidor cada 5 minutos como máximo, por debajo del RPO de 15. También apoya **R-03**, porque con `recovery_target_time` se puede volver al minuto anterior a un error humano. | Un segmento tarda unos 29 minutos en llenarse en temporada alta, así que sin `archive_timeout` no se cumpliría el RPO. El costo calculado es de 4.61 GB diarios (64.5 GB en 14 días). Ante un apagón con el disco intacto, la recuperación de PostgreSQL no pierde transacciones confirmadas. El RPO solo aplica si se pierde el disco. Una transferencia de la Rutina 2 se confirma en un solo `COMMIT`, así que un PITR la recupera completa o no la recupera. |
| **Ubicación y retención** | Previene la pérdida total de los respaldos ante fallos físicos del servidor principal. | **Tres copias sin nube**: el servidor principal, el servidor de respaldos de la sede central (1 TB, con RAID) y una copia fuera de sitio en la Bodega Norte. La copia remota recibe el WAL en forma continua y los completos e incrementales cada noche, con límite de ancho de banda. Alerta al 80 % del disco (800 GB) y purga automática de lo vencido. | Envío de completos e incrementales de 22:00 a 6:00; el WAL, continuo. Una prueba de restauración mensual en la Bodega Norte, el primer domingo después del cierre. | En la Bodega Norte, lo necesario para recuperar 14 días: 3 completos, los incrementales y el WAL (473.7 GB en el mes 12). Los mensuales quedan solo en la sede central. | **Mitiga R-04:** si se pierde el servidor de respaldos o la sede central completa, existe otra copia en otra ciudad. La prueba mensual de restauración también ataca **R-05**. | El negocio prohíbe contratar nube, así que la copia externa va a la otra sede de la empresa. Si la sede central se pierde, se restaura directamente en la Bodega Norte con la copia local, sin pasar 50 GB por el canal limitado, lo que mantiene el RTO. Las alertas y la purga respetan el umbral de 1 TB. El cálculo muestra que se llega al 80 % en el mes 14, antes de eso hay que activar la compresión (1.74:1 alcanza hasta el mes 24) o ampliar el disco. |

## 4. Relación con las demás restricciones

- **Picos de venta** (12:00–14:00, 17:00–19:00 y sábados en la mañana). Ningún respaldo pesado corre en esas horas. Solo el WAL corre de día, y su volumen es mínimo.
- **Cierres de mes**, cuando gerencia y auditoría ejecutan los reportes masivos durante 4 días hábiles. Los respaldos completos van el domingo y los incrementales de noche, así que no compiten con los reportes. El respaldo mensual se toma después de esos días, cuando los datos del mes ya están cerrados.
- **Apagones en época lluviosa** (mayo a noviembre). Con `fsync` y `synchronous_commit` activos, un apagón no corrompe las transacciones confirmadas. Se recomienda una UPS en el servidor principal y en el de respaldos para que el archivado del WAL no se interrumpa.
- **Mercancía en tránsito.** La base registra la transferencia completa en el `COMMIT`, aunque el camión todavía vaya por la autopista. Modelar un estado «en tránsito» sería un cambio al esquema que el enunciado no pide. El plan solo garantiza que, después de restaurar, la transferencia aparece completa o no aparece.

## 5. Procedimiento de recuperación (resumen)

1. Se toman el último respaldo completo y sus incrementales, en la sede central o en la Bodega Norte, según el desastre.
2. `pg_combinebackup` arma un respaldo completo sintético en el directorio destino.
3. Se configuran `restore_command` (para leer el WAL archivado) y, si hace falta, `recovery_target_time`.
4. Se arranca PostgreSQL. Reproduce el WAL hasta el punto pedido y queda listo para operar.
