import { cn } from "@/lib/utils";

export function Panel({
  title,
  aside,
  className,
  children,
}: {
  title?: React.ReactNode;
  aside?: React.ReactNode;
  className?: string;
  children: React.ReactNode;
}) {
  return (
    <section className={cn("rounded-2xl border border-line bg-panel/80 p-5 sm:p-6", className)}>
      {title || aside ? (
        <header className="mb-5 flex items-center justify-between gap-3">
          {title ? <h2 className="text-sm font-medium text-muted">{title}</h2> : <span />}
          {aside}
        </header>
      ) : null}
      {children}
    </section>
  );
}

type ButtonVariant = "primary" | "secondary" | "ghost" | "warning";

const buttonVariants: Record<ButtonVariant, string> = {
  primary: "bg-accent text-ink hover:bg-accent-strong disabled:bg-line-strong disabled:text-faint",
  secondary: "border border-line-strong bg-raised text-text hover:border-accent/50 disabled:text-faint",
  ghost: "text-muted hover:bg-raised hover:text-text",
  warning: "border border-partial/40 bg-partial/10 text-partial hover:bg-partial/15",
};

export function Button({
  variant = "secondary",
  size = "md",
  className,
  ...props
}: React.ButtonHTMLAttributes<HTMLButtonElement> & { variant?: ButtonVariant; size?: "sm" | "md" | "lg" }) {
  return (
    <button
      className={cn(
        "inline-flex items-center justify-center gap-2 rounded-xl font-medium transition-colors disabled:cursor-not-allowed",
        size === "sm" && "h-8 px-3 text-xs",
        size === "md" && "h-10 px-4 text-sm",
        size === "lg" && "h-12 px-5 text-[0.95rem]",
        buttonVariants[variant],
        className,
      )}
      {...props}
    />
  );
}

export function Stat({
  label,
  value,
  hint,
  tone,
}: {
  label: string;
  value: React.ReactNode;
  hint?: React.ReactNode;
  tone?: string;
}) {
  return (
    <div>
      <p className="text-xs text-muted">{label}</p>
      <p className={cn("tnum mt-1.5 font-mono text-xl text-text", tone)}>{value}</p>
      {hint ? <p className="mt-1 text-xs text-faint">{hint}</p> : null}
    </div>
  );
}

export function Row({ label, value, className }: { label: string; value: React.ReactNode; className?: string }) {
  return (
    <div className={cn("flex items-baseline justify-between gap-4 py-1.5", className)}>
      <dt className="text-sm text-muted">{label}</dt>
      <dd className="tnum font-mono text-sm text-text">{value}</dd>
    </div>
  );
}
