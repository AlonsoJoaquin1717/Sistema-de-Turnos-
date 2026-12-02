BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE usuarios (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email text NOT NULL,
    nombre text NOT NULL,
    password_hash text NOT NULL
);

CREATE UNIQUE INDEX usuarios_email_normalizado ON usuarios (lower(email));

CREATE TABLE negocios (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre text NOT NULL,
    zona_horaria text NOT NULL
);

CREATE TABLE membresias (
    negocio_id bigint REFERENCES negocios,
    usuario_id bigint REFERENCES usuarios,
    encargado boolean NOT NULL DEFAULT false,
    PRIMARY KEY (negocio_id, usuario_id)
);

CREATE TABLE profesionales (
    id bigint GENERATED ALWAYS AS IDENTITY,
    negocio_id bigint NOT NULL,
    usuario_id bigint NOT NULL,
    PRIMARY KEY (negocio_id, id),
    UNIQUE (negocio_id, usuario_id),
    FOREIGN KEY (negocio_id, usuario_id) REFERENCES membresias
);

CREATE TABLE servicios (
    id bigint GENERATED ALWAYS AS IDENTITY,
    negocio_id bigint REFERENCES negocios,
    nombre text NOT NULL,
    minutos integer NOT NULL CHECK (minutos BETWEEN 1 AND 1440),
    PRIMARY KEY (negocio_id, id)
);

CREATE TABLE profesional_servicios (
    negocio_id bigint,
    profesional_id bigint,
    servicio_id bigint,
    minutos_propios integer CHECK (minutos_propios BETWEEN 1 AND 1440),
    PRIMARY KEY (negocio_id, profesional_id, servicio_id),
    FOREIGN KEY (negocio_id, profesional_id) REFERENCES profesionales,
    FOREIGN KEY (negocio_id, servicio_id) REFERENCES servicios
);

CREATE TABLE disponibilidades (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    negocio_id bigint NOT NULL,
    profesional_id bigint NOT NULL,
    dia_iso smallint NOT NULL CHECK (dia_iso BETWEEN 1 AND 7),
    inicio time NOT NULL,
    fin time NOT NULL,
    es_descanso boolean NOT NULL DEFAULT false,
    CHECK (inicio < fin),
    FOREIGN KEY (negocio_id, profesional_id) REFERENCES profesionales
);

CREATE TABLE bloqueos (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    negocio_id bigint NOT NULL,
    profesional_id bigint NOT NULL,
    inicio timestamptz NOT NULL,
    fin timestamptz NOT NULL,
    CHECK (inicio < fin),
    FOREIGN KEY (negocio_id, profesional_id) REFERENCES profesionales
);

CREATE TABLE turnos (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    negocio_id bigint NOT NULL,
    profesional_id bigint NOT NULL,
    servicio_id bigint NOT NULL,
    cliente_id bigint NOT NULL REFERENCES usuarios,
    inicio timestamptz NOT NULL,
    fin timestamptz NOT NULL,
    cancelado_en timestamptz,
    CHECK (inicio < fin),
    FOREIGN KEY (negocio_id, profesional_id, servicio_id) REFERENCES profesional_servicios,
    CONSTRAINT turnos_activos_sin_superposicion EXCLUDE USING gist (
        negocio_id WITH =,
        profesional_id WITH =,
        tstzrange(inicio, fin, '[)') WITH &&
    ) WHERE (cancelado_en IS NULL)
);

COMMIT;
