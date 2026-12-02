#include "cuentas.h"
#include "negocio_http.h"
#include "postgres.h"

#include <drogon/drogon.h>
#include <sodium.h>

#include <chrono>
#include <mutex>
#include <stdexcept>
#include <unordered_map>

namespace turnos {
namespace {
using namespace drogon;
using Responder = std::function<void(const HttpResponsePtr&)>;
using Reloj = std::chrono::steady_clock;
constexpr auto duracionSesion = std::chrono::hours(8);
std::string cookieSesion(int negocio) {
    return "turnos_sesion_" + std::to_string(negocio);
}

struct Sesion {
    Cuenta cuenta;
    std::string csrf;
    Reloj::time_point vence;
    int negocio;
};

std::string token() {
    unsigned char bytes[32];
    char hex[sizeof(bytes) * 2 + 1];
    randombytes_buf(bytes, sizeof(bytes));
    sodium_bin2hex(hex, sizeof(hex), bytes, sizeof(bytes));
    return hex;
}

HttpResponsePtr datosPersonal(const Json::Value& datos, HttpStatusCode estado = k200OK) {
    auto resp = HttpResponse::newHttpJsonResponse(datos);
    resp->addHeader("Cache-Control", "no-store");
    resp->setStatusCode(estado);
    return resp;
}

HttpResponsePtr respuesta(HttpStatusCode estado, const char* mensaje = nullptr) {
    Json::Value body(Json::objectValue);
    if (mensaje)
        body["error"] = mensaje;
    auto resp = HttpResponse::newHttpJsonResponse(body);
    resp->setStatusCode(estado);
    resp->addHeader("Cache-Control", "no-store");
    return resp;
}

HttpResponsePtr sesionJson(const Sesion* sesion) {
    Json::Value body;
    body["autenticado"] = sesion != nullptr;
    if (sesion) {
        body["usuario"]["id"] = sesion->cuenta.id;
        body["usuario"]["nombre"] = sesion->cuenta.nombre;
        body["usuario"]["tiene_celular"] = sesion->cuenta.tieneCelular;
        body["csrf"] = sesion->csrf;
    }
    auto resp = HttpResponse::newHttpJsonResponse(body);
    resp->addHeader("Cache-Control", "no-store");
    return resp;
}

void agregarCookie(const HttpResponsePtr& resp, const std::string& valor, int negocio) {
    const auto segundos = valor.empty() ? 0 :
        std::chrono::duration_cast<std::chrono::seconds>(duracionSesion).count();
    resp->addHeader("Set-Cookie", cookieSesion(negocio) + "=" + valor +
        "; Path=/; HttpOnly; SameSite=Strict; Max-Age=" + std::to_string(segundos));
}

bool leerCampo(const Json::Value& json, const char* campo, std::string& valor,
    std::size_t minimo, std::size_t maximo) {
    if (!json[campo].isString())
        return false;
    valor = json[campo].asString();
    return valor.size() >= minimo && valor.size() <= maximo
        && valor.find('\0') == std::string::npos;
}

bool emailValido(const std::string& email) {
    const auto arroba = email.find('@');
    return arroba != std::string::npos && arroba > 0 && arroba + 1 < email.size()
        && email.find('@', arroba + 1) == std::string::npos
        && email.find_first_of(" \t\r\n") == std::string::npos;
}

class RutasCuentas {
public:
    explicit RutasCuentas(std::string origen) : origen_(std::move(origen)) {}

    HttpResponsePtr consultar(const HttpRequestPtr& req, int negocio) {
        std::optional<Sesion> sesion;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            const auto it = sesiones_.find(req->getCookie(cookieSesion(negocio)));
            if (sesionValida(it, negocio))
                sesion = it->second;
        }
        return sesionJson(sesion && cuentaEnLocal(negocio, sesion->cuenta.id) ? &*sesion : nullptr);
    }

    HttpResponsePtr registrar(const HttpRequestPtr& req, int negocio) {
        if (!origenValido(req))
            return respuesta(k403Forbidden, "La solicitud debe salir de la demo local.");
        auto json = req->getJsonObject();
        std::string email, nombre, clave;
        if (!json || !json->isObject() || !leerCampo(*json, "email", email, 3, 254)
            || !emailValido(email) || !leerCampo(*json, "nombre", nombre, 1, 120)
            || nombre.find_first_not_of(" \t\r\n") == std::string::npos
            || !leerCampo(*json, "clave", clave, 6, 256))
            return respuesta(k400BadRequest, "Ingresá nombre, correo y una contraseña de al menos 6 caracteres.");

        std::string celular;
        const Json::Value& datos = *json;
        if (datos.isMember("celular") &&
            (!leerCampo(datos, "celular", celular, 0, 16)
                || (!celular.empty() && (celular.size() < 9 || celular.front() != '+'
                    || celular[1] == '0' || celular.find_first_not_of("0123456789", 1) != std::string::npos))))
            return respuesta(k400BadRequest, "Ingresá el celular con +, código de país y número, sin espacios.");

        char hash[crypto_pwhash_STRBYTES];
        if (crypto_pwhash_str_alg(hash, clave.data(), clave.size(),
                crypto_pwhash_OPSLIMIT_INTERACTIVE, crypto_pwhash_MEMLIMIT_INTERACTIVE,
                crypto_pwhash_ALG_ARGON2ID13) != 0)
            return respuesta(k503ServiceUnavailable, "No se pudo registrar la cuenta.");
        switch (registrarCuenta(negocio, email, nombre, hash, celular)) {
            case EstadoCuenta::ok:
                return respuesta(k201Created);
            case EstadoCuenta::duplicada:
                return respuesta(k409Conflict, "Ya existe una cuenta con ese correo.");
            default:
                return respuesta(k503ServiceUnavailable, "No se pudo registrar la cuenta.");
        }
    }

    HttpResponsePtr ingresar(const HttpRequestPtr& req, int negocio) {
        if (!origenValido(req))
            return respuesta(k403Forbidden, "La solicitud debe salir de la demo local.");
        auto json = req->getJsonObject();
        std::string email, clave;
        if (!json || !json->isObject() || !leerCampo(*json, "email", email, 3, 254)
            || !emailValido(email) || !leerCampo(*json, "clave", clave, 1, 256))
            return respuesta(k400BadRequest, "Ingresá correo y contraseña.");

        Cuenta cuenta;
        const auto estado = autenticarCuenta(negocio, email, clave, cuenta);
        if (estado == EstadoCuenta::credencialesInvalidas)
            return respuesta(k401Unauthorized, "Correo o contraseña incorrectos.");
        if (estado != EstadoCuenta::ok)
            return respuesta(k503ServiceUnavailable, "No se pudo iniciar sesión.");

        const auto id = token();
        const auto ahora = Reloj::now();
        Sesion sesion{std::move(cuenta), token(), ahora + duracionSesion, negocio};
        auto resp = sesionJson(&sesion);
        agregarCookie(resp, id, negocio);
        std::lock_guard<std::mutex> lock(mutex_);
        const auto anterior = sesiones_.find(req->getCookie(cookieSesion(negocio)));
        if (anterior != sesiones_.end() && anterior->second.negocio == negocio)
            sesiones_.erase(anterior);
        for (auto it = sesiones_.begin(); it != sesiones_.end();) {
            if (it->second.vence <= ahora)
                it = sesiones_.erase(it);
            else
                ++it;
        }
        if (sesiones_.size() >= 1024)
            return respuesta(k503ServiceUnavailable, "No se pudo abrir otra sesión.");
        sesiones_.emplace(id, std::move(sesion));
        return resp;
    }

    HttpResponsePtr salir(const HttpRequestPtr& req, int negocio) {
        if (!origenValido(req))
            return respuesta(k403Forbidden, "La solicitud debe salir de la demo local.");
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sesiones_.find(req->getCookie(cookieSesion(negocio)));
        if (auto rechazo = validarCambio(req, it, negocio))
            return rechazo;
        sesiones_.erase(it);
        auto resp = sesionJson(nullptr);
        agregarCookie(resp, "", negocio);
        return resp;
    }

    HttpResponsePtr autorizarCuenta(const HttpRequestPtr& req, std::string& cliente, bool exigirCsrf) {
        const auto negocio = localSolicitado(req);
        std::string usuario;
        if (!negocio)
            return respuesta(k400BadRequest, "Elegí un local válido.");
        {
            std::lock_guard<std::mutex> lock(mutex_);
            const auto it = sesiones_.find(req->getCookie(cookieSesion(*negocio)));
            if (exigirCsrf) {
                if (auto rechazo = validarCambio(req, it, *negocio))
                    return rechazo;
            } else if (!sesionValida(it, *negocio)) {
                return respuesta(k401Unauthorized, "Iniciá sesión para continuar.");
            }
            usuario = it->second.cuenta.id;
        }
        if (!cuentaEnLocal(*negocio, usuario))
            return respuesta(k401Unauthorized, "Iniciá sesión para continuar.");
        cliente = std::move(usuario);
        return nullptr;
    }

    HttpResponsePtr permisos(const HttpRequestPtr& req, int negocio) {
        std::string usuario;
        if (auto rechazo = autorizarCuenta(req, usuario, false))
            return rechazo;
        const auto roles = consultarPermisos(negocio, usuario);
        if (!roles)
            return respuesta(k503ServiceUnavailable, "No se pudieron consultar los permisos.");
        Json::Value datos;
        datos["usuario"] = usuario;
        datos["encargado"] = roles->encargado;
        datos["profesional"] = roles->profesional;
        return datosPersonal(datos);
    }

    HttpResponsePtr darAltaProfesional(const HttpRequestPtr& req, int negocio) {
        if (!origenValido(req))
            return respuesta(k403Forbidden, "La solicitud debe salir de la demo local.");
        std::string usuario;
        if (auto rechazo = autorizarCuenta(req, usuario, true))
            return rechazo;
        const auto json = req->getJsonObject();
        std::string email;
        if (!json || !json->isObject() || !leerCampo(*json, "email", email, 3, 254) || !emailValido(email))
            return respuesta(k400BadRequest, "Ingresá el correo de la cuenta que querés habilitar.");
        switch (habilitarProfesional(negocio, usuario, email)) {
            case EstadoAltaProfesional::habilitado:
                return respuesta(k201Created);
            case EstadoAltaProfesional::yaHabilitado: {
                Json::Value datos;
                datos["ya_habilitado"] = true;
                return datosPersonal(datos);
            }
            case EstadoAltaProfesional::sinCuenta:
                return respuesta(k404NotFound, "Primero tiene que registrarse una cuenta con ese correo.");
            case EstadoAltaProfesional::sinPermiso:
                return respuesta(k403Forbidden, "Solo un encargado de este negocio puede habilitar profesionales.");
            case EstadoAltaProfesional::error:
                return respuesta(k503ServiceUnavailable, "No se pudo habilitar al profesional.");
        }
        return respuesta(k503ServiceUnavailable, "No se pudo habilitar al profesional.");
    }

    HttpResponsePtr equipo(const HttpRequestPtr& req, int negocio) {
        std::string usuario;
        if (auto rechazo = autorizarCuenta(req, usuario, false))
            return rechazo;
        const auto roles = consultarPermisos(negocio, usuario);
        if (!roles)
            return respuesta(k503ServiceUnavailable, "No se pudieron consultar los permisos.");
        if (!roles->encargado)
            return respuesta(k403Forbidden, "Solo el encargado puede consultar el equipo.");
        const auto equipo = consultarEquipo(negocio);
        if (!equipo)
            return respuesta(k503ServiceUnavailable, "No se pudo consultar el equipo.");
        Json::Value datos(Json::arrayValue);
        for (const auto& profesional : *equipo) {
            Json::Value item;
            item["id"] = profesional.id;
            item["nombre"] = profesional.nombre;
            item["email"] = profesional.email;
            datos.append(std::move(item));
        }
        return datosPersonal(datos);
    }

    HttpResponsePtr bajaProfesional(const HttpRequestPtr& req, int negocio) {
        if (!origenValido(req))
            return respuesta(k403Forbidden, "La solicitud debe salir de la demo local.");
        std::string usuario;
        if (auto rechazo = autorizarCuenta(req, usuario, true))
            return rechazo;
        const auto json = req->getJsonObject();
        if (!json || !json->isObject() || !(*json)["id"].isInt() || (*json)["id"].asInt() >= 0)
            return respuesta(k400BadRequest, "Elegí un profesional válido.");
        const auto baja = darBajaProfesional(negocio, usuario, (*json)["id"].asInt());
        if (!baja)
            return respuesta(k503ServiceUnavailable, "No se pudo dar de baja al profesional.");
        if (*baja == "sin_permiso")
            return respuesta(k403Forbidden, "Solo el encargado puede dar de baja profesionales.");
        if (*baja == "no_existe")
            return respuesta(k404NotFound, "No se encontró ese profesional en este local.");
        return respuesta(k200OK);
    }

private:
    using Sesiones = std::unordered_map<std::string, Sesion>;

    bool sesionValida(Sesiones::const_iterator it, int negocio) const {
        return it != sesiones_.end() && it->second.negocio == negocio && it->second.vence > Reloj::now();
    }

    HttpResponsePtr validarCambio(const HttpRequestPtr& req, Sesiones::const_iterator it, int negocio) const {
        if (!sesionValida(it, negocio))
            return respuesta(k401Unauthorized, "Iniciá sesión para continuar.");
        const auto& recibido = req->getHeader("X-CSRF-Token");
        const auto& esperado = it->second.csrf;
        if (recibido.size() != esperado.size()
            || sodium_memcmp(recibido.data(), esperado.data(), esperado.size()) != 0)
            return respuesta(k403Forbidden, "No se pudo verificar la solicitud.");
        return nullptr;
    }

    bool origenValido(const HttpRequestPtr& req) const {
        return req->getHeader("Origin") == origen_
            && req->getHeader("X-Turnos-Request") == "1";
    }

    std::string origen_;
    std::mutex mutex_;
    Sesiones sesiones_;
};
}

AutorizarCuenta registrarRutasCuentas(const std::string& origen) {
    if (sodium_init() < 0)
        throw std::runtime_error("No se pudo inicializar libsodium.");

    const auto rutas = std::make_shared<RutasCuentas>(origen);
    registrarRutaLocal("/api/sesion", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->consultar(req, negocio));
    }, Get);
    registrarRutaLocal("/api/registro", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->registrar(req, negocio));
    }, Post);
    registrarRutaLocal("/api/login", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->ingresar(req, negocio));
    }, Post);
    registrarRutaLocal("/api/logout", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->salir(req, negocio));
    }, Post);
    registrarRutaLocal("/api/personal", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->permisos(req, negocio));
    }, Get);
    registrarRutaLocal("/api/personal/profesionales", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->darAltaProfesional(req, negocio));
    }, Post);
    registrarRutaLocal("/api/personal/profesionales", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->equipo(req, negocio));
    }, Get);
    registrarRutaLocal("/api/personal/profesionales/baja", [rutas](const HttpRequestPtr& req, Responder&& responder, int negocio) {
        responder(rutas->bajaProfesional(req, negocio));
    }, Post);
    return [rutas](const HttpRequestPtr& req, std::string& cliente, bool exigirCsrf) {
        return rutas->autorizarCuenta(req, cliente, exigirCsrf);
    };
}

}
