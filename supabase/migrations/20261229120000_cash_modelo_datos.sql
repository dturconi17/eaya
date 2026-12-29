
BEGIN;

-- =====================================================
-- CASH 01B
-- Modelo de datos de la integracion comercial CASH
-- =====================================================


-- =====================================================
-- 1. SECUENCIA DE IDENTIFICADORES
-- =====================================================

CREATE SEQUENCE public.cash_affiliate_user_id_seq
    AS bigint
    START WITH 3000000000000
    INCREMENT BY 1
    MINVALUE 3000000000000
    MAXVALUE 9007199254740991
    NO CYCLE
    CACHE 1;

REVOKE ALL PRIVILEGES
ON SEQUENCE public.cash_affiliate_user_id_seq
FROM PUBLIC, anon, authenticated, service_role;

GRANT USAGE
ON SEQUENCE public.cash_affiliate_user_id_seq
TO service_role;


-- =====================================================
-- 2. TABLA CASH_DERIVACIONES
-- =====================================================

CREATE TABLE public.cash_derivaciones (

    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    lead_producto_id uuid NOT NULL,

    affiliate_user_id bigint NOT NULL
        DEFAULT nextval(
            'public.cash_affiliate_user_id_seq'::regclass
        ),

    estado_envio text NOT NULL DEFAULT 'pendiente',

    estado_cash text,

    monto_ofertado numeric(18,2),

    monto_otorgado numeric(18,2),

    comision_informada numeric(18,2),

    moneda text,

    cantidad_cuotas integer,

    validated_at timestamptz,

    offered_at timestamptz,

    granted_at timestamptz,

    denied_at timestamptz,

    created_by uuid NOT NULL,

    created_at timestamptz NOT NULL DEFAULT now(),

    updated_at timestamptz NOT NULL DEFAULT now(),

    CONSTRAINT cash_derivaciones_operacion_fk
        FOREIGN KEY (lead_producto_id)
        REFERENCES public.lead_producto(id)
        ON DELETE RESTRICT,

    CONSTRAINT cash_derivaciones_operacion_unique
        UNIQUE (lead_producto_id),

    CONSTRAINT cash_derivaciones_affiliate_unique
        UNIQUE (affiliate_user_id),

    CONSTRAINT cash_derivaciones_id_affiliate_unique
        UNIQUE (id, affiliate_user_id),

    CONSTRAINT cash_derivaciones_affiliate_check
        CHECK (
            affiliate_user_id BETWEEN
                3000000000000 AND 9007199254740991
        ),

    CONSTRAINT cash_derivaciones_estado_envio_check
        CHECK (
            estado_envio IN (
                'pendiente',
                'en_proceso',
                'respondido',
                'error_reintentable',
                'error_definitivo'
            )
        ),

    CONSTRAINT cash_derivaciones_estado_cash_check
        CHECK (
            estado_cash IS NULL
            OR estado_cash IN (
                'ok',
                'ko',
                'validated',
                'offered',
                'granted',
                'denied'
            )
        ),

    CONSTRAINT cash_derivaciones_montos_check
        CHECK (
            (monto_ofertado IS NULL OR monto_ofertado > 0)
            AND
            (monto_otorgado IS NULL OR monto_otorgado > 0)
            AND
            (comision_informada IS NULL OR comision_informada >= 0)
        ),

    CONSTRAINT cash_derivaciones_moneda_check
        CHECK (
            moneda IS NULL OR moneda = 'ARS'
        ),

    CONSTRAINT cash_derivaciones_cuotas_check
        CHECK (
            cantidad_cuotas IS NULL OR cantidad_cuotas > 0
        )

);

ALTER SEQUENCE public.cash_affiliate_user_id_seq
OWNED BY public.cash_derivaciones.affiliate_user_id;


-- =====================================================
-- 3. TABLA CASH_INTENTOS
-- =====================================================

CREATE TABLE public.cash_intentos (

    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    derivacion_id uuid NOT NULL,

    numero_intento integer NOT NULL,

    tipo_intento text NOT NULL,

    estado text NOT NULL DEFAULT 'en_proceso',

    http_status integer,

    status_cash text,

    duracion_ms integer,

    codigo_error text,

    created_by uuid,

    created_at timestamptz NOT NULL DEFAULT now(),

    finalizado_at timestamptz,

    CONSTRAINT cash_intentos_derivacion_fk
        FOREIGN KEY (derivacion_id)
        REFERENCES public.cash_derivaciones(id)
        ON DELETE RESTRICT,

    CONSTRAINT cash_intentos_numero_unique
        UNIQUE (derivacion_id, numero_intento),

    CONSTRAINT cash_intentos_numero_check
        CHECK (numero_intento > 0),

    CONSTRAINT cash_intentos_tipo_check
        CHECK (
            tipo_intento IN (
                'inicial',
                'reintento',
                'reenvio'
            )
        ),

    CONSTRAINT cash_intentos_estado_check
        CHECK (
            estado IN (
                'en_proceso',
                'completado',
                'error_reintentable',
                'error_definitivo'
            )
        ),

    CONSTRAINT cash_intentos_http_check
        CHECK (
            http_status IS NULL
            OR http_status BETWEEN 100 AND 599
        ),

    CONSTRAINT cash_intentos_status_cash_check
        CHECK (
            status_cash IS NULL
            OR status_cash IN ('ok', 'ko')
        ),

    CONSTRAINT cash_intentos_duracion_check
        CHECK (
            duracion_ms IS NULL OR duracion_ms >= 0
        ),

    CONSTRAINT cash_intentos_finalizacion_check
        CHECK (
            (
                estado = 'en_proceso'
                AND finalizado_at IS NULL
            )
            OR
            (
                estado <> 'en_proceso'
                AND finalizado_at IS NOT NULL
            )
        ),

    CONSTRAINT cash_intentos_fechas_check
        CHECK (
            finalizado_at IS NULL
            OR finalizado_at >= created_at
        )

);


-- =====================================================
-- 4. TABLA CASH_POSTBACKS
-- =====================================================

CREATE TABLE public.cash_postbacks (

    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

    derivacion_id uuid,

    affiliate_user_id bigint NOT NULL,

    status text NOT NULL,

    amount numeric(18,2),

    commission numeric(18,2),

    currency text,

    installments integer,

    validated_at timestamptz,

    offered_at timestamptz,

    granted_at timestamptz,

    firma_valida boolean NOT NULL,

    estado_procesamiento text NOT NULL DEFAULT 'pendiente',

    received_at timestamptz NOT NULL DEFAULT now(),

    processed_at timestamptz,

    CONSTRAINT cash_postbacks_derivacion_fk
        FOREIGN KEY (derivacion_id, affiliate_user_id)
        REFERENCES public.cash_derivaciones(id, affiliate_user_id)
        ON DELETE RESTRICT,

    CONSTRAINT cash_postbacks_evento_unique
        UNIQUE (affiliate_user_id, status),

    CONSTRAINT cash_postbacks_affiliate_check
        CHECK (affiliate_user_id > 0),

    CONSTRAINT cash_postbacks_status_check
        CHECK (
            status IN (
                'validated',
                'offered',
                'granted',
                'denied',
                'test'
            )
        ),

    CONSTRAINT cash_postbacks_montos_check
        CHECK (
            (amount IS NULL OR amount >= 0)
            AND
            (commission IS NULL OR commission >= 0)
        ),

    CONSTRAINT cash_postbacks_currency_check
        CHECK (
            currency IS NULL OR currency = 'ARS'
        ),

    CONSTRAINT cash_postbacks_installments_check
        CHECK (
            installments IS NULL OR installments > 0
        ),

    CONSTRAINT cash_postbacks_firma_check
        CHECK (firma_valida IS TRUE),

    CONSTRAINT cash_postbacks_procesamiento_check
        CHECK (
            estado_procesamiento IN (
                'pendiente',
                'procesado',
                'ignorado',
                'sin_derivacion',
                'error'
            )
        ),

    CONSTRAINT cash_postbacks_procesado_check
        CHECK (
            estado_procesamiento <> 'procesado'
            OR (
                derivacion_id IS NOT NULL
                AND status <> 'test'
                AND processed_at IS NOT NULL
            )
        ),

    CONSTRAINT cash_postbacks_fechas_check
        CHECK (
            processed_at IS NULL
            OR processed_at >= received_at
        )

);


-- =====================================================
-- 5. INDICES
-- =====================================================

CREATE INDEX cash_derivaciones_estado_envio_idx
    ON public.cash_derivaciones(estado_envio);

CREATE INDEX cash_derivaciones_estado_cash_idx
    ON public.cash_derivaciones(estado_cash);

CREATE INDEX cash_derivaciones_created_at_idx
    ON public.cash_derivaciones(created_at DESC);

CREATE INDEX cash_derivaciones_created_by_idx
    ON public.cash_derivaciones(created_by);

CREATE INDEX cash_intentos_created_at_idx
    ON public.cash_intentos(created_at DESC);

CREATE INDEX cash_postbacks_derivacion_idx
    ON public.cash_postbacks(derivacion_id);

CREATE INDEX cash_postbacks_procesamiento_idx
    ON public.cash_postbacks(estado_procesamiento);

CREATE INDEX cash_postbacks_received_at_idx
    ON public.cash_postbacks(received_at DESC);


-- =====================================================
-- 6. ROW LEVEL SECURITY
-- =====================================================

ALTER TABLE public.cash_derivaciones
    ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.cash_intentos
    ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.cash_postbacks
    ENABLE ROW LEVEL SECURITY;


-- =====================================================
-- 7. REVOCAR PERMISOS HEREDADOS
-- =====================================================

REVOKE ALL PRIVILEGES
ON TABLE
    public.cash_derivaciones,
    public.cash_intentos,
    public.cash_postbacks
FROM PUBLIC, anon, authenticated, service_role;


-- =====================================================
-- 8. PERMISOS MINIMOS DEL BACKEND
-- =====================================================

GRANT SELECT, INSERT, UPDATE
ON TABLE
    public.cash_derivaciones,
    public.cash_intentos,
    public.cash_postbacks
TO service_role;


-- =====================================================
-- 9. DOCUMENTACION
-- =====================================================

COMMENT ON TABLE public.cash_derivaciones IS
    'Estado consolidado de una operacion comercial CASH.';

COMMENT ON TABLE public.cash_intentos IS
    'Auditoria de consultas, reintentos y reenvios a CASH.';

COMMENT ON TABLE public.cash_postbacks IS
    'Eventos autenticados recibidos desde CASH.';

COMMENT ON COLUMN public.cash_derivaciones.affiliate_user_id IS
    'Identificador numerico unico enviado a CASH. Se conserva durante los reintentos.';

COMMENT ON COLUMN public.cash_derivaciones.estado_envio IS
    'Estado tecnico de la comunicacion con el proveedor.';

COMMENT ON COLUMN public.cash_derivaciones.estado_cash IS
    'Estado comercial informado por CASH.';

COMMENT ON COLUMN public.cash_derivaciones.comision_informada IS
    'Comision informada por CASH, pendiente de conciliacion comercial.';

COMMENT ON COLUMN public.cash_postbacks.derivacion_id IS
    'Puede ser NULL para eventos de prueba o identificadores desconocidos.';

COMMENT ON COLUMN public.cash_postbacks.firma_valida IS
    'Solo se almacenan eventos previamente autenticados por el backend.';

COMMIT;
