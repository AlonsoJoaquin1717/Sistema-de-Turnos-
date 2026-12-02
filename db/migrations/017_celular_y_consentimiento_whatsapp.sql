BEGIN;

ALTER TABLE public.usuarios ADD COLUMN celular text
    CHECK (celular ~ '^\+[1-9][0-9]{7,14}$');
ALTER TABLE public.turnos ADD COLUMN acepta_whatsapp boolean NOT NULL DEFAULT false;

GRANT SELECT (celular), INSERT (celular) ON public.usuarios TO turnos_app;
GRANT INSERT (acepta_whatsapp) ON public.turnos TO turnos_app;

COMMIT;
