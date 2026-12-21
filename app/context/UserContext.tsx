"use client";

import {
  createContext,
  useContext,
  useEffect,
  useState,
  useCallback,
  useRef,
} from "react";

import { supabase } from "@/lib/supabase";

const PROFILE_CHECK_INTERVAL = 30_000;
const PROFILE_CHECK_TIMEOUT = 10_000;

type AuthStatus =
  | "loading"
  | "authenticated"
  | "unauthenticated"
  | "blocked"
  | "error";

type UserContextType = {
  user: any;
  profile: any;
  role: string | null;
  loading: boolean;
  authStatus: AuthStatus;
  refreshProfile: () => Promise<void>;
};

const UserContext = createContext<UserContextType>({
  user: null,
  profile: null,
  role: null,
  loading: true,
  authStatus: "loading",
  refreshProfile: async () => { },
});

export function UserProvider({
  children,
}: {
  children: React.ReactNode;
}) {
  const [user, setUser] = useState<any>(null);
  const [profile, setProfile] = useState<any>(null);

  const [authStatus, setAuthStatus] =
    useState<AuthStatus>("loading");

  const currentUserRef = useRef<any>(null);
  const blockedUserRef = useRef<string | null>(null);
  const requestVersion = useRef(0);
  const mountedRef = useRef(false);

  const activeRequestRef =
    useRef<AbortController | null>(null);

  // ==========================================
  // LIMPIAR CONTEXTO
  // ==========================================

  const clearContext = useCallback(
    (status: AuthStatus) => {
      requestVersion.current += 1;

      activeRequestRef.current?.abort();
      activeRequestRef.current = null;

      currentUserRef.current = null;

      setUser(null);
      setProfile(null);
      setAuthStatus(status);
    },
    []
  );

  // ==========================================
  // BLOQUEAR USUARIO NO AUTORIZADO
  // ==========================================

  const blockSession = useCallback(
    async (userId: string) => {
      blockedUserRef.current = userId;

      // Primero bloqueamos el acceso visual.
      clearContext("blocked");

      // Después intentamos cerrar la sesión.
      try {
        const { error } = await supabase.auth.signOut({
          scope: "local",
        });

        if (error) {
          console.error(
            "No se pudo cerrar la sesión local."
          );
        }
      } catch {
        console.error(
          "Error durante el cierre de sesión."
        );
      }
    },
    [clearContext]
  );

  // ==========================================
  // VALIDAR PERFIL
  // ==========================================

  const fetchProfile = useCallback(
    async (currentUser: any) => {
      if (
        !mountedRef.current ||
        !currentUser?.id ||
        blockedUserRef.current === currentUser.id
      ) {
        return;
      }

      if (
        currentUserRef.current?.id !== currentUser.id
      ) {
        return;
      }

      const version = ++requestVersion.current;

      activeRequestRef.current?.abort();

      const controller = new AbortController();

      activeRequestRef.current = controller;

      const timeout = window.setTimeout(() => {
        controller.abort();
      }, PROFILE_CHECK_TIMEOUT);

      const isCurrentRequest = () =>
        mountedRef.current &&
        version === requestVersion.current &&
        currentUserRef.current?.id === currentUser.id;

      try {
        const { data, error } = await supabase
          .from("profiles")
          .select("*")
          .eq("id", currentUser.id)
          .abortSignal(controller.signal)
          .maybeSingle();

        // Ignorar respuestas de sesiones anteriores.
        if (!isCurrentRequest()) {
          return;
        }

        // Si falla la validación, bloquear el contenido.
        // No asumimos que un error de red sea una baja.
        if (error) {
          setProfile(null);
          setAuthStatus("error");

          console.error(
            "No se pudo validar el perfil."
          );

          return;
        }

        // RLS devuelve cero registros si el usuario
        // fue desactivado o no tiene un perfil válido.
        if (!data || data.activo !== true) {
          await blockSession(currentUser.id);
          return;
        }

        setUser(currentUser);

        setProfile((previous: any) => {
          if (
            previous &&
            JSON.stringify(previous) === JSON.stringify(data)
          ) {
            return previous;
          }

          return data;
        });

        setAuthStatus("authenticated");

      } catch {
        if (!isCurrentRequest()) {
          return;
        }

        setProfile(null);
        setAuthStatus("error");

        console.error(
          "Error verificando la autorización."
        );

      } finally {
        window.clearTimeout(timeout);

        if (
          activeRequestRef.current === controller
        ) {
          activeRequestRef.current = null;
        }
      }
    },
    [blockSession]
  );

  // ==========================================
  // ACTUALIZACION MANUAL DEL PERFIL
  // ==========================================

  const refreshProfile = useCallback(async () => {
    const currentUser = currentUserRef.current;

    if (currentUser) {
      await fetchProfile(currentUser);
    }
  }, [fetchProfile]);

  // ==========================================
  // ESCUCHAR CAMBIOS DE AUTENTICACION
  // ==========================================

  useEffect(() => {
    mountedRef.current = true;

    let authTimer: number | undefined;

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange(
      (event, session) => {
        window.clearTimeout(authTimer);

        if (event === "SIGNED_OUT") {
          blockedUserRef.current = null;

          clearContext("unauthenticated");
          return;
        }

        const nextUser = session?.user ?? null;

        if (!nextUser) {
          clearContext("unauthenticated");
          return;
        }

        if (
          blockedUserRef.current === nextUser.id
        ) {
          clearContext("blocked");
          return;
        }

        const previousUserId =
          currentUserRef.current?.id;

        if (previousUserId !== nextUser.id) {
          requestVersion.current += 1;

          activeRequestRef.current?.abort();

          setProfile(null);
          setAuthStatus("loading");
        }

        currentUserRef.current = nextUser;

        setUser(nextUser);

        // Ejecutar fuera del callback de Supabase
        // para evitar bloqueos internos de Auth.
        authTimer = window.setTimeout(() => {
          void fetchProfile(nextUser);
        }, 0);
      }
    );

    return () => {
      mountedRef.current = false;

      requestVersion.current += 1;

      activeRequestRef.current?.abort();

      window.clearTimeout(authTimer);

      subscription.unsubscribe();
    };
  }, [clearContext, fetchProfile]);

  // ==========================================
  // VALIDACION PERIODICA
  // ==========================================

  useEffect(() => {
    const validateSession = () => {
      if (
        currentUserRef.current &&
        !activeRequestRef.current
      ) {
        void refreshProfile();
      }
    };

    const interval = window.setInterval(
      validateSession,
      PROFILE_CHECK_INTERVAL
    );

    const handleVisibility = () => {
      if (document.visibilityState === "visible") {
        validateSession();
      }
    };

    window.addEventListener(
      "focus",
      validateSession
    );

    document.addEventListener(
      "visibilitychange",
      handleVisibility
    );

    return () => {
      window.clearInterval(interval);

      window.removeEventListener(
        "focus",
        validateSession
      );

      document.removeEventListener(
        "visibilitychange",
        handleVisibility
      );
    };
  }, [refreshProfile]);

  return (
    <UserContext.Provider
      value={{
        user,
        profile,
        role: profile?.role ?? null,
        loading: authStatus === "loading",
        authStatus,
        refreshProfile,
      }}
    >
      {children}
    </UserContext.Provider>
  );
}

export const useUser = () => useContext(UserContext);