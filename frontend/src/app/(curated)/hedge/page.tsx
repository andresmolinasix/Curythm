import type { Metadata } from "next";
import { HedgeScreen } from "@/components/curated/hedge-screen";

export const metadata: Metadata = { title: "Hedge" };

export default function HedgePage() {
  return <HedgeScreen />;
}
