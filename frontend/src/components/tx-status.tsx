"use client";

import { CheckCircle2, CircleAlert, LoaderCircle } from "lucide-react";
import type { Hash } from "viem";
import { unichainSepolia } from "@/lib/protocol/chain";
import { errorMessage } from "@/lib/utils";

const explorer = unichainSepolia.blockExplorers.default.url;

/** One status line for a write: waiting for wallet → confirming → done / failed. */
export function TxStatus({
  isPending,
  isConfirming,
  isSuccess,
  hash,
  error,
  successText,
}: {
  isPending: boolean;
  isConfirming: boolean;
  isSuccess: boolean;
  hash?: Hash;
  error?: unknown;
  successText: string;
}) {
  const link = hash ? (
    <a href={`${explorer}/tx/${hash}`} target="_blank" rel="noopener noreferrer" className="underline underline-offset-2 hover:text-text">
      View transaction
    </a>
  ) : null;

  if (isPending) {
    return (
      <p className="flex items-center gap-2 text-xs text-muted">
        <LoaderCircle className="size-3.5 animate-spin" /> Confirm in your wallet
      </p>
    );
  }
  if (isConfirming) {
    return (
      <p className="flex items-center gap-2 text-xs text-muted">
        <LoaderCircle className="size-3.5 animate-spin" /> Waiting for confirmation · {link}
      </p>
    );
  }
  if (error) {
    return (
      <p className="flex items-start gap-2 text-xs text-lapsed">
        <CircleAlert className="mt-px size-3.5 shrink-0" /> {errorMessage(error)}
      </p>
    );
  }
  if (isSuccess) {
    return (
      <p className="flex items-center gap-2 text-xs text-active">
        <CheckCircle2 className="size-3.5" /> {successText} · {link}
      </p>
    );
  }
  return null;
}
