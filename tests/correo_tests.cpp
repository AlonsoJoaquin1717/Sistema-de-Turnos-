#include "correo.h"

#include <drogon/drogon.h>
#include <atomic>
#include <iostream>
#include <thread>

int main() {
    using namespace drogon;
    std::atomic<int> solicitudes{0};
    bool correcto = false;
    app().registerHandler("/emails",
        [&solicitudes](const HttpRequestPtr& req, std::function<void(const HttpResponsePtr&)>&& responder) {
            const auto json = req->getJsonObject();
            const Json::Value datos = json ? *json : Json::Value{};
            const auto& destinatarios = datos["to"];
            const bool valido = req->getHeader("authorization") == "Bearer token_ficticio"
                && req->getHeader("idempotency-key") == "recordatorio/id-prueba"
                && datos["from"] == "agenda@example.invalid" && datos["subject"] == "Turno en Peluquería"
                && destinatarios.isArray() && destinatarios.size() == 1
                && destinatarios[0] == "cliente@example.invalid"
                && datos["text"] == "Cita el 10/12/2026 a las 17:30 en Peluquería.";
            Json::Value cuerpo;
            const auto numero = ++solicitudes;
            if (numero == 1 && valido)
                cuerpo["id"] = "correo-simulado";
            auto respuesta = HttpResponse::newHttpJsonResponse(cuerpo);
            respuesta->setStatusCode(!valido || numero == 2 ? k400BadRequest : k200OK);
            responder(respuesta);
        }, {Post});

    std::thread prueba;
    app().registerBeginningAdvice([&] {
        prueba = std::thread([&] {
            turnos::NotificadorCorreo notificador(
                {1, "cliente@example.invalid", "agenda@example.invalid", "token_ficticio"},
                "http://127.0.0.1:18083");
            const auto enviar = [&] {
                return notificador.enviar("id-prueba", "cliente@example.invalid", "Peluquería", "10/12/2026", "17:30",
                    "Turno en {local}", "Cita el {fecha} a las {hora} en {local}.");
            };
            const auto aceptado = enviar();
            const auto rechazado = enviar();
            const auto incierto = enviar();
            const auto invalido = notificador.enviar("id-prueba", "otro@example.invalid,tercero@example.invalid",
                "Peluquería", "10/12/2026", "17:30", "Asunto", "Mensaje");
            correcto = std::string(aceptado.estado) == "aceptado" && aceptado.id == "correo-simulado"
                && std::string(rechazado.estado) == "rechazado" && std::string(incierto.estado) == "incierto"
                && std::string(invalido.estado) == "rechazado" && solicitudes == 3;
            app().quit();
        });
    });
    app().setThreadNum(1).addListener("127.0.0.1", 18083).run();
    prueba.join();
    if (!correcto) {
        std::cerr << "Falló la prueba del adaptador de correo.\n";
        return 1;
    }
}
