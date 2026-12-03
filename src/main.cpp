#include "agenda.h"
#include "cuentas.h"
#include "negocio_http.h"

#include <drogon/drogon.h>
#include <charconv>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <map>
#include <memory>
#include <string_view>

#ifdef TURNOS_WITH_POSTGRES
#include "configuracion.h"
#include "postgres.h"
#include "recordatorios.h"
#include "correo.h"
#endif

namespace {
using namespace drogon;
using Responder = std::function<void(const HttpResponsePtr&)>;

HttpResponsePtr error(HttpStatusCode estado, const char* mensaje) {
    Json::Value body;
    body["error"] = mensaje;
    auto respuesta = HttpResponse::newHttpJsonResponse(body);
    respuesta->setStatusCode(estado);
    return respuesta;
}

Json::Value intervaloJson(turnos::Intervalo horario) {
    Json::Value json;
    json["inicio"] = horario.inicio;
    json["fin"] = horario.fin;
    return json;
}

Json::Value turnoJson(const turnos::Turno& turno) {
    auto json = intervaloJson(turno.horario);
    json["id"] = Json::Int64(turno.id);
    json["profesional"] = turno.profesional;
    if (!turno.nombreProfesional.empty()) {
        json["nombre_profesional"] = turno.nombreProfesional;
        json["de_prueba"] = turno.profesional > 0;
    }
    json["servicio"] = turno.servicio;
    if (!turno.fecha.empty())
        json["fecha"] = turno.fecha;
    if (!turno.nombreServicio.empty())
        json["nombre_servicio"] = turno.nombreServicio;
    json["reprogramable"] = turno.reprogramable;
    return json;
}

#ifdef TURNOS_WITH_POSTGRES
std::string escaparHtml(const std::string& nombre) {
    std::string seguro;
    for (const char letra : nombre) {
        switch (letra) {
            case '&': seguro += "&amp;"; break;
            case '<': seguro += "&lt;"; break;
            case '>': seguro += "&gt;"; break;
            case '"': seguro += "&quot;"; break;
            case '\'': seguro += "&#39;"; break;
            default: seguro += letra; break;
        }
    }
    return seguro;
}

HttpResponsePtr paginaLocal(int negocio) {
    const auto local = turnos::informacionLocal(negocio);
    if (!local)
        return error(k404NotFound, "No se encontró este local.");
    std::ifstream archivo(std::filesystem::u8path(TURNOS_WEB_ROOT) / "index.html", std::ios::binary);
    if (!archivo)
        return error(k503ServiceUnavailable, "No se pudo cargar la página de turnos.");
    std::string pagina((std::istreambuf_iterator<char>(archivo)), std::istreambuf_iterator<char>());
    const auto nombre = escaparHtml(local->nombre);
    const auto reemplazar = [&pagina](std::string_view base, const std::string& valor) {
        if (const auto posicion = pagina.find(base); posicion != std::string::npos)
            pagina.replace(posicion, base.size(), valor);
    };
    reemplazar("<title>Turnos</title>", "<title>Turnos | " + nombre + "</title>");
    reemplazar("<h1 id=\"negocio\">Turnos</h1>", "<h1 id=\"negocio\">" + nombre + "</h1>");
    auto respuesta = HttpResponse::newHttpResponse();
    respuesta->setContentTypeCode(CT_TEXT_HTML);
    respuesta->addHeader("Cache-Control", "no-store");
    respuesta->setBody(std::move(pagina));
    return respuesta;
}
#endif

void registrarRutas(turnos::Agenda& agenda, bool postgresVerificado, const std::string& origenDemo,
    const turnos::AutorizarCuenta& autorizarCuenta) {
    app().registerHandler("/health", [postgresVerificado](const HttpRequestPtr&, Responder&& responder) {
        Json::Value json;
        json["status"] = "ok";
        if (postgresVerificado)
            json["postgres_al_arrancar"] = "ok";
        responder(HttpResponse::newHttpJsonResponse(json));
    }, {Get});

    turnos::registrarRutaLocal("/api/catalogo", [&agenda, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        Json::Value json;
        json["negocio"]["id"] = negocio;
        json["negocio"]["nombre"] = agenda.negocio().nombre;
        json["servicios"] = Json::Value(Json::arrayValue);
        json["profesionales"] = Json::Value(Json::arrayValue);
        auto servicios = agenda.servicios();
        auto profesionales = agenda.profesionales();
        auto asignaciones = agenda.asignaciones();
#ifdef TURNOS_WITH_POSTGRES
        if (autorizarCuenta) {
            std::string cliente;
            autorizarCuenta(req, cliente, false);
            auto catalogo = turnos::consultarProfesionales(agenda, negocio, cliente);
            auto serviciosDB = turnos::consultarServicios(negocio);
            auto local = turnos::informacionLocal(negocio);
            if (!catalogo || !serviciosDB || !local) {
                responder(error(k503ServiceUnavailable, "No se pudo consultar el catálogo."));
                return;
            }
            profesionales = std::move(catalogo->profesionales);
            asignaciones = std::move(catalogo->asignaciones);
            servicios = std::move(*serviciosDB);
            json["hoy"] = local->hoy;
            json["recordatorios_activos"] = local->recordatoriosActivos;
            json["negocio"]["nombre"] = local->nombre;
        }
#endif
        for (const auto& servicio : servicios) {
            Json::Value item;
            item["id"] = servicio.id;
            item["nombre"] = servicio.nombre;
            item["minutos"] = servicio.minutos;
            json["servicios"].append(item);
        }
        for (const auto& profesional : profesionales) {
            Json::Value item;
            item["id"] = profesional.id;
            item["nombre"] = profesional.nombre;
            item["servicios"] = Json::Value(Json::arrayValue);
            for (const auto& asignacion : asignaciones)
                if (asignacion.profesional == profesional.id)
                    item["servicios"].append(asignacion.servicio);
            json["profesionales"].append(item);
        }
        auto respuesta = HttpResponse::newHttpJsonResponse(json);
        respuesta->addHeader("Cache-Control", "no-store");
        responder(respuesta);
    }, Get);

    turnos::registrarRutaLocal("/api/horarios", [&agenda, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        const auto profesional = req->getOptionalParameter<int>("profesional");
        const auto servicio = req->getOptionalParameter<int>("servicio");
        if (!profesional || !servicio) {
            responder(error(k400BadRequest, "Elegí un profesional y un servicio válidos."));
            return;
        }
        Json::Value json;
        int minutos = agenda.duracion(*profesional, *servicio);
        json["horarios"] = Json::Value(Json::arrayValue);
        std::vector<turnos::Intervalo> horarios;
#ifdef TURNOS_WITH_POSTGRES
        if (autorizarCuenta) {
            std::string cliente;
            if (auto rechazo = autorizarCuenta(req, cliente, false)) {
                responder(rechazo);
                return;
            }
            const auto fecha = req->getParameter("fecha");
            if (!turnos::fechaValida(fecha)) {
                responder(error(k400BadRequest, "Elegí una fecha válida."));
                return;
            }
            auto opciones = turnos::consultarHorarios(negocio, *profesional, *servicio, fecha, cliente);
            if (!opciones) {
                responder(error(k503ServiceUnavailable, "No se pudieron consultar los horarios."));
                return;
            }
            horarios = std::move(*opciones);
            minutos = horarios.empty() ? 0 : horarios.front().fin - horarios.front().inicio;
        } else {
#endif
            horarios = agenda.horarios(*profesional, *servicio);
            if (minutos == 0) {
                responder(error(k400BadRequest, "Elegí un profesional y un servicio válidos."));
                return;
            }
#ifdef TURNOS_WITH_POSTGRES
        }
#endif
        json["minutos"] = minutos;
        for (const auto& horario : horarios)
            json["horarios"].append(intervaloJson(horario));
        auto respuesta = HttpResponse::newHttpJsonResponse(json);
        respuesta->addHeader("Cache-Control", "no-store");
        responder(respuesta);
    }, Get);

    const auto listarTurnos = [&agenda, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        std::vector<turnos::Turno> reservas;
        std::string cliente;
#ifdef TURNOS_WITH_POSTGRES
        if (autorizarCuenta) {
            if (auto rechazo = autorizarCuenta(req, cliente, false)) {
                responder(rechazo);
                return;
            }
            auto propias = turnos::consultarReservas(negocio, cliente);
            if (!propias) {
                responder(error(k503ServiceUnavailable, "No se pudieron consultar tus turnos."));
                return;
            }
            reservas = std::move(*propias);
        } else
#endif
            reservas = agenda.turnos();
        Json::Value json(Json::arrayValue);
        for (const auto& turno : reservas)
            json.append(turnoJson(turno));
        if (req->path() == "/api/mis-turnos") {
            Json::Value privados;
            privados["cliente"] = cliente;
            privados["turnos"] = std::move(json);
            privados["puede_cancelar"] = true;
            json = std::move(privados);
        }
        auto respuesta = HttpResponse::newHttpJsonResponse(json);
        respuesta->addHeader("Cache-Control", "no-store");
        responder(respuesta);
    };
    turnos::registrarRutaLocal("/api/turnos", listarTurnos, Get);
    if (autorizarCuenta)
        turnos::registrarRutaLocal("/api/mis-turnos", listarTurnos, Get);

#ifdef TURNOS_WITH_POSTGRES
    if (autorizarCuenta) {
        turnos::registrarRutaLocal("/", [](const HttpRequestPtr&, Responder&& responder, int negocio) {
            responder(paginaLocal(negocio));
        }, Get);
        turnos::registrarRutaLocal("/api/mis-turnos/reprogramar",
            [autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
                std::string cliente;
                if (auto rechazo = autorizarCuenta(req, cliente, false)) {
                    responder(rechazo);
                    return;
                }
                const auto id = req->getOptionalParameter<std::int64_t>("id");
                const auto fecha = req->getParameter("fecha");
                if (!id || *id <= 0 || !turnos::fechaValida(fecha)) {
                    responder(error(k400BadRequest, "Elegí un turno y una fecha válidos."));
                    return;
                }
                bool encontrado = false;
                const auto horarios = turnos::horariosReprogramacion(negocio, cliente, *id, fecha, encontrado);
                if (!horarios) {
                    responder(error(k503ServiceUnavailable, "No se pudieron consultar los horarios."));
                    return;
                }
                if (!encontrado) {
                    responder(error(k404NotFound, "No se encontró un turno futuro para reprogramar."));
                    return;
                }
                Json::Value datos;
                datos["horarios"] = Json::Value(Json::arrayValue);
                for (const auto& horario : *horarios)
                    datos["horarios"].append(intervaloJson(horario));
                auto respuesta = HttpResponse::newHttpJsonResponse(datos);
                respuesta->addHeader("Cache-Control", "no-store");
                responder(respuesta);
            }, Get);
        turnos::registrarRutaLocal("/api/mis-turnos/reprogramar",
            [origenDemo, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
                if (req->getHeader("origin") != origenDemo) {
                    responder(error(k403Forbidden, "Origen inválido."));
                    return;
                }
                std::string cliente;
                if (auto rechazo = autorizarCuenta(req, cliente, true)) {
                    responder(rechazo);
                    return;
                }
                const auto json = req->getJsonObject();
                if (!json || !json->isObject() || !(*json)["id"].isInt64() || (*json)["id"].asInt64() <= 0
                    || !(*json)["fecha"].isString() || !turnos::fechaValida((*json)["fecha"].asString())
                    || !(*json)["inicio"].isInt() || (*json)["inicio"].asInt() < 0
                    || (*json)["inicio"].asInt() >= 1440 || (*json)["inicio"].asInt() % 15 != 0) {
                    responder(error(k400BadRequest, "Elegí un turno, una fecha y una hora válidos."));
                    return;
                }
                const auto resultado = turnos::reprogramarReserva(negocio, cliente, (*json)["id"].asInt64(),
                    (*json)["fecha"].asString(), (*json)["inicio"].asInt());
                switch (resultado.estado) {
                    case turnos::EstadoReserva::confirmada:
                        responder(HttpResponse::newHttpJsonResponse(turnoJson(resultado.turno)));
                        return;
                    case turnos::EstadoReserva::noEncontrada:
                        responder(error(k404NotFound, "No se encontró un turno futuro para reprogramar."));
                        return;
                    case turnos::EstadoReserva::noDisponible:
                    case turnos::EstadoReserva::clienteOcupado:
                        responder(error(k409Conflict, "Ese horario dejó de estar disponible. Tu turno original se conserva."));
                        return;
                    default:
                        responder(error(k503ServiceUnavailable, "No se pudo confirmar el cambio."));
                        return;
                }
            }, Post);
        turnos::registrarRutaLocal("/api/agenda-general",
            [&agenda, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
                std::string usuario;
                if (auto rechazo = autorizarCuenta(req, usuario, false)) {
                    responder(rechazo);
                    return;
                }
                const auto permisos = turnos::consultarPermisos(negocio, usuario);
                if (!permisos) {
                    responder(error(k503ServiceUnavailable, "No se pudieron verificar los permisos."));
                    return;
                }
                if (!permisos->encargado) {
                    responder(error(k403Forbidden, "Solo un encargado de este negocio puede consultar la agenda general."));
                    return;
                }
                const auto fecha = req->getParameter("fecha");
                const auto filtro = req->getParameter("profesional");
                const auto profesional = req->getOptionalParameter<int>("profesional");
                if (!turnos::fechaValida(fecha) || (!filtro.empty() && (!profesional || *profesional == 0))) {
                    responder(error(k400BadRequest, "Elegí una fecha y un profesional válidos."));
                    return;
                }
                const auto turnos = turnos::consultarAgendaGeneral(negocio, fecha);
                const auto catalogo = turnos::consultarProfesionales(agenda, negocio);
                if (!turnos || !catalogo) {
                    responder(error(k503ServiceUnavailable, "No se pudo consultar la agenda general."));
                    return;
                }
                Json::Value datos;
                datos["usuario"] = usuario;
                datos["fecha"] = fecha;
                datos["turnos"] = Json::Value(Json::arrayValue);
                datos["profesionales"] = Json::Value(Json::arrayValue);
                std::map<int, std::string> profesionales;
                for (const auto& persona : catalogo->profesionales)
                    profesionales.emplace(persona.id, persona.nombre);
                for (const auto& turno : *turnos) {
                    profesionales.emplace(turno.profesional, turno.nombreProfesional);
                    if (!profesional || turno.profesional == *profesional) {
                        auto item = turnoJson(turno);
                        item["nombre_cliente"] = turno.nombreCliente;
                        datos["turnos"].append(std::move(item));
                    }
                }
                for (const auto& [id, nombre] : profesionales) {
                    Json::Value opcion;
                    opcion["id"] = id;
                    opcion["nombre"] = nombre;
                    datos["profesionales"].append(std::move(opcion));
                }
                auto respuesta = HttpResponse::newHttpJsonResponse(datos);
                respuesta->addHeader("Cache-Control", "no-store");
                responder(respuesta);
            }, Get);
        turnos::registrarRutaLocal("/api/agenda-profesional",
            [autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
                std::string usuario;
                if (auto rechazo = autorizarCuenta(req, usuario, false)) {
                    responder(rechazo);
                    return;
                }
                const auto permisos = turnos::consultarPermisos(negocio, usuario);
                if (permisos && !permisos->profesional) {
                    responder(error(k403Forbidden, "Esta cuenta no es profesional de este negocio."));
                    return;
                }
                const auto turnos = permisos ? turnos::consultarAgendaProfesional(negocio, usuario) : std::nullopt;
                if (!turnos) {
                    responder(error(k503ServiceUnavailable, "No se pudo consultar la agenda profesional."));
                    return;
                }
                Json::Value datos;
                datos["usuario"] = usuario;
                datos["turnos"] = Json::Value(Json::arrayValue);
                for (const auto& turno : *turnos) {
                    auto item = turnoJson(turno);
                    item["nombre_cliente"] = turno.nombreCliente;
                    datos["turnos"].append(std::move(item));
                }
                auto respuesta = HttpResponse::newHttpJsonResponse(datos);
                respuesta->addHeader("Cache-Control", "no-store");
                responder(respuesta);
            }, Get);
        turnos::registrarRutaLocal("/api/mis-turnos/cancelar",
            [origenDemo, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
                if (req->getHeader("origin") != origenDemo) {
                    responder(error(k403Forbidden, "La cancelación debe originarse en la demo local."));
                    return;
                }
                std::string cliente;
                if (auto rechazo = autorizarCuenta(req, cliente, true)) {
                    responder(rechazo);
                    return;
                }
                const auto json = req->getJsonObject();
                if (!json || !json->isObject() || !(*json)["id"].isInt64() || (*json)["id"].asInt64() <= 0) {
                    responder(error(k400BadRequest, "Identificador de turno inválido."));
                    return;
                }
                switch (turnos::cancelarReserva(negocio, cliente, (*json)["id"].asInt64())) {
                    case turnos::EstadoCancelacion::cancelado: {
                        Json::Value datos;
                        datos["cancelado"] = true;
                        responder(HttpResponse::newHttpJsonResponse(datos));
                        return;
                    }
                    case turnos::EstadoCancelacion::noEncontrado:
                        responder(error(k404NotFound, "No se encontró el turno."));
                        return;
                    case turnos::EstadoCancelacion::error:
                        responder(error(k503ServiceUnavailable, "No se pudo cancelar el turno."));
                        return;
                }
            }, Post);
    }
#endif

    turnos::registrarRutaLocal("/api/turnos", [&agenda, origenDemo, autorizarCuenta](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        if (req->getHeader("origin") != origenDemo) {
            responder(error(k403Forbidden, "La reserva debe originarse en la demo local."));
            return;
        }
        std::string cliente;
        if (autorizarCuenta) {
            if (auto rechazo = autorizarCuenta(req, cliente, true)) {
                responder(rechazo);
                return;
            }
        }
        const auto json = req->getJsonObject();
        if (!json || !json->isObject() || !(*json)["profesional"].isInt()
            || !(*json)["servicio"].isInt() || !(*json)["inicio"].isInt()) {
            responder(error(k400BadRequest, "Enviá profesional, servicio e inicio como enteros."));
            return;
        }

        const int profesional = (*json)["profesional"].asInt();
        const int servicio = (*json)["servicio"].asInt();
        const int inicio = (*json)["inicio"].asInt();
        turnos::ResultadoReserva resultado;
#ifdef TURNOS_WITH_POSTGRES
        if (autorizarCuenta) {
            const auto& dia = (*json)["fecha"];
            const auto& datosReserva = *json;
            const auto& consentimiento = datosReserva["acepta_recordatorio"];
            const auto& correo = datosReserva["acepta_email"];
            if ((datosReserva.isMember("acepta_recordatorio") && !consentimiento.isBool())
                || (datosReserva.isMember("acepta_email") && !correo.isBool())) {
                responder(error(k400BadRequest, "El consentimiento debe ser verdadero o falso."));
                return;
            }
            if (!dia.isString() || !turnos::fechaValida(dia.asString()) || inicio < 0 || inicio >= 1440
                || inicio % 15 != 0 || profesional == 0 || servicio == 0) {
                responder(error(k400BadRequest, "Elegí una fecha, profesional, servicio y horario válidos."));
                return;
            }
            resultado = turnos::guardarReserva({0, negocio, profesional, servicio, {inicio, 0}},
                cliente, dia.asString(), (consentimiento.isBool() && consentimiento.asBool()) || (correo.isBool() && correo.asBool()),
                correo.isBool() && correo.asBool());
        } else
#endif
            resultado = agenda.reservar(profesional, servicio, inicio);
        switch (resultado.estado) {
            case turnos::EstadoReserva::noEncontrada:
                responder(error(k404NotFound, "No se encontró el turno."));
                return;
            case turnos::EstadoReserva::sinPermiso:
                responder(error(k403Forbidden, "No podés reservar un turno con vos mismo."));
                return;
            case turnos::EstadoReserva::clienteOcupado:
                responder(error(k409Conflict, "Ya tenés un turno que se superpone con ese horario."));
                return;
            case turnos::EstadoReserva::error:
                responder(error(k503ServiceUnavailable, "No se pudo guardar el turno."));
                return;
            case turnos::EstadoReserva::invalida:
                responder(error(k400BadRequest, "Los datos de la reserva son inválidos."));
                return;
            case turnos::EstadoReserva::noDisponible:
                responder(error(k409Conflict, "Ese horario ya pasó o dejó de estar disponible."));
                return;
            case turnos::EstadoReserva::confirmada:
                auto respuesta = HttpResponse::newHttpJsonResponse(turnoJson(resultado.turno));
                respuesta->setStatusCode(k201Created);
                responder(respuesta);
        }
    }, Post);
}
}

int main(int argc, char* argv[]) {
#ifdef TURNOS_WITH_POSTGRES
    if (argc == 2 && std::string_view(argv[1]) == "--diagnostico-correo")
        return turnos::diagnosticarCorreo();
#endif
    unsigned puerto = 8080;
    if (const char* configurado = std::getenv("TURNOS_PORT")) {
        const std::string_view valor(configurado);
        const auto resultado = std::from_chars(valor.data(), valor.data() + valor.size(), puerto);
        if (resultado.ec != std::errc{} || resultado.ptr != valor.data() + valor.size()
            || puerto == 0 || puerto > 65535) {
            std::cerr << "TURNOS_PORT debe ser un puerto entre 1 y 65535.\n";
            return 1;
        }
    }
    const std::string origenDemo = "http://127.0.0.1:" + std::to_string(puerto);
    turnos::Agenda agenda;
    turnos::AutorizarCuenta autorizarCuenta;
    const char* configurarPostgres = std::getenv("TURNOS_POSTGRES");
    const bool usarPostgres = configurarPostgres && std::string_view(configurarPostgres) == "1";
#ifdef TURNOS_WITH_POSTGRES
    std::unique_ptr<turnos::ProcesadorRecordatorios> procesador;
#endif
    if (usarPostgres) {
#ifdef TURNOS_WITH_POSTGRES
        if (!turnos::verificarPostgres()) {
            std::cerr << "No se pudo verificar PostgreSQL. Revisá el servicio, las credenciales "
                         "de turnos_app y las migraciones de turnos_dev.\n";
            return 1;
        }
        autorizarCuenta = turnos::registrarRutasCuentas(origenDemo);
        turnos::registrarRutasConfiguracion(autorizarCuenta, origenDemo);
        try {
            procesador = std::make_unique<turnos::ProcesadorRecordatorios>(turnos::configurarCorreo());
        } catch (const std::invalid_argument& error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
#else
        std::cerr << "Esta compilación no tiene soporte para PostgreSQL.\n";
        return 1;
#endif
    }
    registrarRutas(agenda, usarPostgres, origenDemo, autorizarCuenta);
    drogon::app().setDocumentRoot(TURNOS_WEB_ROOT)
        .setThreadNum(2)
        .addListener("127.0.0.1", static_cast<unsigned short>(puerto))
        .run();
}
