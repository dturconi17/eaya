import CRMAuthGuard from "@/app/components/CRMAuthGuard";

export default function CompletarPerfilLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <CRMAuthGuard>
      {children}
    </CRMAuthGuard>
  );
}