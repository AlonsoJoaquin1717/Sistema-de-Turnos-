# Sistema de turnos

Demo local de un día de ejemplo para Estudio Horizonte. Elegí Corte o Tratamiento capilar y reservá con Sofía o Nico. El corte dura 30 minutos con Sofía y 45 minutos con Nico. La versión sin cuentas guarda las reservas en memoria. La versión con cuentas guarda los turnos en PostgreSQL.

El servidor escucha en `127.0.0.1`. Podés probar una demo abierta en memoria o habilitar la versión local con login y PostgreSQL.

## Compilar y ejecutar en Windows

Usá una terminal PowerShell con CMake, vcpkg y un compilador compatible. Con MSVC y vcpkg ya disponibles, apuntá `VCPKG_ROOT` a tu copia de vcpkg y generá un proyecto de Visual Studio. Ajustá el nombre del generador al que figure en `cmake --help` para tu instalación.

```powershell
$env:VCPKG_ROOT = 'C:\ruta\a\vcpkg'
cmake -S . -B build/server -G "Visual Studio 17 2022" -A x64 "-DCMAKE_TOOLCHAIN_FILE=$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" -DVCPKG_TARGET_TRIPLET=x64-windows
cmake --build build/server --config Debug
.\build\server\Debug\turnos.exe
```

Abrí <http://127.0.0.1:8080/>. Elegí un profesional, un servicio y un horario, y confirmá la reserva. El turno debe aparecer en la agenda. En <http://127.0.0.1:8080/health> el servidor devuelve `{"status":"ok"}`.

Para correr las pruebas de la compilación completa, detené el servidor con **Ctrl+C** y ejecutá:

```powershell
ctest --test-dir build/server -C Debug --output-on-failure
```

La prueba HTTP inicia su propio servidor y necesita el puerto 8080 libre. Comprueba la página, la disponibilidad, una reserva confirmada con HTTP 201 y el rechazo simultáneo de una reserva superpuesta con HTTP 409.

## Probar solo la agenda

Con GCC de MSYS2 UCRT64, CMake y Ninja:

```powershell
$env:Path = "C:\msys64\ucrt64\bin;$env:Path"
cmake -S . -B build/core -G Ninja -DTURNOS_BUILD_SERVER=OFF
cmake --build build/core
ctest --test-dir build/core --output-on-failure
```

Las tres pruebas CTest cubren un servicio que no entra en el hueco, turnos consecutivos y dos intentos concurrentes desde C++.

## Migración PostgreSQL

Para preparar el esquema en una base de desarrollo vacía, usá una cuenta con permiso para crear la extensión `btree_gist`:

```powershell
psql -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\001_inicial.sql
```

La restricción de exclusión protege los turnos activos del mismo profesional en un negocio. Usa intervalos `[inicio, fin)`, que permiten que un turno empiece al terminar otro.

## Verificar la conexión del servidor a PostgreSQL en Windows

Con la migración aplicada a `turnos_dev`, prepará el usuario de desarrollo `turnos_app`:

```powershell
$pgBin = "$env:ProgramFiles\PostgreSQL\18\bin"
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -f .\db\configurar_app.psql
```

Primero ingresá la contraseña de `postgres`. Después elegí y repetí una contraseña distinta para `turnos_app`. El script asigna los permisos necesarios para verificar el esquema. Si volvés a ejecutarlo, cambia la contraseña de la cuenta de desarrollo.

Aplicá las migraciones pendientes en orden como `postgres`. Si ya podés registrar un celular, aplicá solo la 018 para preparar WhatsApp. La 007 pertenece al flujo anterior por enlace y es opcional:

```powershell
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\002_permisos_cuentas.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\003_reservas_demo.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\004_cancelacion_turnos.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\005_invitaciones_profesionales.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\006_profesionales_reservables.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\007_validar_invitaciones.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\008_alta_directa_profesionales.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\009_turnos_sin_superposicion_cliente.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\010_agenda_servicios.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\011_configuracion_local.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\012_perfiles_por_local.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\013_cuentas_por_local.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\014_reprogramacion.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\015_baja_profesionales.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\016_recordatorios_simulados.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\017_celular_y_consentimiento_whatsapp.sql
& "$pgBin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -v ON_ERROR_STOP=1 -f .\db\migrations\018_envios_whatsapp.sql
```

La compilación con PostgreSQL y cuentas queda en `build/server-cuentas`. Si ya tenés vcpkg en `build/vcpkg-local` y compilaste la demo en `build/server-local`, podés reutilizar las dependencias:

```powershell
$env:VCPKG_ROOT = (Resolve-Path build/vcpkg-local).Path
$deps = (Resolve-Path build/server-local/vcpkg_installed).Path
cmake -S . -B build/server-cuentas -G "Visual Studio 18 2026" -A x64 "-DCMAKE_TOOLCHAIN_FILE=$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" "-DVCPKG_INSTALLED_DIR=$deps" -DVCPKG_TARGET_TRIPLET=x64-windows -DTURNOS_WITH_POSTGRES=ON "-DPostgreSQL_ROOT=$env:ProgramFiles/PostgreSQL/18"
cmake --build build/server-cuentas --config RelWithDebInfo
```

Para arrancar la versión con cuentas, usá el puerto 8081 si la demo anterior sigue en el 8080. Ingresá la contraseña de `turnos_app` en PowerShell. La contraseña queda en el entorno del proceso durante esta ejecución.

```powershell
$env:Path = "$env:ProgramFiles\PostgreSQL\18\bin;$env:Path"
$env:TURNOS_POSTGRES = '1'
$env:TURNOS_PORT = '8081'
try {
    $pruebaPuerto = [System.Net.Sockets.TcpClient]::new()
    try {
        $pruebaPuerto.Connect('127.0.0.1', 8081)
    } catch [System.Net.Sockets.SocketException] {
        if ($_.Exception.SocketErrorCode -ne 'ConnectionRefused') { throw }
    } finally {
        $puertoOcupado = $pruebaPuerto.Connected
        $pruebaPuerto.Dispose()
    }
    if ($puertoOcupado) {
        throw 'Ya hay un servidor en el puerto 8081. Detenelo antes de arrancar otra copia.'
    }
    $clave = Read-Host 'Contraseña de turnos_app' -AsSecureString
    $env:PGPASSWORD = [System.Net.NetworkCredential]::new('', $clave).Password
    .\build\server-cuentas\RelWithDebInfo\turnos.exe
} finally {
    Remove-Item Env:PGPASSWORD, Env:TURNOS_POSTGRES, Env:TURNOS_PORT -ErrorAction SilentlyContinue
}
```

Abrí [la versión con cuentas](http://127.0.0.1:8081/). Podés crear una cuenta con una contraseña de al menos 6 caracteres. Iniciá sesión y elegí una fecha para ver los horarios disponibles. En **Mis turnos**, cada cuenta puede ver y cancelar sus propias reservas. Al cancelar, se libera el horario y PostgreSQL conserva la fecha de cancelación. Las reservas anteriores en memoria no se importan. Las cuentas y las nuevas reservas sobreviven al reinicio. Las sesiones quedan en memoria y caducan a las ocho horas o al reiniciar el servidor.

## Probar los recordatorios simulados

Con la migración 016 aplicada y el servidor actualizado en marcha:

1. Entrá como encargado a **Configuración del local → Recordatorios**. Activá los recordatorios, elegí la anticipación y guardá.
2. Entrá como cliente y reservá marcando **Acepto recibir un recordatorio de este turno**.
3. Volvé al panel del encargado y elegí **Actualizar conteos**. Si el turno todavía está dentro del plazo previo al aviso, aparecerá como pendiente. Una vez alcanzada la hora del aviso, el proceso en segundo plano lo registrará como simulado. Para verlo enseguida, elegí una anticipación mayor que el tiempo que falta hasta un turno futuro.
4. Si cancelás el turno antes del aviso, se retira de la cola. Si lo reprogramás, el aviso pendiente se ajusta a la nueva fecha y hora.

La simulación guarda el resultado en PostgreSQL. Con la migración 017, al registrarte podés elegir el país y agregar un celular. Para Argentina, ingresá los 10 dígitos con código de área, sin el `0` ni el `15`. El formulario agrega `+549`. Si elegís **Otro país**, ingresá el número completo con su prefijo internacional. Las cuentas anteriores pueden seguir reservando. Si tu cuenta tiene celular y el local activó los recordatorios, al reservar aparece una casilla aparte para consentir avisos por WhatsApp. El sistema registra ese consentimiento por turno. El envío por WhatsApp se habilita explícitamente en modo de prueba.

## Preparar una prueba con WhatsApp Cloud API

La simulación funciona con el bloque de arranque habitual. La prueba con Meta requiere la migración 018, un número emisor de prueba, un destinatario habilitado en Meta y una plantilla de utilidad aprobada con tres parámetros de texto en el cuerpo. El orden es nombre del local, fecha (`DD/MM/AAAA`) y hora local (`HH:MM`). Un ejemplo de cuerpo para solicitar aprobación es «Recordatorio de {{1}}. Tu turno es el {{2}} a las {{3}}».

Una vez autorizada la prueba, configurá estas variables en la misma terminal donde arrancás el servidor. Usá el ID positivo que identifica al local en su URL (el local inicial tiene ID 1), la versión de Graph API indicada por Meta y el código de idioma exacto de tu plantilla aprobada.

```powershell
$env:TURNOS_WHATSAPP_PRUEBA = '1'
$env:TURNOS_WA_LOCAL = Read-Host 'ID del local de prueba'
$env:TURNOS_WA_DESTINATARIO = Read-Host 'Tu número habilitado en Meta en formato internacional'
$env:TURNOS_WA_VERSION = Read-Host 'Versión de Graph API, incluido el prefijo v'
$env:TURNOS_WA_NUMERO_ID = Read-Host 'ID del número emisor en Meta'
$env:TURNOS_WA_PLANTILLA = Read-Host 'Nombre de la plantilla aprobada'
$env:TURNOS_WA_IDIOMA = Read-Host 'Código de idioma de la plantilla'
$tokenWa = Read-Host 'Token de Meta' -AsSecureString
$env:TURNOS_WA_TOKEN = [System.Net.NetworkCredential]::new('', $tokenWa).Password
```

Luego usá el bloque de arranque habitual. El proceso busca únicamente turnos futuros del local y número configurados, con consentimiento y aviso vencido. Eso incluye reservas de prueba existentes que cumplan esas condiciones. Activá el modo con tu cuenta de prueba y un destinatario propio autorizado. Al detener el servidor, cerrá esa terminal para limpiar las variables de prueba.

PostgreSQL reserva un único intento por turno y horario antes de llamar a Meta. Reprogramar o cancelar antes de esa reserva actualiza o excluye el candidato. Una vez iniciado el envío, Meta puede aceptarlo aunque luego se cancele el turno. Si el resultado es incierto o el proceso se interrumpe, el sistema conserva el intento para revisión manual y evita reenviarlo automáticamente. El estado `aceptado` significa que Meta devolvió un ID de mensaje. La confirmación de entrega por webhook queda pendiente.

## Habilitar profesionales en el local de prueba

Para asignarle el permiso de encargado a una cuenta ya registrada, ejecutá el siguiente comando e ingresá el correo de esa cuenta cuando te lo pida:

```powershell
& "$env:ProgramFiles\PostgreSQL\18\bin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -f .\db\configurar_encargado.psql
```

En **Configuración del local → Agregar personal**, el encargado ingresa el correo de una cuenta ya registrada y pulsa **Habilitar profesional**. El permiso queda activo de inmediato para ese negocio. El encargado también puede ingresar su propio correo para tener ambos roles. El menú principal del encargado muestra **Configuración del local**, **Agenda profesional** y **Pedir turno**. En **Configuración del local** están **Local y horarios**, **Servicios** y **Agregar personal**.

PostgreSQL impide confirmar dos turnos activos superpuestos del mismo cliente, aunque sean con distintos profesionales. Si la migración 009 encuentra cruces existentes, informa los identificadores y deja los turnos intactos. Usá el servidor anterior para cancelar el turno que el cliente decida liberar desde **Mis turnos**, y luego repetí la migración.

En **Local y horarios**, el encargado puede editar el nombre que aparece en la página, el horario y los descansos comunes, y los cierres del local. **Copiar lunes a toda la semana** replica ese día con su descanso, si tiene uno. Un cierre del local bloquea nuevas reservas con cualquier profesional, incluso si usa un horario propio. Los turnos confirmados se conservan.

Los profesionales nuevos usan el horario del local. Desde **Agenda profesional → Mis horarios y servicios** pueden activar **Usar un horario propio** si algún día trabajan en otro horario o no trabajan. Al activarlo, configuran toda su semana, incluidos los días que coinciden con el horario del local. Desde el mismo panel pueden agregar bloqueos personales y seleccionar qué servicios ofrecen. Si dejan vacía la duración propia, se usa la del catálogo. El encargado puede agregar, editar o desactivar servicios en **Configuración del local → Servicios**.

El cliente puede elegir cualquier fecha con disponibilidad. El servidor usa la zona horaria del negocio y rechaza días y horas pasados. Los cambios de horarios y duración afectan a las nuevas reservas. Los turnos confirmados conservan sus fechas y horas guardadas. Si queda un solo profesional para el servicio elegido, el formulario lo selecciona automáticamente.

Desde **Mis turnos → Reprogramar**, el cliente puede cambiar la fecha y la hora de un turno futuro con el mismo profesional y servicio. El nuevo horario se calcula con la duración vigente. Si no se puede confirmar, la reserva original se conserva.

**Mi agenda profesional** muestra las reservas activas que los clientes hicieron con esa cuenta, con horario, nombre del cliente y servicio. Las reservas que el profesional hizo para sí como cliente están en **Mis turnos como cliente**. Si conserva reservas con el catálogo inicial, aparecen en **Reservas del catálogo de prueba** dentro de esa sección.

En **Agenda → Agenda general**, el encargado ve las reservas confirmadas del local por fecha y puede filtrar por profesional. Si también atiende clientes, conserva el acceso a **Mi agenda** desde el mismo menú.

En **Configuración del local → Agregar personal → Profesionales activos**, el encargado puede dar de baja a un profesional. Su perfil deja de aparecer en nuevas reservas y sus turnos confirmados se conservan. Para reactivarlo con su misma configuración, usá **Habilitar profesional** con su correo.

Al elegir un horario, la web filtra las opciones que se superponen con reservas del profesional o del cliente. Si alguien toma el horario entre la consulta y la confirmación, la base rechaza el cruce y la página vuelve a consultar la disponibilidad.

## Crear otro negocio independiente

Registrá una cuenta nueva, sin turnos ni permisos, en la página inicial. Después ejecutá este comando como `postgres` y completá el nombre del nuevo local y el correo de esa cuenta. La cuenta se traslada al nuevo local y queda como encargada:

```powershell
& "$env:ProgramFiles\PostgreSQL\18\bin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -f .\db\crear_local.psql
```

El comando imprime el enlace de acceso del local. Compartí ese enlace con su encargado, equipo y clientes. La página muestra ese negocio y cada persona se registra e inicia sesión dentro de él. Una misma dirección de correo puede registrarse por separado en distintos negocios. Cada sesión corresponde a un solo local.

Para recuperar los enlaces de los locales existentes, ejecutá como `postgres`:

```powershell
& "$env:ProgramFiles\PostgreSQL\18\bin\psql.exe" -h 127.0.0.1 -U postgres -d turnos_dev -c "SELECT nombre, 'http://127.0.0.1:8081/?local=' || (-id) AS enlace FROM public.negocios ORDER BY nombre;"
```

La migración asigna las cuentas existentes al único local donde tenían membresías o reservas. Las cuentas sin una asociación única quedan en el primer local. Las reservas ya guardadas conservan su negocio y su cliente originales.
