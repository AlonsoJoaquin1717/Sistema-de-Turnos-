#include "correo.h"

#include <drogon/HttpClient.h>
#include <trantor/net/EventLoopThread.h>
#include <algorithm>
#include <charconv>
#include <cstdlib>
#include <iostream>
#include <regex>
#include <stdexcept>

namespace turnos {
namespace {
std::string variable(const char* nombre) {
    const auto* valor = std::getenv(nombre);
    return valor ? valor : "";
}

void mostrarErrorResend(const drogon::HttpResponsePtr& respuesta) {
    std::cerr << "Correo: Resend rechazo el pedido (HTTP " << static_cast<int>(respuesta->statusCode()) << ")";
    const auto json = respuesta->getJsonObject();
    if (json && json->isObject()) {
        const Json::Value& error = *json;
        static const std::regex nombreSeguro("[a-z_]{1,48}");
        if (error["name"].isString() && std::regex_match(error["name"].asString(), nombreSeguro))
            std::cerr << " " << error["name"].asString();
        if (error["message"].isString()) {
            const auto mensaje = error["message"].asString();
            if (mensaje.find("API key is invalid") != std::string::npos)
                std::cerr << " - clave de API invalida";
            else if (mensaje.find("required") != std::string::npos)
                std::cerr << " - faltan campos obligatorios";
            else if (mensaje.find("testing emails") != std::string::npos)
                std::cerr << " - el remitente de prueba solo permite el correo de tu cuenta de Resend";
        }
    }
    std::cerr << ".\n";
}

std::string completarPlantilla(const std::string& plantilla, const std::string& negocio,
    const std::string& fecha, const std::string& hora) {
    static const std::regex variable(R"(\{(local|fecha|hora)\})");
    std::string mensaje;
    std::size_t fin = 0;
    for (std::sregex_iterator it(plantilla.begin(), plantilla.end(), variable), ultimo; it != ultimo; ++it) {
        const auto inicio = static_cast<std::size_t>(it->position());
        mensaje.append(plantilla, fin, inicio - fin);
        const auto clave = (*it)[1].str();
        mensaje += clave == "local" ? negocio : clave == "fecha" ? fecha : hora;
        fin = inicio + it->length();
    }
    return mensaje.append(plantilla, fin, std::string::npos);
}

bool direccionValida(const std::string& valor) {
    static const std::regex formato(R"([^\s@<>,;]+@[^\s@<>,;]+\.[^\s@<>,;.]+)");
    return valor.size() <= 254 && std::regex_match(valor, formato);
}
}

NotificadorCorreo::NotificadorCorreo(ConfigCorreo config, std::string servidor)
    : config_(std::move(config)), servidor_(std::move(servidor)),
      hilo_(std::make_unique<trantor::EventLoopThread>()) {
    hilo_->run();
}

NotificadorCorreo::~NotificadorCorreo() = default;

ResultadoCorreo NotificadorCorreo::enviar(const std::string& clave, const std::string& destinatario,
    const std::string& negocio, const std::string& fecha, const std::string& hora,
    const std::string& asunto, const std::string& cuerpo) const {
    if (!direccionValida(destinatario)) {
        std::cerr << "Correo: dirección de destino inválida.\n";
        return {"rechazado", {}};
    }

    Json::Value mensaje;
    mensaje["from"] = config_.remitente;
    mensaje["to"].append(destinatario);
    auto asuntoCompleto = completarPlantilla(asunto, negocio, fecha, hora);
    std::replace_if(asuntoCompleto.begin(), asuntoCompleto.end(),
        [](char c) { return c == '\r' || c == '\n'; }, ' ');
    mensaje["subject"] = asuntoCompleto;
    mensaje["text"] = completarPlantilla(cuerpo, negocio, fecha, hora);

    const auto solicitud = drogon::HttpRequest::newHttpJsonRequest(mensaje);
    solicitud->setMethod(drogon::Post);
    solicitud->setPath("/emails");
    solicitud->addHeader("Authorization", "Bearer " + config_.token);
    solicitud->addHeader("Idempotency-Key", "recordatorio/" + clave);
    const auto cliente = drogon::HttpClient::newHttpClient(servidor_, hilo_->getLoop());
    const auto [resultado, respuesta] = cliente->sendRequest(solicitud, 8.0);
    if (resultado != drogon::ReqResult::Ok || !respuesta) {
        std::cerr << "Correo: fallo de conexión con Resend (" << drogon::to_string_view(resultado) << ").\n";
        return {"incierto", {}};
    }
    const auto estado = respuesta->statusCode();
    if (estado >= 400 && estado < 500) {
        mostrarErrorResend(respuesta);
        return {"rechazado", {}};
    }
    const auto json = respuesta->getJsonObject();
    if (estado >= 200 && estado < 300 && json && json->isObject()) {
        const Json::Value& datos = *json;
        if (datos["id"].isString() && !datos["id"].asString().empty())
            return {"aceptado", datos["id"].asString()};
    }
    std::cerr << "Correo: respuesta de Resend sin confirmación (HTTP " << static_cast<int>(estado) << ").\n";
    return {"incierto", {}};
}

int diagnosticarCorreo() {
    trantor::EventLoopThread hilo;
    hilo.run();
    const auto cliente = drogon::HttpClient::newHttpClient("https://api.resend.com", hilo.getLoop());
    const auto token = variable("TURNOS_CORREO_TOKEN");
    if (token.find_first_of(" \t\r\n") != std::string::npos) {
        std::cerr << "Correo: la clave contiene espacios o saltos de linea.\n";
        return 1;
    }
    // La prueba autenticada omite todos los campos obligatorios del mensaje.
    const auto solicitud = token.empty() ? drogon::HttpRequest::newHttpRequest()
        : drogon::HttpRequest::newHttpJsonRequest(Json::Value(Json::objectValue));
    solicitud->setMethod(token.empty() ? drogon::Head : drogon::Post);
    if (!token.empty())
        solicitud->addHeader("Authorization", "Bearer " + token);
    solicitud->setPath("/emails");
    const auto [resultado, respuesta] = cliente->sendRequest(solicitud, 8.0);
    if (resultado != drogon::ReqResult::Ok || !respuesta) {
        std::cerr << "Conexión HTTPS con Resend: " << drogon::to_string_view(resultado) << '\n';
        return 1;
    }
    if (!token.empty()) {
        mostrarErrorResend(respuesta);
        return 0;
    }
    std::cout << "Conexión HTTPS con Resend correcta (HTTP "
              << static_cast<int>(respuesta->statusCode()) << ").\n";
    return 0;
}

std::unique_ptr<NotificadorCorreo> configurarCorreo() {
    if (variable("TURNOS_CORREO_ACTIVO") != "1")
        return nullptr;

    ConfigCorreo config{0, variable("TURNOS_CORREO_DESTINATARIO_PRUEBA"),
        variable("TURNOS_CORREO_REMITENTE"), variable("TURNOS_CORREO_TOKEN")};
    const auto local = variable("TURNOS_CORREO_LOCAL");
    const auto [fin, error] = std::from_chars(local.data(), local.data() + local.size(), config.local);
    if (error != std::errc{} || fin != local.data() + local.size() || config.local <= 0
        || !direccionValida(config.remitente)
        || (!config.destinatarioPrueba.empty() && !direccionValida(config.destinatarioPrueba))
        || config.token.empty() || config.token.find_first_of(" \t\r\n") != std::string::npos)
        throw std::invalid_argument("Revisá TURNOS_CORREO_LOCAL, REMITENTE, TOKEN y DESTINATARIO_PRUEBA.");
    return std::make_unique<NotificadorCorreo>(std::move(config));
}

}
