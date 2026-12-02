#include "whatsapp.h"

#include <drogon/drogon.h>
#include <atomic>
#include <iostream>
#include <thread>

int main() {
    using namespace drogon;
    std::atomic<int> solicitudes{0};
    bool correcto = false;
    app().registerHandler("/v27.0/456/messages",
        [&solicitudes](const HttpRequestPtr& req, std::function<void(const HttpResponsePtr&)>&& responder) {
            const auto json = req->getJsonObject();
            const Json::Value datos = json ? *json : Json::Value{};
            const auto& plantilla = datos["template"];
            const auto& parametros = plantilla["components"][0]["parameters"];
            const bool valido = req->getHeader("authorization") == "Bearer token_ficticio"
                && datos["messaging_product"] == "whatsapp" && datos["type"] == "template"
                && datos["to"] == "12025550123" && plantilla["name"] == "recordatorio_turno"
                && plantilla["language"]["code"] == "es_AR"
                && parametros.size() == 3 && parametros[0]["text"] == "Peluquería"
                && parametros[1]["text"] == "10/12/2026" && parametros[2]["text"] == "17:30";
            Json::Value cuerpo;
            const auto numero = ++solicitudes;
            if (numero == 1 && valido) {
                Json::Value mensaje;
                mensaje["id"] = "wamid.simulado";
                cuerpo["messages"].append(mensaje);
            }
            auto respuesta = HttpResponse::newHttpJsonResponse(cuerpo);
            respuesta->setStatusCode(!valido || numero == 2 ? k400BadRequest : k200OK);
            responder(respuesta);
        }, {Post});

    std::thread prueba;
    app().registerBeginningAdvice([&] {
        prueba = std::thread([&] {
            turnos::NotificadorWhatsApp notificador(
                {1, "+12025550123", "v27.0", "456", "recordatorio_turno", "es_AR", "token_ficticio"},
                "http://127.0.0.1:18083");
            const auto enviar = [&] { return notificador.enviar("Peluquería", "10/12/2026", "17:30"); };
            const auto aceptado = enviar();
            const auto rechazado = enviar();
            const auto incierto = enviar();
            correcto = std::string(aceptado.estado) == "aceptado" && aceptado.id == "wamid.simulado"
                && std::string(rechazado.estado) == "rechazado" && std::string(incierto.estado) == "incierto"
                && solicitudes == 3;
            app().quit();
        });
    });
    app().setThreadNum(1).addListener("127.0.0.1", 18083).run();
    prueba.join();
    if (!correcto) {
        std::cerr << "Falló la prueba del adaptador de WhatsApp.\n";
        return 1;
    }
}
