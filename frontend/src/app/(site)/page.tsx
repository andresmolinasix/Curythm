import { ArchitectureSection } from "@/components/landing/architecture-section";
import { Hero } from "@/components/landing/hero";
import { LandingNav } from "@/components/landing/landing-nav";
import { ProblemSection } from "@/components/landing/problem/problem-section";
import { StageStepper } from "@/components/landing/stage-stepper";

/** The landing page: the story first, then the way into the app. Sections below the hero come next. */
export default function LandingPage() {
  return (
    <>
      <LandingNav />
      <main>
        <Hero />
        <ProblemSection />
        <ArchitectureSection />
      </main>
      <StageStepper />
    </>
  );
}
