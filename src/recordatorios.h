#pragma once

#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <thread>

namespace turnos {

struct AvisoRecordatorio {
    std::int64_t id;
    std::int64_t turno;
};

class Notificador {
public:
    virtual ~Notificador() = default;
    virtual bool enviar(const AvisoRecordatorio& aviso) const = 0;
};

class NotificadorSimulado final : public Notificador {
public:
    bool enviar(const AvisoRecordatorio&) const override { return true; }
};

class NotificadorWhatsApp;

class ProcesadorRecordatorios {
public:
    explicit ProcesadorRecordatorios(std::unique_ptr<NotificadorWhatsApp> whatsapp);
    ~ProcesadorRecordatorios();

private:
    void ejecutar();

    NotificadorSimulado notificador_;
    std::unique_ptr<NotificadorWhatsApp> whatsapp_;
    std::mutex mutex_;
    std::condition_variable cambio_;
    bool detener_ = false;
    std::thread hilo_;
};

}
