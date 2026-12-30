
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
