BEGIN;

GRANT SELECT (id) ON public.profesionales TO turnos_app;
GRANT SELECT (negocio_id, profesional_id, servicio_id, minutos_propios)
    ON public.profesional_servicios TO turnos_app;

-- Activar los servicios de la demo para quienes ya aceptaron una invitación.
INSERT INTO public.profesional_servicios (negocio_id, profesional_id, servicio_id)
SELECT profesional.negocio_id, profesional.id, servicio.id
FROM public.profesionales AS profesional
JOIN public.servicios AS servicio ON servicio.negocio_id = profesional.negocio_id
WHERE profesional.negocio_id = -1 AND profesional.id > 0 AND servicio.id IN (-1, -2)
ON CONFLICT DO NOTHING;

CREATE FUNCTION public.activar_servicios_demo() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    INSERT INTO public.profesional_servicios (negocio_id, profesional_id, servicio_id)
    SELECT NEW.negocio_id, NEW.id, servicio.id
    FROM public.servicios AS servicio
    WHERE servicio.negocio_id = NEW.negocio_id AND servicio.id IN (-1, -2)
    ON CONFLICT DO NOTHING;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.activar_servicios_demo() FROM PUBLIC;
CREATE TRIGGER activar_servicios_demo
AFTER INSERT ON public.profesionales
FOR EACH ROW WHEN (NEW.negocio_id = -1 AND NEW.id > 0)
EXECUTE FUNCTION public.activar_servicios_demo();

COMMIT;
