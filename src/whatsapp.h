#pragma once

#include <memory>
#include <string>

namespace trantor { class EventLoopThread; }

namespace turnos {

struct ConfigWhatsApp {
    int local;
    std::string destinatario;
    std::string version;
    std::string numeroId;
    std::string plantilla;
    std::string idioma;
    std::string token;
};

struct ResultadoWhatsApp {
    const char* estado;
    std::string id;
};

class NotificadorWhatsApp {
public:
    explicit NotificadorWhatsApp(ConfigWhatsApp config, std::string servidor = "https://graph.facebook.com");
    ~NotificadorWhatsApp();

    int local() const { return config_.local; }
    const std::string& destinatario() const { return config_.destinatario; }
    ResultadoWhatsApp enviar(const std::string& negocio, const std::string& fecha, const std::string& hora) const;

private:
    ConfigWhatsApp config_;
    std::string servidor_;
    std::unique_ptr<trantor::EventLoopThread> hilo_;
};

std::unique_ptr<NotificadorWhatsApp> configurarWhatsApp();

}
