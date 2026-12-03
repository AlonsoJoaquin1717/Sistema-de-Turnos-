BEGIN;

DROP FUNCTION IF EXISTS public.reservar_envio_whatsapp(bigint,text);
DROP FUNCTION IF EXISTS public.finalizar_envio_whatsapp(bigint,text,text);
ALTER TABLE IF EXISTS public.envios_whatsapp RENAME TO envios_canal_retirado;
ALTER TABLE public.turnos ADD COLUMN acepta_email boolean NOT NULL DEFAULT false;
GRANT INSERT (acepta_email) ON public.turnos TO turnos_app;

CREATE TABLE public.envios_correo (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    turno_id bigint NOT NULL REFERENCES public.turnos,
    inicio_turno timestamptz NOT NULL,
    clave uuid NOT NULL DEFAULT gen_random_uuid(),
    reservado_en timestamptz NOT NULL DEFAULT clock_timestamp(),
    resultado text NOT NULL DEFAULT 'reservado'
        CHECK (resultado IN ('reservado', 'aceptado', 'rechazado', 'incierto')),
    id_mensaje text,
    UNIQUE (turno_id, inicio_turno)
);

CREATE FUNCTION public.reservar_envio_correo(p_negocio bigint, p_destinatario text)
RETURNS TABLE(envio_id bigint, clave uuid, destinatario text, negocio text, fecha text, hora text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    WITH candidato AS MATERIALIZED (
        SELECT t.id, t.inicio, u.email::text, n.nombre::text, t.inicio AT TIME ZONE n.zona_horaria AS inicio_local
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
    SELECT r.id, r.clave, c.email, c.nombre, to_char(c.inicio_local, 'DD/MM/YYYY'), to_char(c.inicio_local, 'HH24:MI')
    FROM reservado r JOIN candidato c ON c.id = r.turno_id;
$$;

CREATE FUNCTION public.finalizar_envio_correo(p_envio bigint, p_resultado text, p_mensaje text)
RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    WITH guardado AS (
        UPDATE public.envios_correo SET resultado = p_resultado, id_mensaje = p_mensaje
        WHERE id = p_envio AND resultado = 'reservado'
            AND p_resultado IN ('aceptado', 'rechazado', 'incierto')
        RETURNING id
    )
    SELECT EXISTS (SELECT FROM guardado);
$$;

REVOKE ALL ON FUNCTION public.reservar_envio_correo(bigint,text),
    public.finalizar_envio_correo(bigint,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reservar_envio_correo(bigint,text),
    public.finalizar_envio_correo(bigint,text,text) TO turnos_app;

CREATE FUNCTION public.resumen_envios_correo(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT public.configuracion_recordatorios(p_negocio, p_usuario) || jsonb_build_object(
        'correos_aceptados', count(*) FILTER (WHERE e.resultado = 'aceptado'),
        'correos_para_revisar', count(*) FILTER (WHERE e.resultado <> 'aceptado'))
    FROM public.envios_correo e JOIN public.turnos t ON t.id = e.turno_id
    WHERE t.negocio_id = p_negocio;
$$;

REVOKE ALL ON FUNCTION public.resumen_envios_correo(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resumen_envios_correo(bigint,bigint) TO turnos_app;

COMMIT;
