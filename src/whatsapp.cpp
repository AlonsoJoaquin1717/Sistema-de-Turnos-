#include "whatsapp.h"

#include <drogon/HttpClient.h>
#include <trantor/net/EventLoopThread.h>
#include <charconv>
#include <cstdlib>
#include <regex>
#include <stdexcept>

namespace turnos {
namespace {
std::string variable(const char* nombre) {
    const auto* valor = std::getenv(nombre);
    return valor ? valor : "";
}
}

NotificadorWhatsApp::NotificadorWhatsApp(ConfigWhatsApp config, std::string servidor)
    : config_(std::move(config)), servidor_(std::move(servidor)),
      hilo_(std::make_unique<trantor::EventLoopThread>()) {
    hilo_->run();
}

NotificadorWhatsApp::~NotificadorWhatsApp() = default;

ResultadoWhatsApp NotificadorWhatsApp::enviar(const std::string& negocio, const std::string& fecha,
    const std::string& hora) const {
    Json::Value mensaje;
    mensaje["messaging_product"] = "whatsapp";
    mensaje["to"] = config_.destinatario.substr(1);
    mensaje["type"] = "template";
    auto& plantilla = mensaje["template"];
    plantilla["name"] = config_.plantilla;
    plantilla["language"]["code"] = config_.idioma;
    Json::Value cuerpo;
    cuerpo["type"] = "body";
    for (const auto* texto : {&negocio, &fecha, &hora}) {
        Json::Value parametro;
        parametro["type"] = "text";
        parametro["text"] = *texto;
        cuerpo["parameters"].append(parametro);
    }
    plantilla["components"].append(cuerpo);

    const auto solicitud = drogon::HttpRequest::newHttpJsonRequest(mensaje);
    solicitud->setMethod(drogon::Post);
    solicitud->setPath("/" + config_.version + "/" + config_.numeroId + "/messages");
    solicitud->addHeader("Authorization", "Bearer " + config_.token);
    const auto cliente = drogon::HttpClient::newHttpClient(servidor_, hilo_->getLoop());
    const auto [resultado, respuesta] = cliente->sendRequest(solicitud, 8.0);
    if (resultado != drogon::ReqResult::Ok || !respuesta)
        return {"incierto", {}};
    const auto estado = respuesta->statusCode();
    if (estado >= 400 && estado < 500)
        return {"rechazado", {}};
    const auto json = respuesta->getJsonObject();
    if (estado >= 200 && estado < 300 && json && json->isObject()) {
        const Json::Value& datos = *json;
        const auto& mensajes = datos["messages"];
        if (mensajes.isArray() && !mensajes.empty() && mensajes[0].isObject()) {
            const auto& id = mensajes[0]["id"];
            if (id.isString() && !id.asString().empty())
                return {"aceptado", id.asString()};
        }
    }
    return {"incierto", {}};
}

std::unique_ptr<NotificadorWhatsApp> configurarWhatsApp() {
    if (variable("TURNOS_WHATSAPP_PRUEBA") != "1")
        return nullptr;

    ConfigWhatsApp config{0, variable("TURNOS_WA_DESTINATARIO"), variable("TURNOS_WA_VERSION"),
        variable("TURNOS_WA_NUMERO_ID"), variable("TURNOS_WA_PLANTILLA"), variable("TURNOS_WA_IDIOMA"),
        variable("TURNOS_WA_TOKEN")};
    const auto local = variable("TURNOS_WA_LOCAL");
    const auto [fin, error] = std::from_chars(local.data(), local.data() + local.size(), config.local);
    if (error != std::errc{} || fin != local.data() + local.size() || config.local <= 0
        || !std::regex_match(config.destinatario, std::regex("[+][1-9][0-9]{7,14}"))
        || !std::regex_match(config.version, std::regex("v[0-9]+[.][0-9]+"))
        || !std::regex_match(config.numeroId, std::regex("[0-9]+"))
        || !std::regex_match(config.plantilla, std::regex("[a-z0-9_]+"))
        || !std::regex_match(config.idioma, std::regex("[a-z]{2}(_[A-Z]{2})?"))
        || config.token.empty() || config.token.find_first_of(" \t\r\n") != std::string::npos)
        throw std::invalid_argument("Revisá TURNOS_WA_LOCAL, DESTINATARIO, VERSION, NUMERO_ID, PLANTILLA, IDIOMA y TOKEN.");
    return std::make_unique<NotificadorWhatsApp>(std::move(config));
}

}
