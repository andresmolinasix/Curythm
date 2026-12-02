"use client";

import { ChevronDown, Copy, ExternalLink, LoaderCircle, LogOut, Wallet } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useAccount, useBalance, useConnect, useConnectors, useDisconnect, useSwitchChain } from "wagmi";
import { Button } from "@/components/ui";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatAddress, formatEth } from "@/lib/protocol/format";
import { cn, errorMessage } from "@/lib/utils";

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

/** Connect / switch network / account menu, used in the header and inline in forms. */
export function WalletControl({ className, block = false }: { className?: string; block?: boolean }) {
  const { address, isConnected, chainId } = useAccount();
  const connectors = useConnectors();
  const { connect, isPending, error, variables } = useConnect();
  const { disconnect } = useDisconnect();
  const { switchChain, isPending: isSwitching } = useSwitchChain();
  const { data: balance } = useBalance({
    address,
    chainId: unichainSepolia.id,
    query: { enabled: Boolean(address), refetchInterval: 12000 },
  });

  const [open, setOpen] = useState(false);
  const [copied, setCopied] = useState(false);
  const ref = useClickOutside(() => setOpen(false));

  // Wallets announced via EIP-6963 plus the generic connectors; drop duplicates by name
  // and hide the generic "Injected" entry once a named browser wallet is present.
  const options = connectors.filter(
    (connector, index, all) => all.findIndex((c) => c.name === connector.name) === index,
  );
  const hasNamedInjected = options.some((c) => c.type === "injected" && c.id !== "injected");
  const wallets = options.filter((c) => !(c.id === "injected" && hasNamedInjected));

  if (!isConnected || !address) {
    return (
      <div ref={ref} className={cn("relative", block && "w-full", className)}>
        <Button
          variant="primary"
          size={block ? "lg" : "md"}
          className={cn(block && "w-full")}
          onClick={() => setOpen((v) => !v)}
          disabled={isPending}
          aria-expanded={open}
          aria-haspopup="menu"
        >
          {isPending ? <LoaderCircle className="size-4 animate-spin" /> : <Wallet className="size-4" />}
          {isPending ? "Connecting…" : "Connect wallet"}
        </Button>

        {open ? (
          <div
            role="menu"
            className={cn(
              "absolute z-50 mt-2 w-64 rounded-xl border border-line-strong bg-raised p-1.5 shadow-2xl shadow-black/50",
              block ? "left-0" : "right-0",
            )}
          >
            {wallets.map((connector) => (
              <button
                key={connector.uid}
                role="menuitem"
                onClick={() => {
                  connect({ connector, chainId: unichainSepolia.id });
                  setOpen(false);
                }}
                className="flex w-full items-center gap-3 rounded-lg px-3 py-2.5 text-left text-sm hover:bg-line"
              >
                {connector.icon ? (
                  // eslint-disable-next-line @next/next/no-img-element
                  <img src={connector.icon} alt="" className="size-5 rounded" />
                ) : (
                  <Wallet className="size-5 text-muted" />
                )}
                {connector.id === "injected" ? "Browser wallet" : connector.name}
                {isPending && variables?.connector === connector ? (
                  <LoaderCircle className="ml-auto size-4 animate-spin text-muted" />
                ) : null}
              </button>
            ))}
            <a
              href="https://metamask.io/download/"
              target="_blank"
              rel="noopener noreferrer"
              className="mt-1 block border-t border-line px-3 pb-1.5 pt-2.5 text-xs text-muted hover:text-text"
            >
              No wallet yet? Install MetaMask
            </a>
          </div>
        ) : null}

        {error ? <p className="mt-2 max-w-xs text-xs text-lapsed">{errorMessage(error)}</p> : null}
      </div>
    );
  }

  if (chainId !== unichainSepolia.id) {
    return (
      <Button
        variant="warning"
        size={block ? "lg" : "md"}
        className={cn(block && "w-full", className)}
        onClick={() => switchChain({ chainId: unichainSepolia.id })}
        disabled={isSwitching}
      >
        {isSwitching ? <LoaderCircle className="size-4 animate-spin" /> : null}
        {isSwitching ? "Switching…" : "Switch to Unichain Sepolia"}
      </Button>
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
        <span className="tnum hidden font-mono text-xs text-muted sm:inline">
          {balance ? `${formatEth(balance.value, 4)} ETH` : "—"}
        </span>
        <span className="font-mono text-xs">{formatAddress(address)}</span>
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
