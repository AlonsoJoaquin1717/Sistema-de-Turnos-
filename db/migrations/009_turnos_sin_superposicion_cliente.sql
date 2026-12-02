BEGIN;

-- No cancelar reservas existentes sin que el cliente elija cuál conservar.
LOCK TABLE public.turnos IN ACCESS EXCLUSIVE MODE;
DO $$
DECLARE
    primero bigint;
    segundo bigint;
BEGIN
    SELECT a.id, b.id INTO primero, segundo
    FROM public.turnos AS a JOIN public.turnos AS b
        ON a.cliente_id = b.cliente_id AND a.id < b.id
        AND a.inicio < b.fin AND b.inicio < a.fin
    WHERE a.cancelado_en IS NULL AND b.cancelado_en IS NULL
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'Ya existen turnos activos superpuestos para un cliente (turnos % y %).', primero, segundo
            USING HINT = 'Desde Mis turnos, cancela el que no quieras conservar y vuelve a ejecutar la migracion 009.';
    END IF;
END;
$$;

ALTER TABLE public.turnos
    ADD CONSTRAINT turnos_cliente_sin_superposicion EXCLUDE USING gist (
        cliente_id WITH =,
        tstzrange(inicio, fin, '[)') WITH &&
    ) WHERE (cancelado_en IS NULL);

COMMIT;
