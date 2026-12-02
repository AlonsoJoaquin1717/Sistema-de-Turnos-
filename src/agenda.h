#pragma once

#include <cstdint>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace turnos {

struct Intervalo {
    int inicio;
    int fin;
};

struct Negocio { int id; const char* nombre; };
struct Servicio { int id; int negocio; std::string nombre; int minutos; bool activo = true; };
struct Profesional {
    int id;
    int negocio;
    std::string nombre;
    std::vector<Intervalo> jornadas;
    std::vector<Intervalo> descansos;
    std::vector<Intervalo> bloqueos;
};
struct ProfesionalServicio {
    int profesional;
    int servicio;
    int minutosPropios; // Cero indica la duración del catálogo.
};
struct Turno {
    std::int64_t id;
    int negocio;
    int profesional;
    int servicio;
    Intervalo horario;
    std::string nombreProfesional;
    std::string nombreCliente;
    std::string fecha;
    std::string nombreServicio;
    bool reprogramable = false;
};

enum class EstadoReserva { confirmada, invalida, noDisponible, clienteOcupado, sinCelular, sinPermiso, noEncontrada, error };

struct ResultadoReserva {
    EstadoReserva estado;
    Turno turno{};
};

class Agenda {
public:
    Agenda() = default;
    Agenda(std::vector<Profesional> profesionales, std::vector<ProfesionalServicio> asignaciones)
        : profesionales_(std::move(profesionales)), asignaciones_(std::move(asignaciones)) {}
    const Negocio& negocio() const { return negocio_; }
    const std::vector<Servicio>& servicios() const { return servicios_; }
    const std::vector<Profesional>& profesionales() const { return profesionales_; }
    const std::vector<ProfesionalServicio>& asignaciones() const { return asignaciones_; }

    int duracion(int profesional, int servicio) const;
    std::vector<Intervalo> horarios(int profesional, int servicio) const;
    std::vector<Intervalo> horarios(int profesional, int servicio, const std::vector<Turno>& ocupados) const;
    ResultadoReserva evaluarReserva(int profesional, int servicio, int inicio,
        const std::vector<Turno>& ocupados) const;
    ResultadoReserva reservar(int profesional, int servicio, int inicio);
    std::vector<Turno> turnos() const;

private:
    const Profesional* buscarProfesional(int id) const;
    bool disponible(const Profesional& profesional, Intervalo candidato,
        const std::vector<Turno>& ocupados) const;

    const Negocio negocio_{1, "Estudio Horizonte"};
    const std::vector<Servicio> servicios_{
        {1, 1, "Corte", 30}, {2, 1, "Tratamiento capilar", 60}};
    const std::vector<Profesional> profesionales_{
        {1, 1, "Sofía", {{540, 1020}}, {{720, 780}}, {{900, 930}}},
        {2, 1, "Nico", {{600, 1080}}, {{780, 840}}, {{960, 990}}}};
    const std::vector<ProfesionalServicio> asignaciones_{
        {1, 1, 0}, {1, 2, 0}, {2, 1, 45}, {2, 2, 0}};
    mutable std::mutex mutex_;
    std::vector<Turno> turnos_;
};

}
