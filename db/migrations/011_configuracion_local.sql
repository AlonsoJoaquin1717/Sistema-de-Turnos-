BEGIN;

ALTER TABLE public.profesionales ADD COLUMN horario_propio boolean NOT NULL DEFAULT false;
GRANT SELECT (nombre) ON public.negocios TO turnos_app;

CREATE TABLE public.horarios_local (
    negocio_id bigint REFERENCES public.negocios,
    dia_iso smallint CHECK (dia_iso BETWEEN 1 AND 7),
    inicio time NOT NULL,
    fin time NOT NULL CHECK (inicio < fin),
    es_descanso boolean,
    PRIMARY KEY (negocio_id, dia_iso, es_descanso)
);

CREATE TABLE public.cierres_local (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    negocio_id bigint NOT NULL REFERENCES public.negocios,
    inicio timestamptz NOT NULL,
    fin timestamptz NOT NULL CHECK (inicio < fin)
);

INSERT INTO public.horarios_local (negocio_id, dia_iso, inicio, fin, es_descanso)
SELECT n.id, dia, h.inicio, h.fin, h.descanso FROM public.negocios n
CROSS JOIN generate_series(1, 7) AS dia
CROSS JOIN (VALUES (time '09:00', time '17:00', false),
                   (time '12:00', time '13:00', true)) AS h(inicio, fin, descanso)
WHERE n.id = -1;

-- Las agendas iguales al horario inicial pasan a usar el horario del local.
-- Las agendas modificadas, incluidos los perfiles sin jornada, conservan sus reglas.
UPDATE public.profesionales p SET horario_propio = true
WHERE EXISTS (
    SELECT dia_iso, inicio, fin, es_descanso FROM public.disponibilidades
    WHERE negocio_id = p.negocio_id AND profesional_id = p.id
    EXCEPT
    SELECT dia_iso, inicio, fin, es_descanso FROM public.horarios_local WHERE negocio_id = p.negocio_id
) OR EXISTS (
    SELECT dia_iso, inicio, fin, es_descanso FROM public.horarios_local WHERE negocio_id = p.negocio_id
    EXCEPT
    SELECT dia_iso, inicio, fin, es_descanso FROM public.disponibilidades
    WHERE negocio_id = p.negocio_id AND profesional_id = p.id
);

CREATE FUNCTION public.horario_profesional_aplicable(p_negocio bigint, p_profesional bigint)
RETURNS TABLE (dia_iso smallint, inicio time, fin time, es_descanso boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT d.dia_iso, d.inicio, d.fin, d.es_descanso FROM public.disponibilidades d
    JOIN public.profesionales p ON p.negocio_id = d.negocio_id AND p.id = d.profesional_id
    WHERE d.negocio_id = p_negocio AND p.id = p_profesional AND p.horario_propio
    UNION ALL
    SELECT h.dia_iso, h.inicio, h.fin, h.es_descanso FROM public.horarios_local h
    JOIN public.profesionales p ON p.negocio_id = h.negocio_id
    WHERE h.negocio_id = p_negocio AND p.id = p_profesional AND NOT p.horario_propio;
$$;

CREATE OR REPLACE FUNCTION public.horario_reservable(p_negocio bigint, p_profesional bigint, p_servicio bigint,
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
    ), agenda_dia AS MATERIALIZED (
        SELECT dia_iso, inicio, fin, es_descanso FROM public.horario_profesional_aplicable(p_negocio, p_profesional)
    ), intervalo AS (
        SELECT h.*, tstzrange(h.inicio AT TIME ZONE h.zona_horaria, h.fin AT TIME ZONE h.zona_horaria, '[)') AS rango
        FROM horario h
        WHERE h.inicio AT TIME ZONE h.zona_horaria > statement_timestamp()
          AND h.fin <= p_fecha + interval '1 day'
    )
    SELECT i.rango FROM intervalo i
    WHERE EXISTS (
        SELECT FROM agenda_dia d
        WHERE d.dia_iso = extract(isodow FROM p_fecha) AND NOT d.es_descanso
          AND p_fecha + d.inicio <= i.inicio AND i.fin <= p_fecha + d.fin
    ) AND NOT EXISTS (
        SELECT FROM agenda_dia d
        WHERE d.dia_iso = extract(isodow FROM p_fecha) AND d.es_descanso
          AND p_fecha + d.inicio < i.fin AND i.inicio < p_fecha + d.fin
    ) AND NOT EXISTS (
        SELECT FROM public.cierres_local c
        WHERE c.negocio_id = p_negocio AND tstzrange(c.inicio, c.fin, '[)') && i.rango
    ) AND NOT EXISTS (
        SELECT FROM public.bloqueos b
        WHERE b.negocio_id = p_negocio AND b.profesional_id = p_profesional
          AND tstzrange(b.inicio, b.fin, '[)') && i.rango
    );
$$;

CREATE FUNCTION public.configuracion_local(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT jsonb_build_object(
        'nombre', n.nombre,
        'jornadas', coalesce((
            SELECT jsonb_agg(jsonb_build_object('dia', h.dia_iso, 'inicio', (extract(epoch FROM h.inicio) / 60)::int,
                'fin', (extract(epoch FROM h.fin) / 60)::int, 'descanso', h.es_descanso)
                ORDER BY h.dia_iso, h.es_descanso)
            FROM public.horarios_local h WHERE h.negocio_id = n.id
        ), '[]'::jsonb),
        'bloqueos', coalesce((
            SELECT jsonb_agg(jsonb_build_object('inicio', to_char(c.inicio AT TIME ZONE n.zona_horaria, 'YYYY-MM-DD"T"HH24:MI'),
                'fin', to_char(c.fin AT TIME ZONE n.zona_horaria, 'YYYY-MM-DD"T"HH24:MI')) ORDER BY c.inicio)
            FROM public.cierres_local c WHERE c.negocio_id = n.id
        ), '[]'::jsonb))
    FROM public.negocios n
    JOIN public.membresias m ON m.negocio_id = n.id
    WHERE n.id = p_negocio AND m.usuario_id = p_usuario AND m.encargado;
$$;

CREATE FUNCTION public.guardar_configuracion_local(p_negocio bigint, p_usuario bigint, p_datos jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    zona text;
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    SELECT n.zona_horaria INTO zona FROM public.negocios n
    JOIN public.membresias m ON m.negocio_id = n.id
    WHERE n.id = p_negocio AND m.usuario_id = p_usuario AND m.encargado
    FOR SHARE OF m;
    IF NOT FOUND THEN RETURN false; END IF;

    UPDATE public.negocios SET nombre = p_datos->>'nombre' WHERE id = p_negocio;
    DELETE FROM public.horarios_local WHERE negocio_id = p_negocio;
    INSERT INTO public.horarios_local (negocio_id, dia_iso, inicio, fin, es_descanso)
    SELECT p_negocio, j.dia, time '00:00' + make_interval(mins => j.inicio),
        CASE WHEN j.fin = 1440 THEN time '24:00' ELSE time '00:00' + make_interval(mins => j.fin) END,
        j.descanso
    FROM jsonb_to_recordset(p_datos->'jornadas') AS j(dia smallint, inicio integer, fin integer, descanso boolean);

    DELETE FROM public.cierres_local WHERE negocio_id = p_negocio;
    INSERT INTO public.cierres_local (negocio_id, inicio, fin)
    SELECT p_negocio, b.inicio AT TIME ZONE zona, b.fin AT TIME ZONE zona
    FROM jsonb_to_recordset(p_datos->'bloqueos') AS b(inicio timestamp, fin timestamp);
    RETURN true;
END;
$$;

ALTER FUNCTION public.configuracion_profesional(bigint,bigint) RENAME TO configuracion_profesional_detalle;
ALTER FUNCTION public.guardar_configuracion_profesional(bigint,bigint,jsonb) RENAME TO guardar_configuracion_profesional_detalle;

CREATE FUNCTION public.configuracion_profesional(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT public.configuracion_profesional_detalle(p_negocio, p_usuario) ||
        jsonb_build_object('horario_propio', p.horario_propio)
    FROM public.profesionales p WHERE p.negocio_id = p_negocio AND p.usuario_id = p_usuario;
$$;

CREATE FUNCTION public.guardar_configuracion_profesional(p_negocio bigint, p_usuario bigint, p_datos jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF NOT public.guardar_configuracion_profesional_detalle(p_negocio, p_usuario, p_datos) THEN
        RETURN false;
    END IF;
    UPDATE public.profesionales SET horario_propio = coalesce((p_datos->>'horario_propio')::boolean, true)
        WHERE negocio_id = p_negocio AND usuario_id = p_usuario;
    RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.horario_profesional_aplicable(bigint,bigint),
    public.configuracion_local(bigint,bigint), public.guardar_configuracion_local(bigint,bigint,jsonb),
    public.configuracion_profesional(bigint,bigint), public.guardar_configuracion_profesional(bigint,bigint,jsonb)
    FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.configuracion_profesional_detalle(bigint,bigint),
    public.guardar_configuracion_profesional_detalle(bigint,bigint,jsonb) FROM turnos_app;
GRANT EXECUTE ON FUNCTION public.configuracion_local(bigint,bigint), public.guardar_configuracion_local(bigint,bigint,jsonb),
    public.configuracion_profesional(bigint,bigint), public.guardar_configuracion_profesional(bigint,bigint,jsonb)
    TO turnos_app;

COMMIT;
