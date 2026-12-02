BEGIN;

ALTER TABLE public.profesionales ADD COLUMN activo boolean NOT NULL DEFAULT true;
GRANT SELECT (activo) ON public.profesionales TO turnos_app;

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
        JOIN public.profesionales p ON p.negocio_id = n.id AND p.id = ps.profesional_id AND p.activo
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

CREATE OR REPLACE FUNCTION public.habilitar_profesional(
    p_negocio bigint, p_encargado bigint, p_email text
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    destinatario bigint;
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    PERFORM 1 FROM public.membresias
    WHERE negocio_id = p_negocio AND usuario_id = p_encargado AND encargado
    FOR SHARE;
    IF NOT FOUND THEN
        RETURN 'sin_permiso';
    END IF;

    SELECT id INTO destinatario FROM public.usuarios
    WHERE id > 0 AND local_registro = p_negocio AND lower(email) = lower(p_email);
    IF NOT FOUND THEN
        RETURN 'sin_cuenta';
    END IF;

    INSERT INTO public.membresias (negocio_id, usuario_id)
    VALUES (p_negocio, destinatario)
    ON CONFLICT (negocio_id, usuario_id) DO NOTHING;

    INSERT INTO public.profesionales (negocio_id, usuario_id)
    VALUES (p_negocio, destinatario)
    ON CONFLICT (negocio_id, usuario_id) DO NOTHING;
    IF NOT FOUND THEN
        UPDATE public.profesionales SET activo = true
        WHERE negocio_id = p_negocio AND usuario_id = destinatario AND NOT activo;
        IF NOT FOUND THEN RETURN 'ya_habilitado'; END IF;
    END IF;
    RETURN 'habilitado';
END;
$$;

CREATE OR REPLACE FUNCTION public.configuracion_profesional(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT public.configuracion_profesional_detalle(p_negocio, p_usuario) ||
        jsonb_build_object('horario_propio', p.horario_propio)
    FROM public.profesionales p WHERE p.negocio_id = p_negocio AND p.usuario_id = p_usuario AND p.activo;
$$;

CREATE OR REPLACE FUNCTION public.guardar_configuracion_profesional(p_negocio bigint, p_usuario bigint, p_datos jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    IF NOT EXISTS (SELECT FROM public.profesionales WHERE negocio_id = p_negocio
        AND usuario_id = p_usuario AND activo) THEN
        RETURN false;
    END IF;
    IF NOT public.guardar_configuracion_profesional_detalle(p_negocio, p_usuario, p_datos) THEN
        RETURN false;
    END IF;
    UPDATE public.profesionales SET horario_propio = coalesce((p_datos->>'horario_propio')::boolean, true)
        WHERE negocio_id = p_negocio AND usuario_id = p_usuario;
    RETURN true;
END;
$$;

CREATE FUNCTION public.dar_baja_profesional(p_negocio bigint, p_encargado bigint, p_profesional bigint)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    PERFORM 1 FROM public.membresias
    WHERE negocio_id = p_negocio AND usuario_id = p_encargado AND encargado
    FOR SHARE;
    IF NOT FOUND THEN RETURN 'sin_permiso'; END IF;

    UPDATE public.profesionales SET activo = false
    WHERE negocio_id = p_negocio AND id = p_profesional AND id > 0 AND activo;
    IF FOUND THEN RETURN 'ok'; END IF;
    IF EXISTS (SELECT FROM public.profesionales
               WHERE negocio_id = p_negocio AND id = p_profesional AND id > 0) THEN
        RETURN 'ok';
    END IF;
    RETURN 'no_existe';
END;
$$;

REVOKE ALL ON FUNCTION public.dar_baja_profesional(bigint,bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dar_baja_profesional(bigint,bigint,bigint) TO turnos_app;

COMMIT;
