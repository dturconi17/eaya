
BEGIN;

-- ==========================================
-- 1. CONFIGURACION DE PROVEEDOR
-- ==========================================

ALTER TABLE public.productos
ADD COLUMN proveedor_integracion text;

-- ==========================================
-- 2. PROVEEDORES ADMITIDOS
-- ==========================================

ALTER TABLE public.productos
ADD CONSTRAINT productos_proveedor_integracion_check
CHECK (
    proveedor_integracion IS NULL
    OR proveedor_integracion IN ('cash')
);

-- ==========================================
-- 3. PROTECCION TEMPORAL
-- ==========================================

-- Hasta completar el desarrollo comercial,
-- los productos CASH deben permanecer inactivos.

ALTER TABLE public.productos
ADD CONSTRAINT productos_cash_activacion_temporal_check
CHECK (
    proveedor_integracion IS DISTINCT FROM 'cash'
    OR activo IS FALSE
);

-- ==========================================
-- 4. DOCUMENTACION
-- ==========================================

COMMENT ON COLUMN public.productos.proveedor_integracion
IS 'Proveedor externo responsable del flujo comercial del producto. NULL indica comercializacion tradicional de EAYA.';

COMMENT ON CONSTRAINT productos_cash_activacion_temporal_check
ON public.productos
IS 'Proteccion temporal hasta completar el desarrollo y QA de la integracion CASH.';

COMMIT;
