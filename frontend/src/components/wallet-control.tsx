"use client";

import { ChevronDown, Copy, ExternalLink, LoaderCircle, LogOut, Wallet } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useAccount, useBalance, useConnect, useConnectors, useDisconnect } from "wagmi";
import { Button } from "@/components/ui";
import { LOCAL_WALLET, unichainSepolia } from "@/lib/protocol/chain";
import { useEnsureUnichainSepolia } from "@/lib/protocol/useEnsureChain";
import { formatAddress, formatEth } from "@/lib/protocol/format";
import { cn, errorMessage } from "@/lib/utils";
import { METAMASK_EXTENSION_ID } from "@/lib/wagmi";

function useClickOutside(onOutside: () => void) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const handler = (event: MouseEvent) => {
      if (ref.current && !ref.current.contains(event.target as Node)) onOutside();
    };
    const onKey = (event: KeyboardEvent) => event.key === "Escape" && onOutside();
    document.addEventListener("mousedown", handler);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", handler);
      document.removeEventListener("keydown", onKey);
    };
  }, [onOutside]);
  return ref;
}

type Step = "idle" | "account" | "network";

class MissingMetaMaskError extends Error {
  constructor() {
    super("MetaMask isn't installed in this browser. Use Chrome, Brave, Firefox or Edge with the MetaMask extension.");
  }
}

/**
 * Connect / network / account menu, used in the header and inline in forms.
 *
 * "Connect wallet" is one click that ends on Unichain Sepolia: it asks
 * MetaMask for the account, then (only if needed) adds the network and
 * switches to it. Each request waits for the previous one, so MetaMask never
 * has two prompts open at once.
 */
export function WalletControl({ className, block = false }: { className?: string; block?: boolean }) {
  const { address, isConnected, chainId } = useAccount();
  const connectors = useConnectors();
  const { connectAsync } = useConnect();
  const { disconnect } = useDisconnect();
  const ensureChain = useEnsureUnichainSepolia();
  const { data: balance } = useBalance({
    address,
    chainId: unichainSepolia.id,
    query: { enabled: Boolean(address), refetchInterval: 12000 },
  });

  const [open, setOpen] = useState(false);
  const [copied, setCopied] = useState(false);
  const [step, setStep] = useState<Step>("idle");
  const [failure, setFailure] = useState<unknown>(null);
  const ref = useClickOutside(() => setOpen(false));

  /** Adds Unichain Sepolia to MetaMask if it's missing, then switches to it. */
  const ensureNetwork = async () => {
    setStep("network");
    await ensureChain();
  };

  const run = async (task: () => Promise<void>) => {
    setFailure(null);
    try {
      await task();
    } catch (err) {
      console.error("[wallet]", err);
      setFailure(err);
    } finally {
      setStep("idle");
    }
  };

  /** Local fork only: connect the built-in test wallet (Anvil signs for it), no MetaMask involved. */
  const connectLocal = () =>
    run(async () => {
      const connector = connectors.find((c) => c.id === "mock");
      if (!connector) throw new Error("The local test wallet isn't configured (NEXT_PUBLIC_LOCAL_WALLET).");
      setStep("account");
      await connectAsync({ connector, chainId: unichainSepolia.id });
    });

  const connectMetaMask = () =>
    run(async () => {
      const hasExtension = Boolean((window as { ethereum?: { isMetaMask?: boolean } }).ethereum?.isMetaMask);
      const connector = connectors.find((c) => c.id === METAMASK_EXTENSION_ID);
      if (!hasExtension || !connector) throw new MissingMetaMaskError();

      setStep("account");
      const result = await connectAsync({ connector });
      if (result.chainId !== unichainSepolia.id) await ensureNetwork();
    });

  const busy = step !== "idle";
  const busyLabel = !block
    ? "Check MetaMask…"
    : step === "account"
      ? "Approve the connection in MetaMask…"
      : "Approve Unichain Sepolia in MetaMask…";
  const failureNote = failure ? (
    <p
      role="alert"
      className={cn(
        "text-xs leading-relaxed text-lapsed",
        block ? "mt-2" : "absolute right-0 top-full z-50 mt-2 w-72 rounded-xl border border-line-strong bg-raised p-3 shadow-2xl shadow-black/50",
      )}
    >
      {errorMessage(failure)}
      {failure instanceof MissingMetaMaskError ? (
        <>
          {" "}
          <a href="https://metamask.io/download/" target="_blank" rel="noopener noreferrer" className="underline underline-offset-2">
            Get MetaMask
          </a>
        </>
      ) : null}
    </p>
  ) : null;

  if (!isConnected || !address) {
    return (
      <div className={cn("relative", block && "w-full", className)}>
        <Button
          variant="primary"
          size={block ? "lg" : "md"}
          className={cn(block && "w-full")}
          onClick={LOCAL_WALLET ? connectLocal : connectMetaMask}
          disabled={busy}
        >
          {busy ? <LoaderCircle className="size-4 animate-spin" /> : <Wallet className="size-4" />}
          {busy ? busyLabel : LOCAL_WALLET ? "Use local test wallet" : "Connect wallet"}
        </Button>
        {failureNote}
      </div>
    );
  }

  // Connected, but MetaMask is on another network (e.g. after switching in MetaMask, or on reload).
  if (chainId !== unichainSepolia.id) {
    return (
      <div className={cn("relative", block && "w-full", className)}>
        <Button
          variant="warning"
          size={block ? "lg" : "md"}
          className={cn(block && "w-full")}
          onClick={() => run(ensureNetwork)}
          disabled={busy}
        >
          {busy ? <LoaderCircle className="size-4 animate-spin" /> : null}
          {busy ? busyLabel : `Switch to ${unichainSepolia.name}`}
        </Button>
        {failureNote}
      </div>
    );
  }

  return (
    <div ref={ref} className={cn("relative", className)}>
      <button
        onClick={() => setOpen((v) => !v)}
        aria-expanded={open}
        aria-haspopup="menu"
        className="flex h-10 items-center gap-3 rounded-xl border border-line-strong bg-raised pl-3 pr-2.5 text-sm hover:border-accent/50"
      >
        <span className="live-dot size-2 rounded-full bg-active" aria-hidden />
        <span className="tnum hidden text-xs text-muted sm:inline">
          {balance ? `${formatEth(balance.value, 4)} ETH` : "—"}
        </span>
        <span className="tnum text-xs">{formatAddress(address)}</span>
        <ChevronDown className="size-4 text-muted" />
      </button>

      {open ? (
        <div
          role="menu"
          className="absolute right-0 z-50 mt-2 w-60 rounded-xl border border-line-strong bg-raised p-1.5 shadow-2xl shadow-black/50"
        >
          <p className="px-3 pb-2 pt-1.5 text-xs text-muted">Connected to Unichain Sepolia</p>
          <button
            role="menuitem"
            onClick={async () => {
              await navigator.clipboard.writeText(address);
              setCopied(true);
              setTimeout(() => setCopied(false), 1500);
            }}
            className="flex w-full items-center gap-3 rounded-lg px-3 py-2 text-sm hover:bg-line"
          >
            <Copy className="size-4 text-muted" /> {copied ? "Copied" : "Copy address"}
          </button>
          <a
            role="menuitem"
            href={`${unichainSepolia.blockExplorers.default.url}/address/${address}`}
            target="_blank"
            rel="noopener noreferrer"
            className="flex w-full items-center gap-3 rounded-lg px-3 py-2 text-sm hover:bg-line"
          >
            <ExternalLink className="size-4 text-muted" /> View on Uniscan
          </a>
          <button
            role="menuitem"
            onClick={() => {
              disconnect();
              setOpen(false);
            }}
            className="flex w-full items-center gap-3 rounded-lg px-3 py-2 text-sm text-lapsed hover:bg-line"
          >
            <LogOut className="size-4" /> Disconnect
          </button>
        </div>
      ) : null}
    </div>
  );
}

/** True once the wallet is connected and on the right network. */
export function useWalletReady() {
  const { isConnected, chainId } = useAccount();
  return isConnected && chainId === unichainSepolia.id;
}
