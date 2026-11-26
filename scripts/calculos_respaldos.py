"""Cálculos del plan de respaldos de la Fase 6 (Proyecto III, Petit Monde).

Todos los datos de entrada salen del enunciado, salvo los marcados como
SUPUESTO. Unidades decimales: 1 GB = 1000 MB, 1 TB = 1000 GB.
"""

# ---------------------------------------------------------------------
# Datos del enunciado
# ---------------------------------------------------------------------
UMBRAL_DISCO_GB = 1000          # 1 TB antes de alertas críticas (R-04)
BASE_DATOS_GB = 1.2             # tablas
BASE_INDICES_GB = 0.4           # índices
CRECIMIENTO_MES_GB = 4.0        # bitácoras y reportes históricos
TRANSACCIONES_DIA = (15_000, 20_000)
WAL_KB_POR_TX = (2, 5)
WAL_DIA_MB = (100, 150)         # WAL diario declarado
FACTOR_PICO = 3.5               # +250 % en el peor caso (decisión D7)
FACTOR_INCREMENTALES_14D = 1.5  # 14 días de incrementales = 1.5 respaldos completos
HORAS_OPERACION = 16

# ---------------------------------------------------------------------
# Decisiones del plan
# ---------------------------------------------------------------------
SEGMENTO_WAL_MB = 16            # tamaño por defecto de un segmento WAL
ARCHIVE_TIMEOUT_MIN = 5         # cambio forzado de segmento
RETENCION_SEMANALES = 3         # cubren la cadena de 14 días de incrementales
RETENCION_MENSUALES = 6         # respaldos completos mensuales (auditoría)
RETENCION_WAL_DIAS = 21         # cubre el completo semanal más viejo (3 semanas)
VENTANA_NOCTURNA_H = 8          # SUPUESTO: operación 6:00-22:00; el completo va del sábado 22:00 al domingo 6:00
UMBRAL_ALERTA = 0.80            # alerta preventiva al 80 % del disco
VELOCIDAD_DISCO_MB_S = 100      # SUPUESTO: lectura/escritura sostenida al restaurar
INCREMENTALES_POR_CADENA = 6    # lunes a sábado después del completo del domingo


def tamano_completo(mes):
    """Tamaño de un respaldo completo físico (datos + índices) en el mes dado."""
    return BASE_DATOS_GB + BASE_INDICES_GB + CRECIMIENTO_MES_GB * mes


def wal_archivado_dia_gb():
    """Peor caso de WAL archivado por día con archive_timeout.

    Cada segmento cerrado antes de tiempo se archiva con su tamaño completo
    (16 MB). Con actividad las 24 horas, el servidor puede cerrar como máximo
    un segmento cada ARCHIVE_TIMEOUT_MIN minutos, además de los que se llenen
    solos. Si el WAL real de un intervalo es menor que un segmento, el máximo
    es un segmento por intervalo.
    """
    intervalos = 24 * 60 // ARCHIVE_TIMEOUT_MIN
    wal_real_pico_mb = WAL_DIA_MB[1] * FACTOR_PICO
    por_intervalo_mb = wal_real_pico_mb / intervalos
    segmentos_por_intervalo = max(1, -(-por_intervalo_mb // SEGMENTO_WAL_MB))
    return intervalos * segmentos_por_intervalo * SEGMENTO_WAL_MB / 1000


def ocupacion_sede_central(mes):
    """Espacio ocupado en el servidor de respaldos de la sede central."""
    f = tamano_completo(mes)
    semanales = RETENCION_SEMANALES * f
    mensuales = sum(tamano_completo(mes - k)
                    for k in range(min(RETENCION_MENSUALES, mes + 1)))
    incrementales = FACTOR_INCREMENTALES_14D * f * FACTOR_PICO
    wal = RETENCION_WAL_DIAS * wal_archivado_dia_gb()
    return {
        "completo": f,
        "semanales": semanales,
        "mensuales": mensuales,
        "incrementales": incrementales,
        "wal": wal,
        "total": semanales + mensuales + incrementales + wal,
    }


def ocupacion_fuera_de_sitio(mes):
    """Copia en la Bodega Norte: lo necesario para recuperar los últimos 14 días."""
    o = ocupacion_sede_central(mes)
    return o["semanales"] + o["incrementales"] + o["wal"]


def rto_estimado_min(mes):
    """Tiempo de E/S para restaurar en el peor día (sábado, cadena completa).

    pg_combinebackup lee el completo y los incrementales y escribe un
    completo sintético; después se reproduce como máximo un día de WAL.
    """
    f = tamano_completo(mes)
    incremental = FACTOR_INCREMENTALES_14D * f * FACTOR_PICO / 14
    leidos = f + INCREMENTALES_POR_CADENA * incremental + wal_archivado_dia_gb()
    escritos = f
    return (leidos + escritos) * 1000 / VELOCIDAD_DISCO_MB_S / 60


def mbps(gigabytes, horas):
    """Ancho de banda necesario para mover cierto volumen en cierto tiempo."""
    return gigabytes * 8000 / (horas * 3600)


def main():
    print("=== Verificación de los datos del WAL ===")
    for tx in TRANSACCIONES_DIA:
        for kb in WAL_KB_POR_TX:
            print(f"  {tx:>6} tx/día x {kb} KB = {tx * kb / 1000:6.1f} MB/día")
    print(f"  WAL declarado: {WAL_DIA_MB[0]}-{WAL_DIA_MB[1]} MB/día; "
          f"en pico (x{FACTOR_PICO}): {WAL_DIA_MB[0] * FACTOR_PICO:.0f}-"
          f"{WAL_DIA_MB[1] * FACTOR_PICO:.0f} MB/día")
    print(f"  WAL real en pico por hora de operación: "
          f"{WAL_DIA_MB[1] * FACTOR_PICO / HORAS_OPERACION:.1f} MB "
          f"(un segmento de {SEGMENTO_WAL_MB} MB tarda "
          f"{SEGMENTO_WAL_MB / (WAL_DIA_MB[1] * FACTOR_PICO / HORAS_OPERACION) * 60:.0f} min en llenarse)")
    print(f"  WAL archivado con archive_timeout = {ARCHIVE_TIMEOUT_MIN} min "
          f"(peor caso, 24 h): {wal_archivado_dia_gb():.2f} GB/día")
    print(f"  Retención de {RETENCION_WAL_DIAS} días: "
          f"{RETENCION_WAL_DIAS * wal_archivado_dia_gb():.1f} GB")

    print("\n=== Ocupación del servidor de respaldos (sede central), peor caso ===")
    print(f"{'Mes':>4} {'Completo':>9} {'Semanales':>10} {'Mensuales':>10} "
          f"{'Increm.':>8} {'WAL':>6} {'Total':>7} {'% de 1 TB':>9}")
    for mes in (0, 3, 6, 12, 18, 24):
        o = ocupacion_sede_central(mes)
        print(f"{mes:>4} {o['completo']:>9.1f} {o['semanales']:>10.1f} "
              f"{o['mensuales']:>10.1f} {o['incrementales']:>8.1f} {o['wal']:>6.1f} "
              f"{o['total']:>7.1f} {o['total'] / UMBRAL_DISCO_GB * 100:>8.1f}%")

    alerta = next(m for m in range(240)
                  if ocupacion_sede_central(m)["total"] >= UMBRAL_ALERTA * UMBRAL_DISCO_GB)
    limite = next(m for m in range(240)
                  if ocupacion_sede_central(m)["total"] >= UMBRAL_DISCO_GB)
    print(f"\n  Se alcanza el {UMBRAL_ALERTA:.0%} del disco en el mes {alerta} "
          f"y el 100 % en el mes {limite}.")

    for mes in (12, 24):
        razon = ocupacion_sede_central(mes)["total"] / (UMBRAL_ALERTA * UMBRAL_DISCO_GB)
        if razon <= 1:
            print(f"  Mes {mes}: queda bajo el {UMBRAL_ALERTA:.0%} sin comprimir")
        else:
            print(f"  Mes {mes}: para quedar bajo el {UMBRAL_ALERTA:.0%} haría falta "
                  f"comprimir {razon:.2f}:1")

    print("\n=== Copia fuera de sitio (Bodega Norte) ===")
    for mes in (12, 24):
        print(f"  Mes {mes}: {ocupacion_fuera_de_sitio(mes):.1f} GB")

    print(f"\n=== Tiempo de E/S de una restauración (disco a {VELOCIDAD_DISCO_MB_S} MB/s) ===")
    for mes in (0, 12, 24):
        print(f"  Mes {mes}: {rto_estimado_min(mes):.0f} min")

    print("\n=== Ancho de banda para la ventana nocturna ===")
    for mes in (12, 24):
        f = tamano_completo(mes)
        inc = FACTOR_INCREMENTALES_14D * f * FACTOR_PICO / 14
        print(f"  Mes {mes}: completo de {f:.1f} GB en {VENTANA_NOCTURNA_H} h = "
              f"{mbps(f, VENTANA_NOCTURNA_H):.1f} Mbps; incremental diario "
              f"(pico) de {inc:.1f} GB = {mbps(inc, VENTANA_NOCTURNA_H):.1f} Mbps")
    wal = wal_archivado_dia_gb()
    print(f"  WAL continuo: {wal:.2f} GB/día = {mbps(wal, 24) * 1000:.0f} kbps promedio")


if __name__ == "__main__":
    main()
