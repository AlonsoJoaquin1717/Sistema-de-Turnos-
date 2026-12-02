#pragma once

#include <drogon/HttpRequest.h>
#include <drogon/HttpResponse.h>
#include <functional>
#include <string>

namespace turnos {

using AutorizarCuenta = std::function<drogon::HttpResponsePtr(
    const drogon::HttpRequestPtr&, std::string& cliente, bool exigirCsrf)>;
AutorizarCuenta registrarRutasCuentas(const std::string& origen);

}
