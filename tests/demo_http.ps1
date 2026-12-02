param([Parameter(Mandatory = $true)][string]$Servidor)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
$puerto = if ($env:TURNOS_PORT) { [int]$env:TURNOS_PORT } else { 8080 }
$base = "http://127.0.0.1:$puerto"
$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$cliente = [System.Net.Http.HttpClient]::new($handler)
$cliente.Timeout = [TimeSpan]::FromSeconds(3)
$proceso = $null

function Leer-Json([string]$Ruta) {
    return $cliente.GetStringAsync($base + $Ruta).GetAwaiter().GetResult() | ConvertFrom-Json
}

function Nueva-Reserva([int]$Inicio) {
    $pedido = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$base/api/turnos")
    $pedido.Headers.Add('Origin', $base)
    $body = @{ profesional = 1; servicio = 1; inicio = $Inicio } | ConvertTo-Json -Compress
    $pedido.Content = [System.Net.Http.StringContent]::new($body, [Text.Encoding]::UTF8, 'application/json')
    return $pedido
}

try {
    if (Get-NetTCPConnection -LocalPort $puerto -State Listen -ErrorAction SilentlyContinue) {
        throw "El puerto $puerto debe estar libre para la prueba HTTP."
    }
    $proceso = Start-Process -FilePath $Servidor -WindowStyle Hidden -PassThru
    $listo = $false
    for ($intento = 0; $intento -lt 50; $intento++) {
        if ($proceso.HasExited) { throw 'El servidor termino antes de responder.' }
        try {
            $listo = (Leer-Json '/health').status -eq 'ok'
        } catch {
            Start-Sleep -Milliseconds 100
        }
        if ($listo) { break }
    }
    if (!$listo) { throw 'GET /health no respondio.' }

    $html = $cliente.GetStringAsync("$base/").GetAwaiter().GetResult()
    if ($html -notmatch 'id="reserva"') { throw 'La pagina no contiene el formulario.' }
    if ($html -notmatch 'id="confirmar-reserva" type="submit"' -or $html -notmatch 'id="fecha-hoy" type="button"') {
        throw 'El formulario debe distinguir el boton Hoy de Confirmar reserva.'
    }
    $catalogo = Leer-Json '/api/catalogo'
    if ($catalogo.profesionales.Count -ne 2 -or $catalogo.servicios.Count -ne 2) {
        throw 'El catalogo de demo no tiene los datos previstos.'
    }
    $opciones = Leer-Json '/api/horarios?profesional=1&servicio=1'
    if (540 -notin $opciones.horarios.inicio -or 555 -notin $opciones.horarios.inicio) {
        throw 'Faltan los horarios iniciales.'
    }

    $primero = $cliente.SendAsync((Nueva-Reserva 540))
    $segundo = $cliente.SendAsync((Nueva-Reserva 555))
    $a = $primero.GetAwaiter().GetResult()
    $b = $segundo.GetAwaiter().GetResult()
    $estados = @([int]$a.StatusCode, [int]$b.StatusCode) | Sort-Object
    if (($estados -join ',') -ne '201,409') {
        throw "Se esperaba HTTP 201 y 409. Resultado $estados"
    }
    $creado = if ([int]$a.StatusCode -eq 201) { $a } else { $b }
    $turno = $creado.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    $agenda = @(Leer-Json '/api/turnos')
    if ($agenda.Count -ne 1 -or $agenda[0].id -ne $turno.id -or
        $agenda[0].inicio -ne $turno.inicio -or $agenda[0].fin -ne ($turno.inicio + 30)) {
        throw 'La agenda debe contener exactamente la reserva confirmada.'
    }
    Write-Output 'La demo sirvio el formulario, confirmo un turno y devolvio HTTP 409 para el cruce.'
} finally {
    $cliente.Dispose()
    if ($proceso -and !$proceso.HasExited) {
        Stop-Process -Id $proceso.Id
        $proceso.WaitForExit()
    }
}
