import type { Metadata } from "next";
import { SafetyScreen } from "@/components/curated/safety-screen";

export const metadata: Metadata = { title: "Oracle and safety" };

export default function SafetyPage() {
  return <SafetyScreen />;
}
