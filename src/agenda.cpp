#include "agenda.h"

#include <algorithm>

namespace turnos {
namespace {

constexpr int minutosPorDia = 1440;
constexpr int paso = 15;

bool seSuperponen(Intervalo a, Intervalo b) {
    return a.inicio < b.fin && b.inicio < a.fin;
}

}

const Profesional* Agenda::buscarProfesional(int id) const {
    for (const auto& profesional : profesionales_) {
        if (profesional.id == id && profesional.negocio == negocio_.id)
            return &profesional;
    }
    return nullptr;
}

int Agenda::duracion(int profesional, int servicio) const {
    for (const auto& asignacion : asignaciones_) {
        if (asignacion.profesional == profesional && asignacion.servicio == servicio) {
            for (const auto& item : servicios_) {
                if (item.id == servicio && item.negocio == negocio_.id)
                    return asignacion.minutosPropios > 0 ? asignacion.minutosPropios : item.minutos;
            }
        }
    }
    return 0;
}

bool Agenda::disponible(const Profesional& profesional, Intervalo candidato,
    const std::vector<Turno>& ocupados) const {
    const auto interfiere = [candidato](Intervalo intervalo) {
        return seSuperponen(intervalo, candidato);
    };
    const bool dentro = std::any_of(profesional.jornadas.begin(), profesional.jornadas.end(),
        [candidato](Intervalo jornada) {
            return jornada.inicio <= candidato.inicio && candidato.fin <= jornada.fin;
        });
    return dentro
        && std::none_of(profesional.descansos.begin(), profesional.descansos.end(), interfiere)
        && std::none_of(profesional.bloqueos.begin(), profesional.bloqueos.end(), interfiere)
        && std::none_of(ocupados.begin(), ocupados.end(), [&](const Turno& turno) {
            return turno.negocio == profesional.negocio && turno.profesional == profesional.id
                && interfiere(turno.horario);
        });
}

std::vector<Intervalo> Agenda::horarios(int profesional, int servicio) const {
    std::lock_guard<std::mutex> lock(mutex_);
    return horarios(profesional, servicio, turnos_);
}

std::vector<Intervalo> Agenda::horarios(int profesional, int servicio,
    const std::vector<Turno>& ocupados) const {
    const auto* persona = buscarProfesional(profesional);
    const int minutos = duracion(profesional, servicio);
    std::vector<Intervalo> resultado;
    if (!persona || minutos == 0)
        return resultado;

    for (int inicio = 0; inicio + minutos <= minutosPorDia; inicio += paso) {
        const Intervalo candidato{inicio, inicio + minutos};
        if (disponible(*persona, candidato, ocupados))
            resultado.push_back(candidato);
    }
    return resultado;
}

ResultadoReserva Agenda::evaluarReserva(int profesional, int servicio, int inicio,
    const std::vector<Turno>& ocupados) const {
    const auto* persona = buscarProfesional(profesional);
    const int minutos = duracion(profesional, servicio);
    if (!persona || minutos == 0 || inicio < 0 || inicio >= minutosPorDia || inicio % paso != 0)
        return {EstadoReserva::invalida};

    const Intervalo candidato{inicio, inicio + minutos};
    if (!disponible(*persona, candidato, ocupados))
        return {EstadoReserva::noDisponible};

    return {EstadoReserva::confirmada, {0, negocio_.id, profesional, servicio, candidato}};
}

ResultadoReserva Agenda::reservar(int profesional, int servicio, int inicio) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto resultado = evaluarReserva(profesional, servicio, inicio, turnos_);
    if (resultado.estado == EstadoReserva::confirmada) {
        resultado.turno.id = static_cast<std::int64_t>(turnos_.size()) + 1;
        turnos_.push_back(resultado.turno);
    }
    return resultado;
}

std::vector<Turno> Agenda::turnos() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return turnos_;
}

}
