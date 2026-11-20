# Configuración local de PostgreSQL para el proyecto (se corre una sola vez).
# Uso: abrir PowerShell como administrador, ir a la carpeta del proyecto y ejecutar
#   powershell -ExecutionPolicy Bypass -File scripts\configurar_local.ps1
#
# Qué hace:
#   1. Inicia el servicio de PostgreSQL 18 si está detenido.
#   2. Pide la contraseña del usuario postgres y la guarda en pgpass.conf
#      (archivo estándar de PostgreSQL en %APPDATA%\postgresql) para que psql
#      se conecte sin volver a pedirla. Ese archivo queda fuera del repositorio.
#   3. Crea la base de datos petit_monde si no existe.

$ErrorActionPreference = "Stop"
$pgBin    = "D:\PostgreSQL\bin"
$psql     = Join-Path $pgBin "psql.exe"
$servicio = "postgresql-x64-18"
$puerto   = 5432
$baseDatos = "petit_monde"

# 1. servicio
$svc = Get-Service $servicio
if ($svc.Status -ne "Running") {
    Write-Host "Iniciando el servicio $servicio..."
    try {
        Start-Service $servicio
    } catch {
        Write-Host "No se pudo iniciar el servicio. Abra PowerShell como administrador y vuelva a ejecutar el script." -ForegroundColor Red
        exit 1
    }
}
Write-Host "Servicio de PostgreSQL en ejecución." -ForegroundColor Green

# 2. contraseña de postgres en pgpass.conf
$seguro = Read-Host "Contraseña del usuario postgres" -AsSecureString
$clave  = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($seguro))

$carpeta = Join-Path $env:APPDATA "postgresql"
$archivo = Join-Path $carpeta "pgpass.conf"
New-Item -ItemType Directory -Force $carpeta | Out-Null

# en pgpass los caracteres : y \ de la contraseña se escapan con \
$claveEscapada = $clave.Replace("\", "\\").Replace(":", "\:")
$linea = "localhost:${puerto}:*:postgres:$claveEscapada"

# se reemplaza la línea anterior de postgres en localhost, si existía
$otras = @()
if (Test-Path $archivo) {
    $otras = Get-Content $archivo | Where-Object { $_ -notmatch "^localhost:${puerto}:\*:postgres:" }
}
# UTF-8 sin BOM: libpq no reconoce la primera línea si el archivo trae BOM
[IO.File]::WriteAllLines($archivo, [string[]]($otras + $linea), (New-Object Text.UTF8Encoding($false)))

# prueba de conexión
& $psql -h localhost -p $puerto -U postgres -d postgres -w -tAc "select version();"
if ($LASTEXITCODE -ne 0) {
    Write-Host "La contraseña no funcionó. Vuelva a ejecutar el script." -ForegroundColor Red
    exit 1
}

# 3. base de datos
$existe = & $psql -h localhost -p $puerto -U postgres -d postgres -w -tAc "select 1 from pg_database where datname = '$baseDatos';"
if ($existe -ne "1") {
    & $psql -h localhost -p $puerto -U postgres -d postgres -w -c "create database $baseDatos;"
}
Write-Host "Listo: base de datos '$baseDatos' disponible en localhost:$puerto." -ForegroundColor Green
