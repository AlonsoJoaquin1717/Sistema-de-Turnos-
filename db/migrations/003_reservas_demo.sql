BEGIN;

-- Los IDs negativos reservan el catálogo ficticio sin consumir IDs de las secuencias.
INSERT INTO public.negocios (id, nombre, zona_horaria) OVERRIDING SYSTEM VALUE
    VALUES (-1, 'Estudio Horizonte', 'America/Argentina/Buenos_Aires');
INSERT INTO public.usuarios (id, email, nombre, password_hash) OVERRIDING SYSTEM VALUE
    VALUES (-1, 'sofia@fixture.invalid', 'Sofía', '!'),
           (-2, 'nico@fixture.invalid', 'Nico', '!');
INSERT INTO public.membresias (negocio_id, usuario_id) VALUES (-1, -1), (-1, -2);
INSERT INTO public.profesionales (negocio_id, id, usuario_id) OVERRIDING SYSTEM VALUE
    VALUES (-1, -1, -1), (-1, -2, -2);
INSERT INTO public.servicios (negocio_id, id, nombre, minutos) OVERRIDING SYSTEM VALUE
    VALUES (-1, -1, 'Corte', 30), (-1, -2, 'Tratamiento capilar', 60);
INSERT INTO public.profesional_servicios (negocio_id, profesional_id, servicio_id, minutos_propios)
    VALUES (-1, -1, -1, NULL), (-1, -1, -2, NULL), (-1, -2, -1, 45), (-1, -2, -2, NULL);

GRANT SELECT (id, negocio_id, profesional_id, servicio_id, cliente_id, inicio, fin, cancelado_en),
      INSERT (negocio_id, profesional_id, servicio_id, cliente_id, inicio, fin)
      ON TABLE public.turnos TO turnos_app;
GRANT SELECT (id) ON TABLE public.negocios TO turnos_app;

COMMIT;
