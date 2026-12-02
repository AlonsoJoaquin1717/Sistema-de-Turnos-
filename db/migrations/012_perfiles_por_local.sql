BEGIN;

-- La inicialización existente asigna servicios y horarios dentro del negocio de NEW.
DROP TRIGGER activar_servicios_demo ON public.profesionales;
CREATE TRIGGER activar_servicios_demo
AFTER INSERT ON public.profesionales
FOR EACH ROW WHEN (NEW.id > 0)
EXECUTE FUNCTION public.activar_servicios_demo();

COMMIT;
