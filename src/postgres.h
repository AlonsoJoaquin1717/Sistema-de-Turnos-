#pragma once

#include "agenda.h"

#include <optional>
#include <string>

namespace turnos {

bool verificarPostgres();
class Notificador;
class NotificadorWhatsApp;
bool procesarRecordatorio(const Notificador& notificador);
bool procesarWhatsApp(const NotificadorWhatsApp& notificador);
std::optional<std::string> consultarRecordatorios(int negocio, const std::string& usuario);
std::optional<std::string> guardarRecordatorios(int negocio, const std::string& usuario, bool activo, int minutos);

enum class EstadoCuenta { ok, duplicada, credencialesInvalidas, error };

struct Cuenta {
    std::string id;
    std::string nombre;
    bool tieneCelular = false;
};

EstadoCuenta registrarCuenta(int negocio, const std::string& email, const std::string& nombre,
    const std::string& hash, const std::string& celular);
EstadoCuenta autenticarCuenta(int negocio, const std::string& email, const std::string& clave, Cuenta& cuenta);
bool cuentaEnLocal(int negocio, const std::string& usuario);

std::optional<std::vector<Turno>> consultarReservas(int negocio, const std::string& cliente = {});
std::optional<std::vector<Turno>> consultarAgendaProfesional(int negocio, const std::string& usuario);
std::optional<std::vector<Turno>> consultarAgendaGeneral(int negocio, const std::string& fecha);
ResultadoReserva guardarReserva(Turno turno, const std::string& cliente, const std::string& fecha, bool aceptaRecordatorio, bool aceptaWhatsApp);
std::optional<std::vector<Intervalo>> consultarHorarios(int negocio, int profesional, int servicio,
    const std::string& fecha, const std::string& cliente, std::int64_t ignorarTurno = 0);
std::optional<std::vector<Intervalo>> horariosReprogramacion(int negocio, const std::string& cliente,
    std::int64_t id, const std::string& fecha, bool& encontrado);
ResultadoReserva reprogramarReserva(int negocio, const std::string& cliente, std::int64_t id,
    const std::string& fecha, int inicio);
std::optional<std::vector<Servicio>> consultarServicios(int negocio, bool incluirInactivos = false);
struct InformacionLocal { std::string nombre; std::string hoy; bool recordatoriosActivos; };
std::optional<InformacionLocal> informacionLocal(int negocio);
std::optional<std::string> consultarConfiguracion(int negocio, const std::string& usuario, bool local);
std::optional<std::string> guardarConfiguracion(int negocio, const std::string& usuario,
    const std::string& json, bool local);
std::optional<std::string> guardarServicio(int negocio, const std::string& usuario, const Servicio& servicio);
enum class EstadoCancelacion { cancelado, noEncontrado, error };
EstadoCancelacion cancelarReserva(int negocio, const std::string& cliente, std::int64_t id);

struct PermisosPersonal {
    bool encargado;
    bool profesional;
};

std::optional<PermisosPersonal> consultarPermisos(int negocio, const std::string& usuario);
enum class EstadoAltaProfesional { habilitado, yaHabilitado, sinCuenta, sinPermiso, error };
EstadoAltaProfesional habilitarProfesional(int negocio, const std::string& encargado,
    const std::string& email);
struct ProfesionalEquipo { int id; std::string nombre; std::string email; };
std::optional<std::vector<ProfesionalEquipo>> consultarEquipo(int negocio);
std::optional<std::string> darBajaProfesional(int negocio, const std::string& encargado, int profesional);

struct CatalogoProfesional {
    std::vector<Profesional> profesionales;
    std::vector<ProfesionalServicio> asignaciones;
};

std::optional<CatalogoProfesional> consultarProfesionales(const Agenda& demo,
    int negocio, const std::string& excluirUsuario = {});

}
