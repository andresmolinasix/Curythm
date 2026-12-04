import type { Metadata } from "next";
import { VaultScreen } from "@/components/curated/vault-screen";

export const metadata: Metadata = { title: "Vault" };

export default function VaultPage() {
  return <VaultScreen />;
}
