import { redirect } from "next/navigation";

// El relevamiento antiguo deja de escribir tablas comerciales.
export default async function RelevamientoClientePage({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  const { id } = await params;
  redirect(`/clientes/${encodeURIComponent(id)}/onboarding/intereses`);
}
