import type { Metadata } from "next";
import { OperatorScreen } from "@/components/curated/operator-screen";

export const metadata: Metadata = { title: "Demo operator" };

export default function OperatorPage() {
  return <OperatorScreen />;
}
