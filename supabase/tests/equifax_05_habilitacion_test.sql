
-- =====================================================
-- EAYA - Equifax
-- EQ-05 - Pruebas de habilitacion TEST
-- Ejecutar dentro de una transaccion con ROLLBACK.
-- Exclusivamente en Eaya-Test.
-- =====================================================

DO $qa$
DECLARE

    v_usuario_id uuid :=
        'd119bda2-4978-4651-8b4a-2768315208dc';

    v_operacion_id uuid :=
        '3115633a-d01e-4861-b27c-01e7ae3f671f';

    v_resultado jsonb;
    v_verificacion_id uuid;
    v_intento_id uuid;
    v_intento_anterior uuid;
    v_sandbox_id uuid;
    v_sandbox_antes jsonb;
    v_sandbox_despues jsonb;
    v_intento_antes jsonb;
    v_intento_despues jsonb;
    v_ambiente text;
    v_estado text;
    v_cantidad integer;
    v_bloqueado boolean;
    v_pruebas integer := 0;

BEGIN

    -- =================================================
    -- 01. Validar operacion de prueba existente
    -- =================================================

    IF NOT EXISTS (
        SELECT 1
        FROM public.lead_producto
        WHERE id = v_operacion_id
          AND estado = 'pendiente_datos'
    ) THEN
        RAISE EXCEPTION
            'QA 01: Operacion de prueba no disponible';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.cliente_verificaciones_crediticias
        WHERE lead_producto_id = v_operacion_id
          AND ambiente = 'test'
    ) THEN
        RAISE EXCEPTION
            'QA 01: Ya existe una verificacion TEST';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 01 - Operacion de prueba disponible';

    -- =================================================
    -- 02. Capturar estado historico Sandbox
    -- =================================================

    SELECT
        v.id,
        jsonb_build_object(
            'verificacion', to_jsonb(v),
            'intentos', (
                SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id)
                FROM public.equifax_solicitudes_consulta s
                WHERE s.verificacion_crediticia_id = v.id
            )
        )
    INTO v_sandbox_id, v_sandbox_antes
    FROM public.cliente_verificaciones_crediticias v
    WHERE v.lead_producto_id = v_operacion_id
      AND v.ambiente = 'sandbox'
      AND v.estado = 'completado';

    IF v_sandbox_id IS NULL THEN
        RAISE EXCEPTION
            'QA 02: Verificacion Sandbox no encontrada';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 02 - Linea base Sandbox capturada';

    -- =================================================
    -- 03. Sandbox completado no se vuelve a consultar
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_usuario_id,
            v_operacion_id,
            'sandbox'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'existente'
       OR (v_resultado->>'verificacion_id')::uuid
        IS DISTINCT FROM v_sandbox_id
    THEN
        RAISE EXCEPTION
            'QA 03: Resultado Sandbox incorrecto';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 03 - Sandbox existente reutilizado';

    -- =================================================
    -- 04 a 06. Ambientes no permitidos
    -- =================================================

    FOREACH v_ambiente IN ARRAY
        ARRAY['live', NULL, 'desconocido']::text[]
    LOOP

        v_bloqueado := false;

        BEGIN

            PERFORM public.equifax_reservar_consulta(
                v_usuario_id,
                v_operacion_id,
                v_ambiente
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
                'QA: Ambiente no autorizado permitido';
        END IF;

        v_pruebas := v_pruebas + 1;

        RAISE NOTICE
            'OK % - Ambiente % bloqueado',
            v_pruebas,
            COALESCE(v_ambiente, 'NULL');

    END LOOP;

    -- =================================================
    -- 07. Usuario inexistente bloqueado
    -- =================================================

    v_bloqueado := false;

    BEGIN

        PERFORM public.equifax_reservar_consulta(
            NULL,
            v_operacion_id,
            'test'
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
            'QA 07: Usuario no autorizado permitido';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 07 - Usuario no autorizado bloqueado';

    -- =================================================
    -- 08. Reserva TEST
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_usuario_id,
            v_operacion_id,
            'test'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'reservado'
       OR v_resultado->>'ambiente'
        IS DISTINCT FROM 'test'
    THEN
        RAISE EXCEPTION
            'QA 08: Reserva TEST incorrecta';
    END IF;

    v_verificacion_id :=
        (v_resultado->>'verificacion_id')::uuid;

    v_intento_id :=
        (v_resultado->>'intento_id')::uuid;

    IF v_verificacion_id IS NULL
       OR v_intento_id IS NULL
    THEN
        RAISE EXCEPTION
            'QA 08: Identificadores ausentes';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 08 - Reserva TEST exitosa';

    -- =================================================
    -- 09. Separacion Sandbox y TEST
    -- =================================================

    IF v_verificacion_id = v_sandbox_id THEN
        RAISE EXCEPTION
            'QA 09: Verificaciones no independientes';
    END IF;

    SELECT COUNT(*)
    INTO v_cantidad
    FROM public.cliente_verificaciones_crediticias
    WHERE lead_producto_id = v_operacion_id
      AND ambiente IN ('sandbox', 'test');

    IF v_cantidad <> 2 THEN
        RAISE EXCEPTION
            'QA 09: Cantidad de verificaciones incorrecta';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 09 - Ambientes independientes';

    -- =================================================
    -- 10. Segunda reserva bloqueada
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_usuario_id,
            v_operacion_id,
            'test'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'bloqueado'
    THEN
        RAISE EXCEPTION
            'QA 10: Reserva duplicada permitida';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 10 - Reserva duplicada bloqueada';

    -- =================================================
    -- 11. Unico intento registrado
    -- =================================================

    SELECT COUNT(*)
    INTO v_cantidad
    FROM public.equifax_solicitudes_consulta
    WHERE verificacion_crediticia_id =
        v_verificacion_id;

    IF v_cantidad <> 1 THEN
        RAISE EXCEPTION
            'QA 11: Intentos duplicados';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 11 - Unico intento registrado';

    -- =================================================
    -- 12. Error confirmado antes del envio
    -- =================================================

    v_resultado :=
        public.equifax_finalizar_consulta(
            p_intento_id => v_intento_id,
            p_estado => 'error',
            p_codigo_error => 'OAUTH_ERROR',
            p_duracion_ms => 10
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'finalizado'
       OR v_resultado->>'estado'
        IS DISTINCT FROM 'error'
    THEN
        RAISE EXCEPTION
            'QA 12: Error previo al envio incorrecto';
    END IF;

    v_intento_anterior := v_intento_id;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 12 - Error previo al envio registrado';

    -- =================================================
    -- 13. Nuevo intento permitido
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_usuario_id,
            v_operacion_id,
            'test'
        );

    v_intento_id :=
        (v_resultado->>'intento_id')::uuid;

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'reservado'
       OR v_intento_id IS NULL
       OR v_intento_id = v_intento_anterior
       OR (v_resultado->>'verificacion_id')::uuid
        IS DISTINCT FROM v_verificacion_id
    THEN
        RAISE EXCEPTION
            'QA 13: Nuevo intento incorrecto';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 13 - Nuevo intento independiente';

    -- =================================================
    -- 14. Error incierto no puede ser reintentable
    -- =================================================

    v_bloqueado := false;

    BEGIN

        PERFORM public.equifax_finalizar_consulta(
            p_intento_id => v_intento_id,
            p_estado => 'error',
            p_codigo_error => 'NETWORK_OR_TIMEOUT'
        );

    EXCEPTION WHEN SQLSTATE 'P0001' THEN

        IF SQLERRM IS DISTINCT FROM
            'El resultado debe quedar pendiente de revisión'
        THEN
            RAISE;
        END IF;

        v_bloqueado := true;

    END;

    IF NOT v_bloqueado THEN
        RAISE EXCEPTION
            'QA 14: Error incierto reintentable';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 14 - Error incierto protegido';

    -- =================================================
    -- 15. Resultado crediticio incompleto rechazado
    -- =================================================

    v_bloqueado := false;

    BEGIN

        PERFORM public.equifax_finalizar_consulta(
            p_intento_id => v_intento_id,
            p_estado => 'completado',
            p_transaction_id => 'qa-test-001',
            p_http_status => 200
        );

    EXCEPTION WHEN SQLSTATE 'P0001' THEN

        IF SQLERRM IS DISTINCT FROM
            'Resultado crediticio Equifax incompleto o invalido'
        THEN
            RAISE;
        END IF;

        v_bloqueado := true;

    END;

    IF NOT v_bloqueado THEN
        RAISE EXCEPTION
            'QA 15: Resultado incompleto aceptado';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 15 - Resultado incompleto rechazado';

    -- =================================================
    -- 16. Score invalido rechazado
    -- =================================================

    v_bloqueado := false;

    BEGIN

        PERFORM public.equifax_finalizar_consulta(
            p_intento_id => v_intento_id,
            p_estado => 'completado',
            p_transaction_id => 'qa-test-001',
            p_http_status => 200,
            p_decision_crediticia => 'APROBAR',
            p_score_crediticio => 'NaN'::numeric
        );

    EXCEPTION WHEN SQLSTATE 'P0001' THEN

        IF SQLERRM IS DISTINCT FROM
            'Resultado crediticio Equifax incompleto o invalido'
        THEN
            RAISE;
        END IF;

        v_bloqueado := true;

    END;

    IF NOT v_bloqueado THEN
        RAISE EXCEPTION
            'QA 16: Score invalido aceptado';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 16 - Score invalido rechazado';

    -- =================================================
    -- 17. Finalizacion TEST simulada
    -- =================================================

    v_resultado :=
        public.equifax_finalizar_consulta(
            p_intento_id => v_intento_id,
            p_estado => 'completado',
            p_transaction_id => 'qa-test-001',
            p_original_transaction_id => 'qa-original-001',
            p_http_status => 200,
            p_duracion_ms => 150,
            p_decision_crediticia => 'APROBAR',
            p_score_crediticio => 750
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'finalizado'
       OR v_resultado->>'ambiente'
        IS DISTINCT FROM 'test'
       OR v_resultado->>'estado'
        IS DISTINCT FROM 'completado'
    THEN
        RAISE EXCEPTION
            'QA 17: Finalizacion TEST incorrecta';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 17 - Finalizacion TEST exitosa';

    -- =================================================
    -- 18. Persistencia del resultado
    -- =================================================

    IF NOT EXISTS (
        SELECT 1
        FROM public.equifax_solicitudes_consulta s
        JOIN public.cliente_verificaciones_crediticias v
            ON v.id = s.verificacion_crediticia_id
        WHERE s.id = v_intento_id
          AND s.estado = 'completado'
          AND v.estado = 'completado'
          AND v.ambiente = 'test'
          AND s.score_crediticio = 750
          AND s.decision_crediticia = 'APROBAR'
          AND s.transaction_id = 'qa-test-001'
          AND s.original_transaction_id = 'qa-original-001'
          AND s.http_status = 200
          AND s.duracion_ms = 150
          AND s.codigo_error IS NULL
          AND s.finalizado_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION
            'QA 18: Persistencia incorrecta';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 18 - Resultado persistido correctamente';

    -- =================================================
    -- 19. Finalizacion repetida no modifica resultado
    -- =================================================

    SELECT to_jsonb(s)
    INTO v_intento_antes
    FROM public.equifax_solicitudes_consulta s
    WHERE s.id = v_intento_id;

    v_resultado :=
        public.equifax_finalizar_consulta(
            p_intento_id => v_intento_id,
            p_estado => 'completado',
            p_transaction_id => 'qa-modificado',
            p_http_status => 200,
            p_decision_crediticia => 'RECHAZAR',
            p_score_crediticio => 100
        );

    SELECT to_jsonb(s)
    INTO v_intento_despues
    FROM public.equifax_solicitudes_consulta s
    WHERE s.id = v_intento_id;

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'ya_finalizado'
       OR v_intento_antes
        IS DISTINCT FROM v_intento_despues
    THEN
        RAISE EXCEPTION
            'QA 19: Resultado finalizado modificado';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 19 - Finalizacion idempotente';

    -- =================================================
    -- 20. Consulta TEST completada no repetible
    -- =================================================

    v_resultado :=
        public.equifax_reservar_consulta(
            v_usuario_id,
            v_operacion_id,
            'test'
        );

    IF v_resultado->>'resultado'
        IS DISTINCT FROM 'existente'
    THEN
        RAISE EXCEPTION
            'QA 20: Consulta completada repetible';
    END IF;

    SELECT COUNT(*)
    INTO v_cantidad
    FROM public.equifax_solicitudes_consulta
    WHERE verificacion_crediticia_id =
        v_verificacion_id;

    IF v_cantidad <> 2 THEN
        RAISE EXCEPTION
            'QA 20: Cantidad de intentos incorrecta';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 20 - Consulta completada no repetible';

    -- =================================================
    -- 21. Contratacion real permanece bloqueada
    -- =================================================

    v_bloqueado := false;

    BEGIN

        UPDATE public.lead_producto
        SET estado = 'completado'
        WHERE id = v_operacion_id;

    EXCEPTION WHEN SQLSTATE 'P0001' THEN

        IF SQLERRM IS DISTINCT FROM
            'No se puede completar la operación: el producto requiere validación crediticia y Equifax aún no está habilitado para contrataciones reales.'
        THEN
            RAISE;
        END IF;

        v_bloqueado := true;

    END;

    IF NOT v_bloqueado THEN
        RAISE EXCEPTION
            'QA 21: Contratacion real permitida';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 21 - Contratacion real bloqueada';

    -- =================================================
    -- 22. Operacion comercial permanece pendiente
    -- =================================================

    SELECT estado
    INTO v_estado
    FROM public.lead_producto
    WHERE id = v_operacion_id;

    IF v_estado IS DISTINCT FROM 'pendiente_datos' THEN
        RAISE EXCEPTION
            'QA 22: Estado comercial modificado';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 22 - Operacion comercial intacta';

    -- =================================================
    -- 23. Verificacion historica Sandbox intacta
    -- =================================================

    SELECT jsonb_build_object(
        'verificacion', to_jsonb(v),
        'intentos', (
            SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id)
            FROM public.equifax_solicitudes_consulta s
            WHERE s.verificacion_crediticia_id = v.id
        )
    )
    INTO v_sandbox_despues
    FROM public.cliente_verificaciones_crediticias v
    WHERE v.id = v_sandbox_id;

    IF v_sandbox_antes
        IS DISTINCT FROM v_sandbox_despues
    THEN
        RAISE EXCEPTION
            'QA 23: Datos Sandbox modificados';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 23 - Historial Sandbox intacto';

    -- =================================================
    -- 24. Permisos RPC de reserva
    -- =================================================

    IF has_function_privilege(
        'anon',
        'public.equifax_reservar_consulta(uuid,uuid,text)',
        'EXECUTE'
    )
    OR has_function_privilege(
        'authenticated',
        'public.equifax_reservar_consulta(uuid,uuid,text)',
        'EXECUTE'
    )
    OR NOT has_function_privilege(
        'service_role',
        'public.equifax_reservar_consulta(uuid,uuid,text)',
        'EXECUTE'
    )
    THEN
        RAISE EXCEPTION
            'QA 24: Permisos de reserva incorrectos';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 24 - Permisos de reserva conservados';

    -- =================================================
    -- 25. Permisos RPC de finalizacion
    -- =================================================

    IF has_function_privilege(
        'anon',
        'public.equifax_finalizar_consulta(uuid,text,text,text,integer,integer,text,text,numeric)',
        'EXECUTE'
    )
    OR has_function_privilege(
        'authenticated',
        'public.equifax_finalizar_consulta(uuid,text,text,text,integer,integer,text,text,numeric)',
        'EXECUTE'
    )
    OR NOT has_function_privilege(
        'service_role',
        'public.equifax_finalizar_consulta(uuid,text,text,text,integer,integer,text,text,numeric)',
        'EXECUTE'
    )
    THEN
        RAISE EXCEPTION
            'QA 25: Permisos de finalizacion incorrectos';
    END IF;

    v_pruebas := v_pruebas + 1;
    RAISE NOTICE 'OK 25 - Permisos de finalizacion conservados';

    -- =================================================
    -- RESULTADO GENERAL
    -- =================================================

    IF v_pruebas <> 25 THEN
        RAISE EXCEPTION
            'Cantidad de pruebas incorrecta: %',
            v_pruebas;
    END IF;

    RAISE NOTICE
        'EQUIFAX EQ-05: %/25 PRUEBAS APROBADAS',
        v_pruebas;

END;
$qa$;
