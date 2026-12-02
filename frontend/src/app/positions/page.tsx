"use client";

import Link from "next/link";
import { Plus } from "lucide-react";
import { useState } from "react";
import { useAccount } from "wagmi";
import { PositionCard } from "@/components/position-card";
import { Button, Panel } from "@/components/ui";
import { NEW_POSITION_TICK_LOWER, NEW_POSITION_TICK_UPPER } from "@/lib/protocol/addresses";
import { usePositions } from "@/lib/protocol/usePositions";

export default function PositionsPage() {
  const { isConnected } = useAccount();
  const { positions, addPosition, removePosition, isTracked } = usePositions();
  const [tokenId, setTokenId] = useState("");
  const [lower, setLower] = useState(String(NEW_POSITION_TICK_LOWER));
  const [upper, setUpper] = useState(String(NEW_POSITION_TICK_UPPER));
  const [formError, setFormError] = useState("");

  const track = (event: React.FormEvent) => {
    event.preventDefault();
    const lo = Number(lower);
    const hi = Number(upper);
    if (!/^\d+$/.test(tokenId.trim())) return setFormError("Enter the position's token ID, digits only.");
    if (!Number.isInteger(lo) || !Number.isInteger(hi) || lo >= hi) {
      return setFormError("The lower tick must be a whole number below the upper tick.");
    }
    const id = BigInt(tokenId.trim());
    addPosition({ tokenId: id, tickLower: lo, tickUpper: hi, label: `Position #${id}` });
    setTokenId("");
    setFormError("");
  };

  return (
    <div className="space-y-6">
      <header className="flex flex-col gap-4 border-b border-line pb-6 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h1 className="font-display text-3xl font-semibold tracking-tight sm:text-4xl">My positions</h1>
          <p className="mt-2 max-w-xl text-muted">
            Coverage status, impermanent loss and what the reserve owes you, read live from the contracts.
            {isConnected ? null : " Connect your wallet to see the positions you've opened."}
          </p>
        </div>
        <Link href="/open">
          <Button variant="primary">
            <Plus className="size-4" /> Open a position
          </Button>
        </Link>
      </header>

      <div className="grid gap-4 lg:grid-cols-2">
        {positions.map((p) => (
          <PositionCard
            key={p.tokenId.toString()}
            position={p}
            onRemove={isTracked(p.tokenId) ? () => removePosition(p.tokenId) : undefined}
          />
        ))}
      </div>

      <Panel title="Track a position opened somewhere else">
        <form onSubmit={track} className="grid gap-3 sm:grid-cols-[1.4fr_1fr_1fr_auto] sm:items-end">
          <Field label="Token ID" value={tokenId} onChange={setTokenId} placeholder="e.g. 7752" />
          <Field label="Lower tick" value={lower} onChange={setLower} />
          <Field label="Upper tick" value={upper} onChange={setUpper} />
          <Button type="submit">Track position</Button>
        </form>
        <p className="mt-3 text-xs text-faint">
          The ticks must match the position exactly; positions opened here use {NEW_POSITION_TICK_LOWER} to{" "}
          {NEW_POSITION_TICK_UPPER}. Tracked positions are saved in this browser for the connected wallet.
        </p>
        {formError ? <p className="mt-2 text-xs text-lapsed">{formError}</p> : null}
      </Panel>
    </div>
  );
}

function Field({
  label,
  value,
  onChange,
  placeholder,
}: {
  label: string;
  value: string;
  onChange: (v: string) => void;
  placeholder?: string;
}) {
  return (
    <label className="block">
      <span className="text-xs text-muted">{label}</span>
      <input
        value={value}
        onChange={(e) => onChange(e.target.value)}
        placeholder={placeholder}
        inputMode="numeric"
        className="tnum mt-1.5 h-10 w-full rounded-xl border border-line-strong bg-ink px-3 font-mono text-sm outline-none placeholder:text-faint focus:border-accent"
      />
    </label>
  );
}
