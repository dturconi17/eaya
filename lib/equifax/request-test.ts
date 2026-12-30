
import "server-only";

import {
    EquifaxConfigError,
    getEquifaxTestCommercialConfig,
    getEquifaxTestAllowedDocuments,
} from "./config";

import type {
    EquifaxTestExecutionRequest,
} from "./types";

/**
 * Valida un documento autorizado para Equifax TEST.
 *
 * No consulta al proveedor ni accede a Supabase.
 */
function validateTestDocument(
    documento: number
): number {

    if (
        typeof documento !== "number" ||
        !Number.isSafeInteger(documento) ||
        documento <= 0
    ) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Documento Equifax TEST inválido."
        );
    }

    const allowedDocuments =
        getEquifaxTestAllowedDocuments();

    if (!allowedDocuments.includes(documento)) {
        throw new EquifaxConfigError(
            "CONFIG_ERROR",
            "Documento no autorizado para Equifax TEST."
        );
    }

    return documento;
}

/**
 * Construye el payload comercial EAYA para UAT.
 *
 * No ejecuta solicitudes HTTP.
 * No obtiene tokens OAuth.
 * No modifica operaciones comerciales.
 */
export function buildEquifaxTestRequest(
    documento: number
): EquifaxTestExecutionRequest {

    const config =
        getEquifaxTestCommercialConfig();

    const authorizedDocument =
        validateTestDocument(documento);

    return {
        applicants: {
            primaryConsumer: {
                variablesDeEntrada: {},

                personalInformation: {
                    documento: authorizedDocument,
                    nombre: "",
                    sexo: "",
                },
            },
        },

        productData: {
            sector: config.product.sector,

            billTo: config.product.billTo,

            shipTo: config.product.shipTo,

            formatReport:
                config.product.formatReport,

            producto: config.product.producto,

            productName:
                config.product.productName,

            productOrch:
                config.product.productOrch,

            configuration:
                config.product.configuration,

            customer: config.product.customer,

            model: config.product.model,
        },
    };
}
