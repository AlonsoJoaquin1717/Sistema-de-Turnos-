#include "recordatorios.h"
#include "postgres.h"
#include "correo.h"

#include <chrono>

namespace turnos {

ProcesadorRecordatorios::ProcesadorRecordatorios(std::unique_ptr<NotificadorCorreo> correo)
    : correo_(std::move(correo)), hilo_([this] { ejecutar(); }) {}

ProcesadorRecordatorios::~ProcesadorRecordatorios() {
    {
        std::lock_guard<std::mutex> bloqueo(mutex_);
        detener_ = true;
    }
    cambio_.notify_one();
    hilo_.join();
}

void ProcesadorRecordatorios::ejecutar() {
    std::unique_lock<std::mutex> bloqueo(mutex_);
    while (!detener_) {
        bloqueo.unlock();
        for (int procesados = 0; procesados < 20 && procesarRecordatorio(notificador_); ++procesados) {}
        if (correo_) procesarCorreo(*correo_);
        bloqueo.lock();
        cambio_.wait_for(bloqueo, std::chrono::seconds(2), [this] { return detener_; });
    }
}

}
