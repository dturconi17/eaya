
export type EquifaxEnvironment =
    | "sandbox"
    | "test"
    | "live";

export type EquifaxVerificationStatus =
    | "pendiente"
    | "consultando"
    | "completado"
    | "error"
    | "requiere_revision";

export interface EquifaxProductData {
    productName: string;
    productOrch: string;
    configuration: string;
    customer: string;
    model: string;
}

export interface EquifaxExecutionRequest {
    applicants: {
        primaryConsumer: {
            personalInformation: {
                entityKey: string;
            };
        };
    };
    productData: EquifaxProductData;
}

export interface EquifaxRule {
    regla: string;
    glosa: string;
}

export interface EquifaxRulesEditor {
    decision?: string;
    score?: number;
    reglas?: EquifaxRule[];
}

export interface EquifaxExecutionResponse {
    transactionId: string;
    status: string;
    rulesEditor?: EquifaxRulesEditor;
    originalTransactionId?: string;
}

export interface EquifaxExecutionResult {
    ambiente: EquifaxEnvironment;
    httpStatus: number;
    duracionMs: number;
    respuesta: EquifaxExecutionResponse;
}

// ======================================================
// EAYA - Equifax TEST / UAT
// Contrato de ejecución específico del proveedor
// EQ-04.3.3
// ======================================================

export interface EquifaxTestProductData
    extends EquifaxProductData {

    sector: string;
    billTo: string;
    shipTo: string;
    formatReport: string;
    producto: string;
}

export interface EquifaxTestPersonalInformation {
    documento: number;
    nombre: string;
    sexo: string;
}

export interface EquifaxTestExecutionRequest {

    applicants: {
        primaryConsumer: {
            variablesDeEntrada: Record<string, never>;

            personalInformation:
                EquifaxTestPersonalInformation;
        };
    };

    productData: EquifaxTestProductData;
}
// ======================================================
// EAYA - Equifax TEST / UAT
// Contrato normalizado de respuesta
// EQ-04.5.2
// ======================================================

export type EquifaxTestResponseErrorCode =
    | "INVALID_RESPONSE"
    | "INVALID_TRANSACTION_ID"
    | "INVALID_ORIGINAL_TRANSACTION_ID"
    | "UNCONFIRMED_PROVIDER_STATUS"
    | "INVALID_CREDIT_RESULT";

export interface EquifaxTestResponseValid {

    valido: true;

    ambiente: "test";

    estadoProveedor: "completed";

    transactionId: string;

    originalTransactionId?: string;

    decisionCrediticia: string;

    scoreCrediticio: number;
}

export interface EquifaxTestResponseInvalid {

    valido: false;

    ambiente: "test";

    estado: "requiere_revision";

    codigoError: EquifaxTestResponseErrorCode;

    transactionId?: string;

    originalTransactionId?: string;
}

export type EquifaxTestNormalizedResponse =
    | EquifaxTestResponseValid
    | EquifaxTestResponseInvalid;

// ======================================================
// EAYA - Equifax TEST / UAT
// Contrato de ejecucion integrada
// EQ-04.6.2
// ======================================================

export type EquifaxTestExecutionErrorCode =
    | "CONFIG_CHANGED"
    | "OAUTH_ERROR"
    | "INVALID_ACCESS_TOKEN"
    | "NETWORK_OR_TIMEOUT"
    | "HTTP_ERROR"
    | "INVALID_JSON";

export interface EquifaxTestExecutionResult {

    ambiente: "test";

    simulado: true;

    habilitaContratacion: false;

    httpStatus: number;

    duracionMs: number;

    respuesta: EquifaxTestNormalizedResponse;
}
