"use client";

import { useRef } from "react";
import gsap from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import { useGSAP } from "@gsap/react";

gsap.registerPlugin(ScrollTrigger, useGSAP);

/**
 * Scroll-driven entrance for the problem section. Every `[data-motion-block]`
 * plays one timeline the first time it enters the viewport: text rises, then
 * the chart marks animate according to their data attributes (see charts.tsx).
 *
 * Nothing runs under `prefers-reduced-motion: reduce`; the markup is already in
 * its final state, so the page reads the same without animation or without JS.
 */
export function ScrollMotion({ children, className }: { children: React.ReactNode; className?: string }) {
  const scope = useRef<HTMLDivElement>(null);

  useGSAP(
    () => {
      const mm = gsap.matchMedia();
      mm.add("(prefers-reduced-motion: no-preference)", () => {
        for (const block of gsap.utils.toArray<HTMLElement>("[data-motion-block]")) {
          const q = <T extends Element>(sel: string) => Array.from(block.querySelectorAll<T>(sel));
          const tl = gsap.timeline({
            defaults: { ease: "power3.out" },
            scrollTrigger: { trigger: block, start: "top 78%", once: true },
          });

          const reveal = q<HTMLElement>("[data-reveal]");
          if (reveal.length) tl.from(reveal, { y: 20, autoAlpha: 0, duration: 0.7, stagger: 0.08 });

          const growLeft = q<SVGElement>('[data-grow-x="left"]');
          if (growLeft.length) tl.from(growLeft, { scaleX: 0, transformOrigin: "0% 50%", duration: 1, stagger: 0.12 }, "<0.15");

          const growRight = q<SVGElement>('[data-grow-x="right"]');
          if (growRight.length) tl.from(growRight, { scaleX: 0, transformOrigin: "100% 50%", duration: 1.1, stagger: 0.15 }, "<");

          const growY = q<SVGElement>("[data-grow-y]");
          if (growY.length) tl.from(growY, { scaleY: 0, transformOrigin: "50% 100%", duration: 1, stagger: 0.12 }, "<0.1");

          const pops = q<Element>("[data-pop]");
          if (pops.length) {
            tl.from(
              pops,
              { scale: 0, autoAlpha: 0, transformOrigin: "50% 50%", duration: 0.45, ease: "back.out(2)", stagger: { amount: 0.9, from: "start" } },
              "<0.1",
            );
          }

          for (const path of q<SVGPathElement>("[data-draw]")) {
            const length = path.getTotalLength();
            tl.fromTo(
              path,
              { strokeDasharray: length, strokeDashoffset: length },
              { strokeDashoffset: 0, duration: 1.4, ease: "power2.inOut", clearProps: "strokeDasharray,strokeDashoffset" },
              "<0.1",
            );
          }

          for (const el of q<SVGElement>("[data-shift-x]")) {
            tl.from(el, { x: Number(el.dataset.shiftX ?? 0), duration: 1.3, ease: "power2.inOut" }, "<0.1");
          }

          for (const el of q<HTMLElement>("[data-count]")) {
            const to = Number(el.dataset.count);
            const decimals = Number(el.dataset.decimals ?? 0);
            const prefix = el.dataset.prefix ?? "";
            const suffix = el.dataset.suffix ?? "";
            const counter = { v: 0 };
            tl.to(
              counter,
              {
                v: to,
                duration: 1.4,
                ease: "power2.out",
                onUpdate: () => {
                  el.textContent = `${prefix}${counter.v.toFixed(decimals)}${suffix}`;
                },
              },
              "<",
            );
          }

          const fades = q<Element>("[data-fade]");
          if (fades.length) tl.from(fades, { autoAlpha: 0, duration: 0.6, stagger: 0.06 }, "-=0.5");
        }
      });
      return () => mm.revert();
    },
    { scope },
  );

  return (
    <div ref={scope} className={className}>
      {children}
    </div>
  );
}
