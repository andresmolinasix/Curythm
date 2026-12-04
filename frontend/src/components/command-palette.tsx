"use client";

import { useRouter } from "next/navigation";
import { Copy, CornerDownLeft, ExternalLink, Gauge, Layers, Plus, Search, Waves } from "lucide-react";
import { useEffect, useMemo, useState } from "react";
import { useAccount } from "wagmi";
import { COVERAGE_HOOK_ADDRESS } from "@/lib/protocol/addresses";
import { unichainSepolia } from "@/lib/protocol/chain";
import { cn } from "@/lib/utils";

const OPEN_EVENT = "curythm:command-palette";

export function openCommandPalette() {
  window.dispatchEvent(new Event(OPEN_EVENT));
}

interface Item {
  id: string;
  label: string;
  group: "Go to" | "Actions";
  icon: React.ComponentType<{ className?: string }>;
  run: () => void;
}

/** ⌘K / Ctrl K menu to jump between pages and run quick actions. */
export function CommandPalette() {
  const router = useRouter();
  const { address } = useAccount();
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  const [index, setIndex] = useState(0);

  useEffect(() => {
    const show = () => {
      setQuery("");
      setIndex(0);
      setOpen(true);
    };
    const onKey = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        show();
      }
    };
    const onOpen = show;
    window.addEventListener("keydown", onKey);
    window.addEventListener(OPEN_EVENT, onOpen);
    return () => {
      window.removeEventListener("keydown", onKey);
      window.removeEventListener(OPEN_EVENT, onOpen);
    };
  }, []);

  const items = useMemo<Item[]>(() => {
    const explorer = unichainSepolia.blockExplorers.default.url;
    const go = (href: string) => () => router.push(href);
    const list: Item[] = [
      { id: "overview", label: "Overview", group: "Go to", icon: Gauge, run: go("/app") },
      { id: "option", label: "Live option", group: "Go to", icon: Waves, run: go("/option") },
      { id: "open", label: "Open a position", group: "Go to", icon: Plus, run: go("/open") },
      { id: "positions", label: "My positions", group: "Go to", icon: Layers, run: go("/positions") },
      {
        id: "hook",
        label: "View the coverage contract on Uniscan",
        group: "Actions",
        icon: ExternalLink,
        run: () => window.open(`${explorer}/address/${COVERAGE_HOOK_ADDRESS}`, "_blank", "noopener"),
      },
    ];
    if (address) {
      list.push({
        id: "copy",
        label: "Copy my wallet address",
        group: "Actions",
        icon: Copy,
        run: () => navigator.clipboard.writeText(address),
      });
    }
    return list;
  }, [router, address]);

  const filtered = items.filter((item) => item.label.toLowerCase().includes(query.trim().toLowerCase()));

  if (!open) return null;

  const choose = (item: Item | undefined) => {
    if (!item) return;
    setOpen(false);
    item.run();
  };

  return (
    <div className="fixed inset-0 z-50 flex items-start justify-center bg-black/60 px-4 pt-[14vh] backdrop-blur-sm" onMouseDown={() => setOpen(false)}>
      <div
        role="dialog"
        aria-modal="true"
        aria-label="Command menu"
        className="rise w-full max-w-lg overflow-hidden rounded-2xl border border-line-strong bg-panel shadow-2xl shadow-black/60"
        onMouseDown={(e) => e.stopPropagation()}
        onKeyDown={(e) => {
          if (e.key === "Escape") setOpen(false);
          else if (e.key === "ArrowDown") {
            e.preventDefault();
            setIndex((i) => Math.min(i + 1, filtered.length - 1));
          } else if (e.key === "ArrowUp") {
            e.preventDefault();
            setIndex((i) => Math.max(i - 1, 0));
          } else if (e.key === "Enter") {
            e.preventDefault();
            choose(filtered[index]);
          }
        }}
      >
        <div className="flex items-center gap-3 border-b border-line px-4">
          <Search className="size-4 text-faint" />
          <input
            autoFocus
            value={query}
            onChange={(e) => {
              setQuery(e.target.value);
              setIndex(0);
            }}
            placeholder="Go to a page or run an action"
            aria-label="Search commands"
            className="h-12 flex-1 bg-transparent text-sm outline-none placeholder:text-faint"
          />
          <kbd className="rounded-md border border-line-strong px-1.5 tnum text-[0.62rem] text-faint">esc</kbd>
        </div>
        <ul role="listbox" className="max-h-80 overflow-y-auto p-2">
          {filtered.length === 0 ? <li className="px-3 py-6 text-center text-sm text-muted">Nothing matches “{query}”.</li> : null}
          {filtered.map((item, i) => {
            const Icon = item.icon;
            const showGroup = i === 0 || filtered[i - 1].group !== item.group;
            return (
              <li key={item.id}>
                {showGroup ? <p className="eyebrow px-3 pb-1.5 pt-2.5">{item.group}</p> : null}
                <button
                  type="button"
                  role="option"
                  aria-selected={i === index}
                  onMouseEnter={() => setIndex(i)}
                  onClick={() => choose(item)}
                  className={cn(
                    "flex w-full items-center gap-3 rounded-xl px-3 py-2.5 text-left text-sm",
                    i === index ? "bg-lavender text-graphite" : "text-text",
                  )}
                >
                  <Icon className="size-4 shrink-0 opacity-80" />
                  <span className="flex-1">{item.label}</span>
                  {i === index ? <CornerDownLeft className="size-3.5 opacity-60" /> : null}
                </button>
              </li>
            );
          })}
        </ul>
      </div>
    </div>
  );
}
