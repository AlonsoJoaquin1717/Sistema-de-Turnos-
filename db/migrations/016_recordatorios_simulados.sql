BEGIN;

ALTER TABLE public.negocios
    ADD COLUMN recordatorios_activos boolean NOT NULL DEFAULT false,
    ADD COLUMN recordatorio_minutos integer NOT NULL DEFAULT 1440 CHECK (recordatorio_minutos BETWEEN 1 AND 10080);
ALTER TABLE public.turnos ADD COLUMN acepta_recordatorio boolean NOT NULL DEFAULT false;
GRANT SELECT (recordatorios_activos) ON public.negocios TO turnos_app;
GRANT INSERT (acepta_recordatorio) ON public.turnos TO turnos_app;

CREATE TABLE public.recordatorios_turno (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    turno_id bigint NOT NULL REFERENCES public.turnos,
    inicio_turno timestamptz NOT NULL,
    programado_en timestamptz NOT NULL,
    enviado_en timestamptz,
    UNIQUE (turno_id, inicio_turno)
);
CREATE INDEX recordatorios_pendientes ON public.recordatorios_turno (programado_en, id)
    WHERE enviado_en IS NULL;

CREATE FUNCTION public.sincronizar_recordatorio(p_turno bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    inicio_actual timestamptz;
    anticipacion integer;
BEGIN
    SELECT t.inicio, n.recordatorio_minutos INTO inicio_actual, anticipacion
    FROM public.turnos t JOIN public.negocios n ON n.id = t.negocio_id
    WHERE t.id = p_turno AND t.cancelado_en IS NULL AND t.acepta_recordatorio
        AND n.recordatorios_activos AND t.inicio > CURRENT_TIMESTAMP;

    DELETE FROM public.recordatorios_turno
    WHERE turno_id = p_turno AND enviado_en IS NULL
        AND inicio_turno IS DISTINCT FROM inicio_actual;

    IF inicio_actual IS NOT NULL THEN
        INSERT INTO public.recordatorios_turno (turno_id, inicio_turno, programado_en)
        VALUES (p_turno, inicio_actual, inicio_actual - make_interval(mins => anticipacion))
        ON CONFLICT (turno_id, inicio_turno) DO UPDATE SET programado_en = EXCLUDED.programado_en
        WHERE public.recordatorios_turno.enviado_en IS NULL;
    END IF;
END;
$$;

CREATE FUNCTION public.actualizar_recordatorio_turno() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    PERFORM public.sincronizar_recordatorio(NEW.id);
    RETURN NEW;
END;
$$;

CREATE TRIGGER actualizar_recordatorio_turno
AFTER INSERT OR UPDATE OF inicio, cancelado_en, acepta_recordatorio ON public.turnos
FOR EACH ROW EXECUTE FUNCTION public.actualizar_recordatorio_turno();

CREATE FUNCTION public.configuracion_recordatorios(p_negocio bigint, p_usuario bigint)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT jsonb_build_object(
        'activo', n.recordatorios_activos, 'minutos', n.recordatorio_minutos,
        'pendientes', (SELECT count(*) FROM public.recordatorios_turno r
            JOIN public.turnos t ON t.id = r.turno_id WHERE t.negocio_id = n.id
                AND r.enviado_en IS NULL AND r.inicio_turno > CURRENT_TIMESTAMP),
        'simulados', (SELECT count(*) FROM public.recordatorios_turno r
            JOIN public.turnos t ON t.id = r.turno_id WHERE t.negocio_id = n.id AND r.enviado_en IS NOT NULL)
    )
    FROM public.negocios n JOIN public.membresias m ON m.negocio_id = n.id
    WHERE n.id = p_negocio AND m.usuario_id = p_usuario AND m.encargado;
$$;

CREATE FUNCTION public.guardar_recordatorios(p_negocio bigint, p_usuario bigint, p_activo boolean, p_minutos integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(p_negocio);
    PERFORM 1 FROM public.membresias
    WHERE negocio_id = p_negocio AND usuario_id = p_usuario AND encargado FOR SHARE;
    IF NOT FOUND THEN RETURN false; END IF;
    UPDATE public.negocios SET recordatorios_activos = p_activo, recordatorio_minutos = p_minutos
        WHERE id = p_negocio;

    IF p_activo THEN
        PERFORM public.sincronizar_recordatorio(t.id)
        FROM public.turnos t WHERE t.negocio_id = p_negocio AND t.acepta_recordatorio
            AND t.cancelado_en IS NULL AND t.inicio > CURRENT_TIMESTAMP ORDER BY t.id;
    ELSE
        DELETE FROM public.recordatorios_turno r USING public.turnos t
        WHERE t.id = r.turno_id AND t.negocio_id = p_negocio AND r.enviado_en IS NULL;
    END IF;
    RETURN true;
END;
$$;

CREATE FUNCTION public.tomar_recordatorio_vencido()
RETURNS TABLE(recordatorio_id bigint, turno_id bigint)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT r.id, t.id
    FROM public.recordatorios_turno r
    JOIN public.turnos t ON t.id = r.turno_id
    JOIN public.negocios n ON n.id = t.negocio_id
    WHERE r.enviado_en IS NULL AND r.programado_en <= statement_timestamp()
        AND r.inicio_turno > statement_timestamp() AND r.inicio_turno = t.inicio
        AND t.cancelado_en IS NULL AND t.acepta_recordatorio AND n.recordatorios_activos
    ORDER BY r.programado_en, r.id LIMIT 1 FOR UPDATE OF t, r SKIP LOCKED;
$$;

CREATE FUNCTION public.confirmar_recordatorio_simulado(p_recordatorio bigint)
RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    WITH enviado AS (
        UPDATE public.recordatorios_turno r SET enviado_en = clock_timestamp()
        WHERE r.id = p_recordatorio AND r.enviado_en IS NULL
            AND r.programado_en <= statement_timestamp() AND r.inicio_turno > statement_timestamp()
        RETURNING r.id
    )
    SELECT EXISTS (SELECT FROM enviado);
$$;

REVOKE ALL ON FUNCTION public.sincronizar_recordatorio(bigint), public.actualizar_recordatorio_turno(),
    public.configuracion_recordatorios(bigint,bigint), public.guardar_recordatorios(bigint,bigint,boolean,integer),
    public.tomar_recordatorio_vencido(), public.confirmar_recordatorio_simulado(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.configuracion_recordatorios(bigint,bigint),
    public.guardar_recordatorios(bigint,bigint,boolean,integer),
    public.tomar_recordatorio_vencido(), public.confirmar_recordatorio_simulado(bigint) TO turnos_app;

COMMIT;
