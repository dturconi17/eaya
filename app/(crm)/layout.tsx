import { SidebarMenu } from "@/app/components/SidebarMenu";
import CRMAuthGuard from "@/app/components/CRMAuthGuard";

import styles from "./layout.module.css";

export default function CRMLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <CRMAuthGuard>
      <div className={styles.crmLayout}>
        <SidebarMenu />

        <div className={styles.crmContent}>
          {children}
        </div>
      </div>
    </CRMAuthGuard>
  );
}