#include "configuracion.h"
#include "negocio_http.h"
#include "postgres.h"

#include <drogon/drogon.h>
#include <algorithm>
#include <array>
#include <set>

namespace turnos {

bool fechaValida(const std::string& fecha) {
    if (fecha.size() != 10 || fecha[4] != '-' || fecha[7] != '-')
        return false;
    for (std::size_t i = 0; i < fecha.size(); ++i)
        if (i != 4 && i != 7 && (fecha[i] < '0' || fecha[i] > '9'))
            return false;
    const int ano = std::stoi(fecha.substr(0, 4));
    const int mes = std::stoi(fecha.substr(5, 2));
    const int dia = std::stoi(fecha.substr(8, 2));
    constexpr int dias[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const bool bisiesto = ano % 4 == 0 && (ano % 100 != 0 || ano % 400 == 0);
    return ano > 0 && mes >= 1 && mes <= 12 && dia >= 1 && dia <= dias[mes - 1] + (mes == 2 && bisiesto);
}

namespace {
using namespace drogon;
using Responder = std::function<void(const HttpResponsePtr&)>;

HttpResponsePtr respuesta(HttpStatusCode codigo, Json::Value datos) {
    auto resp = HttpResponse::newHttpJsonResponse(datos);
    resp->setStatusCode(codigo);
    resp->addHeader("Cache-Control", "no-store");
    return resp;
}

HttpResponsePtr error(HttpStatusCode codigo, const char* mensaje) {
    Json::Value datos;
    datos["error"] = mensaje;
    return respuesta(codigo, datos);
}

bool enteroEntre(const Json::Value& valor, int minimo, int maximo) {
    return valor.isInt() && valor.asInt() >= minimo && valor.asInt() <= maximo;
}

bool fechaHoraValida(const Json::Value& valor) {
    if (!valor.isString())
        return false;
    const auto texto = valor.asString();
    return texto.size() == 16 && fechaValida(texto.substr(0, 10)) && texto[10] == 'T'
        && texto[13] == ':' && texto[11] >= '0' && texto[11] <= '2'
        && texto[12] >= '0' && texto[12] <= (texto[11] == '2' ? '3' : '9')
        && texto[14] >= '0' && texto[14] <= '5' && texto[15] >= '0' && texto[15] <= '9';
}

bool nombreValido(const Json::Value& dato) {
    if (!dato.isString())
        return false;
    const auto nombre = dato.asString();
    return nombre.size() <= 120 && nombre.find('\0') == std::string::npos
        && nombre.find_first_not_of(" \t\r\n") != std::string::npos;
}

bool configuracionValida(const Json::Value& datos, bool local) {
    if (!datos.isObject() || !datos["jornadas"].isArray() || datos["jornadas"].size() > 14
        || !datos["bloqueos"].isArray() || datos["bloqueos"].size() > 100)
        return false;
    std::array<const Json::Value*, 8> jornadas{};
    std::array<const Json::Value*, 8> descansos{};
    for (const auto& j : datos["jornadas"]) {
        if (!j.isObject() || !enteroEntre(j["dia"], 1, 7) || !enteroEntre(j["inicio"], 0, 1439)
            || !enteroEntre(j["fin"], 1, 1440) || j["inicio"].asInt() >= j["fin"].asInt()
            || !j["descanso"].isBool())
            return false;
        auto& destino = j["descanso"].asBool() ? descansos[j["dia"].asInt()] : jornadas[j["dia"].asInt()];
        if (destino)
            return false;
        destino = &j;
    }
    for (int dia = 1; dia <= 7; ++dia) {
        if (descansos[dia] && (!jornadas[dia]
            || (*descansos[dia])["inicio"].asInt() < (*jornadas[dia])["inicio"].asInt()
            || (*descansos[dia])["fin"].asInt() > (*jornadas[dia])["fin"].asInt()))
            return false;
    }
    for (const auto& b : datos["bloqueos"]) {
        if (!b.isObject() || !fechaHoraValida(b["inicio"]) || !fechaHoraValida(b["fin"])
            || b["inicio"].asString() >= b["fin"].asString())
            return false;
    }
    if (local)
        return nombreValido(datos["nombre"]);
    if ((!datos["horario_propio"].isNull() && !datos["horario_propio"].isBool())
        || !datos["servicios"].isArray() || datos["servicios"].size() > 2000)
        return false;
    std::set<int> ids;
    for (const auto& s : datos["servicios"]) {
        if (!s.isObject() || !s["id"].isInt() || s["id"].asInt() == 0
            || !ids.insert(s["id"].asInt()).second || !s["habilitado"].isBool()
            || !(s["propios"].isNull() || enteroEntre(s["propios"], 1, 1440)))
            return false;
    }
    return true;
}

bool servicioValido(const Json::Value& datos) {
    return datos.isObject() && datos["id"].isInt() && nombreValido(datos["nombre"])
        && enteroEntre(datos["minutos"], 1, 1440) && datos["activo"].isBool();
}
void registrarConfiguracion(const AutorizarCuenta& autorizar, const std::string& origen, bool local) {
    const char* ruta = local ? "/api/configuracion-local" : "/api/configuracion-profesional";
    const char* denegado = local ? "Solo un encargado puede configurar el local." : "Esta cuenta no es profesional.";
    registrarRutaLocal(ruta, [autorizar, local, denegado](const HttpRequestPtr& req, Responder&& cb, int negocio) {
        std::string usuario;
        if (auto rechazo = autorizar(req, usuario, false)) { cb(rechazo); return; }
        const auto config = consultarConfiguracion(negocio, usuario, local);
        if (!config) { cb(error(k503ServiceUnavailable, "No se pudo leer tu configuración.")); return; }
        if (config->empty()) { cb(error(k403Forbidden, denegado)); return; }
        Json::Reader reader;
        Json::Value datos;
        if (!reader.parse(*config, datos)) { cb(error(k503ServiceUnavailable, "No se pudo leer tu configuración.")); return; }
        cb(respuesta(k200OK, datos));
    }, Get);

    registrarRutaLocal(ruta, [autorizar, origen, local, denegado](const HttpRequestPtr& req, Responder&& cb, int negocio) {
        if (req->getHeader("origin") != origen) { cb(error(k403Forbidden, "Origen inválido.")); return; }
        std::string usuario;
        if (auto rechazo = autorizar(req, usuario, true)) { cb(rechazo); return; }
        auto datos = req->getJsonObject();
        if (!datos || !configuracionValida(*datos, local)) { cb(error(k400BadRequest,
            local ? "Revisá el nombre, los horarios, descansos y cierres."
                  : "Revisá los horarios, descansos, bloqueos y servicios.")); return; }
        Json::StreamWriterBuilder writer;
        const auto cambio = guardarConfiguracion(negocio, usuario, Json::writeString(writer, *datos), local);
        if (!cambio) { cb(error(k503ServiceUnavailable, "No se pudo guardar tu configuración.")); return; }
        if (*cambio != "t") { cb(error(k403Forbidden, denegado)); return; }
        cb(respuesta(k200OK, Json::Value(Json::objectValue)));
    }, Post);
}
}

void registrarRutasConfiguracion(const AutorizarCuenta& autorizar, const std::string& origen) {
    registrarConfiguracion(autorizar, origen, false);
    registrarConfiguracion(autorizar, origen, true);

    registrarRutaLocal("/api/recordatorios", [autorizar](const HttpRequestPtr& req, Responder&& cb, int negocio) {
        std::string usuario;
        if (auto rechazo = autorizar(req, usuario, false)) { cb(rechazo); return; }
        const auto config = consultarRecordatorios(negocio, usuario);
        if (config && config->empty()) {
            cb(error(k403Forbidden, "Solo el encargado puede configurar los recordatorios."));
            return;
        }
        Json::Reader reader;
        Json::Value datos;
        if (!config || !reader.parse(*config, datos)) {
            cb(error(k503ServiceUnavailable, "No se pudieron consultar los recordatorios."));
            return;
        }
        cb(respuesta(k200OK, datos));
    }, Get);

    registrarRutaLocal("/api/recordatorios", [autorizar, origen](const HttpRequestPtr& req, Responder&& cb, int negocio) {
        if (req->getHeader("origin") != origen) { cb(error(k403Forbidden, "Origen inválido.")); return; }
        std::string usuario;
        if (auto rechazo = autorizar(req, usuario, true)) { cb(rechazo); return; }
        const auto datos = req->getJsonObject();
        if (!datos || !(*datos)["activo"].isBool() || !enteroEntre((*datos)["minutos"], 1, 10080)) {
            cb(error(k400BadRequest, "Ingresá una anticipación de entre 1 y 10080 minutos."));
            return;
        }
        std::string asunto, cuerpo;
        if (datos->isMember("asunto") || datos->isMember("cuerpo")) {
            const Json::Value& contenido = *datos;
            if (!contenido["asunto"].isString() || !contenido["cuerpo"].isString()) {
                cb(error(k400BadRequest, "Completá el asunto y el mensaje del correo."));
                return;
            }
            asunto = contenido["asunto"].asString();
            cuerpo = contenido["cuerpo"].asString();
            const auto longitud = [](const std::string& texto) {
                return std::count_if(texto.begin(), texto.end(),
                    [](unsigned char c) { return (c & 0xc0) != 0x80; });
            };
            if (asunto.find_first_not_of(" \t") == std::string::npos || longitud(asunto) > 120
                || asunto.find_first_of("\r\n") != std::string::npos || asunto.find('\0') != std::string::npos
                || cuerpo.find_first_not_of(" \t\r\n") == std::string::npos || longitud(cuerpo) > 2000
                || cuerpo.find('\0') != std::string::npos) {
                cb(error(k400BadRequest, "Ingresá un asunto de hasta 120 caracteres y un mensaje de hasta 2000."));
                return;
            }
        }
        const auto cambio = guardarRecordatorios(negocio, usuario, (*datos)["activo"].asBool(),
            (*datos)["minutos"].asInt(), asunto, cuerpo);
        if (!cambio) { cb(error(k503ServiceUnavailable, "No se pudieron guardar los recordatorios.")); return; }
        if (*cambio != "t") { cb(error(k403Forbidden, "Solo el encargado puede configurar los recordatorios.")); return; }
        cb(respuesta(k200OK, Json::Value(Json::objectValue)));
    }, Post);

    registrarRutaLocal("/api/servicios-admin", [autorizar](const HttpRequestPtr& req, Responder&& cb, int negocio) {
        std::string usuario;
        if (auto rechazo = autorizar(req, usuario, false)) { cb(rechazo); return; }
        const auto permisos = consultarPermisos(negocio, usuario);
        if (!permisos) { cb(error(k503ServiceUnavailable, "No se pudieron consultar los permisos.")); return; }
        if (!permisos->encargado) { cb(error(k403Forbidden, "Solo el encargado puede administrar servicios.")); return; }
        const auto lista = consultarServicios(negocio, true);
        if (!lista) { cb(error(k503ServiceUnavailable, "No se pudo consultar el catálogo.")); return; }
        Json::Value datos(Json::arrayValue);
        for (const auto& servicio : *lista) {
            Json::Value item;
            item["id"] = servicio.id;
            item["nombre"] = servicio.nombre;
            item["minutos"] = servicio.minutos;
            item["activo"] = servicio.activo;
            datos.append(item);
        }
        cb(respuesta(k200OK, datos));
    }, Get);

    registrarRutaLocal("/api/servicios-admin", [autorizar, origen](const HttpRequestPtr& req, Responder&& cb, int negocio) {
        if (req->getHeader("origin") != origen) { cb(error(k403Forbidden, "Origen inválido.")); return; }
        std::string usuario;
        if (auto rechazo = autorizar(req, usuario, true)) { cb(rechazo); return; }
        const auto datos = req->getJsonObject();
        if (!datos || !servicioValido(*datos)) { cb(error(k400BadRequest, "Ingresá un nombre y una duración válida.")); return; }
        const auto cambio = guardarServicio(negocio, usuario, {(*datos)["id"].asInt(), negocio,
            (*datos)["nombre"].asString(), (*datos)["minutos"].asInt(), (*datos)["activo"].asBool()});
        if (!cambio) { cb(error(k503ServiceUnavailable, "No se pudo guardar el servicio.")); return; }
        if (*cambio == "sin_permiso") { cb(error(k403Forbidden, "Solo el encargado puede administrar servicios.")); return; }
        if (*cambio == "no_existe") { cb(error(k404NotFound, "El servicio no existe.")); return; }
        cb(respuesta(k200OK, Json::Value(Json::objectValue)));
    }, Post);
}

}
