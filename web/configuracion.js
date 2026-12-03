'use strict';

const configuracionPanel = document.querySelector('#configurar-profesional');
const horarioSemanal = document.querySelector('#horario-semanal');
const panelBloqueos = document.querySelector('#bloqueos');
const panelServiciosProfesional = document.querySelector('#servicios-profesional');
const panelCatalogoAdmin = document.querySelector('#catalogo-admin');
const estadoConfiguracion = document.querySelector('#estado-configuracion');
const estadoServicios = document.querySelector('#estado-servicios');
const formularioLocal = document.querySelector('#configurar-local');
const nombreLocal = document.querySelector('#nombre-local');
const horarioLocal = document.querySelector('#horario-local');
const cierresLocal = document.querySelector('#cierres-local');
const estadoLocal = document.querySelector('#estado-local');
const horarioPropio = document.querySelector('#horario-propio');
const camposHorarioPropio = document.querySelector('#campos-horario-propio');
const avisoHorarioLocal = document.querySelector('#aviso-horario-local');
const diasSemana = ['Lunes', 'Martes', 'Miércoles', 'Jueves', 'Viernes', 'Sábado', 'Domingo'];
let revisionConfiguracion = 0;
let csrfConfiguracion = '';

function campoConfig(texto, tipo, valor) {
  const etiqueta = document.createElement('label');
  etiqueta.textContent = texto;
  const control = document.createElement('input');
  control.type = tipo;
  if (tipo === 'checkbox') control.checked = Boolean(valor);
  else control.value = valor ?? '';
  etiqueta.append(control);
  return [etiqueta, control];
}

function cajaConfig(clase = 'fila-configuracion') {
  const fila = document.createElement('div');
  fila.className = clase;
  return fila;
}

function minutosConfig(valor, final = false) {
  const [horas, minutos] = valor.split(':').map(Number);
  return final && horas === 0 && minutos === 0 ? 1440 : horas * 60 + minutos;
}

function controlHora(texto, minutos) {
  return campoConfig(texto, 'time', minutos === 1440 ? '00:00' : hora(minutos));
}

function cargarJornadas(jornadas, panel = horarioSemanal) {
  panel.replaceChildren();
  diasSemana.forEach((nombre, indice) => {
    const dia = indice + 1;
    const jornada = jornadas.find(item => item.dia === dia && !item.descanso);
    const pausa = jornadas.find(item => item.dia === dia && item.descanso);
    const fila = cajaConfig('fila-configuracion dia-semanal');
    fila.dataset.dia = dia;
    const [trabaja, check] = campoConfig(nombre, 'checkbox', jornada);
    const [inicio, desde] = controlHora('Entrada', jornada?.inicio ?? 540);
    const [fin, hasta] = controlHora('Salida', jornada?.fin ?? 1020);
    const [descanso, checkPausa] = campoConfig('Descanso', 'checkbox', pausa);
    const [inicioPausa, desdePausa] = controlHora('Inicio descanso', pausa?.inicio ?? 720);
    const [finPausa, hastaPausa] = controlHora('Fin descanso', pausa?.fin ?? 780);
    const actualizar = () => {
      desde.disabled = hasta.disabled = checkPausa.disabled = !check.checked;
      desdePausa.disabled = hastaPausa.disabled = !check.checked || !checkPausa.checked;
      desde.required = hasta.required = check.checked;
      desdePausa.required = hastaPausa.required = check.checked && checkPausa.checked;
    };
    check.addEventListener('change', actualizar);
    checkPausa.addEventListener('change', actualizar);
    fila.append(trabaja, inicio, fin, descanso, inicioPausa, finPausa);
    actualizar();
    panel.append(fila);
  });
}

function agregarBloqueo(bloqueo = {}, panel = panelBloqueos, textoBoton = 'Quitar bloqueo') {
  const fila = cajaConfig();
  const [inicio, desde] = campoConfig('Desde', 'datetime-local', bloqueo.inicio);
  const [fin, hasta] = campoConfig('Hasta', 'datetime-local', bloqueo.fin);
  desde.required = hasta.required = true;
  const quitar = document.createElement('button');
  quitar.type = 'button';
  quitar.textContent = textoBoton;
  quitar.addEventListener('click', () => fila.remove());
  fila.append(inicio, fin, quitar);
  panel.append(fila);
}

document.querySelector('#agregar-bloqueo').addEventListener('click', () => agregarBloqueo());
document.querySelector('#agregar-cierre').addEventListener('click', () => agregarBloqueo({}, cierresLocal, 'Quitar cierre'));

function mostrarHorarioPropio() {
  camposHorarioPropio.hidden = camposHorarioPropio.disabled = !horarioPropio.checked;
  avisoHorarioLocal.hidden = horarioPropio.checked;
}

horarioPropio.addEventListener('change', mostrarHorarioPropio);

function cargarServiciosProfesional(servicios) {
  panelServiciosProfesional.replaceChildren();
  for (const item of servicios) {
    const fila = cajaConfig('fila-configuracion servicio-profesional');
    fila.dataset.id = item.id;
    const [servicio] = campoConfig(item.nombre, 'checkbox', item.habilitado);
    const [duracion, control] = campoConfig('Duración propia (min)', 'number', item.propios);
    control.min = 1;
    control.max = 1440;
    control.placeholder = String(item.minutos);
    const efectiva = document.createElement('span');
    efectiva.className = 'duracion-efectiva';
    efectiva.textContent = !item.habilitado ? 'Servicio desactivado' : item.propios == null
      ? item.minutos + ' min · duración del negocio'
      : item.propios + ' min · duración propia';
    fila.append(servicio, duracion, efectiva);
    panelServiciosProfesional.append(fila);
  }
}

function leerJornadas(panel) {
  const jornadas = [];
  for (const fila of panel.children) {
    const [trabaja, desde, hasta, descanso, pausaDesde, pausaHasta] = fila.querySelectorAll('input');
    if (!trabaja.checked) continue;
    const dia = Number(fila.dataset.dia);
    jornadas.push({dia, inicio: minutosConfig(desde.value), fin: minutosConfig(hasta.value, true), descanso: false});
    if (descanso.checked) {
      jornadas.push({dia, inicio: minutosConfig(pausaDesde.value), fin: minutosConfig(pausaHasta.value, true), descanso: true});
    }
  }
  return jornadas;
}

function leerBloqueos(panel) {
  return [...panel.children].map(fila => {
    const [inicio, fin] = fila.querySelectorAll('input');
    return {inicio: inicio.value, fin: fin.value};
  });
}

document.querySelector('#copiar-lunes-local').addEventListener('click', () => {
  const campos = horarioLocal.firstElementChild?.querySelectorAll('input');
  if (!campos || [...campos].some(campo => !campo.reportValidity())) return;
  const lunes = leerJornadas(horarioLocal).filter(jornada => jornada.dia === 1);
  cargarJornadas(diasSemana.flatMap((_, indice) =>
    lunes.map(jornada => ({...jornada, dia: indice + 1}))), horarioLocal);
});

function datosProfesional() {
  const servicios = [...panelServiciosProfesional.children].map(fila => {
    const [habilitado, propios] = fila.querySelectorAll('input');
    return {id: Number(fila.dataset.id), habilitado: habilitado.checked, propios: propios.value === '' ? null : Number(propios.value)};
  });
  return {jornadas: leerJornadas(horarioSemanal), bloqueos: leerBloqueos(panelBloqueos),
    servicios, horario_propio: horarioPropio.checked};
}

function enviarConfig(ruta, datos) {
  return api(ruta, {method: 'POST',
    headers: {'Content-Type': 'application/json', 'X-CSRF-Token': csrfConfiguracion},
    body: JSON.stringify(datos)});
}

configuracionPanel.addEventListener('submit', async evento => {
  evento.preventDefault();
  const revision = revisionConfiguracion;
  const boton = configuracionPanel.querySelector('button[type="submit"]');
  boton.disabled = true;
  estadoConfiguracion.textContent = '';
  try {
    await enviarConfig('/api/configuracion-profesional', datosProfesional());
    if (revision !== revisionConfiguracion) return;
    const guardado = await api('/api/configuracion-profesional');
    if (revision !== revisionConfiguracion) return;
    cargarServiciosProfesional(guardado.servicios);
    estadoConfiguracion.textContent = 'Configuración guardada.';
  } catch (error) {
    if (revision === revisionConfiguracion) estadoConfiguracion.textContent = error.message;
  } finally {
    boton.disabled = false;
  }
});

formularioLocal.addEventListener('submit', async evento => {
  evento.preventDefault();
  const revision = revisionConfiguracion;
  const boton = formularioLocal.querySelector('button[type="submit"]');
  boton.disabled = true;
  estadoLocal.textContent = '';
  try {
    await enviarConfig('/api/configuracion-local', {
      nombre: nombreLocal.value.trim(),
      jornadas: leerJornadas(horarioLocal),
      bloqueos: leerBloqueos(cierresLocal)
    });
    if (revision !== revisionConfiguracion) return;
    estadoLocal.textContent = 'Configuración del local guardada.';
    actualizarCatalogo();
  } catch (error) {
    if (revision === revisionConfiguracion) estadoLocal.textContent = error.message;
  } finally {
    boton.disabled = false;
  }
});

function formularioServicio(servicio = {id: 0, nombre: '', minutos: 30, activo: true}) {
  const form = document.createElement('form');
  form.className = 'fila-configuracion';
  const [nombre, texto] = campoConfig('Nombre del servicio', 'text', servicio.nombre);
  texto.required = true;
  texto.maxLength = 120;
  const [duracion, minutos] = campoConfig('Duración por defecto (min)', 'number', servicio.minutos);
  minutos.required = true;
  minutos.min = 1;
  minutos.max = 1440;
  const [activo, habilitado] = campoConfig('Activo', 'checkbox', servicio.activo);
  const boton = document.createElement('button');
  boton.textContent = servicio.id ? 'Guardar cambios' : 'Agregar servicio';
  form.append(nombre, duracion, activo, boton);
  form.addEventListener('submit', async evento => {
    evento.preventDefault();
    const revision = revisionConfiguracion;
    boton.disabled = true;
    estadoServicios.textContent = '';
    try {
      await enviarConfig('/api/servicios-admin', {id: servicio.id, nombre: texto.value.trim(),
        minutos: Number(minutos.value), activo: habilitado.checked});
      if (revision !== revisionConfiguracion) return;
      if (!servicio.id) await cargarCatalogoAdmin(revision);
      if (revision === revisionConfiguracion) estadoServicios.textContent = 'Servicio guardado.';
    } catch (error) {
      if (revision === revisionConfiguracion) estadoServicios.textContent = error.message;
    } finally {
      boton.disabled = false;
    }
  });
  return form;
}

async function cargarCatalogoAdmin(revision) {
  const servicios = await api('/api/servicios-admin');
  if (revision !== revisionConfiguracion) return;
  panelCatalogoAdmin.replaceChildren(...servicios.map(formularioServicio), formularioServicio());
}

const formularioRecordatorios = document.querySelector('#configurar-recordatorios');
const activarRecordatorios = document.querySelector('#recordatorios-activos');
const minutosRecordatorio = document.querySelector('#recordatorio-minutos');
const asuntoCorreo = document.querySelector('#correo-asunto');
const cuerpoCorreo = document.querySelector('#correo-cuerpo');

function actualizarVistaCorreo() {
  const valores = {local: document.querySelector('#negocio').textContent, fecha: '15/01/2027', hora: '15:30'};
  const completar = texto => texto.replace(/\{(local|fecha|hora)\}/g, (_, clave) => valores[clave]);
  document.querySelector('#correo-vista-asunto').textContent = completar(asuntoCorreo.value);
  document.querySelector('#correo-vista-cuerpo').textContent = completar(cuerpoCorreo.value);
}

asuntoCorreo.addEventListener('input', actualizarVistaCorreo);
cuerpoCorreo.addEventListener('input', actualizarVistaCorreo);
const conteosRecordatorios = document.querySelector('#conteos-recordatorios');
const estadoRecordatorios = document.querySelector('#estado-recordatorios');

async function cargarRecordatorios(revision, cargarCampos = true) {
  const datos = await api('/api/recordatorios');
  if (revision !== revisionConfiguracion) return;
  if (cargarCampos) {
    activarRecordatorios.checked = datos.activo;
    asuntoCorreo.value = datos.asunto;
    cuerpoCorreo.value = datos.cuerpo;
    actualizarVistaCorreo();
    minutosRecordatorio.value = datos.minutos;
  }
  conteosRecordatorios.textContent = 'Simulación pendiente: ' + datos.pendientes + ' · Simulados: ' + datos.simulados
    + ' · Correos aceptados: ' + datos.correos_aceptados + ' · Por revisar: ' + datos.correos_para_revisar;
  formularioRecordatorios.hidden = false;
}

formularioRecordatorios.addEventListener('submit', async evento => {
  evento.preventDefault();
  const revision = revisionConfiguracion;
  const guardar = formularioRecordatorios.querySelector('button[type="submit"]');
  guardar.disabled = true;
  estadoRecordatorios.textContent = '';
  try {
    await enviarConfig('/api/recordatorios', {
      activo: activarRecordatorios.checked, minutos: Number(minutosRecordatorio.value),
      asunto: asuntoCorreo.value, cuerpo: cuerpoCorreo.value
    });
    if (revision !== revisionConfiguracion) return;
    actualizarCatalogo();
    await cargarRecordatorios(revision, false);
    if (revision === revisionConfiguracion) estadoRecordatorios.textContent = 'Configuración guardada.';
  } catch (error) {
    if (revision === revisionConfiguracion) estadoRecordatorios.textContent = error.message;
  } finally {
    guardar.disabled = false;
  }
});

document.querySelector('#actualizar-recordatorios').addEventListener('click', async () => {
  const revision = revisionConfiguracion;
  estadoRecordatorios.textContent = '';
  try {
    await cargarRecordatorios(revision, false);
  } catch (error) {
    if (revision === revisionConfiguracion) estadoRecordatorios.textContent = error.message;
  }
});

async function abrirConfiguracion(vista, csrf) {
  const revision = ++revisionConfiguracion;
  csrfConfiguracion = csrf;
  configuracionPanel.hidden = true;
  formularioLocal.hidden = true;
  formularioRecordatorios.hidden = true;
  estadoRecordatorios.textContent = '';
  panelCatalogoAdmin.replaceChildren();
  estadoConfiguracion.textContent = estadoServicios.textContent = estadoLocal.textContent = '';
  try {
    if (vista === 'recordatorios') await cargarRecordatorios(revision);
    if (vista === 'servicios') await cargarCatalogoAdmin(revision);
    if (vista === 'local') {
      const datos = await api('/api/configuracion-local');
      if (revision !== revisionConfiguracion) return;
      nombreLocal.value = datos.nombre;
      cargarJornadas(datos.jornadas, horarioLocal);
      cierresLocal.replaceChildren();
      for (const cierre of datos.bloqueos) agregarBloqueo(cierre, cierresLocal, 'Quitar cierre');
      formularioLocal.hidden = false;
    }
    if (vista === 'configuracion') {
      const datos = await api('/api/configuracion-profesional');
      if (revision !== revisionConfiguracion) return;
      cargarJornadas(datos.jornadas);
      horarioPropio.checked = datos.horario_propio;
      mostrarHorarioPropio();
      panelBloqueos.replaceChildren();
      for (const bloqueo of datos.bloqueos) agregarBloqueo(bloqueo);
      cargarServiciosProfesional(datos.servicios);
      configuracionPanel.hidden = false;
    }
  } catch (error) {
    if (revision === revisionConfiguracion) {
      if (vista === 'recordatorios') {
        estadoRecordatorios.textContent = error.message;
        return;
      }
      const estado = vista === 'servicios' ? estadoServicios : vista === 'local' ? estadoLocal : estadoConfiguracion;
      estado.textContent = error.message;
    }
  }
}
