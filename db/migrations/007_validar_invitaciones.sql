BEGIN;

CREATE OR REPLACE FUNCTION public.invitacion_profesional_vigente(p_negocio bigint, p_usuario bigint, p_hash text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT EXISTS (
        SELECT FROM public.invitaciones_profesionales AS invitacion
        JOIN public.usuarios AS usuario ON lower(usuario.email) = invitacion.email
        WHERE invitacion.negocio_id = p_negocio AND usuario.id = p_usuario
            AND invitacion.codigo_hash = p_hash AND invitacion.aceptado_en IS NULL
            AND invitacion.vence_en > CURRENT_TIMESTAMP
    );
$$;

REVOKE ALL ON FUNCTION public.invitacion_profesional_vigente(bigint, bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.invitacion_profesional_vigente(bigint, bigint, text) TO turnos_app;

COMMIT;
