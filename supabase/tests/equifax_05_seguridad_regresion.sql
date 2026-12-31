
-- =====================================================
-- EAYA - Equifax
-- EQ-05 - Seguridad y regresion complementaria
-- Exclusivamente Eaya-Test.
-- Ejecutar dentro de BEGIN / ROLLBACK.
-- =====================================================

DO $qa$
DECLARE
    v_admin uuid :=
        '18b8bc67-c65e-42dd-ba1e-9b5084b08c2f';

    v_vendedor uuid :=
        'd119bda2-4978-4651-8b4a-2768315208dc';

    v_operacion uuid :=
        '3115633a-d01e-4861-b27c-01e7ae3f671f';

    v_operacion_completada uuid :=
        'd297d2b5-ba45-4d4d-8f6c-4ead8d7d5486';

    v_cliente uuid :=
        '0a1cfa6e-e0e9-4c4b-a3a1-d10987c321ce';

    v_producto uuid :=
        'aa708f6a-2fc0-48a0-b2a5-40564db22aae';

    v_resultado jsonb;
    v_verificacion uuid;
    v_intento uuid;
    v_sandbox uuid;
    v_antes jsonb;
    v_despues jsonb;
    v_rol text;
    v_bloqueado boolean;
    v_pruebas integer := 25;

BEGIN

    -- =================================================
    -- PRECONDICIONES
    -- =================================================

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = v_admin
          AND role = 'admin'
          AND activo IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = v_vendedor
          AND role = 'vendedor'
          AND activo IS TRUE
    ) THEN
        RAISE EXCEPTION
            'QA: Perfiles de prueba no disponibles';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.lead_producto
        WHERE id = v_operacion
          AND cliente_id = v_cliente
          AND producto_id = v_producto
          AND estado = 'pendiente_datos'
    ) THEN
        RAISE EXCEPTION
            'QA: Operacion de prueba no disponible';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.cliente_verificaciones_crediticias
        WHERE lead_producto_id = v_operacion
          AND ambiente IN ('test', 'live')
    ) THEN
        RAISE EXCEPTION
            'QA: Existen verificaciones TEST o LIVE';
    END IF;

    SELECT id
    INTO STRICT v_sandbox
    FROM public.cliente_verificaciones_crediticias
    WHERE lead_producto_id = v_operacion
      AND ambiente = 'sandbox'
      AND estado = 'completado';

    SELECT jsonb_build_object(
        'verificacion', to_jsonb(v),
        'intentos', (
            SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id)
            FROM public.equifax_solicitudes_consulta s
            WHERE s.verificacion_crediticia_id = v.id
        )
    )
    INTO v_antes
    FROM public.cliente_verificaciones_crediticias v
    WHERE v.id = v_sandbox;

    -- Contexto administrativo simulado localmente.
    -- No se genera ni utiliza un JWT real.

    PERFORM set_config(
        'request.jwt.claims',
        jsonb_build_object(
            'sub', v_admin::text,
            'role', 'authenticated'
        )::text,
        true
    );

    PERFORM set_config(
        'request.jwt.claim.sub',
        v_admin::text,
        true
    );

    PERFORM set_config(
        'request.jwt.claim.role',
        'authenticated',
        true
    );

    -- =================================================
    -- QA 26. Usuario inactivo
    -- =================================================

    BEGIN

        UPDATE public.profiles
        SET activo = false
        WHERE id = v_vendedor;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_reservar_consulta(
                v_vendedor, v_operacion, 'test'
            );
        EXCEPTION WHEN insufficient_privilege THEN
            IF SQLERRM IS DISTINCT FROM
                'Usuario comercial no autorizado'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA 26: Usuario inactivo permitido';
        END IF;

        RAISE EXCEPTION USING
            ERRCODE = 'ZQ001',
            MESSAGE = 'Revertir escenario temporal';

    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN
        NULL;
    END;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 26 - Usuario inactivo bloqueado';

    -- =================================================
    -- QA 27. Gerente no autorizado
    -- =================================================

    BEGIN

        UPDATE public.profiles
        SET role = 'gerente'
        WHERE id = v_vendedor;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_reservar_consulta(
                v_vendedor, v_operacion, 'test'
            );
        EXCEPTION WHEN insufficient_privilege THEN
            IF SQLERRM IS DISTINCT FROM
                'Usuario comercial no autorizado'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA 27: Gerente autorizado indebidamente';
        END IF;

        RAISE EXCEPTION USING
            ERRCODE = 'ZQ001',
            MESSAGE = 'Revertir escenario temporal';

    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN
        NULL;
    END;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 27 - Gerente bloqueado';

    -- =================================================
    -- QA 28. Vendedor sin permisos
    -- =================================================

    BEGIN

        -- El admin no es propietario del cliente.
        -- Simular que tiene rol vendedor.

        UPDATE public.profiles
        SET role = 'vendedor'
        WHERE id = v_admin;

        IF public.usuario_puede_gestionar_cliente(
            v_admin, v_cliente
        ) IS DISTINCT FROM FALSE THEN
            RAISE EXCEPTION
                'QA 28: Escenario sin permisos invalido';
        END IF;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_reservar_consulta(
                v_admin, v_operacion, 'test'
            );
        EXCEPTION WHEN insufficient_privilege THEN
            IF SQLERRM IS DISTINCT FROM
                'Sin permisos sobre el cliente'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA 28: Acceso a cliente ajeno permitido';
        END IF;

        RAISE EXCEPTION USING
            ERRCODE = 'ZQ001',
            MESSAGE = 'Revertir escenario temporal';

    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN
        NULL;
    END;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 28 - Cliente ajeno protegido';

    -- =================================================
    -- QA 29. Producto sin requisito crediticio
    -- =================================================

    BEGIN

        UPDATE public.productos
        SET requiere_validacion_crediticia = false
        WHERE id = v_producto;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_reservar_consulta(
                v_vendedor, v_operacion, 'test'
            );
        EXCEPTION WHEN SQLSTATE 'P0001' THEN
            IF SQLERRM IS DISTINCT FROM
                'El producto no requiere validación crediticia'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA 29: Producto no crediticio permitido';
        END IF;

        RAISE EXCEPTION USING
            ERRCODE = 'ZQ001',
            MESSAGE = 'Revertir escenario temporal';

    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN
        NULL;
    END;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 29 - Producto no crediticio bloqueado';

    -- =================================================
    -- QA 30. Operacion completada
    -- =================================================

    v_bloqueado := false;

    BEGIN
        PERFORM public.equifax_reservar_consulta(
            v_admin,
            v_operacion_completada,
            'test'
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF SQLERRM IS DISTINCT FROM
            'Operación no habilitada para consultar Equifax'
        THEN
            RAISE;
        END IF;
        v_bloqueado := true;
    END;

    IF NOT v_bloqueado THEN
        RAISE EXCEPTION
            'QA 30: Operacion completada permitida';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 30 - Operacion completada bloqueada';

    -- =================================================
    -- QA 31. Resultado incierto
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_vendedor, v_operacion, 'test'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'reservado'
    THEN
        RAISE EXCEPTION
            'QA 31: Reserva inicial incorrecta';
    END IF;

    v_verificacion :=
        (v_resultado->>'verificacion_id')::uuid;

    v_intento :=
        (v_resultado->>'intento_id')::uuid;

    v_resultado :=
        public.equifax_finalizar_consulta(
            p_intento_id => v_intento,
            p_estado => 'requiere_revision',
            p_codigo_error => 'NETWORK_OR_TIMEOUT',
            p_duracion_ms => 30000
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'finalizado'
       OR NOT EXISTS (
            SELECT 1
            FROM public.equifax_solicitudes_consulta s
            JOIN public.cliente_verificaciones_crediticias v
                ON v.id = s.verificacion_crediticia_id
            WHERE s.id = v_intento
              AND v.id = v_verificacion
              AND v.estado = 'requiere_revision'
              AND s.estado = 'requiere_revision'
              AND s.codigo_error = 'NETWORK_OR_TIMEOUT'
              AND s.score_crediticio IS NULL
              AND s.decision_crediticia IS NULL
              AND s.finalizado_at IS NOT NULL
        )
    THEN
        RAISE EXCEPTION
            'QA 31: Revision no persistida correctamente';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 31 - Resultado incierto registrado';

    -- =================================================
    -- QA 32. Reintento en revision bloqueado
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_vendedor, v_operacion, 'test'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'bloqueado'
       OR v_resultado->>'estado'
        IS DISTINCT FROM 'requiere_revision'
       OR (
            SELECT COUNT(*)
            FROM public.equifax_solicitudes_consulta
            WHERE verificacion_crediticia_id =
                v_verificacion
        ) <> 1
    THEN
        RAISE EXCEPTION
            'QA 32: Reintento incierto permitido';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 32 - Reintento incierto bloqueado';

    -- =================================================
    -- QA 33. Finalizacion LIVE bloqueada
    -- =================================================

    BEGIN

        INSERT INTO public.cliente_verificaciones_crediticias (
            lead_producto_id,
            cliente_id,
            producto_id,
            ambiente,
            estado,
            created_by
        )
        VALUES (
            v_operacion,
            v_cliente,
            v_producto,
            'live',
            'consultando',
            v_vendedor
        )
        RETURNING id INTO v_verificacion;

        INSERT INTO public.equifax_solicitudes_consulta (
            verificacion_crediticia_id,
            estado,
            created_by
        )
        VALUES (
            v_verificacion,
            'consultando',
            v_vendedor
        )
        RETURNING id INTO v_intento;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_finalizar_consulta(
                p_intento_id => v_intento,
                p_estado => 'completado',
                p_transaction_id => 'qa-live-simulado',
                p_http_status => 200,
                p_decision_crediticia => 'APROBAR',
                p_score_crediticio => 750
            );
        EXCEPTION WHEN SQLSTATE 'P0001' THEN
            IF SQLERRM IS DISTINCT FROM
                'Ambiente Equifax no habilitado'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA 33: Finalizacion LIVE permitida';
        END IF;

        RAISE EXCEPTION USING
            ERRCODE = 'ZQ001',
            MESSAGE = 'Revertir escenario temporal';

    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN
        NULL;
    END;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 33 - Finalizacion LIVE bloqueada';

    -- =================================================
    -- QA 34. Ejecucion efectiva service_role
    -- =================================================

    SET LOCAL ROLE service_role;

    IF current_user IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION
            'QA 34: Contexto service_role incorrecto';
    END IF;

    v_resultado :=
        public.equifax_reservar_consulta(
            v_vendedor, v_operacion, 'sandbox'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'existente'
    THEN
        RAISE EXCEPTION
            'QA 34: Ejecucion service_role incorrecta';
    END IF;

    RESET ROLE;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 34 - service_role autorizado';

    -- =================================================
    -- QA 35 y 36. Roles PostgreSQL sin acceso
    -- =================================================

    FOREACH v_rol IN ARRAY
        ARRAY['authenticated', 'anon']
    LOOP

        EXECUTE format('SET LOCAL ROLE %I', v_rol);

        IF current_user::text IS DISTINCT FROM v_rol THEN
            RAISE EXCEPTION
                'QA: Contexto PostgreSQL incorrecto';
        END IF;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_reservar_consulta(
                v_vendedor, v_operacion, 'test'
            );
        EXCEPTION WHEN insufficient_privilege THEN
            IF SQLERRM NOT LIKE
                'permission denied for function equifax_reservar_consulta%'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA: Reserva permitida para %', v_rol;
        END IF;

        v_bloqueado := false;

        BEGIN
            PERFORM public.equifax_finalizar_consulta(
                p_intento_id => NULL,
                p_estado => 'error',
                p_codigo_error => 'OAUTH_ERROR'
            );
        EXCEPTION WHEN insufficient_privilege THEN
            IF SQLERRM NOT LIKE
                'permission denied for function equifax_finalizar_consulta%'
            THEN
                RAISE;
            END IF;
            v_bloqueado := true;
        END;

        IF NOT v_bloqueado THEN
            RAISE EXCEPTION
                'QA: Finalizacion permitida para %', v_rol;
        END IF;

        RESET ROLE;

        v_pruebas := v_pruebas + 1;

        RAISE NOTICE
            'OK % - RPC bloqueadas para %',
            v_pruebas,
            v_rol;

    END LOOP;

    -- =================================================
    -- QA 37 y 38. Regresion completa Sandbox
    -- =================================================

    BEGIN

        -- Fixture temporal: retirar exclusivamente el
        -- historial Sandbox de la operacion ficticia.
        -- La subtransaccion lo restaura al finalizar.

        DELETE FROM public.equifax_solicitudes_consulta
        WHERE verificacion_crediticia_id = v_sandbox;

        DELETE FROM public.cliente_verificaciones_crediticias
        WHERE id = v_sandbox;

        SET LOCAL ROLE service_role;

        v_resultado :=
            public.equifax_reservar_consulta(
                v_vendedor, v_operacion, 'sandbox'
            );

        IF v_resultado->>'resultado'
            IS DISTINCT FROM 'reservado'
           OR v_resultado->>'ambiente'
            IS DISTINCT FROM 'sandbox'
        THEN
            RAISE EXCEPTION
                'QA 37: Nueva reserva Sandbox incorrecta';
        END IF;

        v_intento :=
            (v_resultado->>'intento_id')::uuid;

        v_pruebas := v_pruebas + 1;
        RAISE NOTICE 'OK 37 - Nueva reserva Sandbox';

        v_resultado :=
            public.equifax_finalizar_consulta(
                p_intento_id => v_intento,
                p_estado => 'completado',
                p_transaction_id => 'qa-sandbox-regresion',
                p_http_status => 200,
                p_duracion_ms => 100,
                p_decision_crediticia => 'Pre-aprobado',
                p_score_crediticio => 837
            );

        IF v_resultado->>'resultado'
            IS DISTINCT FROM 'finalizado'
           OR v_resultado->>'ambiente'
            IS DISTINCT FROM 'sandbox'
           OR NOT EXISTS (
                SELECT 1
                FROM public.equifax_solicitudes_consulta
                WHERE id = v_intento
                  AND estado = 'completado'
                  AND score_crediticio = 837
                  AND decision_crediticia = 'Pre-aprobado'
           )
        THEN
            RAISE EXCEPTION
                'QA 38: Finalizacion Sandbox incorrecta';
        END IF;

        RESET ROLE;

        v_pruebas := v_pruebas + 1;
        RAISE NOTICE 'OK 38 - Finalizacion Sandbox';

        RAISE EXCEPTION USING
            ERRCODE = 'ZQ001',
            MESSAGE = 'Restaurar historial Sandbox';

    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN
        NULL;
    END;

    -- =================================================
    -- QA 39. Cierre comercial mediante RPC
    -- =================================================

    PERFORM set_config(
        'request.jwt.claims',
        jsonb_build_object(
            'sub', v_vendedor::text,
            'role', 'authenticated'
        )::text,
        true
    );

    PERFORM set_config(
        'request.jwt.claim.sub',
        v_vendedor::text,
        true
    );

    SET LOCAL ROLE authenticated;

    v_bloqueado := false;

    BEGIN
        PERFORM public.finalizar_operacion_comercial(
            v_operacion,
            '{}'::jsonb
        );
    EXCEPTION WHEN check_violation THEN
        IF SQLERRM IS DISTINCT FROM
            'La validacion crediticia de esta operacion requiere un circuito de aprobacion aun no habilitado.'
        THEN
            RAISE;
        END IF;
        v_bloqueado := true;
    END;

    IF NOT v_bloqueado THEN
        RAISE EXCEPTION
            'QA 39: Cierre comercial permitido';
    END IF;

    RESET ROLE;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 39 - Cierre comercial bloqueado';

    -- =================================================
    -- QA 40. Integridad de datos
    -- =================================================

    SELECT jsonb_build_object(
        'verificacion', to_jsonb(v),
        'intentos', (
            SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id)
            FROM public.equifax_solicitudes_consulta s
            WHERE s.verificacion_crediticia_id = v.id
        )
    )
    INTO v_despues
    FROM public.cliente_verificaciones_crediticias v
    WHERE v.id = v_sandbox;

    IF v_antes IS DISTINCT FROM v_despues THEN
        RAISE EXCEPTION
            'QA 40: Historial Sandbox alterado';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.lead_producto
        WHERE id = v_operacion
          AND estado = 'pendiente_datos'
    ) OR EXISTS (
        SELECT 1
        FROM public.cliente_eventos
        WHERE lead_producto_id = v_operacion
          AND tipo_evento = 'venta_completada'
    ) THEN
        RAISE EXCEPTION
            'QA 40: Operacion comercial alterada';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = v_admin
          AND role = 'admin'
          AND activo IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = v_vendedor
          AND role = 'vendedor'
          AND activo IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.productos
        WHERE id = v_producto
          AND requiere_validacion_crediticia IS TRUE
    ) THEN
        RAISE EXCEPTION
            'QA 40: Configuracion original alterada';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.cliente_verificaciones_crediticias
        WHERE lead_producto_id = v_operacion
          AND ambiente = 'live'
    ) THEN
        RAISE EXCEPTION
            'QA 40: Fixture LIVE no revertido';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 40 - Integridad conservada';

    IF v_pruebas <> 40 THEN
        RAISE EXCEPTION
            'Cantidad incorrecta de pruebas: %',
            v_pruebas;
    END IF;

    RAISE NOTICE
        'EQUIFAX EQ-05 SEGURIDAD: 15/15 PRUEBAS APROBADAS';

END;
$qa$;
