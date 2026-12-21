
BEGIN;

-- =====================================================
-- EAYA - Protección temporal del cierre crediticio
-- Equifax / Veraz - Etapa Sandbox
-- =====================================================

CREATE OR REPLACE FUNCTION
    public.validar_credito_al_completar_lead_producto()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_requiere_validacion_crediticia boolean;
BEGIN

    -- 1. Solo controlar operaciones completadas.

    IF NEW.estado IS DISTINCT FROM 'completado' THEN
        RETURN NEW;
    END IF;

    -- 2. Consultar la configuración real del producto.

    SELECT p.requiere_validacion_crediticia
    INTO v_requiere_validacion_crediticia
    FROM public.productos p
    WHERE p.id = NEW.producto_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'El producto asociado a la operación no existe.'
            USING ERRCODE = 'P0001';
    END IF;

    -- 3. Los productos sin requisito crediticio
    -- mantienen su funcionamiento habitual.

    IF v_requiere_validacion_crediticia IS NOT TRUE THEN
        RETURN NEW;
    END IF;

    -- 4. Durante Sandbox no se autoriza ninguna
    -- contratación que requiera validación crediticia.
    --
    -- Una consulta completada en Sandbox no representa
    -- una aprobación crediticia real.

    RAISE EXCEPTION
        'No se puede completar la operación: el producto requiere validación crediticia y Equifax aún no está habilitado para contrataciones reales.'
        USING ERRCODE = 'P0001';

END;
$function$;

-- Impedir la ejecución directa de la función
-- desde los roles utilizados por el navegador.

REVOKE ALL ON FUNCTION
    public.validar_credito_al_completar_lead_producto()
FROM PUBLIC, anon, authenticated;

-- Crear un trigger independiente del existente de VU.

CREATE TRIGGER trg_validar_credito_lead_producto
BEFORE INSERT OR UPDATE OF estado, producto_id, cliente_id
ON public.lead_producto
FOR EACH ROW
EXECUTE FUNCTION
    public.validar_credito_al_completar_lead_producto();

COMMENT ON FUNCTION
    public.validar_credito_al_completar_lead_producto()
IS
    'Bloquea el cierre de operaciones que requieren validación crediticia durante la integración Equifax Sandbox.';

COMMENT ON TRIGGER
    trg_validar_credito_lead_producto
ON public.lead_producto
IS
    'Protección temporal e independiente de la validación de identidad VU.';

COMMIT;
