BEGIN;

ALTER TABLE public.negocios
    ADD COLUMN correo_asunto text NOT NULL DEFAULT 'Recordatorio de turno en {local}'
        CHECK (char_length(correo_asunto) BETWEEN 1 AND 120 AND correo_asunto !~ '[\r\n]'),
    ADD COLUMN correo_cuerpo text NOT NULL DEFAULT
        E'Hola. Te recordamos que tenés un turno en {local} el {fecha} a las {hora} (hora del local).\n\n¡Te esperamos!'
        CHECK (char_length(correo_cuerpo) BETWEEN 1 AND 2000);

CREATE FUNCTION public.guardar_plantilla_recordatorios(p_negocio bigint, p_usuario bigint,
    p_activo boolean, p_minutos integer, p_asunto text, p_cuerpo text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF NOT public.guardar_recordatorios(p_negocio, p_usuario, p_activo, p_minutos) THEN
        RETURN false;
    END IF;
    IF p_asunto IS NOT NULL AND p_cuerpo IS NOT NULL THEN
        UPDATE public.negocios SET correo_asunto = p_asunto, correo_cuerpo = p_cuerpo
        WHERE id = p_negocio;
    END IF;
    RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.resumen_envios_correo(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT public.configuracion_recordatorios(p_negocio, p_usuario) || jsonb_build_object(
        'asunto', n.correo_asunto, 'cuerpo', n.correo_cuerpo,
        'correos_aceptados', (SELECT count(*) FROM public.envios_correo e
            JOIN public.turnos t ON t.id = e.turno_id
            WHERE t.negocio_id = n.id AND e.resultado = 'aceptado'),
        'correos_para_revisar', (SELECT count(*) FROM public.envios_correo e
            JOIN public.turnos t ON t.id = e.turno_id
            WHERE t.negocio_id = n.id AND e.resultado <> 'aceptado'))
    FROM public.negocios n WHERE n.id = p_negocio;
$$;

DROP FUNCTION public.reservar_envio_correo(bigint,text);
CREATE FUNCTION public.reservar_envio_correo(p_negocio bigint, p_destinatario text)
RETURNS TABLE(envio_id bigint, clave uuid, destinatario text, negocio text, fecha text, hora text, asunto text, cuerpo text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    WITH candidato AS MATERIALIZED (
        SELECT t.id, t.inicio, u.email::text, n.nombre::text, n.correo_asunto, n.correo_cuerpo, t.inicio AT TIME ZONE n.zona_horaria AS inicio_local
        FROM public.turnos t JOIN public.negocios n ON n.id = t.negocio_id
        JOIN public.usuarios u ON u.id = t.cliente_id AND u.local_registro = t.negocio_id
        WHERE t.negocio_id = p_negocio AND (p_destinatario = '' OR lower(u.email) = lower(p_destinatario))
            AND n.recordatorios_activos AND t.acepta_email AND t.cancelado_en IS NULL
            AND t.inicio > statement_timestamp()
            AND t.inicio - make_interval(mins => n.recordatorio_minutos) <= statement_timestamp()
            AND NOT EXISTS (SELECT FROM public.envios_correo e
                WHERE e.turno_id = t.id AND e.inicio_turno = t.inicio)
        ORDER BY t.inicio, t.id
        LIMIT 1 FOR UPDATE OF t SKIP LOCKED
    ), reservado AS (
        INSERT INTO public.envios_correo (turno_id, inicio_turno)
        SELECT id, inicio FROM candidato ON CONFLICT (turno_id, inicio_turno) DO NOTHING
        RETURNING id, turno_id, clave
    )
    SELECT r.id, r.clave, c.email, c.nombre, to_char(c.inicio_local, 'DD/MM/YYYY'), to_char(c.inicio_local, 'HH24:MI'), c.correo_asunto, c.correo_cuerpo
    FROM reservado r JOIN candidato c ON c.id = r.turno_id;
$$;

REVOKE ALL ON FUNCTION public.guardar_plantilla_recordatorios(bigint,bigint,boolean,integer,text,text),
    public.reservar_envio_correo(bigint,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guardar_plantilla_recordatorios(bigint,bigint,boolean,integer,text,text),
    public.reservar_envio_correo(bigint,text) TO turnos_app;

COMMIT;
