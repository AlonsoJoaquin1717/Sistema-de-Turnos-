#include "postgres.h"
#include "recordatorios.h"
#include "whatsapp.h"

#include <libpq-fe.h>
#include <memory>
#include <sodium.h>
#include <string_view>

namespace turnos {

namespace {
using Conexion = std::unique_ptr<PGconn, decltype(&PQfinish)>;
using Resultado = std::unique_ptr<PGresult, decltype(&PQclear)>;

Conexion conectar() {
    const char* claves[] = {"host", "dbname", "user", "connect_timeout",
        "client_encoding", "options", nullptr};
    const char* valores[] = {"127.0.0.1", "turnos_dev", "turnos_app", "3",
        "UTF8", "-c statement_timeout=3000", nullptr};
    Conexion conexion(PQconnectdbParams(claves, valores, 0), PQfinish);
    if (conexion && PQstatus(conexion.get()) != CONNECTION_OK)
        conexion.reset();
    return conexion;
}

bool comandoOk(const Conexion& conexion, const char* sql) {
    const Resultado resultado(PQexec(conexion.get(), sql), PQclear);
    return resultado && PQresultStatus(resultado.get()) == PGRES_COMMAND_OK;
}

bool iniciarTransaccionHorario(const Conexion& conexion, const char* negocio) {
    if (!comandoOk(conexion, "BEGIN"))
        return false;
    const char* parametros[] = {negocio};
    const Resultado bloqueo(PQexecParams(conexion.get(), "SELECT pg_advisory_xact_lock_shared($1::bigint)",
        1, nullptr, parametros, nullptr, nullptr, 0), PQclear);
    return bloqueo && PQresultStatus(bloqueo.get()) == PGRES_TUPLES_OK;
}

EstadoReserva errorReserva(PGresult* resultado) {
    const char* codigo = PQresultErrorField(resultado, PG_DIAG_SQLSTATE);
    if (codigo && std::string_view(codigo) == "23P01") {
        const char* restriccion = PQresultErrorField(resultado, PG_DIAG_CONSTRAINT_NAME);
        return restriccion && std::string_view(restriccion) == "turnos_cliente_sin_superposicion"
            ? EstadoReserva::clienteOcupado : EstadoReserva::noDisponible;
    }
    return EstadoReserva::error;
}
}

bool verificarPostgres() {
    auto conexion = conectar();
    if (!conexion)
        return false;
    const Resultado resultado(PQexec(conexion.get(),
        "SELECT id, email, nombre, password_hash, local_registro, celular FROM public.usuarios LIMIT 0"), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK)
        return false;
    const Resultado catalogo(PQexec(conexion.get(),
        "SELECT id FROM public.negocios WHERE id = -1"), PQclear);
    const Resultado restriccion(PQexec(conexion.get(),
        "SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid = 'public.turnos'::regclass"
        " AND conname = 'turnos_cliente_sin_superposicion'"), PQclear);
    return catalogo && PQresultStatus(catalogo.get()) == PGRES_TUPLES_OK
        && PQntuples(catalogo.get()) == 1
        && restriccion && PQresultStatus(restriccion.get()) == PGRES_TUPLES_OK
        && PQntuples(restriccion.get()) == 1 && consultarReservas(1).has_value()
        && consultarServicios(1).has_value() && informacionLocal(1).has_value();
}

EstadoCuenta registrarCuenta(int negocio, const std::string& email, const std::string& nombre,
    const std::string& hash, const std::string& celular) {
    auto conexion = conectar();
    if (!conexion)
        return EstadoCuenta::error;
    const auto local = std::to_string(-negocio);
    const char* datos[] = {email.c_str(), nombre.c_str(), hash.c_str(), local.c_str(), celular.empty() ? nullptr : celular.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "INSERT INTO public.usuarios (email, nombre, password_hash, local_registro, celular) VALUES ($1, $2, $3, $4, $5)",
        5, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!resultado)
        return EstadoCuenta::error;
    if (PQresultStatus(resultado.get()) == PGRES_COMMAND_OK)
        return EstadoCuenta::ok;
    const char* codigo = PQresultErrorField(resultado.get(), PG_DIAG_SQLSTATE);
    return codigo && std::string_view(codigo) == "23505"
        ? EstadoCuenta::duplicada : EstadoCuenta::error;
}

EstadoCuenta autenticarCuenta(int negocio, const std::string& email, const std::string& clave, Cuenta& cuenta) {
    auto conexion = conectar();
    if (!conexion)
        return EstadoCuenta::error;
    const auto local = std::to_string(-negocio);
    const char* datos[] = {email.c_str(), local.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "SELECT id, nombre, password_hash, celular IS NOT NULL FROM public.usuarios"
        " WHERE id > 0 AND local_registro = $2 AND lower(email) = lower($1)",
        2, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK)
        return EstadoCuenta::error;
    if (PQntuples(resultado.get()) == 0 || crypto_pwhash_str_verify(
            PQgetvalue(resultado.get(), 0, 2), clave.data(), clave.size()) != 0)
        return EstadoCuenta::credencialesInvalidas;
    cuenta = {PQgetvalue(resultado.get(), 0, 0), PQgetvalue(resultado.get(), 0, 1),
        *PQgetvalue(resultado.get(), 0, 3) == 't'};
    return EstadoCuenta::ok;
}

bool cuentaEnLocal(int negocio, const std::string& usuario) {
    auto conexion = conectar();
    if (!conexion)
        return false;
    const auto local = std::to_string(-negocio);
    const char* datos[] = {local.c_str(), usuario.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "SELECT 1 FROM public.usuarios WHERE local_registro = $1 AND id = $2",
        2, nullptr, datos, nullptr, nullptr, 0), PQclear);
    return resultado && PQresultStatus(resultado.get()) == PGRES_TUPLES_OK && PQntuples(resultado.get()) == 1;
}

namespace {
std::optional<std::vector<Turno>> consultarTurnos(int negocio, const std::string& usuario,
    bool mostrarClientes, const std::string& fecha = {}, std::int64_t id = 0) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto negocioDb = std::to_string(-negocio);
    const auto turnoDb = std::to_string(id);
    const char* datos[] = {negocioDb.c_str(), usuario.empty() ? nullptr : usuario.c_str(),
        mostrarClientes ? "true" : "false", fecha.empty() ? nullptr : fecha.c_str(), turnoDb.c_str()};
    const Resultado filas(PQexecParams(conexion.get(),
        "SELECT turno.id, -turno.profesional_id, -turno.servicio_id,"
        " (extract(epoch FROM (turno.inicio AT TIME ZONE n.zona_horaria)::time) / 60)::int,"
        " (extract(epoch FROM ((turno.fin AT TIME ZONE n.zona_horaria) - date_trunc('day',"
        " turno.inicio AT TIME ZONE n.zona_horaria))) / 60)::int,"
        " prestador.nombre, CASE WHEN $3::boolean THEN cliente.nombre ELSE '' END,"
        " to_char(turno.inicio AT TIME ZONE n.zona_horaria, 'YYYY-MM-DD'), s.nombre,"
        " turno.inicio > statement_timestamp() AND profesional.activo"
        " FROM public.turnos AS turno JOIN public.profesionales AS profesional"
        " ON profesional.negocio_id = turno.negocio_id AND profesional.id = turno.profesional_id"
        " JOIN public.usuarios AS prestador ON prestador.id = profesional.usuario_id"
        " JOIN public.usuarios AS cliente ON cliente.id = turno.cliente_id"
        " JOIN public.negocios n ON n.id = turno.negocio_id"
        " JOIN public.servicios s ON s.negocio_id = turno.negocio_id AND s.id = turno.servicio_id"
        " WHERE turno.negocio_id = $1 AND cancelado_en IS NULL"
        " AND ($2::bigint IS NULL OR CASE WHEN $3 THEN profesional.usuario_id ELSE turno.cliente_id END = $2)"
        " AND ($4::date IS NULL OR (turno.inicio >= ($4::date::timestamp AT TIME ZONE n.zona_horaria)"
        " AND turno.inicio < (($4::date + 1)::timestamp AT TIME ZONE n.zona_horaria)))"
        " AND ($5::bigint = 0 OR turno.id = $5)"
        " ORDER BY turno.inicio, turno.id",
        5, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!filas || PQresultStatus(filas.get()) != PGRES_TUPLES_OK)
        return std::nullopt;

    std::vector<Turno> turnos;
    for (int fila = 0; fila < PQntuples(filas.get()); ++fila) {
        turnos.push_back({std::stoll(PQgetvalue(filas.get(), fila, 0)), negocio,
            std::stoi(PQgetvalue(filas.get(), fila, 1)), std::stoi(PQgetvalue(filas.get(), fila, 2)),
            {std::stoi(PQgetvalue(filas.get(), fila, 3)), std::stoi(PQgetvalue(filas.get(), fila, 4))},
            PQgetvalue(filas.get(), fila, 5), PQgetvalue(filas.get(), fila, 6),
            PQgetvalue(filas.get(), fila, 7), PQgetvalue(filas.get(), fila, 8),
            *PQgetvalue(filas.get(), fila, 9) == 't'});
    }
    return turnos;
}
}

std::optional<std::vector<Turno>> consultarReservas(int negocio, const std::string& cliente) {
    return consultarTurnos(negocio, cliente, false);
}

std::optional<std::vector<Turno>> consultarAgendaProfesional(int negocio, const std::string& usuario) {
    if (usuario.empty())
        return std::nullopt;
    return consultarTurnos(negocio, usuario, true);
}

std::optional<std::vector<Turno>> consultarAgendaGeneral(int negocio, const std::string& fecha) {
    if (fecha.empty())
        return std::nullopt;
    return consultarTurnos(negocio, {}, true, fecha);
}

ResultadoReserva guardarReserva(Turno turno, const std::string& cliente, const std::string& fecha, bool aceptaRecordatorio, bool aceptaWhatsApp) {
    auto conexion = conectar();
    if (!conexion)
        return {EstadoReserva::error};
    const auto negocio = std::to_string(-turno.negocio);
    const auto profesional = std::to_string(-static_cast<std::int64_t>(turno.profesional));
    const auto servicio = std::to_string(-static_cast<std::int64_t>(turno.servicio));
    const auto inicio = std::to_string(turno.horario.inicio);
    const char* datos[] = {negocio.c_str(), profesional.c_str(), servicio.c_str(), cliente.c_str(),
        fecha.c_str(), inicio.c_str(), aceptaRecordatorio ? "true" : "false", aceptaWhatsApp ? "true" : "false"};
    if (!iniciarTransaccionHorario(conexion, negocio.c_str()))
        return {EstadoReserva::error};
    const char* titular[] = {negocio.c_str(), profesional.c_str(), cliente.c_str()};
    const Resultado propio(PQexecParams(conexion.get(),
        "SELECT 1 FROM public.profesionales WHERE negocio_id = $1 AND id = $2 AND usuario_id = $3",
        3, nullptr, titular, nullptr, nullptr, 0), PQclear);
    if (!propio || PQresultStatus(propio.get()) != PGRES_TUPLES_OK)
        return {EstadoReserva::error};
    if (PQntuples(propio.get()))
        return {EstadoReserva::sinPermiso};
    if (aceptaWhatsApp) {
        const char* cuenta[] = {cliente.c_str(), negocio.c_str()};
        const Resultado celular(PQexecParams(conexion.get(),
            "SELECT celular IS NOT NULL FROM public.usuarios WHERE id = $1 AND local_registro = $2",
            2, nullptr, cuenta, nullptr, nullptr, 0), PQclear);
        if (!celular || PQresultStatus(celular.get()) != PGRES_TUPLES_OK || PQntuples(celular.get()) != 1)
            return {EstadoReserva::error};
        if (*PQgetvalue(celular.get(), 0, 0) != 't')
            return {EstadoReserva::sinCelular};
    }
    const Resultado resultado(PQexecParams(conexion.get(),
        "INSERT INTO public.turnos (negocio_id, profesional_id, servicio_id, cliente_id, inicio, fin, acepta_recordatorio, acepta_whatsapp)"
        " SELECT $1::bigint, $2::bigint, $3::bigint, $4::bigint, lower(r), upper(r), $7::boolean, $8::boolean"
        " FROM public.horario_reservable($1, $2, $3, $5::date, $6::int) AS r WHERE r IS NOT NULL"
        " RETURNING id, (extract(epoch FROM fin - inicio) / 60)::int",
        8, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!resultado)
        return {EstadoReserva::error};
    if (PQresultStatus(resultado.get()) == PGRES_TUPLES_OK) {
        if (PQntuples(resultado.get()) == 0)
            return {EstadoReserva::noDisponible};
        turno.id = std::stoll(PQgetvalue(resultado.get(), 0, 0));
        turno.horario.fin = turno.horario.inicio + std::stoi(PQgetvalue(resultado.get(), 0, 1));
        turno.fecha = fecha;
        if (!comandoOk(conexion, "COMMIT"))
            return {EstadoReserva::error};
        return {EstadoReserva::confirmada, turno};
    }
    return {errorReserva(resultado.get())};
}

ResultadoReserva reprogramarReserva(int negocio, const std::string& cliente, std::int64_t id,
    const std::string& fecha, int inicio) {
    auto conexion = conectar();
    const auto n = std::to_string(-negocio);
    if (!conexion || !iniciarTransaccionHorario(conexion, n.c_str()))
        return {EstadoReserva::error};
    const auto turno = std::to_string(id);
    const auto minutos = std::to_string(inicio);
    const char* parametros[] = {n.c_str(), cliente.c_str(), turno.c_str(), fecha.c_str(), minutos.c_str()};
    const Resultado cambio(PQexecParams(conexion.get(),
        "WITH actual AS MATERIALIZED (SELECT id, profesional_id, servicio_id FROM public.turnos"
        " WHERE negocio_id = $1 AND cliente_id = $2 AND id = $3 AND cancelado_en IS NULL"
        " AND inicio > statement_timestamp() FOR UPDATE),"
        " opciones AS MATERIALIZED (SELECT id, public.horario_reservable($1, profesional_id,"
        " servicio_id, $4::date, $5::int) AS rango FROM actual),"
        " cambiado AS (UPDATE public.turnos t SET inicio = lower(o.rango), fin = upper(o.rango)"
        " FROM opciones o WHERE t.id = o.id AND o.rango IS NOT NULL"
        " RETURNING t.id, (extract(epoch FROM t.fin - t.inicio) / 60)::int AS duracion)"
        " SELECT -a.profesional_id, -a.servicio_id, c.duracion FROM actual a"
        " LEFT JOIN cambiado c ON c.id = a.id",
        5, nullptr, parametros, nullptr, nullptr, 0), PQclear);
    if (!cambio)
        return {EstadoReserva::error};
    if (PQresultStatus(cambio.get()) != PGRES_TUPLES_OK)
        return {errorReserva(cambio.get())};
    if (PQntuples(cambio.get()) == 0)
        return {EstadoReserva::noEncontrada};
    if (PQgetisnull(cambio.get(), 0, 2))
        return {EstadoReserva::noDisponible};
    Turno turnoActualizado{id, negocio, std::stoi(PQgetvalue(cambio.get(), 0, 0)),
        std::stoi(PQgetvalue(cambio.get(), 0, 1)),
        {inicio, inicio + std::stoi(PQgetvalue(cambio.get(), 0, 2))}};
    turnoActualizado.fecha = fecha;
    turnoActualizado.reprogramable = true;
    if (!comandoOk(conexion, "COMMIT"))
        return {EstadoReserva::error};
    return {EstadoReserva::confirmada, turnoActualizado};
}

EstadoCancelacion cancelarReserva(int negocio, const std::string& cliente, std::int64_t id) {
    auto conexion = conectar();
    if (!conexion)
        return EstadoCancelacion::error;

    const auto negocioDb = std::to_string(-negocio);
    if (!iniciarTransaccionHorario(conexion, negocioDb.c_str()))
        return EstadoCancelacion::error;
    const auto turnoDb = std::to_string(id);
    const char* datos[] = {negocioDb.c_str(), cliente.c_str(), turnoDb.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "UPDATE public.turnos SET cancelado_en = COALESCE(cancelado_en, CURRENT_TIMESTAMP)"
        " WHERE negocio_id = $1 AND cliente_id = $2 AND id = $3 RETURNING id",
        3, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK)
        return EstadoCancelacion::error;
    if (!comandoOk(conexion, "COMMIT"))
        return EstadoCancelacion::error;
    return PQntuples(resultado.get()) == 1
        ? EstadoCancelacion::cancelado : EstadoCancelacion::noEncontrado;
}

std::optional<PermisosPersonal> consultarPermisos(int negocio, const std::string& usuario) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto negocioDb = std::to_string(-negocio);
    const char* datos[] = {negocioDb.c_str(), usuario.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "SELECT EXISTS (SELECT FROM public.membresias"
        " WHERE negocio_id = $1 AND usuario_id = $2 AND encargado),"
        " EXISTS (SELECT FROM public.profesionales WHERE negocio_id = $1 AND usuario_id = $2 AND activo)",
        2, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK || PQntuples(resultado.get()) != 1)
        return std::nullopt;
    return PermisosPersonal{*PQgetvalue(resultado.get(), 0, 0) == 't',
        *PQgetvalue(resultado.get(), 0, 1) == 't'};
}

EstadoAltaProfesional habilitarProfesional(int negocio, const std::string& encargado,
    const std::string& email) {
    auto conexion = conectar();
    if (!conexion)
        return EstadoAltaProfesional::error;
    const auto negocioDb = std::to_string(-negocio);
    const char* datos[] = {negocioDb.c_str(), encargado.c_str(), email.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "SELECT public.habilitar_profesional($1, $2, $3)", 3,
        nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK || PQntuples(resultado.get()) != 1)
        return EstadoAltaProfesional::error;
    const std::string_view estado = PQgetvalue(resultado.get(), 0, 0);
    if (estado == "habilitado")
        return EstadoAltaProfesional::habilitado;
    if (estado == "ya_habilitado")
        return EstadoAltaProfesional::yaHabilitado;
    if (estado == "sin_cuenta")
        return EstadoAltaProfesional::sinCuenta;
    if (estado == "sin_permiso")
        return EstadoAltaProfesional::sinPermiso;
    return EstadoAltaProfesional::error;
}

std::optional<std::vector<ProfesionalEquipo>> consultarEquipo(int negocio) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto local = std::to_string(-negocio);
    const char* parametros[] = {local.c_str()};
    const Resultado filas(PQexecParams(conexion.get(),
        "SELECT -p.id, u.nombre, u.email FROM public.profesionales p"
        " JOIN public.usuarios u ON u.id = p.usuario_id"
        " WHERE p.negocio_id = $1 AND p.id > 0 AND p.activo ORDER BY u.nombre, p.id",
        1, nullptr, parametros, nullptr, nullptr, 0), PQclear);
    if (!filas || PQresultStatus(filas.get()) != PGRES_TUPLES_OK)
        return std::nullopt;
    std::vector<ProfesionalEquipo> equipo;
    for (int i = 0; i < PQntuples(filas.get()); ++i)
        equipo.push_back({std::stoi(PQgetvalue(filas.get(), i, 0)), PQgetvalue(filas.get(), i, 1),
            PQgetvalue(filas.get(), i, 2)});
    return equipo;
}

std::optional<CatalogoProfesional> consultarProfesionales(const Agenda& demo, int negocio,
    const std::string& excluirUsuario) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto negocioDb = std::to_string(-negocio);
    const char* datos[] = {negocioDb.c_str(), excluirUsuario.empty() ? nullptr : excluirUsuario.c_str()};
    const Resultado filas(PQexecParams(conexion.get(),
        "SELECT -prof.id, usuario.nombre, -servicio.servicio_id, COALESCE(servicio.minutos_propios, 0)"
        " FROM public.profesionales AS prof"
        " JOIN public.usuarios AS usuario ON usuario.id = prof.usuario_id"
        " JOIN public.profesional_servicios AS servicio"
        " ON servicio.negocio_id = prof.negocio_id AND servicio.profesional_id = prof.id"
        " JOIN public.servicios s ON s.negocio_id = prof.negocio_id AND s.id = servicio.servicio_id AND s.activo"
        " WHERE prof.negocio_id = $1 AND prof.activo AND servicio.habilitado"
        " AND ($2::bigint IS NULL OR prof.usuario_id <> $2)"
        " AND (prof.id > 0 OR NOT EXISTS (SELECT FROM public.profesionales"
        " WHERE negocio_id = $1 AND id > 0)) ORDER BY prof.id, servicio.servicio_id",
        2, nullptr, datos, nullptr, nullptr, 0), PQclear);
    if (!filas || PQresultStatus(filas.get()) != PGRES_TUPLES_OK)
        return std::nullopt;
    CatalogoProfesional catalogo;
    for (int fila = 0; fila < PQntuples(filas.get()); ++fila) {
        const int id = std::stoi(PQgetvalue(filas.get(), fila, 0));
        if (catalogo.profesionales.empty() || catalogo.profesionales.back().id != id) {
            Profesional profesional{id, negocio, PQgetvalue(filas.get(), fila, 1),
                {{540, 1020}}, {{720, 780}}, {}};
            for (const auto& ficticio : demo.profesionales()) {
                if (ficticio.id == id && ficticio.negocio == negocio)
                    profesional = ficticio;
            }
            catalogo.profesionales.push_back(std::move(profesional));
        }
        catalogo.asignaciones.push_back({id, std::stoi(PQgetvalue(filas.get(), fila, 2)),
            std::stoi(PQgetvalue(filas.get(), fila, 3))});
    }
    return catalogo;
}

std::optional<std::vector<Intervalo>> consultarHorarios(int negocio, int profesional, int servicio,
    const std::string& fecha, const std::string& cliente, std::int64_t ignorarTurno) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto n = std::to_string(-negocio);
    const auto p = std::to_string(-static_cast<std::int64_t>(profesional));
    const auto s = std::to_string(-static_cast<std::int64_t>(servicio));
    const auto omitir = std::to_string(ignorarTurno);
    const char* args[] = {n.c_str(), p.c_str(), s.c_str(), fecha.c_str(),
        cliente.empty() ? nullptr : cliente.c_str(), omitir.c_str()};
    const Resultado filas(PQexecParams(conexion.get(),
        "WITH candidatos AS MATERIALIZED (SELECT inicio, public.horario_reservable("
        " $1::bigint, $2::bigint, $3::bigint, $4::date, inicio) AS rango"
        " FROM generate_series(0, 1425, 15) AS serie(inicio))"
        " SELECT c.inicio, c.inicio + (extract(epoch FROM upper(c.rango) - lower(c.rango)) / 60)::int"
        " FROM candidatos c WHERE c.rango IS NOT NULL"
        " AND NOT EXISTS (SELECT FROM public.profesionales p WHERE p.negocio_id = $1 AND p.id = $2"
        " AND p.usuario_id = $5::bigint)"
        " AND NOT EXISTS (SELECT FROM public.turnos t WHERE t.cancelado_en IS NULL"
        " AND t.id <> $6::bigint"
        " AND ((t.negocio_id = $1 AND t.profesional_id = $2) OR t.cliente_id = $5)"
        " AND tstzrange(t.inicio, t.fin, '[)') && c.rango) ORDER BY c.inicio",
        6, nullptr, args, nullptr, nullptr, 0), PQclear);
    if (!filas || PQresultStatus(filas.get()) != PGRES_TUPLES_OK)
        return std::nullopt;
    std::vector<Intervalo> horarios;
    for (int i = 0; i < PQntuples(filas.get()); ++i)
        horarios.push_back({std::stoi(PQgetvalue(filas.get(), i, 0)),
            std::stoi(PQgetvalue(filas.get(), i, 1))});
    return horarios;
}

std::optional<std::vector<Intervalo>> horariosReprogramacion(int negocio, const std::string& cliente,
    std::int64_t id, const std::string& fecha, bool& encontrado) {
    const auto turnos = consultarTurnos(negocio, cliente, false, {}, id);
    if (!turnos)
        return std::nullopt;
    encontrado = !turnos->empty() && turnos->front().reprogramable;
    if (!encontrado)
        return std::vector<Intervalo>{};
    const auto& turno = turnos->front();
    return consultarHorarios(negocio, turno.profesional, turno.servicio, fecha, cliente, id);
}

std::optional<std::vector<Servicio>> consultarServicios(int negocio, bool incluirInactivos) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto n = std::to_string(-negocio);
    const char* args[] = {n.c_str(), incluirInactivos ? "true" : "false"};
    const Resultado filas(PQexecParams(conexion.get(),
        "SELECT -id, nombre, minutos, activo FROM public.servicios WHERE negocio_id = $1"
        " AND (activo OR $2::boolean) ORDER BY nombre, id",
        2, nullptr, args, nullptr, nullptr, 0), PQclear);
    if (!filas || PQresultStatus(filas.get()) != PGRES_TUPLES_OK)
        return std::nullopt;
    std::vector<Servicio> servicios;
    for (int i = 0; i < PQntuples(filas.get()); ++i) {
        servicios.push_back({std::stoi(PQgetvalue(filas.get(), i, 0)), negocio,
            PQgetvalue(filas.get(), i, 1), std::stoi(PQgetvalue(filas.get(), i, 2)),
            *PQgetvalue(filas.get(), i, 3) == 't'});
    }
    return servicios;
}

namespace {
std::optional<std::string> consultarTexto(const char* sql, const std::vector<const char*>& argumentos) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const Resultado resultado(PQexecParams(conexion.get(), sql, static_cast<int>(argumentos.size()),
        nullptr, argumentos.data(), nullptr, nullptr, 0), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK || PQntuples(resultado.get()) != 1)
        return std::nullopt;
    return PQgetisnull(resultado.get(), 0, 0) ? "" : PQgetvalue(resultado.get(), 0, 0);
}
}

std::optional<std::string> consultarRecordatorios(int negocio, const std::string& usuario) {
    const auto n = std::to_string(-negocio);
    return consultarTexto("SELECT public.configuracion_recordatorios($1, $2)", {n.c_str(), usuario.c_str()});
}

std::optional<std::string> guardarRecordatorios(int negocio, const std::string& usuario, bool activo, int minutos) {
    const auto n = std::to_string(-negocio);
    const auto m = std::to_string(minutos);
    return consultarTexto("SELECT public.guardar_recordatorios($1, $2, $3, $4)",
        {n.c_str(), usuario.c_str(), activo ? "true" : "false", m.c_str()});
}

bool procesarRecordatorio(const Notificador& notificador) {
    auto conexion = conectar();
    if (!conexion || !comandoOk(conexion, "BEGIN"))
        return false;
    const Resultado aviso(PQexec(conexion.get(), "SELECT * FROM public.tomar_recordatorio_vencido()"), PQclear);
    if (!aviso || PQresultStatus(aviso.get()) != PGRES_TUPLES_OK || PQntuples(aviso.get()) != 1)
        return false;
    const char* id[] = {PQgetvalue(aviso.get(), 0, 0)};
    if (!notificador.enviar({std::stoll(id[0]), std::stoll(PQgetvalue(aviso.get(), 0, 1))}))
        return false;
    const Resultado marcado(PQexecParams(conexion.get(), "SELECT public.confirmar_recordatorio_simulado($1)",
        1, nullptr, id, nullptr, nullptr, 0), PQclear);
    return marcado && PQresultStatus(marcado.get()) == PGRES_TUPLES_OK && PQntuples(marcado.get()) == 1
        && *PQgetvalue(marcado.get(), 0, 0) == 't' && comandoOk(conexion, "COMMIT");
}

bool procesarWhatsApp(const NotificadorWhatsApp& notificador) {
    auto conexion = conectar();
    if (!conexion)
        return false;
    const auto local = std::to_string(-notificador.local());
    if (!iniciarTransaccionHorario(conexion, local.c_str()))
        return false;
    const char* parametros[] = {local.c_str(), notificador.destinatario().c_str()};
    const Resultado aviso(PQexecParams(conexion.get(), "SELECT * FROM public.reservar_envio_whatsapp($1, $2)",
        2, nullptr, parametros, nullptr, nullptr, 0), PQclear);
    if (!aviso || PQresultStatus(aviso.get()) != PGRES_TUPLES_OK || PQntuples(aviso.get()) != 1
        || !comandoOk(conexion, "COMMIT"))
        return false;

    const auto envio = notificador.enviar(PQgetvalue(aviso.get(), 0, 1),
        PQgetvalue(aviso.get(), 0, 2), PQgetvalue(aviso.get(), 0, 3));
    const char* datos[] = {PQgetvalue(aviso.get(), 0, 0), envio.estado, envio.id.empty() ? nullptr : envio.id.c_str()};
    const Resultado guardado(PQexecParams(conexion.get(),
        "SELECT public.finalizar_envio_whatsapp($1, $2, $3)", 3, nullptr, datos, nullptr, nullptr, 0), PQclear);
    return guardado && PQresultStatus(guardado.get()) == PGRES_TUPLES_OK && PQntuples(guardado.get()) == 1
        && *PQgetvalue(guardado.get(), 0, 0) == 't';
}

std::optional<InformacionLocal> informacionLocal(int negocio) {
    auto conexion = conectar();
    if (!conexion)
        return std::nullopt;
    const auto n = std::to_string(-negocio);
    const char* argumentos[] = {n.c_str()};
    const Resultado resultado(PQexecParams(conexion.get(),
        "SELECT nombre, to_char(CURRENT_TIMESTAMP AT TIME ZONE zona_horaria, 'YYYY-MM-DD'), recordatorios_activos"
        " FROM public.negocios WHERE id = $1", 1, nullptr, argumentos, nullptr, nullptr, 0), PQclear);
    if (!resultado || PQresultStatus(resultado.get()) != PGRES_TUPLES_OK || PQntuples(resultado.get()) != 1)
        return std::nullopt;
    return InformacionLocal{PQgetvalue(resultado.get(), 0, 0), PQgetvalue(resultado.get(), 0, 1),
        *PQgetvalue(resultado.get(), 0, 2) == 't'};
}


std::optional<std::string> consultarConfiguracion(int negocio, const std::string& usuario, bool local) {
    const auto n = std::to_string(-negocio);
    return consultarTexto(local ? "SELECT public.configuracion_local($1, $2)"
        : "SELECT public.configuracion_profesional($1, $2)", {n.c_str(), usuario.c_str()});
}

std::optional<std::string> guardarConfiguracion(int negocio, const std::string& usuario,
    const std::string& json, bool local) {
    const auto n = std::to_string(-negocio);
    return consultarTexto(local ? "SELECT public.guardar_configuracion_local($1, $2, $3::jsonb)"
        : "SELECT public.guardar_configuracion_profesional($1, $2, $3::jsonb)",
        {n.c_str(), usuario.c_str(), json.c_str()});
}

std::optional<std::string> guardarServicio(int negocio, const std::string& usuario, const Servicio& servicio) {
    const auto n = std::to_string(-negocio);
    const auto id = std::to_string(-static_cast<std::int64_t>(servicio.id));
    const auto minutos = std::to_string(servicio.minutos);
    return consultarTexto("SELECT public.guardar_servicio($1, $2, $3, $4, $5, $6)",
        {n.c_str(), usuario.c_str(), id.c_str(), servicio.nombre.c_str(), minutos.c_str(),
            servicio.activo ? "true" : "false"});
}

std::optional<std::string> darBajaProfesional(int negocio, const std::string& encargado, int profesional) {
    const auto local = std::to_string(-negocio);
    const auto id = std::to_string(-static_cast<std::int64_t>(profesional));
    return consultarTexto("SELECT public.dar_baja_profesional($1, $2, $3)",
        {local.c_str(), encargado.c_str(), id.c_str()});
}

}
