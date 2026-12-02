'use strict';

const servicio = document.querySelector('#servicio');
const profesional = document.querySelector('#profesional');
const selectorProfesional = document.querySelector('#selector-profesional');
const profesionalUnico = document.querySelector('#profesional-unico');
const horario = document.querySelector('#horario');
const fecha = document.querySelector('#fecha-turno');
const campoFecha = document.querySelector('#campo-fecha');
const fechaHoy = document.querySelector('#fecha-hoy');
const form = document.querySelector('#reserva');
const panelReserva = document.querySelector('#panel-reserva');
const requisitoReserva = document.querySelector('#requisito-reserva');
const confirmar = document.querySelector('#confirmar-reserva');
const ayudaReserva = document.querySelector('#ayuda-reserva');
const estado = document.querySelector('#estado');
const agenda = document.querySelector('#agenda');
const estadoAgenda = document.querySelector('#estado-agenda');
const reservasPrueba = document.querySelector('#reservas-prueba');
const agendaPrueba = document.querySelector('#agenda-prueba');
const panelProfesional = document.querySelector('#agenda-profesional');
const turnosProfesionales = document.querySelector('#turnos-profesionales');
const estadoAgendaProfesional = document.querySelector('#estado-agenda-profesional');
const agendaGeneral = document.querySelector('#vista-agenda-general');
const fechaAgendaGeneral = document.querySelector('#fecha-agenda-general');
const profesionalAgendaGeneral = document.querySelector('#profesional-agenda-general');
const turnosAgendaGeneral = document.querySelector('#turnos-agenda-general');
const estadoAgendaGeneral = document.querySelector('#estado-agenda-general');
const dialogoReprogramar = document.querySelector('#dialogo-reprogramar');
const formularioReprogramar = document.querySelector('#formulario-reprogramar');
const fechaReprogramar = document.querySelector('#fecha-reprogramar');
const horaReprogramar = document.querySelector('#hora-reprogramar');
const estadoReprogramar = document.querySelector('#estado-reprogramar');
const confirmarReprogramar = document.querySelector('#confirmar-reprogramar');
const cerrarReprogramar = document.querySelector('#cerrar-reprogramar');
const duracion = document.querySelector('#duracion');
let consulta = 0;
let consultaAgenda = 0;
let consultaCatalogo = 0;
let consultaProfesional = 0;
let consultaGeneral = 0;
let catalogo;
let csrfReserva = '';
let clienteAgenda = null;
let agendaDisponible = false;
let seleccionHorario = null;
let reservando = false;
let consultandoHorarios = false;
let turnoReprogramar = null;
let consultaReprogramacion = 0;
let confirmandoCambio = false;
const localActivo = new URLSearchParams(location.search).get('local') ?? '1';

const aceptaRecordatorio = document.querySelector('#acepta-recordatorio');
const opcionRecordatorio = document.querySelector('#opcion-recordatorio');

const aceptaWhatsApp = document.querySelector('#acepta-whatsapp');
const opcionWhatsApp = document.querySelector('#opcion-whatsapp');
let cuentaTieneCelular = false;

function establecerAgenda(cliente = null, csrf = '', demo = false, tieneCelular = false) {
  cuentaTieneCelular = tieneCelular;
  aceptaWhatsApp.checked = false;
  opcionWhatsApp.hidden = true;
  aceptaRecordatorio.checked = false;
  opcionRecordatorio.hidden = true;
  if (dialogoReprogramar.open) dialogoReprogramar.close();
  ++consultaAgenda;
  ++consulta;
  consultandoHorarios = false;
  agenda.replaceChildren();
  agendaPrueba.replaceChildren();
  reservasPrueba.hidden = true;
  reservasPrueba.open = false;
  habilitarAgendaProfesional(false);
  ++consultaGeneral;
  fechaAgendaGeneral.value = '';
  fecha.value = '';
  profesionalAgendaGeneral.replaceChildren(new Option('Todos', ''));
  turnosAgendaGeneral.replaceChildren();
  estadoAgendaGeneral.hidden = true;
  estadoAgenda.hidden = true;
  clienteAgenda = cliente;
  seleccionHorario = null;
  csrfReserva = csrf;
  agendaDisponible = Boolean(cliente) || demo;
  catalogo = undefined;
  profesional.replaceChildren();
  selectorProfesional.hidden = true;
  profesionalUnico.hidden = true;
  actualizarCatalogo();
}

function habilitarAgendaProfesional(permitida) {
  ++consultaProfesional;
  panelProfesional.hidden = !permitida;
  turnosProfesionales.replaceChildren();
  estadoAgendaProfesional.hidden = true;
  if (permitida && catalogo) {
    actualizarAgendaProfesional();
    actualizarAgenda();
  }
}

async function actualizarAgendaProfesional() {
  if (panelProfesional.hidden || !catalogo) return;
  const actual = ++consultaProfesional;
  try {
    const datos = await api('/api/agenda-profesional');
    if (actual !== consultaProfesional || datos.usuario !== clienteAgenda) return;
    const filas = turnosPorHorario(datos.turnos).map(turno => {
      const servicio = catalogo.servicios.find(item => item.id === turno.servicio);
      return filaDeTurno(turno, turno.nombre_cliente, turno.nombre_servicio ?? servicio?.nombre);
    });
    if (!filas.length) {
      filas.push(filaVacia('Todavía no tenés turnos reservados por clientes.'));
    }
    turnosProfesionales.replaceChildren(...filas);
    estadoAgendaProfesional.hidden = true;
  } catch (error) {
    if (actual !== consultaProfesional) return;
    if (error.status === 401) {
      document.dispatchEvent(new Event('sesion-vencida'));
      return;
    }
    estadoAgendaProfesional.textContent = 'No se pudo consultar tu agenda profesional.';
    estadoAgendaProfesional.hidden = false;
  }
}

document.querySelector('#actualizar-agenda-profesional')
  .addEventListener('click', actualizarAgendaProfesional);

async function actualizarAgendaGeneral() {
  if (agendaGeneral.hidden || !clienteAgenda || !catalogo?.hoy) return;
  if (!fechaAgendaGeneral.value) fechaAgendaGeneral.value = catalogo.hoy;
  const usuario = clienteAgenda;
  const fecha = fechaAgendaGeneral.value;
  const profesional = profesionalAgendaGeneral.value;
  const actual = ++consultaGeneral;
  const parametros = new URLSearchParams({fecha});
  if (profesional) parametros.set('profesional', profesional);

  estadoAgendaGeneral.textContent = 'Cargando agenda…';
  estadoAgendaGeneral.hidden = false;
  try {
    const datos = await api('/api/agenda-general?' + parametros);
    if (actual !== consultaGeneral || agendaGeneral.hidden || datos.usuario !== usuario) return;
    const opciones = [...datos.profesionales].sort((a, b) => a.nombre.localeCompare(b.nombre, 'es'));
    profesionalAgendaGeneral.replaceChildren(new Option('Todos', ''),
      ...opciones.map(item => new Option(item.nombre, item.id)));
    if (profesional) {
      if (!opciones.some(item => String(item.id) === profesional)) {
        actualizarAgendaGeneral();
        return;
      }
      profesionalAgendaGeneral.value = profesional;
    }
    const filas = turnosPorHorario(datos.turnos).map(turno => filaDeTurno(
      turno, turno.nombre_cliente, [turno.nombre_servicio, turno.nombre_profesional].filter(Boolean).join(' · ')));
    if (!filas.length) filas.push(filaVacia('No hay turnos confirmados para esta selección.'));
    turnosAgendaGeneral.replaceChildren(...filas);
    estadoAgendaGeneral.hidden = true;
  } catch (error) {
    if (actual !== consultaGeneral || agendaGeneral.hidden) return;
    if (error.status === 401) document.dispatchEvent(new Event('sesion-vencida'));
    else {
      turnosAgendaGeneral.replaceChildren();
      estadoAgendaGeneral.textContent = error.message;
    }
  }
}

document.querySelector('#filtros-agenda-general').addEventListener('submit', evento => {
  evento.preventDefault();
  actualizarAgendaGeneral();
});
fechaAgendaGeneral.addEventListener('change', actualizarAgendaGeneral);
profesionalAgendaGeneral.addEventListener('change', actualizarAgendaGeneral);

function habilitarReserva(permitida, ocultarPanel = false) {
  const estabaHabilitada = !form.hidden;
  panelReserva.hidden = ocultarPanel;
  form.hidden = !permitida;
  requisitoReserva.hidden = permitida;
  if (!permitida) {
    ++consulta;
    horario.value = '';
    confirmar.disabled = true;
    estado.textContent = '';
  } else if (!estabaHabilitada && catalogo) {
    cargarHorarios();
  }
}

async function api(ruta, opciones) {
  const destino = localActivo === '1' ? ruta
    : ruta + (ruta.includes('?') ? '&' : '?') + 'local=' + encodeURIComponent(localActivo);
  const respuesta = await fetch(destino, {cache: 'no-store', credentials: 'same-origin', ...opciones});
  const datos = await respuesta.json().catch(() => null);
  if (!respuesta.ok || datos === null) {
    const error = new Error(datos?.error ?? 'No se pudo completar la consulta.');
    error.status = respuesta.status;
    throw error;
  }
  return datos;
}

function hora(minutos) {
  return [Math.floor(minutos / 60), minutos % 60]
    .map(parte => String(parte).padStart(2, '0')).join(':');
}

function rango(turno) {
  return hora(turno.inicio) + '–' + hora(turno.fin);
}

function turnosPorHorario(turnos) {
  return [...turnos].sort((a, b) => (a.fecha ?? '').localeCompare(b.fecha ?? '')
    || a.inicio - b.inicio || a.fin - b.fin || a.id - b.id);
}

function filaDeTurno(turno, persona, servicio) {
  const fila = document.createElement('li');
  fila.className = 'turno';

  const horas = document.createElement('div');
  horas.className = 'turno-horas';
  const inicio = document.createElement('time');
  inicio.dateTime = inicio.textContent = hora(turno.inicio);
  const fin = document.createElement('small');
  fin.textContent = 'hasta ' + hora(turno.fin);
  horas.append(inicio, fin);

  const detalle = document.createElement('div');
  detalle.className = 'turno-detalle';
  const nombre = document.createElement('strong');
  nombre.textContent = persona || servicio || 'Turno';
  detalle.append(nombre);
  if (persona && servicio) {
    const tratamiento = document.createElement('span');
    tratamiento.textContent = servicio;
    detalle.append(tratamiento);
  }
  if (turno.fecha) {
    const dia = document.createElement('time');
    dia.dateTime = turno.fecha;
    dia.textContent = new Intl.DateTimeFormat('es-AR', {
      weekday: 'short', day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC'
    }).format(new Date(turno.fecha + 'T12:00:00Z'));
    detalle.append(dia);
  }
  fila.append(horas, detalle);
  return fila;
}

function filaVacia(mensaje) {
  const fila = document.createElement('li');
  fila.className = 'agenda-vacia';
  fila.textContent = mensaje;
  return fila;
}

function filtroHorarios() {
  const filtro = new URLSearchParams({profesional: profesional.value, servicio: servicio.value});
  if (!campoFecha.hidden) filtro.set('fecha', fecha.value);
  return filtro.toString();
}

function actualizarBotonReserva(mensaje = 'Elegí un horario disponible para activar el botón.') {
  confirmar.disabled = form.hidden || reservando || horario.disabled || horario.value === '';
  ayudaReserva.textContent = confirmar.disabled ? mensaje : '';
  ayudaReserva.hidden = !confirmar.disabled;
}

async function cargarHorarios(modo) {
  const silencioso = modo === true;
  if (silencioso && consultandoHorarios) return;
  const actual = ++consulta;
  const filtro = filtroHorarios();
  if (seleccionHorario?.filtro !== filtro) seleccionHorario = null;
  if (!silencioso) {
    horario.disabled = true;
    horario.replaceChildren(new Option('Cargando…', ''));
    actualizarBotonReserva('Buscando horarios disponibles…');
    duracion.textContent = '';
  }
  if (!profesional.value || !servicio.value || (!campoFecha.hidden && !fecha.value)) {
    consultandoHorarios = false;
    horario.disabled = true;
    horario.replaceChildren(new Option('Sin horarios disponibles', ''));
    actualizarBotonReserva('Elegí un servicio, un profesional y una fecha con disponibilidad.');
    return;
  }
  consultandoHorarios = true;
  try {
    const datos = await api('/api/horarios?' + filtro);
    if (actual !== consulta) return;
    duracion.textContent = datos.minutos ? 'Duración con este profesional: ' + datos.minutos + ' min' : '';
    const sinHorarios = !campoFecha.hidden && fecha.value === fecha.min
      ? 'Hoy no quedan horarios disponibles'
      : 'Sin horarios para esta fecha';
    const opciones = [new Option(datos.horarios.length ? 'Elegí un horario' : sinHorarios, ''),
      ...datos.horarios.map(opcion => new Option(rango(opcion), opcion.inicio))];
    if (!silencioso || opciones.length !== horario.options.length
        || opciones.some((opcion, indice) => opcion.text !== horario.options[indice].text
          || opcion.value !== horario.options[indice].value)) {
      horario.replaceChildren(...opciones);
    }
    horario.disabled = datos.horarios.length === 0;
    if (seleccionHorario && datos.horarios.some(opcion => String(opcion.inicio) === seleccionHorario.inicio)) {
      horario.value = seleccionHorario.inicio;
    } else {
      seleccionHorario = null;
    }
    actualizarBotonReserva(horario.disabled ? sinHorarios + '. Probá otra fecha o profesional.' : undefined);
  } catch (error) {
    if (actual !== consulta) return;
    if (error.status === 401) {
      document.dispatchEvent(new Event('sesion-vencida'));
      return;
    }
    if (silencioso) return;
    horario.replaceChildren(new Option('Horarios no disponibles', ''));
    actualizarBotonReserva('No se pudieron cargar los horarios.');
    estado.textContent = error.message;
  } finally {
    if (actual === consulta) consultandoHorarios = false;
  }
}

async function cargarAgenda(actual) {
  const cliente = clienteAgenda;
  const ruta = cliente ? '/api/mis-turnos' : '/api/turnos';
  let datos;
  try {
    datos = await api(ruta);
  } catch (error) {
    if (!cliente || error.status !== 404) throw error;
    await new Promise(resolver => setTimeout(resolver, 300));
    if (actual !== consultaAgenda || !agendaDisponible) return;
    datos = await api(ruta);
  }
  if (actual !== consultaAgenda || !agendaDisponible) return;
  if (cliente && (datos.cliente !== cliente || !Array.isArray(datos.turnos))) {
    document.dispatchEvent(new Event('sesion-vencida'));
    return;
  }
  const turnos = cliente ? datos.turnos : datos;
  const filas = [];
  const filasPrueba = [];
  for (const turno of turnosPorHorario(turnos)) {
    const persona = catalogo.profesionales.find(item => item.id === turno.profesional);
    const tarea = catalogo.servicios.find(item => item.id === turno.servicio);
    const nombre = turno.nombre_profesional ?? persona?.nombre;
    const nombreServicio = turno.nombre_servicio ?? tarea?.nombre;
    const fila = filaDeTurno(turno, nombre, nombreServicio);
    if (cliente && datos.puede_cancelar) {
      const acciones = document.createElement('div');
      acciones.className = 'turno-acciones';
      if (turno.reprogramable) {
        const cambiar = document.createElement('button');
        cambiar.type = 'button';
        cambiar.className = 'boton-secundario';
        cambiar.textContent = 'Reprogramar';
        cambiar.addEventListener('click', () => abrirReprogramacion(turno));
        acciones.append(cambiar);
      }
      const boton = document.createElement('button');
      boton.type = 'button';
      boton.className = 'cancelar-turno';
      boton.textContent = 'Cancelar turno';
      boton.setAttribute('aria-label', 'Cancelar turno: ' + [turno.fecha, rango(turno), nombre, nombreServicio].filter(Boolean).join(' · '));
      boton.addEventListener('click', () => cancelarTurno(turno.id, boton));
      acciones.append(boton);
      fila.append(acciones);
    }
    const destino = turno.de_prueba && !panelProfesional.hidden ? filasPrueba : filas;
    destino.push(fila);
  }
  if (!filas.length) {
    filas.push(filaVacia(cliente ? 'Todavía no tenés turnos.' : 'Todavía no hay reservas.'));
  }
  agenda.replaceChildren(...filas);
  agendaPrueba.replaceChildren(...filasPrueba);
  reservasPrueba.hidden = filasPrueba.length === 0;
  estadoAgenda.hidden = true;
}

async function actualizarAgenda() {
  const actual = ++consultaAgenda;
  try {
    await cargarAgenda(actual);
  } catch (error) {
    if (actual !== consultaAgenda) return;
    if (error.status === 401) document.dispatchEvent(new Event('sesion-vencida'));
    if (agendaDisponible) {
      agenda.replaceChildren();
      agendaPrueba.replaceChildren();
      reservasPrueba.hidden = true;
      estadoAgenda.textContent = 'No se pudieron cargar tus turnos.';
      estadoAgenda.hidden = false;
    }
  }
}

window.addEventListener('focus', () => {
  if (agendaDisponible) actualizarCatalogo();
});

window.setInterval(() => {
  if (clienteAgenda && !form.hidden && !document.hidden && !reservando
      && !document.querySelector('#vista-turnos').hidden) cargarHorarios(true);
}, 15000);

function abrirReprogramacion(turno) {
  if (dialogoReprogramar.open || confirmandoCambio) return;
  turnoReprogramar = turno;
  fechaReprogramar.min = catalogo.hoy;
  fechaReprogramar.value = turno.fecha;
  document.querySelector('#turno-original').textContent =
    'Turno actual: ' + turno.fecha.split('-').reverse().join('/') + ', ' + rango(turno);
  estadoReprogramar.textContent = '';
  dialogoReprogramar.showModal();
  cargarHorasReprogramacion();
}

async function cargarHorasReprogramacion() {
  if (!turnoReprogramar || !fechaReprogramar.value) return;
  const actual = ++consultaReprogramacion;
  const params = new URLSearchParams({id: turnoReprogramar.id, fecha: fechaReprogramar.value});
  horaReprogramar.disabled = true;
  confirmarReprogramar.disabled = true;
  horaReprogramar.replaceChildren(new Option('Buscando horarios…', ''));
  try {
    const {horarios} = await api('/api/mis-turnos/reprogramar?' + params);
    if (actual !== consultaReprogramacion || !dialogoReprogramar.open) return;
    const posibles = horarios.filter(opcion =>
      fechaReprogramar.value !== turnoReprogramar.fecha || opcion.inicio !== turnoReprogramar.inicio);
    horaReprogramar.replaceChildren(new Option(posibles.length ? 'Elegí un horario' : 'Sin horarios disponibles', ''),
      ...posibles.map(opcion => new Option(rango(opcion), opcion.inicio)));
    horaReprogramar.disabled = posibles.length === 0;
  } catch (error) {
    if (actual !== consultaReprogramacion || !dialogoReprogramar.open) return;
    horaReprogramar.replaceChildren(new Option('Horarios no disponibles', ''));
    estadoReprogramar.textContent = error.message;
  }
}

fechaReprogramar.addEventListener('change', () => {
  estadoReprogramar.textContent = '';
  cargarHorasReprogramacion();
});
horaReprogramar.addEventListener('change', () => {
  confirmarReprogramar.disabled = !horaReprogramar.value || confirmandoCambio;
});
cerrarReprogramar.addEventListener('click', () => dialogoReprogramar.close());
dialogoReprogramar.addEventListener('cancel', evento => {
  if (confirmandoCambio) evento.preventDefault();
});
dialogoReprogramar.addEventListener('close', () => {
  ++consultaReprogramacion;
  turnoReprogramar = null;
});

formularioReprogramar.addEventListener('submit', async evento => {
  evento.preventDefault();
  if (!turnoReprogramar || confirmarReprogramar.disabled || confirmandoCambio) return;
  const csrf = csrfReserva;
  const datos = {id: turnoReprogramar.id, fecha: fechaReprogramar.value, inicio: Number(horaReprogramar.value)};
  confirmandoCambio = true;
  confirmarReprogramar.disabled = cerrarReprogramar.disabled = fechaReprogramar.disabled = horaReprogramar.disabled = true;
  estadoReprogramar.textContent = 'Confirmando cambio…';
  try {
    await api('/api/mis-turnos/reprogramar', {
      method: 'POST',
      headers: {'Content-Type': 'application/json', 'X-CSRF-Token': csrf},
      body: JSON.stringify(datos)
    });
    if (csrf !== csrfReserva) return;
    dialogoReprogramar.close();
    await Promise.all([actualizarAgenda(), form.hidden ? Promise.resolve() : cargarHorarios()]);
    if (csrf === csrfReserva) {
      estadoAgenda.textContent = 'Turno reprogramado.';
      estadoAgenda.hidden = false;
    }
  } catch (error) {
    if (csrf !== csrfReserva || !dialogoReprogramar.open) return;
    estadoReprogramar.textContent = error.message;
    await cargarHorasReprogramacion();
  } finally {
    confirmandoCambio = cerrarReprogramar.disabled = fechaReprogramar.disabled = false;
  }
});

async function cancelarTurno(id, boton) {
  if (!clienteAgenda || boton.disabled) return;
  const csrf = csrfReserva;
  boton.disabled = true;
  estadoAgenda.hidden = true;
  try {
    await api('/api/mis-turnos/cancelar', {
      method: 'POST',
      headers: {'Content-Type': 'application/json', 'X-CSRF-Token': csrf},
      body: JSON.stringify({id})
    });
    if (csrf !== csrfReserva) return;
    await Promise.all([actualizarAgenda(), form.hidden ? Promise.resolve() : cargarHorarios()]);
  } catch (error) {
    if (csrf !== csrfReserva) return;
    if (error.status === 401) {
      document.dispatchEvent(new Event('sesion-vencida'));
      return;
    }
    estadoAgenda.textContent = error.message;
    estadoAgenda.hidden = false;
  } finally {
    boton.disabled = false;
  }
}

function cargarProfesionales() {
  const anterior = profesional.value;
  const opciones = catalogo.profesionales.filter(item =>
    !item.servicios || item.servicios.includes(Number(servicio.value)));
  profesional.replaceChildren(...opciones.map(item => new Option(item.nombre, item.id)));
  if (opciones.some(item => String(item.id) === anterior)) profesional.value = anterior;
  selectorProfesional.hidden = opciones.length <= 1;
  profesionalUnico.hidden = opciones.length !== 1;
  profesionalUnico.textContent = opciones.length === 1 ? 'Te atiende ' + opciones[0].nombre : '';
}

servicio.addEventListener('change', () => {
  estado.textContent = '';
  cargarProfesionales();
  cargarHorarios();
});

profesional.addEventListener('change', () => {
  estado.textContent = '';
  cargarHorarios();
});

fecha.addEventListener('change', cargarHorarios);
fechaHoy.addEventListener('click', () => {
  fecha.value = fecha.min;
  cargarHorarios();
});

horario.addEventListener('change', () => {
  seleccionHorario = horario.value === '' ? null : {filtro: filtroHorarios(), inicio: horario.value};
  actualizarBotonReserva();
});

form.addEventListener('submit', async evento => {
  evento.preventDefault();
  if (form.hidden || reservando || confirmar.disabled || horario.value === '') return;
  const csrf = csrfReserva;
  reservando = true;
  actualizarBotonReserva('Confirmando reserva…');
  servicio.disabled = profesional.disabled = horario.disabled = fecha.disabled = fechaHoy.disabled = true;
  try {
    const turno = await api('/api/turnos', {
      method: 'POST',
      headers: {'Content-Type': 'application/json', 'X-CSRF-Token': csrfReserva},
      body: JSON.stringify({
        profesional: Number(profesional.value),
        servicio: Number(servicio.value),
        inicio: Number(horario.value),
        fecha: fecha.value,
        acepta_recordatorio: !opcionRecordatorio.hidden && aceptaRecordatorio.checked,
        acepta_whatsapp: !opcionWhatsApp.hidden && aceptaWhatsApp.checked
      })
    });
    if (csrf === csrfReserva) {
      seleccionHorario = null;
      aceptaRecordatorio.checked = false;
      aceptaWhatsApp.checked = false;
      estado.textContent = 'Reserva confirmada para ' + rango(turno) + '.';
    }
  } catch (error) {
    if (csrf === csrfReserva) {
      if (error.status === 401) document.dispatchEvent(new Event('sesion-vencida'));
      estado.textContent = error.message;
    }
  }

  await Promise.all([
    form.hidden ? Promise.resolve() : cargarHorarios(),
    agendaDisponible ? actualizarAgenda() : Promise.resolve()
  ]);
  reservando = false;
  servicio.disabled = profesional.disabled = fecha.disabled = fechaHoy.disabled = false;
  if (!horario.disabled) actualizarBotonReserva();
});

async function actualizarCatalogo() {
  const actual = ++consultaCatalogo;
  try {
    const datos = await api('/api/catalogo');
    if (actual !== consultaCatalogo) return;
    const anterior = servicio.value;
    catalogo = datos;
    opcionRecordatorio.hidden = !datos.recordatorios_activos;
    if (opcionRecordatorio.hidden) aceptaRecordatorio.checked = false;
    opcionWhatsApp.hidden = !datos.recordatorios_activos || !cuentaTieneCelular;
    if (opcionWhatsApp.hidden) aceptaWhatsApp.checked = false;
    campoFecha.hidden = !catalogo.hoy;
    fecha.required = Boolean(catalogo.hoy);
    if (catalogo.hoy) {
      fecha.min = catalogo.hoy;
      if (!fecha.value || fecha.value < fecha.min) fecha.value = fecha.min;
    }
    document.querySelector('#negocio').textContent = catalogo.negocio.nombre;
    document.title = 'Turnos | ' + catalogo.negocio.nombre;
    servicio.replaceChildren(...catalogo.servicios.map(item => new Option(item.nombre, item.id)));
    if (catalogo.servicios.some(item => String(item.id) === anterior)) servicio.value = anterior;
    cargarProfesionales();
    if (!form.hidden) cargarHorarios();
    if (agendaDisponible) actualizarAgenda();
    actualizarAgendaProfesional();
    actualizarAgendaGeneral();
  } catch (error) {
    if (actual === consultaCatalogo) estado.textContent = error.message;
  }
}
