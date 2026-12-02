#pragma once

#include "cuentas.h"

namespace turnos {

bool fechaValida(const std::string& fecha);
void registrarRutasConfiguracion(const AutorizarCuenta& autorizar, const std::string& origen);

}
