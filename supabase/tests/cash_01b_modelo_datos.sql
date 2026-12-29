
-- =====================================================
-- CASH 01B - QA FUNCIONAL Y DE SEGURIDAD
-- Ejecutar dentro de una transaccion con ROLLBACK.
-- Requiere que la estructura CASH 01B exista.
-- =====================================================

DO $$
DECLARE

    v_tabla text;
    v_rol text;
    v_permiso text;

    v_operacion uuid;
    v_usuario uuid;

    v_derivacion uuid;
    v_affiliate bigint;
    v_affiliate_2 bigint;

    v_intento uuid;
    v_constraint text;

BEGIN

    -- =================================================
    -- SQL-01: EXISTENCIA DE LAS TABLAS
    -- =================================================

    FOREACH v_tabla IN ARRAY ARRAY[
        'cash_derivaciones',
        'cash_intentos',
        'cash_postbacks'
    ]
    LOOP

        IF to_regclass('public.' || v_tabla) IS NULL THEN
            RAISE EXCEPTION
                'SQL-01 FALLIDO: falta tabla %', v_tabla;
        END IF;

    END LOOP;

    RAISE NOTICE 'SQL-01 OK: tres tablas existentes';


    -- =================================================
    -- SQL-02: GENERACION DE IDENTIFICADORES
    -- =================================================

    v_affiliate := nextval(
        'public.cash_affiliate_user_id_seq'
    );

    v_affiliate_2 := nextval(
        'public.cash_affiliate_user_id_seq'
    );

    IF v_affiliate_2 <> v_affiliate + 1 THEN
        RAISE EXCEPTION
            'SQL-02 FALLIDO: secuencia incorrecta';
    END IF;

    RAISE NOTICE
        'SQL-02 OK: secuencia incremental';


    -- =================================================
    -- SQL-03: RANGO SEGURO DE IDENTIFICADORES
    -- =================================================

    IF v_affiliate < 3000000000000
       OR v_affiliate_2 > 9007199254740991
    THEN
        RAISE EXCEPTION
            'SQL-03 FALLIDO: identificador fuera de rango';
    END IF;

    RAISE NOTICE
        'SQL-03 OK: identificadores comerciales validos';


    -- =================================================
    -- PREPARAR OPERACION DE PRUEBA
    -- =================================================

    SELECT id, created_by
    INTO v_operacion, v_usuario
    FROM public.lead_producto
    WHERE created_by IS NOT NULL
    ORDER BY created_at DESC
    LIMIT 1;

    IF v_operacion IS NULL THEN
        RAISE EXCEPTION
            'QA requiere una operacion comercial de prueba';
    END IF;

    INSERT INTO public.cash_derivaciones (
        lead_producto_id,
        created_by
    )
    VALUES (
        v_operacion,
        v_usuario
    )
    RETURNING id, affiliate_user_id
    INTO v_derivacion, v_affiliate;


    -- =================================================
    -- SQL-04: UNA DERIVACION POR OPERACION
    -- =================================================

    BEGIN

        INSERT INTO public.cash_derivaciones (
            lead_producto_id,
            created_by
        )
        VALUES (
            v_operacion,
            v_usuario
        );

        RAISE EXCEPTION
            'SQL-04 FALLIDO: derivacion duplicada permitida';

    EXCEPTION
        WHEN unique_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_derivaciones_operacion_unique'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-04 OK: derivacion duplicada bloqueada';


    -- =================================================
    -- SQL-05: INTEGRIDAD REFERENCIAL
    -- =================================================

    BEGIN

        INSERT INTO public.cash_derivaciones (
            lead_producto_id,
            created_by
        )
        VALUES (
            gen_random_uuid(),
            v_usuario
        );

        RAISE EXCEPTION
            'SQL-05 FALLIDO: operacion inexistente permitida';

    EXCEPTION
        WHEN foreign_key_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_derivaciones_operacion_fk'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-05 OK: integridad referencial';


    -- =================================================
    -- SQL-06: MULTIPLES INTENTOS
    -- =================================================

    INSERT INTO public.cash_intentos (
        derivacion_id,
        numero_intento,
        tipo_intento,
        created_by
    )
    VALUES (
        v_derivacion,
        1,
        'inicial',
        v_usuario
    )
    RETURNING id INTO v_intento;

    UPDATE public.cash_intentos
    SET estado = 'error_reintentable',
        finalizado_at = now(),
        codigo_error = 'TIMEOUT_QA'
    WHERE id = v_intento;

    INSERT INTO public.cash_intentos (
        derivacion_id,
        numero_intento,
        tipo_intento,
        created_by
    )
    VALUES (
        v_derivacion,
        2,
        'reintento',
        v_usuario
    );

    IF (
        SELECT count(*)
        FROM public.cash_intentos
        WHERE derivacion_id = v_derivacion
    ) <> 2 THEN

        RAISE EXCEPTION
            'SQL-06 FALLIDO: historial de intentos';

    END IF;

    RAISE NOTICE
        'SQL-06 OK: multiples intentos registrados';


    -- =================================================
    -- SQL-07: INTENTO DUPLICADO
    -- =================================================

    BEGIN

        INSERT INTO public.cash_intentos (
            derivacion_id,
            numero_intento,
            tipo_intento
        )
        VALUES (
            v_derivacion,
            2,
            'reintento'
        );

        RAISE EXCEPTION
            'SQL-07 FALLIDO: intento duplicado permitido';

    EXCEPTION
        WHEN unique_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_intentos_numero_unique'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-07 OK: intento duplicado bloqueado';


    -- =================================================
    -- SQL-08: ESTADOS INVALIDOS
    -- =================================================

    BEGIN

        UPDATE public.cash_derivaciones
        SET estado_envio = 'invalido'
        WHERE id = v_derivacion;

        RAISE EXCEPTION
            'SQL-08 FALLIDO: estado tecnico invalido';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_derivaciones_estado_envio_check'
            THEN
                RAISE;
            END IF;

    END;

    BEGIN

        UPDATE public.cash_derivaciones
        SET estado_cash = 'invalido'
        WHERE id = v_derivacion;

        RAISE EXCEPTION
            'SQL-08 FALLIDO: estado comercial invalido';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_derivaciones_estado_cash_check'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-08 OK: estados invalidos bloqueados';


    -- =================================================
    -- SQL-09: MONTOS Y CUOTAS
    -- =================================================

    BEGIN

        UPDATE public.cash_derivaciones
        SET monto_otorgado = -100
        WHERE id = v_derivacion;

        RAISE EXCEPTION
            'SQL-09 FALLIDO: monto negativo permitido';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_derivaciones_montos_check'
            THEN
                RAISE;
            END IF;

    END;

    BEGIN

        UPDATE public.cash_derivaciones
        SET cantidad_cuotas = 0
        WHERE id = v_derivacion;

        RAISE EXCEPTION
            'SQL-09 FALLIDO: cuotas invalidas permitidas';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_derivaciones_cuotas_check'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-09 OK: montos y cuotas validados';


    -- =================================================
    -- SQL-10: POSTBACK DUPLICADO
    -- =================================================

    INSERT INTO public.cash_postbacks (
        derivacion_id,
        affiliate_user_id,
        status,
        firma_valida
    )
    VALUES (
        v_derivacion,
        v_affiliate,
        'validated',
        true
    );

    BEGIN

        INSERT INTO public.cash_postbacks (
            derivacion_id,
            affiliate_user_id,
            status,
            firma_valida
        )
        VALUES (
            v_derivacion,
            v_affiliate,
            'validated',
            true
        );

        RAISE EXCEPTION
            'SQL-10 FALLIDO: postback duplicado permitido';

    EXCEPTION
        WHEN unique_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_postbacks_evento_unique'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-10 OK: postback duplicado bloqueado';


    -- =================================================
    -- SQL-11: FIRMA INVALIDA
    -- =================================================

    BEGIN

        INSERT INTO public.cash_postbacks (
            derivacion_id,
            affiliate_user_id,
            status,
            firma_valida
        )
        VALUES (
            v_derivacion,
            v_affiliate,
            'offered',
            false
        );

        RAISE EXCEPTION
            'SQL-11 FALLIDO: firma invalida permitida';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_postbacks_firma_check'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-11 OK: firma invalida bloqueada';


    -- =================================================
    -- SQL-12: ASOCIACION INCORRECTA
    -- =================================================

    BEGIN

        INSERT INTO public.cash_postbacks (
            derivacion_id,
            affiliate_user_id,
            status,
            firma_valida
        )
        VALUES (
            v_derivacion,
            v_affiliate_2,
            'offered',
            true
        );

        RAISE EXCEPTION
            'SQL-12 FALLIDO: asociacion incorrecta permitida';

    EXCEPTION
        WHEN foreign_key_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_postbacks_derivacion_fk'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-12 OK: asociacion incorrecta bloqueada';


    -- =================================================
    -- SQL-13: POSTBACK SIN DERIVACION
    -- =================================================

    INSERT INTO public.cash_postbacks (
        affiliate_user_id,
        status,
        firma_valida,
        estado_procesamiento
    )
    VALUES (
        v_affiliate_2,
        'validated',
        true,
        'sin_derivacion'
    );

    BEGIN

        UPDATE public.cash_postbacks
        SET estado_procesamiento = 'procesado',
            processed_at = now()
        WHERE affiliate_user_id = v_affiliate_2
          AND status = 'validated';

        RAISE EXCEPTION
            'SQL-13 FALLIDO: evento sin derivacion procesado';

    EXCEPTION
        WHEN check_violation THEN

            GET STACKED DIAGNOSTICS
                v_constraint = CONSTRAINT_NAME;

            IF v_constraint IS DISTINCT FROM
                'cash_postbacks_procesado_check'
            THEN
                RAISE;
            END IF;

    END;

    RAISE NOTICE
        'SQL-13 OK: evento desconocido aislado';


    -- =================================================
    -- SQL-14: ROW LEVEL SECURITY
    -- =================================================

    IF (
        SELECT count(*)
        FROM pg_class c
        JOIN pg_namespace n
            ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname IN (
              'cash_derivaciones',
              'cash_intentos',
              'cash_postbacks'
          )
          AND c.relrowsecurity = true
    ) <> 3 THEN

        RAISE EXCEPTION
            'SQL-14 FALLIDO: RLS incompleto';

    END IF;

    RAISE NOTICE
        'SQL-14 OK: RLS habilitado';


    -- =================================================
    -- SQL-15 Y SQL-16: ANON Y AUTHENTICATED
    -- =================================================

    FOREACH v_rol IN ARRAY ARRAY[
        'anon',
        'authenticated'
    ]
    LOOP

        FOREACH v_tabla IN ARRAY ARRAY[
            'cash_derivaciones',
            'cash_intentos',
            'cash_postbacks'
        ]
        LOOP

            FOREACH v_permiso IN ARRAY ARRAY[
                'SELECT',
                'INSERT',
                'UPDATE',
                'DELETE',
                'TRUNCATE',
                'REFERENCES',
                'TRIGGER'
            ]
            LOOP

                IF has_table_privilege(
                    v_rol,
                    'public.' || v_tabla,
                    v_permiso
                ) THEN

                    RAISE EXCEPTION
                        'Permiso indebido: % - % - %',
                        v_rol, v_tabla, v_permiso;

                END IF;

            END LOOP;

        END LOOP;

    END LOOP;

    RAISE NOTICE
        'SQL-15 OK: anon sin permisos';

    RAISE NOTICE
        'SQL-16 OK: authenticated sin permisos';


    -- =================================================
    -- SQL-17: PERMISOS SERVICE_ROLE
    -- =================================================

    FOREACH v_tabla IN ARRAY ARRAY[
        'cash_derivaciones',
        'cash_intentos',
        'cash_postbacks'
    ]
    LOOP

        FOREACH v_permiso IN ARRAY ARRAY[
            'SELECT',
            'INSERT',
            'UPDATE'
        ]
        LOOP

            IF NOT has_table_privilege(
                'service_role',
                'public.' || v_tabla,
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Falta permiso backend: % - %',
                    v_tabla, v_permiso;

            END IF;

        END LOOP;

        FOREACH v_permiso IN ARRAY ARRAY[
            'DELETE',
            'TRUNCATE',
            'REFERENCES',
            'TRIGGER'
        ]
        LOOP

            IF has_table_privilege(
                'service_role',
                'public.' || v_tabla,
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Permiso backend excesivo: % - %',
                    v_tabla, v_permiso;

            END IF;

        END LOOP;

    END LOOP;

    RAISE NOTICE
        'SQL-17 OK: permisos minimos del backend';


    -- =================================================
    -- SQL-18: PROTECCION DE SECUENCIA
    -- =================================================

    FOREACH v_rol IN ARRAY ARRAY[
        'anon',
        'authenticated'
    ]
    LOOP

        FOREACH v_permiso IN ARRAY ARRAY[
            'USAGE',
            'SELECT',
            'UPDATE'
        ]
        LOOP

            IF has_sequence_privilege(
                v_rol,
                'public.cash_affiliate_user_id_seq',
                v_permiso
            ) THEN

                RAISE EXCEPTION
                    'Permiso indebido en secuencia: % - %',
                    v_rol, v_permiso;

            END IF;

        END LOOP;

    END LOOP;

    IF NOT has_sequence_privilege(
        'service_role',
        'public.cash_affiliate_user_id_seq',
        'USAGE'
    ) OR has_sequence_privilege(
        'service_role',
        'public.cash_affiliate_user_id_seq',
        'UPDATE'
    ) OR has_sequence_privilege(
        'service_role',
        'public.cash_affiliate_user_id_seq',
        'SELECT'
    ) THEN

        RAISE EXCEPTION
            'SQL-18 FALLIDO: permisos secuencia backend';

    END IF;

    RAISE NOTICE
        'SQL-18 OK: secuencia protegida';


    -- =================================================
    -- RESULTADO FINAL
    -- =================================================

    RAISE NOTICE
        '========================================';

    RAISE NOTICE
        'RESULTADO FINAL: 18 DE 18 PRUEBAS APROBADAS';

    RAISE NOTICE
        '========================================';

END;
$$;
