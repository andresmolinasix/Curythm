import { CuratedShell } from "@/components/curated/curated-shell";
import { CuratedFixtureProvider } from "@/lib/curated/store";

/** The older app pages share the Curythm rail; the previous navigation was not Curythm's and is gone. */
export default function AppLayout({ children }: { children: React.ReactNode }) {
  return (
    <CuratedFixtureProvider>
      <CuratedShell>{children}</CuratedShell>
    </CuratedFixtureProvider>
  );
}
