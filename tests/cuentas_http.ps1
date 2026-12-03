param([Parameter(Mandatory = $true)][string]$Servidor,
      [int]$Puerto = 18081,
      [string]$PsqlPrueba)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
if (Get-NetTCPConnection -LocalPort $Puerto -State Listen -ErrorAction SilentlyContinue) {
    throw "El puerto $Puerto debe estar libre."
}
$env:TURNOS_PORT = "$Puerto"
$env:TURNOS_POSTGRES = '1'
$base = "http://127.0.0.1:$Puerto"
$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$cliente = [System.Net.Http.HttpClient]::new($handler)
$cliente.Timeout = [TimeSpan]::FromSeconds(5)
$proceso = $null
$diaBase = (Get-Date).Date.AddDays(7)
$fechaPrueba = $diaBase.ToString('yyyy-MM-dd')

function Nuevo-Pedido($ruta, $datos = $null, $csrf = '', $origen = $base) {
    if ($ruta -like '/api/horarios?*' -and $ruta -notmatch '[?&]fecha=') {
        $ruta += "&fecha=$fechaPrueba"
    }
    if ($ruta -eq '/api/turnos' -and $null -ne $datos -and !$datos.ContainsKey('fecha')) {
        $datos = $datos + @{fecha = $fechaPrueba}
    }
    $metodo = if ($null -eq $datos) { [System.Net.Http.HttpMethod]::Get } else { [System.Net.Http.HttpMethod]::Post }
    $pedido = [System.Net.Http.HttpRequestMessage]::new($metodo, "$base$ruta")
    if ($null -ne $datos) {
        $pedido.Headers.Add('Origin', $origen)
        $pedido.Headers.Add('X-Turnos-Request', '1')
        if ($csrf) { $pedido.Headers.Add('X-CSRF-Token', $csrf) }
        $json = $datos | ConvertTo-Json -Compress -Depth 8
        $pedido.Content = [System.Net.Http.StringContent]::new($json, [Text.Encoding]::UTF8, 'application/json')
    }
    return $pedido
}

function Peticion($ruta, $codigo, $datos = $null, $csrf = '', $origen = $base) {
    $pedido = Nuevo-Pedido $ruta $datos $csrf $origen
    $resp = $cliente.SendAsync($pedido).GetAwaiter().GetResult()
    try {
        $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if ([int]$resp.StatusCode -ne $codigo) {
            $detalle = if ($ruta -eq '/api/turnos' -and $datos) {
                " Fecha $($datos.fecha), inicio $($datos.inicio), profesional $($datos.profesional)."
            } else { '' }
            throw "$ruta devolvio $([int]$resp.StatusCode). Se esperaba $codigo. Linea $($MyInvocation.ScriptLineNumber).$detalle"
        }
        $decodificado = ConvertFrom-Json -InputObject $body
        return $decodificado
    } finally {
        $resp.Dispose()
        $pedido.Dispose()
    }
}

function Iniciar-Servidor {
    $script:proceso = Start-Process -FilePath $Servidor -WindowStyle Hidden -PassThru
    $listo = $false
    for ($i = 0; $i -lt 30; $i++) {
        if ($proceso.HasExited) { throw 'El servidor con cuentas no arranco.' }
        try {
            $listo = (Peticion '/health' 200).postgres_al_arrancar -eq 'ok'
        } catch {
            Start-Sleep -Milliseconds 100
        }
        if ($listo) { break }
    }
    if (!$listo) { throw 'La conexion a PostgreSQL no se pudo verificar.' }
}

try {
    Iniciar-Servidor
    $html = $cliente.GetStringAsync("$base/").GetAwaiter().GetResult()
    if ($html -notmatch 'id="alta-profesional" hidden' -or $html -match 'id="aceptar-invitacion"') {
        throw 'El formulario de alta debe quedar oculto hasta verificar el permiso de encargado.'
    }
    if ($html -notmatch 'data-grupo="local"' -or $html -notmatch 'data-vista="personal"' -or
        $html -notmatch 'data-vista="agenda"' -or $html -notmatch 'data-grupo="turnos"') {
        throw 'Faltan las vistas separadas del personal.'
    }
    if ((Peticion '/api/sesion' 200).autenticado) { throw 'Se esperaba una sesion anonima.' }
    $reserva = @{profesional = 1; servicio = 1; inicio = 540}
    $null = Peticion '/api/turnos' 401 $reserva
    $null = Peticion '/api/turnos' 401
    $null = Peticion '/api/mis-turnos' 401
    $null = Peticion '/api/agenda-profesional' 401
    $null = Peticion "/api/agenda-general?fecha=$fechaPrueba" 401
    $null = Peticion '/api/personal/profesionales' 401 @{email = 'prueba@example.invalid'}
    $null = Peticion '/api/mis-turnos/cancelar' 401 @{id = 1}
    $email = "prueba-$([Guid]::NewGuid().ToString('N'))@example.invalid"
    $cuenta = @{ email = $email; nombre = 'Prueba'; clave = [Guid]::NewGuid().ToString('N').Substring(0, 6) }
    $null = Peticion '/api/registro' 400 @{email = $email; nombre = 'Prueba'; clave = '12345'}
    $null = Peticion '/api/registro' 403 $cuenta '' 'http://example.invalid'
    $null = Peticion '/api/registro' 201 ($cuenta + @{encargado = $true; profesional = $true})
    $null = Peticion '/api/registro' 409 $cuenta
    $null = Peticion '/api/login' 401 @{email = $email; clave = 'incorrecta'}
    $sesion = Peticion '/api/login' 200 $cuenta
    if (!$sesion.autenticado -or $sesion.usuario.nombre -ne 'Prueba' -or !$sesion.csrf) {
        throw 'La respuesta de login no contiene la sesion esperada.'
    }
    if (!(Peticion '/api/sesion' 200).autenticado) { throw 'No se restauro la sesion con la cookie.' }
    $null = Peticion '/api/turnos' 403 $reserva
    $guardado = Peticion '/api/turnos' 201 $reserva $sesion.csrf
    if ($guardado.inicio -ne 540 -or $guardado.fin -ne 570) {
        throw 'El inicio o fin guardado no coincide con la duracion.'
    }
    $reprogramar = '/api/mis-turnos/reprogramar'
    $fechaAlternativa = $diaBase.AddDays(1).ToString('yyyy-MM-dd')
    $opcionesCambio = Peticion "${reprogramar}?id=$($guardado.id)&fecha=$fechaAlternativa" 200
    if (540 -notin $opcionesCambio.horarios.inicio) { throw 'No se ofrecio una fecha futura al reprogramar.' }
    $intentoCambio = @{id = $guardado.id; fecha = $fechaAlternativa; inicio = 540}
    $null = Peticion $reprogramar 403 $intentoCambio
    $cambiado = Peticion $reprogramar 200 $intentoCambio $sesion.csrf
    if ($cambiado.id -ne $guardado.id -or $cambiado.fecha -ne $fechaAlternativa) {
        throw 'No se actualizo la misma reserva al reprogramar.'
    }
    $horarioLiberado = Peticion '/api/horarios?profesional=1&servicio=1' 200
    if (540 -notin $horarioLiberado.horarios.inicio) { throw 'No se libero el horario original.' }
    $bloqueante = Peticion '/api/turnos' 201 $reserva $sesion.csrf
    $intentoCambio.fecha = $fechaPrueba
    $null = Peticion $reprogramar 409 $intentoCambio $sesion.csrf
    $todavia = (Peticion '/api/mis-turnos' 200).turnos | Where-Object id -eq $guardado.id
    if ($todavia.fecha -ne $fechaAlternativa -or $todavia.inicio -ne 540) {
        throw 'El intento fallido cambio la reserva original.'
    }
    $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $bloqueante.id} $sesion.csrf
    $null = Peticion $reprogramar 200 $intentoCambio $sesion.csrf
    Write-Output 'Reprogramacion atomica: mismo identificador, horario liberado y reserva conservada ante conflicto.'
    $null = Peticion '/api/logout' 403 @{}
    $null = Peticion '/api/logout' 200 @{} $sesion.csrf
    if ((Peticion '/api/sesion' 200).autenticado) { throw 'La sesion sigue activa despues de salir.' }
    $null = Peticion '/api/turnos' 401 $reserva $sesion.csrf

    Stop-Process -Id $proceso.Id
    $proceso.WaitForExit()
    Iniciar-Servidor
    $sesion = Peticion '/api/login' 200 $cuenta
    $privados = Peticion '/api/mis-turnos' 200
    if ($privados.cliente -ne $sesion.usuario.id -or $privados.turnos.Count -ne 1 -or
        $privados.turnos[0].id -ne $guardado.id -or !$privados.puede_cancelar) {
        throw 'La reserva no se recupero despues de reiniciar.'
    }
    $horarios = Peticion '/api/horarios?profesional=1&servicio=1' 200
    if (540 -in $horarios.horarios.inicio -or 570 -notin $horarios.horarios.inicio) {
        throw 'La disponibilidad no refleja el turno persistido.'
    }

    $pedidoSofia = Nuevo-Pedido '/api/turnos' @{profesional = 1; servicio = 1; inicio = 600} $sesion.csrf
    $pedidoNico = Nuevo-Pedido '/api/turnos' @{profesional = 2; servicio = 1; inicio = 600} $sesion.csrf
    $tareaSofia = $cliente.SendAsync($pedidoSofia)
    $tareaNico = $cliente.SendAsync($pedidoNico)
    $respuestaSofia = $tareaSofia.GetAwaiter().GetResult()
    $respuestaNico = $tareaNico.GetAwaiter().GetResult()
    try {
        $codigos = @([int]$respuestaSofia.StatusCode, [int]$respuestaNico.StatusCode) | Sort-Object
        if (($codigos -join ',') -ne '201,409') {
            throw 'Un cliente no puede confirmar cruces con profesionales diferentes.'
        }
        $ganadora = if ([int]$respuestaSofia.StatusCode -eq 201) { $respuestaSofia } else { $respuestaNico }
        $rechazada = if ([int]$respuestaSofia.StatusCode -eq 409) { $respuestaSofia } else { $respuestaNico }
        $guardadoEnCruce = $ganadora.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
        $errorCruce = $rechazada.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
        if ($errorCruce.error -notmatch 'superpone') { throw 'El error no identifica el cruce del cliente.' }
    } finally {
        $respuestaSofia.Dispose()
        $respuestaNico.Dispose()
        $pedidoSofia.Dispose()
        $pedidoNico.Dispose()
    }
    $otroProfesional = 3 - $guardadoEnCruce.profesional
    $opciones = Peticion "/api/horarios?profesional=$otroProfesional&servicio=1" 200
    if (600 -in $opciones.horarios.inicio) { throw 'Se ofrece un horario que pisa otro turno del cliente.' }
    $consecutivo = Peticion '/api/turnos' 201 @{
        profesional = $otroProfesional; servicio = 1; inicio = $guardadoEnCruce.fin
    } $sesion.csrf
    $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $guardadoEnCruce.id} $sesion.csrf
    $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $consecutivo.id} $sesion.csrf
    Write-Output 'Cruce por cliente bloqueado con dos profesionales y turnos consecutivos permitidos.'

    $clienteInicial = $cliente
    $otroHandler = [System.Net.Http.HttpClientHandler]::new()
    $otroHandler.UseProxy = $false
    $cliente = [System.Net.Http.HttpClient]::new($otroHandler)
    try {
        $otraCuenta = @{email = "otro-$([Guid]::NewGuid().ToString('N'))@example.invalid"
            nombre = 'Otro cliente'; clave = [Guid]::NewGuid().ToString('N')}
        $null = Peticion '/api/registro' 201 $otraCuenta
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        if (@(Peticion '/api/turnos' 200).Count -ne 0) { throw 'Otro cliente pudo ver un turno ajeno.' }
        $privados = Peticion '/api/mis-turnos' 200
        if ($privados.cliente -ne $otraSesion.usuario.id -or $privados.turnos.Count -ne 0) {
            throw 'La cuenta nueva debe recibir su propia agenda vacia.'
        }
        $rutaCancelar = '/api/mis-turnos/cancelar'
        $cancelacion = @{id = $guardado.id}
        $null = Peticion $rutaCancelar 404 $cancelacion $otraSesion.csrf
        $null = Peticion "${reprogramar}?id=$($guardado.id)&fecha=$fechaPrueba" 404
        $null = Peticion $reprogramar 404 $intentoCambio $otraSesion.csrf
        $horariosDelProfesional = Peticion '/api/horarios?profesional=1&servicio=1' 200
        if (540 -in $horariosDelProfesional.horarios.inicio) {
            throw 'Se ofrece el horario ocupado del profesional a otra cuenta.'
        }
        $null = Peticion '/api/turnos' 409 $reserva $otraSesion.csrf

        $pedidoA = Nuevo-Pedido '/api/turnos' @{profesional = 2; servicio = 1; inicio = 600} $sesion.csrf
        $pedidoB = Nuevo-Pedido '/api/turnos' @{profesional = 2; servicio = 1; inicio = 615} $otraSesion.csrf
        $tareaA = $clienteInicial.SendAsync($pedidoA)
        $tareaB = $cliente.SendAsync($pedidoB)
        $respA = $tareaA.GetAwaiter().GetResult()
        $respB = $tareaB.GetAwaiter().GetResult()
        try {
            $estados = @([int]$respA.StatusCode, [int]$respB.StatusCode) | Sort-Object
            if (($estados -join ',') -ne '201,409') {
                throw "Se esperaba HTTP 201 y 409. Resultado $estados"
            }
            $ganadora = if ([int]$respA.StatusCode -eq 201) { $respA } else { $respB }
            $turno = $ganadora.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
            if ($turno.fin - $turno.inicio -ne 45) { throw 'No se guardo la duracion de Nico.' }
        } finally {
            $respA.Dispose()
            $respB.Dispose()
            $pedidoA.Dispose()
            $pedidoB.Dispose()
        }
    } finally {
        $cliente.Dispose()
        $cliente = $clienteInicial
    }
    $null = Peticion $rutaCancelar 403 $cancelacion
    $null = Peticion $rutaCancelar 400 @{id = 0} $sesion.csrf
    $null = Peticion $rutaCancelar 404 @{id = 999999} $sesion.csrf
    if (!(Peticion $rutaCancelar 200 $cancelacion $sesion.csrf).cancelado) {
        throw 'No se confirmo la cancelacion.'
    }
    $null = Peticion $rutaCancelar 200 $cancelacion $sesion.csrf
    if ($guardado.id -in (Peticion '/api/mis-turnos' 200).turnos.id) {
        throw 'El turno cancelado sigue en la lista de activos.'
    }
    $horarios = Peticion '/api/horarios?profesional=1&servicio=1' 200
    if (540 -notin $horarios.horarios.inicio) { throw 'No se libero el horario.' }

    $otraSesion = Peticion '/api/login' 200 $otraCuenta
    $nuevaReserva = Peticion '/api/turnos' 201 $reserva $otraSesion.csrf
    $privados = Peticion '/api/mis-turnos' 200
    if ($privados.cliente -ne $otraSesion.usuario.id -or $guardado.id -in $privados.turnos.id -or
        $nuevaReserva.id -notin $privados.turnos.id) {
        throw 'La sesion anterior sigue exponiendo reservas tras cambiar de cuenta.'
    }
    Write-Output 'Autenticacion, privacidad, concurrencia y cancelacion con reapertura de horario verificadas.'
    if ($PsqlPrueba) {
        $permisos = Peticion '/api/personal' 200
        if ($permisos.encargado -or $permisos.profesional) { throw 'El registro otorgo permisos de personal.' }
        $alta = '/api/personal/profesionales'
        $destino = @{email = $otraCuenta.email.ToUpperInvariant()}
        $null = Peticion $alta 403 $destino $otraSesion.csrf

        $sesion = Peticion '/api/login' 200 $cuenta
        $permisos = Peticion '/api/personal' 200
        if ($permisos.encargado -or $permisos.profesional) { throw 'El registro otorgo permisos de personal.' }
        if ($env:PGPORT -ne '55439') { throw 'La preparacion del encargado requiere la base temporal.' }
        $cuenta.email | & $PsqlPrueba -X -w -h 127.0.0.1 -U prueba_admin -d turnos_dev -f db/configurar_encargado.psql
        if ($LASTEXITCODE -ne 0) { throw 'No se pudo preparar al encargado de prueba.' }
        if (!(Peticion '/api/personal' 200).encargado) { throw 'El encargado no tiene su permiso.' }
        $reservaEncargado = Peticion '/api/turnos' 201 @{
            profesional = 1; servicio = 1; inicio = 675
        } $sesion.csrf
        $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $reservaEncargado.id} $sesion.csrf
        $turnoLibre = @{profesional = 1; servicio = 1; inicio = 600}
        $null = Peticion $alta 403 $destino
        $null = Peticion $alta 404 @{email = 'sin-cuenta@example.invalid'} $sesion.csrf
        $null = Peticion $alta 201 @{email = $cuenta.email} $sesion.csrf
        $roles = Peticion '/api/personal' 200
        if (!$roles.encargado -or !$roles.profesional) { throw 'El alta propia altero el rol de encargado.' }
        $null = Peticion '/api/mis-turnos' 200

        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $catalogo = Peticion '/api/catalogo' 200
        if ($catalogo.profesionales.Count -ne 1 -or $catalogo.profesionales[0].nombre -ne $cuenta.nombre) {
            throw 'El catalogo debe ofrecer al unico profesional habilitado.'
        }
        $idEncargado = $catalogo.profesionales[0].id
        $sesion = Peticion '/api/login' 200 $cuenta
        $null = Peticion $alta 201 $destino $sesion.csrf
        if (!(Peticion $alta 200 $destino $sesion.csrf).ya_habilitado) {
            throw 'Repetir el alta debe conservar el perfil.'
        }
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        if (!(Peticion '/api/personal' 200).profesional) { throw 'El acceso directo no se activo.' }
        $null = Peticion '/api/logout' 200 @{} $otraSesion.csrf
        Stop-Process -Id $proceso.Id
        $proceso.WaitForExit()
        Iniciar-Servidor
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $roles = Peticion '/api/personal' 200
        if ($roles.encargado -or !$roles.profesional) { throw 'El rol de profesional no persiste al volver a entrar.' }
        $null = Peticion $alta 403 $destino $otraSesion.csrf
        $catalogo = Peticion '/api/catalogo' 200
        if ($catalogo.profesionales.Count -ne 1 -or $catalogo.profesionales[0].id -ne $idEncargado) {
            throw 'El profesional no se debe ver a si mismo al reservar.'
        }
        $null = Peticion '/api/turnos' 201 @{
            profesional = $idEncargado; servicio = 1; inicio = 810
        } $otraSesion.csrf

        $sesion = Peticion '/api/login' 200 $cuenta
        $catalogo = Peticion '/api/catalogo' 200
        $idInvitado = $catalogo.profesionales[0].id
        $turnoLibre.profesional = $idInvitado
        $null = Peticion '/api/turnos' 403 @{profesional = $idEncargado; servicio = 1; inicio = 660} $sesion.csrf
        $reservaEncargado = Peticion '/api/turnos' 201 @{profesional = $idInvitado; servicio = 1; inicio = 660} $sesion.csrf
        $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $reservaEncargado.id} $sesion.csrf
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $null = Peticion '/api/turnos' 403 $turnoLibre $otraSesion.csrf
        $terceraCuenta = @{email = "cliente-$([Guid]::NewGuid().ToString('N'))@example.invalid"
            nombre = 'Cliente'; clave = [Guid]::NewGuid().ToString('N')}
        $null = Peticion '/api/registro' 201 $terceraCuenta
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $catalogo = Peticion '/api/catalogo' 200
        if ($catalogo.profesionales.Count -ne 2 -or $idInvitado -notin $catalogo.profesionales.id) {
            throw 'El nuevo cliente no ve al profesional invitado.'
        }
        $horariosInvitado = Peticion "/api/horarios?profesional=$idInvitado&servicio=1" 200
        if (600 -notin $horariosInvitado.horarios.inicio) { throw 'El profesional invitado no ofrece horarios.' }
        $entregado = Peticion '/api/turnos' 201 $turnoLibre $sesionCliente.csrf
        $null = Peticion '/api/agenda-profesional' 403
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $agendaProfesional = Peticion '/api/agenda-profesional' 200
        if ($agendaProfesional.usuario -ne $otraSesion.usuario.id -or
            $agendaProfesional.turnos.Count -ne 1 -or $agendaProfesional.turnos[0].id -ne $entregado.id -or
            $agendaProfesional.turnos[0].inicio -ne 600 -or $agendaProfesional.turnos[0].fin -ne 630 -or
            $agendaProfesional.turnos[0].nombre_cliente -ne $terceraCuenta.nombre) {
            throw 'La agenda profesional debe mostrar exclusivamente el turno reservado con el profesional.'
        }
        $propios = Peticion '/api/mis-turnos' 200
        if ($entregado.id -in $propios.turnos.id -or
            !($propios.turnos | Where-Object { $_.id -eq $nuevaReserva.id -and $_.de_prueba })) {
            throw 'Las reservas como cliente y los turnos profesionales no deben mezclarse.'
        }
        $sesion = Peticion '/api/login' 200 $cuenta
        $agendaEncargado = Peticion '/api/agenda-profesional' 200
        if ($agendaEncargado.usuario -ne $sesion.usuario.id -or $entregado.id -in $agendaEncargado.turnos.id) {
            throw 'Otro profesional pudo ver un turno que no le correspondia.'
        }
        Write-Output 'Alta directa, roles persistidos, catalogo de profesionales y autorreserva bloqueada.'
        Write-Output 'Agenda profesional, privacidad y separacion de reservas de prueba verificadas.'

        $catalogoAdmin = @(Peticion '/api/servicios-admin' 200)
        if (1 -notin $catalogoAdmin.id) { throw 'No se encontro Corte en el catalogo editable.' }
        $null = Peticion '/api/servicios-admin' 200 @{id = 1; nombre = 'Corte'; minutos = 40; activo = $true} $sesion.csrf
        $null = Peticion '/api/servicios-admin' 200 @{id = 0; nombre = 'Barba'; minutos = 25; activo = $true} $sesion.csrf
        $barba = Peticion '/api/servicios-admin' 200 | Where-Object nombre -eq 'Barba'
        if (!$barba -or $barba.minutos -ne 25) { throw 'No se agrego el nuevo servicio.' }
        $dia = $diaBase.AddDays(1)
        $fechaNueva = $dia.ToString('yyyy-MM-dd')
        $diaIso = (([int]$dia.DayOfWeek + 6) % 7) + 1
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $null = Peticion '/api/servicios-admin' 403
        $config = Peticion '/api/configuracion-profesional' 200
        if (1 -notin $config.servicios.id) { throw 'Faltan servicios en la configuracion del profesional.' }
        $cambio = @{
            jornadas = @(
                @{dia = $diaIso; inicio = 600; fin = 960; descanso = $false},
                @{dia = $diaIso; inicio = 720; fin = 780; descanso = $true}
            )
            bloqueos = @(@{ inicio = "${fechaNueva}T11:00"; fin = "${fechaNueva}T11:30" })
            servicios = @(
                @{id = 1; habilitado = $true; propios = $null},
                @{id = 2; habilitado = $false; propios = $null},
                @{id = $barba.id; habilitado = $true; propios = $null}
            )
        }
        $null = Peticion '/api/configuracion-profesional' 403 $cambio
        $null = Peticion '/api/configuracion-profesional' 200 $cambio $otraSesion.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $null = Peticion '/api/configuracion-profesional' 403
        $rutaDia = "/api/horarios?profesional=$idInvitado&servicio=1&fecha=$fechaNueva"
        $disponibles = Peticion $rutaDia 200
        if ($disponibles.minutos -ne 40 -or 600 -notin $disponibles.horarios.inicio -or
            585 -in $disponibles.horarios.inicio -or 645 -in $disponibles.horarios.inicio -or
            660 -in $disponibles.horarios.inicio -or 720 -in $disponibles.horarios.inicio -or
            930 -in $disponibles.horarios.inicio -or 780 -notin $disponibles.horarios.inicio) {
            throw 'La jornada, el descanso, el bloqueo o la duracion por defecto no se aplicaron.'
        }
        if ((Peticion "/api/horarios?profesional=$idInvitado&servicio=1&fecha=$fechaPrueba" 200).horarios.Count) {
            throw 'Un dia sin jornada debe estar cerrado.'
        }
        $pedidoNuevo = @{profesional = $idInvitado; servicio = 1; inicio = 600; fecha = $fechaNueva}
        $conDefault = Peticion '/api/turnos' 201 $pedidoNuevo $sesionCliente.csrf
        if ($conDefault.fin -ne 640 -or $conDefault.fecha -ne $fechaNueva) { throw 'La reserva guardo otra fecha o duracion.' }
        $null = Peticion '/api/turnos' 409 @{
            profesional = $idInvitado; servicio = 1; inicio = 600; fecha = '2000-01-01'
        } $sesionCliente.csrf
        $null = Peticion '/api/horarios?profesional=1&servicio=1&fecha=2026-02-30' 400

        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $cambio.servicios[0].propios = 45
        $null = Peticion '/api/configuracion-profesional' 200 $cambio $otraSesion.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $disponibles = Peticion $rutaDia 200
        if ($disponibles.minutos -ne 45) { throw 'No se aplico la duracion propia.' }
        $misTurnos = (Peticion '/api/mis-turnos' 200).turnos
        $anterior = $misTurnos | Where-Object id -eq $entregado.id
        $guardadoConDefault = $misTurnos | Where-Object id -eq $conDefault.id
        if ($anterior.fin -ne 630 -or $guardadoConDefault.fin -ne 640) {
            throw 'Editar las duraciones cambio reservas existentes.'
        }
        $conPropia = Peticion '/api/turnos' 201 @{
            profesional = $idInvitado; servicio = 1; inicio = 780; fecha = $fechaNueva
        } $sesionCliente.csrf
        if ($conPropia.fin -ne 825) { throw 'El servidor no calculo la duracion propia al reservar.' }
        $hoyLocal = (Peticion '/api/catalogo' 200).hoy
        $diaHoy = [datetime]::ParseExact($hoyLocal, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $cambio.jornadas = @(@{dia = (([int]$diaHoy.DayOfWeek + 6) % 7) + 1
            inicio = 0; fin = 1440; descanso = $false})
        $null = Peticion '/api/configuracion-profesional' 200 $cambio $otraSesion.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $horariosHoy = Peticion "/api/horarios?profesional=$idInvitado&servicio=1&fecha=$hoyLocal" 200
        if (0 -in $horariosHoy.horarios.inicio) { throw 'Se ofrecio un horario transcurrido de hoy.' }
        $null = Peticion '/api/turnos' 409 @{
            profesional = $idInvitado; servicio = 1; inicio = 0; fecha = $hoyLocal
        } $sesionCliente.csrf
        if ($horariosHoy.horarios.Count) {
            $siguiente = $horariosHoy.horarios[-1]
            $turnoHoy = Peticion '/api/turnos' 201 @{
                profesional = $idInvitado; servicio = 1; inicio = $siguiente.inicio; fecha = $hoyLocal
            } $sesionCliente.csrf
            if ($turnoHoy.fecha -ne $hoyLocal -or $turnoHoy.fin -ne $siguiente.fin) {
                throw 'La reserva del mismo dia no conserva su fecha y hora.'
            }
            Write-Output 'Reserva futura para el mismo dia confirmada.'
        } else {
            Write-Output 'La prueba de reserva para hoy requiere tiempo suficiente antes de medianoche.'
        }
        Write-Output 'Fechas, jornadas, descansos, bloqueos, catalogo editable y duraciones verificadas.'
        $fechaLocalPrueba = $diaBase.AddDays(2)
        $fechaLocalTexto = $fechaLocalPrueba.ToString('yyyy-MM-dd')
        $diaLocalIso = (([int]$fechaLocalPrueba.DayOfWeek + 6) % 7) + 1
        $diaPosterior = $fechaLocalPrueba.AddDays(1).ToString('yyyy-MM-dd')
        $rutaLocal = '/api/configuracion-local'
        $null = Peticion $rutaLocal 403
        $salon = @{
            nombre = 'Peluqueria & Estetica <Prueba>'; jornadas = @(@{dia = $diaLocalIso; inicio = 840; fin = 1080; descanso = $false})
            bloqueos = @()
        }
        $null = Peticion $rutaLocal 403 $salon $sesionCliente.csrf
        $sesion = Peticion '/api/login' 200 $cuenta
        if ((Peticion '/api/configuracion-profesional' 200).horario_propio) {
            throw 'El profesional nuevo debe usar el horario del local.'
        }
        $null = Peticion $rutaLocal 200
        $null = Peticion $rutaLocal 200 $salon $sesion.csrf
        if ((Peticion '/api/catalogo' 200).negocio.nombre -ne $salon.nombre) {
            throw 'El nombre de la peluqueria no se actualizo en el catalogo publico.'
        }
        $htmlInicial = $cliente.GetStringAsync("$base/").GetAwaiter().GetResult()
        if ($htmlInicial -notmatch '<h1 id="negocio">Peluqueria &amp; Estetica &lt;Prueba&gt;</h1>' -or
            $htmlInicial -notmatch '<title>Turnos \| Peluqueria &amp; Estetica &lt;Prueba&gt;</title>') {
            throw 'El nombre del local no viene escapado en la primera respuesta HTML.'
        }
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $cambio.horario_propio = $true
        $cambio.jornadas = @(@{dia = $diaLocalIso; inicio = 540; fin = 660; descanso = $false})
        $null = Peticion '/api/configuracion-profesional' 200 $cambio $otraSesion.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $rutaHeredada = "/api/horarios?profesional=$idEncargado&servicio=1&fecha=$fechaLocalTexto"
        $rutaPropia = "/api/horarios?profesional=$idInvitado&servicio=1&fecha=$fechaLocalTexto"
        $heredados = Peticion $rutaHeredada 200
        $propios = Peticion $rutaPropia 200
        if (840 -notin $heredados.horarios.inicio -or 540 -in $heredados.horarios.inicio -or
            540 -notin $propios.horarios.inicio -or 840 -in $propios.horarios.inicio) {
            throw 'El horario del local y el horario propio no se aplicaron correctamente.'
        }
        $antesDelCierre = Peticion '/api/turnos' 201 @{
            profesional = $idEncargado; servicio = 1; inicio = 840; fecha = $fechaLocalTexto
        } $sesionCliente.csrf
        $sesion = Peticion '/api/login' 200 $cuenta
        $salon.bloqueos = @(@{inicio = "${fechaLocalTexto}T00:00"; fin = "${diaPosterior}T00:00"})
        $null = Peticion $rutaLocal 200 $salon $sesion.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        if ((Peticion $rutaHeredada 200).horarios.Count -or (Peticion $rutaPropia 200).horarios.Count) {
            throw 'Un cierre general debe bloquear a todos los profesionales.'
        }
        $null = Peticion '/api/turnos' 409 @{
            profesional = $idInvitado; servicio = 1; inicio = 540; fecha = $fechaLocalTexto
        } $sesionCliente.csrf
        if ($antesDelCierre.id -notin (Peticion '/api/mis-turnos' 200).turnos.id) {
            throw 'El cierre general altero una reserva confirmada.'
        }
        $sesion = Peticion '/api/login' 200 $cuenta
        $salon.bloqueos = @()
        $null = Peticion $rutaLocal 200 $salon $sesion.csrf
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $cambio.horario_propio = $false
        $null = Peticion '/api/configuracion-profesional' 200 $cambio $otraSesion.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        if (900 -notin (Peticion $rutaPropia 200).horarios.inicio) {
            throw 'Volver a usar el horario del local no restauro la disponibilidad comun.'
        }
        Write-Output 'Nombre publico, horario compartido, excepciones y cierres generales verificados.'
        $segundoDelDia = Peticion '/api/turnos' 201 @{
            profesional = $idInvitado; servicio = 1; inicio = 900; fecha = $fechaLocalTexto
        } $sesionCliente.csrf
        $agendaGeneral = "/api/agenda-general?fecha=$fechaLocalTexto"
        $null = Peticion $agendaGeneral 403
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        $null = Peticion $agendaGeneral 403
        $sesion = Peticion '/api/login' 200 $cuenta
        $todos = Peticion $agendaGeneral 200
        if ($todos.turnos.Count -ne 2 -or $todos.turnos[0].id -ne $antesDelCierre.id -or
            $todos.turnos[1].id -ne $segundoDelDia.id -or $todos.turnos[0].nombre_cliente -ne $terceraCuenta.nombre -or
            $idEncargado -notin $todos.profesionales.id -or $idInvitado -notin $todos.profesionales.id) {
            throw 'La agenda general no muestra correctamente los turnos ordenados del dia.'
        }
        $filtrado = Peticion "$agendaGeneral&profesional=$idInvitado" 200
        if ($filtrado.turnos.Count -ne 1 -or $filtrado.turnos[0].id -ne $segundoDelDia.id) {
            throw 'Fallo el filtro de profesional de la agenda general.'
        }
        $vacio = Peticion "/api/agenda-general?fecha=$diaPosterior" 200
        if ($vacio.turnos.Count) { throw 'La agenda general mezclo fechas diferentes.' }
        $null = Peticion '/api/agenda-general?fecha=2026-02-30' 400
        Write-Output 'Agenda general por fecha y profesional, orden y permisos verificados.'

        $nombreNuevo = 'Segundo negocio'
        $cuentaB = @{email = "encargado-b-$([Guid]::NewGuid().ToString('N'))@example.invalid"
            nombre = 'Encargado B'; clave = [Guid]::NewGuid().ToString('N')}
        $null = Peticion '/api/registro' 201 $cuentaB
        $null = Peticion '/api/login' 200 $cuentaB
        $provision = @($nombreNuevo, $cuentaB.email) | & $PsqlPrueba -X -w -h 127.0.0.1 -U prueba_admin -d turnos_dev -f db/crear_local.psql
        if ($LASTEXITCODE -ne 0) { throw 'No se pudo provisionar el segundo local de prueba.' }
        $enlace = [regex]::Match(($provision -join ' '), '[?](local=\-\d+)')
        if (!$enlace.Success) {
            throw 'La provision no devolvio el enlace privado de gestion del local.'
        }
        $contexto = $enlace.Groups[1].Value
        if ((Peticion '/api/sesion' 200).autenticado) { throw 'La sesion de la cuenta trasladada sigue activa en A.' }
        $null = Peticion '/api/login' 401 $cuentaB
        $sesion = Peticion '/api/login' 200 $cuenta
        if ((Peticion "/api/sesion?$contexto" 200).autenticado) { throw 'La sesion de A habilito B.' }
        $null = Peticion "/api/login?$contexto" 401 $cuenta
        $null = Peticion "/api/agenda-general?fecha=$diaPosterior&$contexto" 401
        $null = Peticion "/api/configuracion-local?$contexto" 401
        $null = Peticion "/api/personal/profesionales?$contexto" 401 @{email = $terceraCuenta.email} $sesion.csrf
        $null = Peticion '/api/catalogo?local=incorrecto' 400
        $html = $cliente.GetStringAsync("$base/?$contexto").GetAwaiter().GetResult()
        if ($html -match 'selector-local|local-activo') { throw 'La pagina expone un selector de negocios.' }
        if ($html -notmatch '<h1 id="negocio">Segundo negocio</h1>' -or $html -match 'Estudio Horizonte') {
            throw 'La portada del segundo local usa el nombre de otro local.'
        }
        $sinListado = $cliente.GetAsync("$base/api/locales").GetAwaiter().GetResult()
        if ([int]$sinListado.StatusCode -ne 404) { throw 'Los negocios quedaron enumerables por la API anterior.' }

        $sesionB = Peticion "/api/login?$contexto" 200 $cuentaB
        if (!(Peticion "/api/personal?$contexto" 200).encargado) { throw 'Falta su permiso de encargado.' }
        if ((Peticion '/api/sesion' 200).usuario.id -ne $sesion.usuario.id) {
            throw 'Iniciar sesion en B reemplazo la sesion de A.'
        }
        $null = Peticion "/api/servicios-admin?$contexto" 200 @{
            id = 0; nombre = 'Servicio propio del segundo local'; minutos = 25; activo = $true
        } $sesionB.csrf
        $null = Peticion "/api/personal/profesionales?$contexto" 404 @{email = $otraCuenta.email} $sesionB.csrf
        $null = Peticion "/api/personal/profesionales?$contexto" 201 @{email = $cuentaB.email} $sesionB.csrf
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $null = Peticion "/api/login?$contexto" 401 $terceraCuenta
        $clienteB = @{email = $terceraCuenta.email; nombre = 'Cliente en B'; clave = [Guid]::NewGuid().ToString('N')}
        $null = Peticion "/api/registro?$contexto" 201 $clienteB
        $sesionClienteB = Peticion "/api/login?$contexto" 200 $clienteB
        if ($sesionClienteB.usuario.id -eq $sesionCliente.usuario.id) { throw 'Las credenciales se comparten entre locales.' }
        $null = Peticion '/api/login' 401 $clienteB
        $catalogoB = Peticion "/api/catalogo?$contexto" 200
        $catalogoA = Peticion '/api/catalogo' 200
        if ($catalogoB.negocio.nombre -ne $nombreNuevo -or $catalogoB.servicios.Count -ne 1 -or
            $catalogoB.profesionales.Count -ne 1 -or $catalogoB.servicios[0].id -in $catalogoA.servicios.id) {
            throw 'El catalogo o el personal se mezclaron entre locales.'
        }
        $reservaB = @{profesional = $catalogoB.profesionales[0].id; servicio = $catalogoB.servicios[0].id
            inicio = 540; fecha = $diaPosterior}
        $null = Peticion '/api/turnos' 409 $reservaB $sesionCliente.csrf
        $hechaEnB = Peticion "/api/turnos?$contexto" 201 $reservaB $sesionClienteB.csrf
        $null = Peticion '/api/mis-turnos/cancelar' 404 @{id = $hechaEnB.id} $sesionCliente.csrf
        if ($hechaEnB.id -in (Peticion '/api/mis-turnos' 200).turnos.id -or
            $hechaEnB.id -notin (Peticion "/api/mis-turnos?$contexto" 200).turnos.id) {
            throw 'La reserva aparecio en un local distinto del contratado.'
        }
        $null = Peticion "/api/logout?$contexto" 200 @{} $sesionClienteB.csrf
        if ((Peticion '/api/sesion' 200).usuario.id -ne $sesionCliente.usuario.id) {
            throw 'Cerrar sesion en B cerro la sesion de A.'
        }
        $null = Peticion "/api/login?$contexto" 200 $cuentaB
        if ($hechaEnB.id -notin (Peticion "/api/agenda-general?fecha=$diaPosterior&$contexto" 200).turnos.id) {
            throw 'El encargado no ve las reservas de su propio local.'
        }
        Write-Output 'Dos enlaces sin selector. Cuentas, sesiones, permisos y reservas separados por local.'

        $rutaEquipo = '/api/personal/profesionales'
        $rutaBaja = '/api/personal/profesionales/baja'
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $null = Peticion $rutaEquipo 403
        $null = Peticion $rutaBaja 403 @{id = $idInvitado} $sesionCliente.csrf
        $sesion = Peticion '/api/login' 200 $cuenta
        $equipo = @(Peticion $rutaEquipo 200)
        if ($idInvitado -notin $equipo.id) { throw 'El profesional no aparece en el equipo.' }
        $null = Peticion $rutaBaja 404 @{id = $catalogoB.profesionales[0].id} $sesion.csrf
        $null = Peticion $rutaBaja 403 @{id = $idInvitado}
        $null = Peticion $rutaBaja 200 @{id = $idInvitado} $sesion.csrf
        if ($idInvitado -in (Peticion $rutaEquipo 200).id) { throw 'La baja no se reflejo en el equipo activo.' }
        $general = Peticion $agendaGeneral 200
        if ($segundoDelDia.id -notin $general.turnos.id) { throw 'La baja elimino un turno confirmado.' }
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        if ($idInvitado -in (Peticion '/api/catalogo' 200).profesionales.id -or
            (Peticion $rutaPropia 200).horarios.Count) {
            throw 'Un profesional inactivo sigue apareciendo como disponible.'
        }
        $null = Peticion '/api/turnos' 409 @{
            profesional = $idInvitado; servicio = 1; inicio = 960; fecha = $fechaLocalTexto
        } $sesionCliente.csrf
        $otraSesion = Peticion '/api/login' 200 $otraCuenta
        if ((Peticion '/api/personal' 200).profesional) { throw 'El perfil inactivo mantiene permisos de profesional.' }
        $null = Peticion '/api/agenda-profesional' 403
        $null = Peticion '/api/configuracion-profesional' 403
        $sesion = Peticion '/api/login' 200 $cuenta
        $null = Peticion $rutaEquipo 201 @{email = $otraCuenta.email} $sesion.csrf
        if ($idInvitado -notin (Peticion $rutaEquipo 200).id) { throw 'No se reactivo el mismo perfil.' }
        Write-Output 'Baja por local, conservacion de turnos confirmados y reactivacion verificadas.'

        $rutaAvisos = '/api/recordatorios'
        $inicial = Peticion $rutaAvisos 200
        if ($inicial.activo -or $inicial.minutos -ne 1440) { throw 'Configuracion inicial incorrecta.' }
        if ($inicial.asunto -ne 'Recordatorio de turno en {local}' -or $inicial.cuerpo -notlike '*{fecha}*{hora}*') {
            throw 'Falta el borrador inicial del correo.'
        }
        $ajuste = @{activo = $true; minutos = 1; asunto = 'Tu cita en {local}'; cuerpo = 'Te esperamos el {fecha} a las {hora}.'}
        $null = Peticion $rutaAvisos 400 @{activo = $true; minutos = 1; asunto = "texto`nsegunda linea"; cuerpo = 'Mensaje'} $sesion.csrf
        $null = Peticion $rutaAvisos 403 $ajuste
        $null = Peticion $rutaAvisos 400 @{activo = $true; minutos = 0} $sesion.csrf
        $null = Peticion $rutaAvisos 200 $ajuste $sesion.csrf
        $plantillaGuardada = Peticion $rutaAvisos 200
        $plantillaOtroLocal = Peticion "/api/recordatorios?$contexto" 200
        if ($plantillaGuardada.asunto -ne $ajuste.asunto -or $plantillaGuardada.cuerpo -ne $ajuste.cuerpo -or
            $plantillaOtroLocal.activo -or $plantillaOtroLocal.asunto -ne $inicial.asunto) {
            throw 'La plantilla no se guardo por local.'
        }
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $null = Peticion $rutaAvisos 403
        $null = Peticion $rutaAvisos 403 $ajuste $sesionCliente.csrf
        if (!(Peticion '/api/catalogo' 200).recordatorios_activos) { throw 'El catalogo no ofrece el consentimiento.' }
        $reservaAviso = @{profesional = $idEncargado; servicio = 1; inicio = 975
            fecha = $fechaLocalTexto; acepta_recordatorio = 'si'}
        $null = Peticion '/api/turnos' 400 $reservaAviso $sesionCliente.csrf
        $reservaAviso.acepta_recordatorio = $false
        $reservaAviso.acepta_email = 'si'
        $null = Peticion '/api/turnos' 400 $reservaAviso $sesionCliente.csrf
        $fechaCorreo = $fechaLocalPrueba.AddDays(-7).ToString('yyyy-MM-dd')
        $reservaAviso.fecha = $fechaCorreo
        function ConsultarCorreo($sql) {
            $resultado = & $PsqlPrueba -X -w -Atq -v ON_ERROR_STOP=1 -h 127.0.0.1 -U prueba_admin -d turnos_dev -c $sql
            if ($LASTEXITCODE -ne 0) { throw 'Fallo la consulta de prueba de correo.' }
            return $resultado
        }
        $tomarCorreo = "public.reservar_envio_correo(-1, '$($terceraCuenta.email)')"
        $reservaAviso.acepta_email = $false
        $reservaAviso.acepta_recordatorio = $true
        $turnoSoloSimulado = Peticion '/api/turnos' 201 $reservaAviso $sesionCliente.csrf
        $ajustarPlazo = 'UPDATE public.negocios SET recordatorio_minutos = {0} WHERE id = -1;'
        $null = ConsultarCorreo ($ajustarPlazo -f 10080)
        if ((ConsultarCorreo "SELECT count(*) FROM $tomarCorreo;") -ne '0') {
            throw 'Se eligio un turno que solo acepto la simulacion.'
        }
        $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $turnoSoloSimulado.id} $sesionCliente.csrf
        $reservaAviso.acepta_recordatorio = $false
        $reservaAviso.acepta_email = $true
        $null = ConsultarCorreo ($ajustarPlazo -f 1)
        $turnoCorreo = Peticion '/api/turnos' 201 $reservaAviso $sesionCliente.csrf
        $null = ConsultarCorreo ($ajustarPlazo -f 10080)
        if ((ConsultarCorreo "SELECT count(*) FROM public.reservar_envio_correo(-1, 'otro@example.invalid');") -ne '0' -or
            (ConsultarCorreo "SELECT count(*) FROM public.reservar_envio_correo(-98765, '');") -ne '0') {
            throw 'El intento no se limito al local y destinatario configurados.'
        }
        $avisoOriginal = [string](ConsultarCorreo "SELECT envio_id, hora, destinatario, asunto, cuerpo FROM $tomarCorreo;")
        if ($avisoOriginal -notmatch '^([0-9]+)\|16:15\|([^|]+)\|([^|]+)\|(.+)$' -or $Matches[2] -ne $terceraCuenta.email -or
            $Matches[3] -ne $ajuste.asunto -or $Matches[4] -ne $ajuste.cuerpo) {
            throw 'Faltan el horario local o el correo de la cuenta en el aviso.'
        }
        $idAviso = $Matches[1]
        if ((ConsultarCorreo "SELECT count(*) FROM $tomarCorreo;") -ne '0' -or
            (ConsultarCorreo "SELECT public.finalizar_envio_correo($idAviso, 'aceptado', 'id-simulado');") -ne 't' -or
            (ConsultarCorreo "SELECT public.finalizar_envio_correo($idAviso, 'aceptado', 'id-simulado');") -ne 'f') {
            throw 'El intento de correo se duplico.'
        }
        $null = ConsultarCorreo ($ajustarPlazo -f 1)
        $null = Peticion $reprogramar 200 @{id = $turnoCorreo.id; fecha = $fechaCorreo; inicio = 1020} $sesionCliente.csrf
        $null = ConsultarCorreo ($ajustarPlazo -f 10080)
        $horaNueva = ConsultarCorreo "BEGIN; SELECT hora FROM $tomarCorreo; ROLLBACK;"
        if ($horaNueva -ne '17:00') { throw 'El nuevo horario no actualizo la hora del aviso.' }
        $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $turnoCorreo.id} $sesionCliente.csrf
        if ((ConsultarCorreo "SELECT count(*) FROM $tomarCorreo;") -ne '0') {
            throw 'Se eligio un aviso cancelado.'
        }
        $null = ConsultarCorreo ($ajustarPlazo -f 1)
        $sesion = Peticion '/api/login' 200 $cuenta
        if ((Peticion $rutaAvisos 200).correos_aceptados -ne 1) { throw 'Falta el correo aceptado en el panel.' }
        $sesionCliente = Peticion '/api/login' 200 $terceraCuenta
        $reservaAviso.fecha = $fechaLocalTexto
        $reservaAviso.Remove('acepta_email')
        Write-Output 'Correo: consentimiento, destinatario, local, idempotencia, reprogramacion y cancelacion verificados.'

        $sinAviso = Peticion '/api/turnos' 201 $reservaAviso $sesionCliente.csrf
        $sinConsentimiento = & $PsqlPrueba -X -w -At -v ON_ERROR_STOP=1 -h 127.0.0.1 -U prueba_admin -d turnos_dev -c (
            "SELECT count(*) FROM public.recordatorios_turno WHERE turno_id = $($sinAviso.id);")
        if ($LASTEXITCODE -ne 0 -or $sinConsentimiento -ne '0') { throw 'Se creo un aviso sin consentimiento.' }
        $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $sinAviso.id} $sesionCliente.csrf
        $reservaAviso.acepta_recordatorio = $true
        $conAviso = Peticion '/api/turnos' 201 $reservaAviso $sesionCliente.csrf
        $null = Peticion $reprogramar 200 @{
            id = $conAviso.id; fecha = $fechaLocalTexto; inicio = 1020
        } $sesionCliente.csrf
        $paraCancelar = Peticion '/api/turnos' 201 $reservaAviso $sesionCliente.csrf
        $null = Peticion '/api/mis-turnos/cancelar' 200 @{id = $paraCancelar.id} $sesionCliente.csrf

        $pendiente = & $PsqlPrueba -X -w -At -v ON_ERROR_STOP=1 -h 127.0.0.1 -U prueba_admin -d turnos_dev -c (
            "SELECT string_agg(r.turno_id::text || ':' || (r.inicio_turno = t.inicio)::text, ',') FROM public.recordatorios_turno r JOIN public.turnos t ON t.id = r.turno_id;")
        if ($LASTEXITCODE -ne 0 -or $pendiente -ne "$($conAviso.id):true") {
            throw 'El aviso original, el cancelado o el rechazado quedaron en la cola.'
        }
        $sesion = Peticion '/api/login' 200 $cuenta
        if ((Peticion $rutaAvisos 200).pendientes -ne 1) { throw 'Falta el aviso reprogramado.' }
        $null = & $PsqlPrueba -X -w -v ON_ERROR_STOP=1 -h 127.0.0.1 -U prueba_admin -d turnos_dev -c (
            "UPDATE public.recordatorios_turno SET programado_en = now() - interval '1 minute' WHERE turno_id = $($conAviso.id);")
        if ($LASTEXITCODE -ne 0) { throw 'No se pudo adelantar el aviso de prueba.' }
        for ($intento = 0; $intento -lt 8; $intento++) {
            $conteos = Peticion $rutaAvisos 200
            if ($conteos.simulados -eq 1) { break }
            Start-Sleep -Seconds 1
        }
        if ($conteos.simulados -ne 1 -or $conteos.pendientes -ne 0) { throw 'El procesador no registro el aviso.' }
        $null = Peticion $rutaAvisos 200 $ajuste $sesion.csrf
        Start-Sleep -Seconds 3
        $conteos = Peticion $rutaAvisos 200
        if ($conteos.simulados -ne 1 -or $conteos.pendientes -ne 0) { throw 'El aviso se volvio a programar.' }
        Write-Output 'Recordatorios por local, permisos, consentimiento, cancelacion, reprogramacion y simulacion sin duplicados verificados.'
    }
} finally {
    $cliente.Dispose()
    if ($proceso -and !$proceso.HasExited) {
        Stop-Process -Id $proceso.Id
        $proceso.WaitForExit()
    }
}
