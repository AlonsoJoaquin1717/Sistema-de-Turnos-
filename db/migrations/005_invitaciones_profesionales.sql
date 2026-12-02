BEGIN;

CREATE TABLE IF NOT EXISTS public.invitaciones_profesionales (
    codigo_hash text PRIMARY KEY CHECK (codigo_hash ~ '^[0-9a-f]{64}$'),
    negocio_id bigint NOT NULL REFERENCES public.negocios,
    email text NOT NULL,
    invitado_por bigint NOT NULL,
    vence_en timestamptz NOT NULL DEFAULT (CURRENT_TIMESTAMP + interval '48 hours'),
    aceptado_por bigint REFERENCES public.usuarios,
    aceptado_en timestamptz,
    FOREIGN KEY (negocio_id, invitado_por) REFERENCES public.membresias,
    CHECK ((aceptado_por IS NULL) = (aceptado_en IS NULL))
);

CREATE OR REPLACE FUNCTION public.crear_invitacion_profesional(
    p_negocio bigint, p_encargado bigint, p_email text, p_hash text
) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    WITH creada AS (
        INSERT INTO public.invitaciones_profesionales (codigo_hash, negocio_id, email, invitado_por)
        SELECT p_hash, p_negocio, lower(p_email), p_encargado
        WHERE EXISTS (
            SELECT FROM public.membresias
            WHERE negocio_id = p_negocio AND usuario_id = p_encargado AND encargado
        )
        RETURNING codigo_hash
    )
    SELECT EXISTS (SELECT FROM creada);
$$;

CREATE OR REPLACE FUNCTION public.aceptar_invitacion_profesional(p_negocio bigint, p_usuario bigint, p_hash text)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    UPDATE public.invitaciones_profesionales AS invitacion
    SET aceptado_por = p_usuario, aceptado_en = CURRENT_TIMESTAMP
    FROM public.usuarios AS usuario
    WHERE invitacion.codigo_hash = p_hash AND invitacion.negocio_id = p_negocio
        AND invitacion.aceptado_en IS NULL AND invitacion.vence_en > CURRENT_TIMESTAMP
        AND usuario.id = p_usuario AND lower(usuario.email) = invitacion.email;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    INSERT INTO public.membresias (negocio_id, usuario_id)
    VALUES (p_negocio, p_usuario)
    ON CONFLICT (negocio_id, usuario_id) DO NOTHING;

    INSERT INTO public.profesionales (negocio_id, usuario_id)
    VALUES (p_negocio, p_usuario)
    ON CONFLICT (negocio_id, usuario_id) DO NOTHING;
    RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.crear_invitacion_profesional(bigint, bigint, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.aceptar_invitacion_profesional(bigint, bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.crear_invitacion_profesional(bigint, bigint, text, text) TO turnos_app;
GRANT EXECUTE ON FUNCTION public.aceptar_invitacion_profesional(bigint, bigint, text) TO turnos_app;
GRANT SELECT (negocio_id, usuario_id, encargado) ON public.membresias TO turnos_app;
GRANT SELECT (negocio_id, usuario_id) ON public.profesionales TO turnos_app;

COMMIT;
