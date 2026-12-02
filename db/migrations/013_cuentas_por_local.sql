BEGIN;

ALTER TABLE public.usuarios ADD COLUMN local_registro bigint REFERENCES public.negocios;

-- Solo se atribuyen a otro local las cuentas con un único local asociado
-- por membresías o reservas. Las demás conservan el primer local.
WITH relaciones AS (
    SELECT usuario_id AS usuario, negocio_id AS negocio FROM public.membresias
    UNION
    SELECT cliente_id, negocio_id FROM public.turnos
), locales_unicos AS (
    SELECT usuario, min(negocio) AS negocio FROM relaciones GROUP BY usuario HAVING count(*) = 1
)
UPDATE public.usuarios u SET local_registro = locales_unicos.negocio
FROM locales_unicos WHERE locales_unicos.usuario = u.id;

UPDATE public.usuarios SET local_registro = -1 WHERE local_registro IS NULL;
ALTER TABLE public.usuarios ALTER COLUMN local_registro SET NOT NULL;
DROP INDEX public.usuarios_email_normalizado;
CREATE UNIQUE INDEX usuarios_email_por_local ON public.usuarios (local_registro, lower(email));

GRANT SELECT (local_registro), INSERT (local_registro) ON public.usuarios TO turnos_app;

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
        RETURN 'ya_habilitado';
    END IF;
    RETURN 'habilitado';
END;
$$;

COMMIT;
