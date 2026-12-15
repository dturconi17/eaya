"use client";

import { useEffect } from "react";
import {
  useRouter,
  usePathname,
} from "next/navigation";

import { useUser } from "@/app/context/UserContext";

export default function CRMAuthGuard({
  children,
}: {
  children: React.ReactNode;
}) {
  const router = useRouter();
  const pathname = usePathname();

  const {
    user,
    profile,
    authStatus,
    refreshProfile,
  } = useUser();

  // ==========================================
  // VALIDAR AL CAMBIAR DE PANTALLA
  // ==========================================

  useEffect(() => {
    void refreshProfile();
  }, [pathname, refreshProfile]);

  // ==========================================
  // REDIRECCIONAR SESIONES NO AUTORIZADAS
  // ==========================================

  useEffect(() => {
    if (
      authStatus === "unauthenticated" ||
      authStatus === "blocked"
    ) {
      router.replace("/login");
    }
  }, [authStatus, router]);

  // ==========================================
  // ERROR TEMPORAL DE VALIDACION
  // ==========================================

  if (authStatus === "error") {
    return (
      <div
        style={{
          minHeight: "100vh",
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          justifyContent: "center",
          gap: "16px",
          padding: "24px",
          textAlign: "center",
        }}
      >
        <h2>No pudimos validar tu sesión</h2>

        <p>
          Verificá tu conexión e intentá nuevamente.
        </p>

        <button
          onClick={() => {
            void refreshProfile();
          }}
          style={{
            padding: "10px 20px",
            border: "1px solid #d1d5db",
            borderRadius: "8px",
            cursor: "pointer",
          }}
        >
          Reintentar
        </button>
      </div>
    );
  }

  // ==========================================
  // BLOQUEAR CONTENIDO NO AUTORIZADO
  // ==========================================

  if (
    authStatus !== "authenticated" ||
    !user ||
    !profile ||
    profile.activo !== true ||
    profile.id !== user.id
  ) {
    return (
      <div
        style={{
          minHeight: "100vh",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          padding: "24px",
        }}
      >
        <p>
          {authStatus === "loading"
            ? "Validando sesión..."
            : "Redireccionando al inicio de sesión..."}
        </p>
      </div>
    );
  }

  return <>{children}</>;
}