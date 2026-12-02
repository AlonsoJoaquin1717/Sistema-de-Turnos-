BEGIN;

CREATE OR REPLACE FUNCTION public.habilitar_profesional(
    p_negocio bigint, p_encargado bigint, p_email text
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    destinatario bigint;
BEGIN
    PERFORM 1 FROM public.membresias
    WHERE negocio_id = p_negocio AND usuario_id = p_encargado AND encargado
    FOR SHARE;
    IF NOT FOUND THEN
        RETURN 'sin_permiso';
    END IF;

    SELECT id INTO destinatario FROM public.usuarios
    WHERE id > 0 AND lower(email) = lower(p_email);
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
        RETURN 'ya_habilitado';
    END IF;
    RETURN 'habilitado';
END;
$$;

REVOKE ALL ON FUNCTION public.habilitar_profesional(bigint, bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.habilitar_profesional(bigint, bigint, text) TO turnos_app;
REVOKE EXECUTE ON FUNCTION public.crear_invitacion_profesional(bigint, bigint, text, text) FROM turnos_app;
REVOKE EXECUTE ON FUNCTION public.aceptar_invitacion_profesional(bigint, bigint, text) FROM turnos_app;

COMMIT;
