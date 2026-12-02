BEGIN;

GRANT SELECT (id, email, nombre, password_hash), INSERT (email, nombre, password_hash)
    ON TABLE public.usuarios TO turnos_app;

COMMIT;
