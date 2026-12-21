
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
