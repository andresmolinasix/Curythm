import { AppShell } from "@/components/app-shell";

/** The app: navigation rail, live ticker and command menu around every page. */
export default function AppLayout({ children }: { children: React.ReactNode }) {
  return <AppShell>{children}</AppShell>;
}
