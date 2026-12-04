import { AppShell } from "@/components/app-shell";

/**
 * Curated Liquidity Hook screens. Uses the existing app shell until CuratedShell (screens 1–3) lands on this
 * branch; replace this layout with that one when merging.
 */
export default function CuratedLayout({ children }: { children: React.ReactNode }) {
  return <AppShell>{children}</AppShell>;
}
