import type { Metadata } from "next";
import { StrategyScreen } from "@/components/curated/strategy-screen";

export const metadata: Metadata = { title: "Strategy" };

export default function StrategyPage() {
  return <StrategyScreen />;
}
