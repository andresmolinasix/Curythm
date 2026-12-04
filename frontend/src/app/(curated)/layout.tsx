import { CuratedShell } from "@/components/curated/curated-shell";
import { CuratedFixtureProvider } from "@/lib/curated/store";

/** Curated liquidity: vault, strategy and swap pages share one rail, ticker and fixture world. */
export default function CuratedLayout({ children }: { children: React.ReactNode }) {
  return (
    <CuratedFixtureProvider>
      <CuratedShell>{children}</CuratedShell>
    </CuratedFixtureProvider>
  );
}
