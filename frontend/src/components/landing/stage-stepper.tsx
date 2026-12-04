"use client";

import { ChevronDown, ChevronUp } from "lucide-react";
import { useCallback, useEffect, useState } from "react";

type Stage = { el: HTMLElement; label: string };

/** Every element marked `data-stage` (its label in `data-stage-label`), in page order. */
function collect(): Stage[] {
  return Array.from(document.querySelectorAll<HTMLElement>("[data-stage]")).map((el) => ({
    el,
    label: el.dataset.stageLabel ?? el.dataset.stage ?? "",
  }));
}

/** The stage whose top has passed 35% of the viewport most recently. */
function currentIndex(stages: Stage[]): number {
  const line = window.innerHeight * 0.35;
  let idx = 0;
  stages.forEach((s, i) => {
    if (s.el.getBoundingClientRect().top <= line) idx = i;
  });
  return idx;
}

/**
 * Presenter control for the landing page: steps through the stages (hero, the problem, each finding, the
 * architecture) with previous / next, shows where you are, and answers the ← → keys while the page has focus.
 */
export function StageStepper() {
  const [stages, setStages] = useState<Stage[]>([]);
  const [index, setIndex] = useState(0);

  useEffect(() => {
    const found = collect();
    let frame = 0;
    const onScroll = () => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        setStages(found);
        setIndex(currentIndex(found));
      });
    };
    onScroll();
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onScroll);
    return () => {
      cancelAnimationFrame(frame);
      window.removeEventListener("scroll", onScroll);
      window.removeEventListener("resize", onScroll);
    };
  }, []);

  const go = useCallback(
    (to: number) => {
      const target = stages[Math.max(0, Math.min(stages.length - 1, to))];
      target?.el.scrollIntoView({ behavior: "smooth", block: "start" });
    },
    [stages],
  );

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null;
      if (t && (t.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(t.tagName))) return;
      if (e.altKey || e.ctrlKey || e.metaKey) return;
      if (e.key === "ArrowRight") {
        e.preventDefault();
        go(index + 1);
      } else if (e.key === "ArrowLeft") {
        e.preventDefault();
        go(index - 1);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [go, index]);

  if (stages.length < 2) return null;
  const atStart = index === 0;
  const atEnd = index === stages.length - 1;

  return (
    <nav
      aria-label="Presentation stages"
      className="fixed bottom-5 right-5 z-50 flex items-center gap-1 rounded-2xl border border-line-strong bg-panel/90 p-1.5 shadow-[0_12px_40px_rgb(0_0_0/0.5)] backdrop-blur-md"
    >
      <button
        type="button"
        onClick={() => go(index - 1)}
        disabled={atStart}
        aria-label="Previous stage"
        className="grid size-11 place-items-center rounded-xl text-text transition-colors hover:bg-raised disabled:opacity-35 disabled:hover:bg-transparent"
      >
        <ChevronUp className="size-5" />
      </button>
      <p className="w-44 truncate px-1 text-center sm:w-56" aria-live="polite">
        <span className="tnum text-xs text-faint">
          {index + 1} / {stages.length}
        </span>
        <span className="block truncate text-[0.8125rem] font-medium text-text">{stages[index]?.label}</span>
      </p>
      <button
        type="button"
        onClick={() => go(index + 1)}
        disabled={atEnd}
        aria-label="Next stage"
        className="grid size-11 place-items-center rounded-xl bg-lavender text-graphite transition-colors hover:bg-lavender-soft disabled:opacity-35"
      >
        <ChevronDown className="size-5" />
      </button>
    </nav>
  );
}
