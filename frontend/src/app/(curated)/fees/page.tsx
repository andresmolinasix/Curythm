import type { Metadata } from "next";
import { FeesScreen } from "@/components/curated/fees-screen";

export const metadata: Metadata = { title: "Fees and toxic flow" };

export default function FeesPage() {
  return <FeesScreen />;
}
