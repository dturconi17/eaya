
BEGIN;

-- ==========================================
-- 1. VERIFICAR MIGRACION APLICADA
-- ==========================================

DO $$
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'productos'
          AND column_name = 'proveedor_integracion'
          AND data_type = 'text'
          AND is_nullable = 'YES'
    ) THEN
        RAISE EXCEPTION
            'La migracion CASH 01A no esta aplicada correctamente';
    END IF;

    IF (
        SELECT count(*)
        FROM pg_constraint
        WHERE conrelid = 'public.productos'::regclass
          AND convalidated = true
          AND conname IN (
              'productos_proveedor_integracion_check',
              'productos_cash_activacion_temporal_check'
          )
    ) <> 2 THEN
        RAISE EXCEPTION
            'Las restricciones CASH 01A no estan correctamente aplicadas';
    END IF;

    RAISE NOTICE
        'PRECHECK OK: migracion CASH 01A aplicada';

END;
$$;
-- ==========================================
-- 2. PRUEBAS FUNCIONALES
-- ==========================================

DO $$
DECLARE
    v_producto_id uuid;
    v_cantidad integer;
    v_constraint text;
BEGIN

    -- SQL-01: productos existentes

    SELECT count(*)
    INTO v_cantidad
    FROM public.productos
    WHERE proveedor_integracion IS NOT NULL;

    IF v_cantidad <> 0 THEN
        RAISE EXCEPTION
            'SQL-01 FALLIDO: existen proveedores asignados';
    END IF;

    RAISE NOTICE
        'SQL-01 OK: productos existentes conservan NULL';

    -- Seleccionar producto existente

    SELECT id
    INTO v_producto_id
    FROM public.productos
    WHERE activo = true
    ORDER BY id
    LIMIT 1;

    IF v_producto_id IS NULL THEN
        RAISE EXCEPTION
            'QA interrumpido: no hay productos activos';
    END IF;

    -- SQL-02: producto tradicional activo

    UPDATE public.productos
    SET proveedor_integracion = NULL,
        activo = true
    WHERE id = v_producto_id;

    RAISE NOTICE
        'SQL-02 OK: producto tradicional activo permitido';

    -- SQL-03: CASH inactivo

    UPDATE public.productos
    SET proveedor_integracion = 'cash',
        activo = false
    WHERE id = v_producto_id;

    RAISE NOTICE
        'SQL-03 OK: producto CASH inactivo permitido';

    -- SQL-04: CASH activo debe bloquearse

    BEGIN

        UPDATE public.productos
        SET activo = true
        WHERE id = v_producto_id;

        RAISE EXCEPTION
            'SQL-04 FALLIDO: CASH activo fue permitido';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'productos_cash_activacion_temporal_check'
            THEN
                RAISE;
            END IF;

            RAISE NOTICE
                'SQL-04 OK: activacion CASH bloqueada';

    END;

    -- SQL-05: proveedor desconocido

    BEGIN

        UPDATE public.productos
        SET proveedor_integracion = 'desconocido'
        WHERE id = v_producto_id;

        RAISE EXCEPTION
            'SQL-05 FALLIDO: proveedor desconocido permitido';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'productos_proveedor_integracion_check'
            THEN
                RAISE;
            END IF;

            RAISE NOTICE
                'SQL-05 OK: proveedor desconocido bloqueado';

    END;

    -- SQL-06: regresar a producto tradicional

    UPDATE public.productos
    SET proveedor_integracion = NULL,
        activo = true
    WHERE id = v_producto_id;

    RAISE NOTICE
        'SQL-06 OK: regreso a proveedor NULL permitido';

    RAISE NOTICE
        'RESULTADO FINAL: 6 DE 6 PRUEBAS APROBADAS';

END;
$$;

-- ==========================================
-- 3. REVERTIR TODOS LOS CAMBIOS
-- ==========================================

ROLLBACK;
