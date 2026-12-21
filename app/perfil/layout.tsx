import CRMAuthGuard from "@/app/components/CRMAuthGuard";

export default function PerfilLayout({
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