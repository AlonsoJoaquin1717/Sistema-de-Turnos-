#pragma once

#include <drogon/drogon.h>
#include <charconv>
#include <limits>
#include <optional>

namespace turnos {

inline std::optional<int> localSolicitado(const drogon::HttpRequestPtr& req) {
    const auto& parametros = req->getParameters();
    const auto encontrado = parametros.find("local");
    if (encontrado == parametros.end())
        return 1;
    const auto& valor = encontrado->second;
    int local = 0;
    const auto conversion = std::from_chars(valor.data(), valor.data() + valor.size(), local);
    if (conversion.ec != std::errc{} || conversion.ptr != valor.data() + valor.size()
        || local == 0 || local == (std::numeric_limits<int>::min)())
        return std::nullopt;
    return local;
}

// El primer local mantiene el identificador usado por los clientes anteriores.
template <typename Accion>
void registrarRutaLocal(const char* ruta, Accion accion, drogon::HttpMethod metodo) {
    using Responder = std::function<void(const drogon::HttpResponsePtr&)>;
    drogon::app().registerHandler(ruta, [accion = std::move(accion)](
        const drogon::HttpRequestPtr& req, Responder&& responder) {
        const auto local = localSolicitado(req);
        if (!local) {
            Json::Value datos;
            datos["error"] = "Elegí un local válido.";
            auto respuesta = drogon::HttpResponse::newHttpJsonResponse(datos);
            respuesta->setStatusCode(drogon::k400BadRequest);
            respuesta->addHeader("Cache-Control", "no-store");
            responder(respuesta);
            return;
        }
        accion(req, std::move(responder), *local);
    }, {metodo});
}

}
