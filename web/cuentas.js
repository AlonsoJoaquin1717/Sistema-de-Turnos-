'use strict';

{
  const panel = document.querySelector('#cuentas');
  const pieCuenta = document.querySelector('#pie-cuenta');
  const formularios = document.querySelector('#formularios-cuenta');
  const sesionActiva = document.querySelector('#sesion-activa');
  const nombre = document.querySelector('#nombre-cuenta');
  const estado = document.querySelector('#estado-cuenta');
  const registro = document.querySelector('#registro');
  const login = document.querySelector('#login');
  const paisCelular = document.querySelector('#pais-celular');
  const numeroCelular = document.querySelector('#numero-celular');
  const ayudaCelular = document.querySelector('#ayuda-celular');

  function actualizarFormatoCelular() {
    const argentina = paisCelular.value === 'AR';
    const prefijo = paisCelular.selectedOptions[0].dataset.prefijo ?? '';
    numeroCelular.autocomplete = prefijo ? 'tel-national' : 'tel';
    numeroCelular.maxLength = argentina ? 10 : 16;
    numeroCelular.pattern = argentina ? '[1-9][0-9]{9}'
      : prefijo ? `[1-9][0-9]{${8 - prefijo.length},${15 - prefijo.length}}`
        : '[+][1-9][0-9]{7,14}';
    numeroCelular.placeholder = argentina ? '11XXXXXXXX' : '';
    ayudaCelular.textContent = argentina ? 'Ingresá los 10 dígitos con código de área, sin el 0 ni el 15.'
      : prefijo ? 'Ingresá el número nacional con código de área, solo dígitos.'
        : 'Ingresá +, código de país y número, todo junto.';
  }

  paisCelular.addEventListener('change', actualizarFormatoCelular);
  actualizarFormatoCelular();
  const salir = document.querySelector('#salir');
  const personal = document.querySelector('#personal');
  const permisos = document.querySelector('#permisos-personal');
  const altaProfesional = document.querySelector('#alta-profesional');
  const estadoPersonal = document.querySelector('#estado-personal');
  const equipoActivo = document.querySelector('#equipo-activo');
  const navegacion = document.querySelector('#navegacion-personal');
  const navegacionLocal = document.querySelector('#navegacion-local');
  const navegacionAgenda = document.querySelector('#navegacion-agenda');
  const botonesGrupo = [...navegacion.querySelectorAll('[data-grupo]')];
  const botonesVista = [...navegacionLocal.querySelectorAll('[data-vista]'),
    ...navegacionAgenda.querySelectorAll('[data-vista]')];
  const vistasLocal = ['local', 'servicios', 'personal', 'recordatorios'];
  const vistaAgenda = document.querySelector('#vista-agenda');
  const vistaAgendaGeneral = document.querySelector('#vista-agenda-general');
  const botonAgendaGeneral = navegacionAgenda.querySelector('[data-vista="agenda-general"]');
  const botonMiAgenda = navegacionAgenda.querySelector('[data-vista="agenda"]');
  const botonMisHorarios = navegacionAgenda.querySelector('[data-vista="configuracion"]');
  const botonAgenda = navegacion.querySelector('[data-grupo="agenda"]');
  const vistaTurnos = document.querySelector('#vista-turnos');
  const vistaRecordatorios = document.querySelector('#vista-recordatorios');
  const vistaServicios = document.querySelector('#vista-servicios');
  const vistaLocal = document.querySelector('#vista-local');
  const vistaConfiguracion = document.querySelector('#vista-configuracion');
  let csrf = '';
  let usuario = null;
  let vistaActual = null;
  let esProfesional = false;
  let esEncargado = false;
  let consultaEquipo = 0;
  const controlesHistorial = document.querySelector('#historial-vistas');
  const anterior = document.querySelector('#vista-anterior');
  const siguiente = document.querySelector('#vista-siguiente');
  let historialVistas = [];
  let posicionVista = -1;

  function vistaPermitida(vista) {
    if (vistasLocal.includes(vista) || vista === 'agenda-general') return esEncargado;
    if (vista === 'agenda' || vista === 'configuracion') return esProfesional;
    return vista === 'turnos';
  }

  function actualizarHistorial() {
    controlesHistorial.hidden = !esEncargado && !esProfesional;
    anterior.disabled = posicionVista <= 0;
    siguiente.disabled = posicionVista >= historialVistas.length - 1;
  }

  function navegarVista(vista) {
    if (vista === vistaActual) return;
    historialVistas.splice(posicionVista + 1, historialVistas.length, vista);
    posicionVista = historialVistas.length - 1;
    mostrarVista(vista);
    actualizarHistorial();
  }

  function recorrerHistorial(paso) {
    const destino = posicionVista + paso;
    if (!vistaPermitida(historialVistas[destino])) return;
    posicionVista = destino;
    mostrarVista(historialVistas[destino]);
    actualizarHistorial();
  }

  anterior.addEventListener('click', () => recorrerHistorial(-1));
  siguiente.addEventListener('click', () => recorrerHistorial(1));

  function grupoDeVista(vista) {
    if (vistasLocal.includes(vista)) return 'local';
    return ['configuracion', 'agenda-general'].includes(vista) ? 'agenda' : vista;
  }

  function mostrarVista(vista) {
    vistaActual = vista;
    personal.hidden = vista !== 'personal';
    vistaAgenda.hidden = vista !== 'agenda';
    vistaAgendaGeneral.hidden = vista !== 'agenda-general';
    vistaTurnos.hidden = vista !== 'turnos';
    vistaRecordatorios.hidden = vista !== 'recordatorios';
    vistaServicios.hidden = vista !== 'servicios';
    vistaLocal.hidden = vista !== 'local';
    vistaConfiguracion.hidden = vista !== 'configuracion';
    const grupo = grupoDeVista(vista);
    navegacionLocal.hidden = grupo !== 'local';
    navegacionAgenda.hidden = grupo !== 'agenda' || !esProfesional;
    abrirConfiguracion(vista, csrf);
    if (vista === 'personal') cargarEquipo();
    if (vista === 'agenda-general') actualizarAgendaGeneral();
    if (vista === 'agenda') actualizarAgendaProfesional();
    if (vista === 'turnos' && usuario) actualizarCatalogo();
    for (const boton of [...botonesGrupo, ...botonesVista]) {
      const activa = boton.dataset.grupo ? boton.dataset.grupo === grupo : boton.dataset.vista === vista;
      if (activa) boton.setAttribute('aria-current', 'true');
      else boton.removeAttribute('aria-current');
    }
  }

  for (const boton of [...botonesGrupo, ...botonesVista]) {
    boton.addEventListener('click', () => {
      const grupo = boton.dataset.grupo;
      if (grupo ? grupo === grupoDeVista(vistaActual) : boton.dataset.vista === vistaActual) return;
      navegarVista(grupo === 'agenda' && esEncargado ? 'agenda-general' : (grupo ?? boton.dataset.vista));
    });
  }

  function mostrarSesion(sesion) {
    if (sesion.autenticado && panel.parentElement !== pieCuenta) pieCuenta.append(panel);
    if (!sesion.autenticado && panel.parentElement === pieCuenta) navegacion.before(panel);
    csrf = sesion.csrf ?? '';
    usuario = sesion.usuario?.id ?? null;
    formularios.hidden = sesion.autenticado;
    sesionActiva.hidden = !sesion.autenticado;
    nombre.textContent = sesion.autenticado ? 'Sesión iniciada como ' + sesion.usuario.nombre : '';
    document.querySelector('#titulo-agenda').textContent = 'Mis turnos';
    establecerAgenda(usuario, csrf, false, Boolean(sesion.usuario?.tiene_celular));
    habilitarReserva(false, Boolean(usuario));
    navegacion.hidden = true;
    esProfesional = false;
    esEncargado = false;
    historialVistas = [];
    posicionVista = -1;
    actualizarHistorial();
    mostrarVista(usuario ? null : 'turnos');
    altaProfesional.hidden = true;
    altaProfesional.reset();
    ++consultaEquipo;
    equipoActivo.replaceChildren();
    estadoPersonal.textContent = '';
    if (usuario) cargarPersonal();
  }

  async function cargarPersonal() {
    const sesion = csrf;
    try {
      const datos = await api('/api/personal');
      if (csrf !== sesion || datos.usuario !== usuario) return;
      const roles = [];
      if (datos.encargado) roles.push('Encargado');
      if (datos.profesional) roles.push('Profesional');
      esProfesional = datos.profesional;
      esEncargado = datos.encargado;
      botonAgendaGeneral.hidden = !esEncargado;
      botonMiAgenda.hidden = botonMisHorarios.hidden = !esProfesional;
      botonAgenda.textContent = esEncargado ? 'Agenda' : 'Agenda profesional';
      document.querySelector('#titulo-agenda').textContent = datos.profesional ? 'Mis turnos como cliente' : 'Mis turnos';
      habilitarAgendaProfesional(datos.profesional);
      permisos.textContent = roles.length ? roles.join(' · ') : 'Cuenta de cliente';
      altaProfesional.hidden = !datos.encargado;
      habilitarReserva(true);
      navegacion.hidden = roles.length === 0;
      navegacion.querySelector('[data-grupo="local"]').hidden = !datos.encargado;
      const posicionPermitida = historialVistas.slice(0, posicionVista + 1).filter(vistaPermitida).length - 1;
      historialVistas = historialVistas.filter(vistaPermitida);
      posicionVista = posicionPermitida;
      if (!vistaPermitida(vistaActual)) {
        navegarVista(esEncargado ? 'local' : esProfesional ? 'agenda' : 'turnos');
      } else {
        navegacionAgenda.hidden = grupoDeVista(vistaActual) !== 'agenda' || !esProfesional;
      }
      actualizarHistorial();
    } catch (error) {
      if (csrf === sesion && error.status !== 404) estado.textContent = error.message;
    }
  }

  function enviar(ruta, datos = {}) {
    return api(ruta, {
      method: 'POST',
      headers: {'Content-Type': 'application/json', 'X-Turnos-Request': '1', 'X-CSRF-Token': csrf},
      body: JSON.stringify(datos)
    });
  }

  async function cargarEquipo() {
    const actual = ++consultaEquipo;
    if (!esEncargado || vistaActual !== 'personal') return;
    try {
      const equipo = await api('/api/personal/profesionales');
      if (actual !== consultaEquipo || vistaActual !== 'personal') return;
      const filas = equipo.map(profesional => {
        const fila = document.createElement('li');
        fila.className = 'turno';
        const detalle = document.createElement('div');
        detalle.className = 'turno-detalle';
        const nombre = document.createElement('strong');
        nombre.textContent = profesional.nombre;
        const correo = document.createElement('span');
        correo.textContent = profesional.email;
        detalle.append(nombre, correo);
        const boton = document.createElement('button');
        boton.type = 'button';
        boton.textContent = 'Dar de baja';
        boton.className = 'cancelar-turno';
        boton.addEventListener('click', () => darBaja(profesional, boton));
        fila.append(detalle, boton);
        return fila;
      });
      equipoActivo.replaceChildren(...(filas.length ? filas : [filaVacia('Todavía no hay profesionales activos.')]));
    } catch (error) {
      if (actual === consultaEquipo && vistaActual === 'personal') estadoPersonal.textContent = error.message;
    }
  }

  async function darBaja(profesional, boton) {
    if (!window.confirm('¿Dar de baja a ' + profesional.nombre + '? Sus turnos confirmados se conservan.')) return;
    const sesion = csrf;
    boton.disabled = true;
    estadoPersonal.textContent = '';
    try {
      await enviar('/api/personal/profesionales/baja', {id: profesional.id});
      if (csrf !== sesion) return;
      estadoPersonal.textContent = 'Profesional dado de baja: ' + profesional.nombre;
      cargarEquipo();
      cargarPersonal();
      actualizarCatalogo();
    } catch (error) {
      if (csrf === sesion) estadoPersonal.textContent = error.message;
    } finally {
      boton.disabled = false;
    }
  }

  async function ejecutar(accion) {
    const botones = [login.querySelector('button'), registro.querySelector('button'), salir];
    for (const boton of botones) boton.disabled = true;
    estado.textContent = '';
    try {
      await accion();
    } catch (error) {
      estado.textContent = error.message;
    } finally {
      for (const boton of botones) boton.disabled = false;
    }
  }

  registro.addEventListener('submit', evento => {
    evento.preventDefault();
    ejecutar(async () => {
      const datos = Object.fromEntries(new FormData(registro));
      if (numeroCelular.value) {
        datos.celular = (paisCelular.selectedOptions[0].dataset.prefijo ?? '') + numeroCelular.value;
      }
      await enviar('/api/registro', datos);
      registro.reset();
      actualizarFormatoCelular();
      login.elements.email.value = datos.email;
      login.elements.clave.focus();
      estado.textContent = 'Cuenta creada. Ya podés iniciar sesión.';
    });
  });

  login.addEventListener('submit', evento => {
    evento.preventDefault();
    ejecutar(async () => {
      const sesion = await enviar('/api/login', Object.fromEntries(new FormData(login)));
      login.reset();
      mostrarSesion(sesion);
    });
  });

  salir.addEventListener('click', () => {
    ejecutar(async () => {
      mostrarSesion(await enviar('/api/logout'));
      estado.textContent = 'Sesión cerrada.';
    });
  });

  altaProfesional.addEventListener('submit', async evento => {
    evento.preventDefault();
    const sesion = csrf;
    const boton = altaProfesional.querySelector('button');
    if (!usuario || altaProfesional.hidden || boton.disabled) return;
    boton.disabled = true;
    estadoPersonal.textContent = '';
    try {
      const datos = Object.fromEntries(new FormData(altaProfesional));
      datos.email = datos.email.trim();
      const respuesta = await enviar('/api/personal/profesionales', datos);
      if (csrf !== sesion) return;
      altaProfesional.reset();
      estadoPersonal.textContent = respuesta.ya_habilitado
        ? 'Esa cuenta ya tiene acceso como profesional.'
        : 'Profesional habilitado: ' + datos.email;
      cargarPersonal();
      cargarEquipo();
      actualizarCatalogo();
    } catch (error) {
      if (csrf === sesion) estadoPersonal.textContent = error.message;
    } finally {
      boton.disabled = false;
    }
  });

  window.addEventListener('focus', () => {
    if (usuario) cargarPersonal();
  });

  document.addEventListener('sesion-vencida', () => mostrarSesion({autenticado: false}));

  function sincronizarSesion() {
    return api('/api/sesion').then(sesion => {
      document.querySelector('#descripcion-agenda').textContent = 'Las reservas se organizan por fecha y horario.';
      mostrarSesion(sesion);
      panel.hidden = false;
    }).catch(error => {
      if (error.status === 404) {
        establecerAgenda(null, '', true);
        habilitarReserva(true);
      } else {
        document.querySelector('#estado').textContent = error.message;
      }
    });
  }
  sincronizarSesion();
  window.addEventListener('pageshow', evento => {
    if (evento.persisted) sincronizarSesion();
  });
}
