BEGIN;

ALTER TABLE public.servicios ADD COLUMN activo boolean NOT NULL DEFAULT true;
ALTER TABLE public.profesional_servicios ADD COLUMN habilitado boolean NOT NULL DEFAULT true;
GRANT SELECT (id, negocio_id, nombre, minutos, activo) ON public.servicios TO turnos_app;
GRANT SELECT (habilitado) ON public.profesional_servicios TO turnos_app;
GRANT SELECT (zona_horaria) ON public.negocios TO turnos_app;

INSERT INTO public.disponibilidades (negocio_id, profesional_id, dia_iso, inicio, fin, es_descanso)
SELECT p.negocio_id, p.id, d.dia, j.inicio, j.fin, j.descanso
FROM public.profesionales p CROSS JOIN generate_series(1, 7) AS d(dia)
CROSS JOIN LATERAL (VALUES
    (CASE WHEN p.id = -2 THEN time '10:00' ELSE time '09:00' END,
     CASE WHEN p.id = -2 THEN time '18:00' ELSE time '17:00' END, false),
    (CASE WHEN p.id = -2 THEN time '13:00' ELSE time '12:00' END,
     CASE WHEN p.id = -2 THEN time '14:00' ELSE time '13:00' END, true)
) AS j(inicio, fin, descanso)
WHERE p.negocio_id = -1
  AND NOT EXISTS (SELECT FROM public.disponibilidades a
                  WHERE a.negocio_id = p.negocio_id AND a.profesional_id = p.id);

CREATE OR REPLACE FUNCTION public.activar_servicios_demo() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    INSERT INTO public.profesional_servicios (negocio_id, profesional_id, servicio_id)
    SELECT NEW.negocio_id, NEW.id, s.id FROM public.servicios s WHERE s.negocio_id = NEW.negocio_id AND s.activo;
    INSERT INTO public.disponibilidades (negocio_id, profesional_id, dia_iso, inicio, fin, es_descanso)
    SELECT NEW.negocio_id, NEW.id, dia, j.inicio, j.fin, j.descanso
    FROM generate_series(1, 7) AS dia
    CROSS JOIN (VALUES (time '09:00', time '17:00', false),
                       (time '12:00', time '13:00', true)) AS j(inicio, fin, descanso);
    RETURN NEW;
END;
$$;

CREATE FUNCTION public.horario_reservable(p_negocio bigint, p_profesional bigint, p_servicio bigint,
    p_fecha date, p_inicio integer)
RETURNS tstzrange LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    WITH horario AS (
        SELECT p_fecha + make_interval(mins => p_inicio) AS inicio,
               p_fecha + make_interval(mins => p_inicio + coalesce(ps.minutos_propios, s.minutos)) AS fin,
               n.zona_horaria
        FROM public.negocios n
        JOIN public.servicios s ON s.negocio_id = n.id AND s.id = p_servicio AND s.activo
        JOIN public.profesional_servicios ps ON ps.negocio_id = n.id AND ps.servicio_id = s.id
            AND ps.profesional_id = p_profesional AND ps.habilitado
        WHERE n.id = p_negocio AND p_inicio BETWEEN 0 AND 1439 AND p_inicio % 15 = 0
            AND (p_profesional > 0 OR NOT EXISTS (
                SELECT FROM public.profesionales p WHERE p.negocio_id = n.id AND p.id > 0))
    ), intervalo AS (
        SELECT h.*, tstzrange(h.inicio AT TIME ZONE h.zona_horaria, h.fin AT TIME ZONE h.zona_horaria, '[)') AS rango
        FROM horario h
        WHERE h.inicio AT TIME ZONE h.zona_horaria > statement_timestamp()
          AND h.fin <= p_fecha + interval '1 day'
    )
    SELECT i.rango FROM intervalo i
    WHERE EXISTS (
        SELECT FROM public.disponibilidades d
        WHERE d.negocio_id = p_negocio AND d.profesional_id = p_profesional
          AND d.dia_iso = extract(isodow FROM p_fecha) AND NOT d.es_descanso
          AND p_fecha + d.inicio <= i.inicio AND i.fin <= p_fecha + d.fin
    ) AND NOT EXISTS (
        SELECT FROM public.disponibilidades d
        WHERE d.negocio_id = p_negocio AND d.profesional_id = p_profesional
          AND d.dia_iso = extract(isodow FROM p_fecha) AND d.es_descanso
          AND p_fecha + d.inicio < i.fin AND i.inicio < p_fecha + d.fin
    ) AND NOT EXISTS (
        SELECT FROM public.bloqueos b
        WHERE b.negocio_id = p_negocio AND b.profesional_id = p_profesional
          AND tstzrange(b.inicio, b.fin, '[)') && i.rango
    );
$$;

CREATE FUNCTION public.configuracion_profesional(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT jsonb_build_object(
      'jornadas', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('dia', d.dia_iso, 'inicio', (extract(epoch FROM d.inicio) / 60)::int,
              'fin', (extract(epoch FROM d.fin) / 60)::int, 'descanso', d.es_descanso)
              ORDER BY d.dia_iso, d.es_descanso, d.inicio)
          FROM public.disponibilidades d WHERE d.negocio_id = p_negocio AND d.profesional_id = p.id
      ), '[]'::jsonb),
      'bloqueos', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('inicio', to_char(b.inicio AT TIME ZONE n.zona_horaria, 'YYYY-MM-DD"T"HH24:MI'),
              'fin', to_char(b.fin AT TIME ZONE n.zona_horaria, 'YYYY-MM-DD"T"HH24:MI')) ORDER BY b.inicio)
          FROM public.bloqueos b WHERE b.negocio_id = p_negocio AND b.profesional_id = p.id
      ), '[]'::jsonb),
      'servicios', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('id', -s.id, 'nombre', s.nombre, 'minutos', s.minutos,
              'habilitado', coalesce(ps.habilitado, false), 'propios', ps.minutos_propios) ORDER BY s.nombre, s.id)
          FROM public.servicios s LEFT JOIN public.profesional_servicios ps
            ON ps.negocio_id = s.negocio_id AND ps.servicio_id = s.id AND ps.profesional_id = p.id
          WHERE s.negocio_id = p_negocio AND s.activo
      ), '[]'::jsonb))
    FROM public.profesionales p JOIN public.negocios n ON n.id = p.negocio_id
    WHERE p.negocio_id = p_negocio AND p.usuario_id = p_usuario;
$$;

CREATE FUNCTION public.guardar_configuracion_profesional(p_negocio bigint, p_usuario bigint, p_datos jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    perfil bigint;
    zona text;
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    SELECT p.id, n.zona_horaria INTO perfil, zona FROM public.profesionales p
    JOIN public.negocios n ON n.id = p.negocio_id
    WHERE p.negocio_id = p_negocio AND p.usuario_id = p_usuario;
    IF NOT FOUND THEN RETURN false; END IF;

    DELETE FROM public.disponibilidades WHERE negocio_id = p_negocio AND profesional_id = perfil;
    INSERT INTO public.disponibilidades (negocio_id, profesional_id, dia_iso, inicio, fin, es_descanso)
    SELECT p_negocio, perfil, j.dia, time '00:00' + make_interval(mins => j.inicio),
        CASE WHEN j.fin = 1440 THEN time '24:00' ELSE time '00:00' + make_interval(mins => j.fin) END,
        j.descanso
    FROM jsonb_to_recordset(p_datos->'jornadas') AS j(dia smallint, inicio integer, fin integer, descanso boolean);

    DELETE FROM public.bloqueos WHERE negocio_id = p_negocio AND profesional_id = perfil;
    INSERT INTO public.bloqueos (negocio_id, profesional_id, inicio, fin)
    SELECT p_negocio, perfil, b.inicio AT TIME ZONE zona, b.fin AT TIME ZONE zona
    FROM jsonb_to_recordset(p_datos->'bloqueos') AS b(inicio timestamp, fin timestamp);

    INSERT INTO public.profesional_servicios (negocio_id, profesional_id, servicio_id, habilitado, minutos_propios)
    SELECT p_negocio, perfil, s.id, x.habilitado, x.propios
    FROM jsonb_to_recordset(p_datos->'servicios') AS x(id bigint, habilitado boolean, propios int)
    JOIN public.servicios s ON s.negocio_id = p_negocio AND s.id = -x.id AND s.activo
    ON CONFLICT (negocio_id, profesional_id, servicio_id) DO UPDATE
    SET habilitado = excluded.habilitado, minutos_propios = excluded.minutos_propios;
    RETURN true;
END;
$$;

CREATE FUNCTION public.guardar_servicio(p_negocio bigint, p_usuario bigint, p_id bigint,
    p_nombre text, p_minutos integer, p_activo boolean)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    IF NOT EXISTS (SELECT FROM public.membresias
                   WHERE negocio_id = p_negocio AND usuario_id = p_usuario AND encargado) THEN
        RETURN 'sin_permiso';
    END IF;
    IF p_id = 0 THEN
        INSERT INTO public.servicios (negocio_id, nombre, minutos, activo)
            VALUES (p_negocio, p_nombre, p_minutos, p_activo);
    ELSE
        UPDATE public.servicios SET nombre = p_nombre, minutos = p_minutos, activo = p_activo
            WHERE negocio_id = p_negocio AND id = p_id;
        IF NOT FOUND THEN RETURN 'no_existe'; END IF;
    END IF;
    RETURN 'ok';
END;
$$;

REVOKE ALL ON FUNCTION public.horario_reservable(bigint,bigint,bigint,date,integer),
    public.configuracion_profesional(bigint,bigint), public.guardar_configuracion_profesional(bigint,bigint,jsonb),
    public.guardar_servicio(bigint,bigint,bigint,text,integer,boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.horario_reservable(bigint,bigint,bigint,date,integer),
    public.configuracion_profesional(bigint,bigint), public.guardar_configuracion_profesional(bigint,bigint,jsonb),
    public.guardar_servicio(bigint,bigint,bigint,text,integer,boolean) TO turnos_app;

COMMIT;
