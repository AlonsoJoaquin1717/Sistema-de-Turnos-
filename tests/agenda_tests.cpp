#include "agenda.h"

#include <algorithm>
#include <future>
#include <iostream>
#include <string>

using namespace turnos;

bool hueco() {
    Agenda agenda;
    if (agenda.reservar(1, 1, 555).estado != EstadoReserva::confirmada)
        return false;
    const auto opciones = agenda.horarios(1, 1);
    const bool ofrecido = std::any_of(opciones.begin(), opciones.end(), [](Intervalo opcion) {
        return opcion.inicio == 540;
    });
    return !ofrecido
        && agenda.reservar(1, 1, 540).estado == EstadoReserva::noDisponible
        && agenda.reservar(1, 2, 690).estado == EstadoReserva::noDisponible
        && agenda.reservar(1, 1, 885).estado == EstadoReserva::noDisponible
        && agenda.reservar(1, 2, 990).estado == EstadoReserva::noDisponible;
}

bool consecutivos() {
    Agenda agenda;
    const auto primero = agenda.reservar(2, 1, 600);
    const auto segundo = agenda.reservar(2, 1, 645);
    return primero.estado == EstadoReserva::confirmada
        && segundo.estado == EstadoReserva::confirmada
        && primero.turno.horario.fin == segundo.turno.horario.inicio
        && segundo.turno.horario.fin == 690;
}

bool simultaneos() {
    Agenda agenda;
    std::promise<void> comenzar;
    auto señal = comenzar.get_future().share();
    auto reservar = [&](int inicio) {
        señal.wait();
        return agenda.reservar(1, 1, inicio).estado;
    };
    auto primero = std::async(std::launch::async, reservar, 540);
    auto segundo = std::async(std::launch::async, reservar, 555);
    comenzar.set_value();

    const auto a = primero.get();
    const auto b = segundo.get();
    return agenda.turnos().size() == 1 &&
        ((a == EstadoReserva::confirmada && b == EstadoReserva::noDisponible)
        || (b == EstadoReserva::confirmada && a == EstadoReserva::noDisponible));
}

int main(int argc, char** argv) {
    const std::string escenario = argc == 2 ? argv[1] : "";
    const bool ok = (escenario == "hueco" && hueco())
        || (escenario == "consecutivos" && consecutivos())
        || (escenario == "simultaneos" && simultaneos());
    if (!ok)
        std::cerr << "Falló el escenario " << escenario << '\n';
    return ok ? 0 : 1;
}
