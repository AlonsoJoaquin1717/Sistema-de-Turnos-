#pragma once

#include <memory>
#include <string>

namespace trantor { class EventLoopThread; }

namespace turnos {

struct ConfigCorreo {
    int local;
    std::string destinatarioPrueba;
    std::string remitente;
    std::string token;
};

struct ResultadoCorreo {
    const char* estado;
    std::string id;
};

class NotificadorCorreo {
public:
    explicit NotificadorCorreo(ConfigCorreo config, std::string servidor = "https://api.resend.com");
    ~NotificadorCorreo();

    int local() const { return config_.local; }
    const std::string& destinatario() const { return config_.destinatarioPrueba; }
    ResultadoCorreo enviar(const std::string& clave, const std::string& destinatario,
        const std::string& negocio, const std::string& fecha, const std::string& hora,
        const std::string& asunto, const std::string& cuerpo) const;

private:
    ConfigCorreo config_;
    std::string servidor_;
    std::unique_ptr<trantor::EventLoopThread> hilo_;
};

std::unique_ptr<NotificadorCorreo> configurarCorreo();
int diagnosticarCorreo();

}
