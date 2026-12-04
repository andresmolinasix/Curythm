import { cn } from "@/lib/utils";

/**
 * A card on the canvas: its title and live status on one line, then the
 * content. `flush` drops the side padding for edge-to-edge lists.
 */
export function Panel({
  title,
  aside,
  className,
  bodyClassName,
  flush = false,
  children,
}: {
  title?: React.ReactNode;
  aside?: React.ReactNode;
  className?: string;
  bodyClassName?: string;
  flush?: boolean;
  children: React.ReactNode;
}) {
  return (
    <section className={cn("surface flex flex-col rounded-2xl", className)}>
      {title || aside ? (
        <header className="flex min-h-6 shrink-0 items-center justify-between gap-3 px-5 pt-5">
          {title ? <h2 className="text-sm font-semibold tracking-[-0.01em] text-text">{title}</h2> : <span />}
          {aside}
        </header>
      ) : null}
      <div className={cn("flex-1", flush ? "mt-4 border-t border-line" : cn("p-5", (title || aside) && "pt-4"), bodyClassName)}>
        {children}
      </div>
    </section>
  );
}

/** Compact page title: name, one line of context, actions on the right. */
export function PageHeader({
  title,
  description,
  back,
  actions,
}: {
  title: string;
  description?: React.ReactNode;
  back?: React.ReactNode;
  actions?: React.ReactNode;
}) {
  return (
    <header className="rise mb-5 flex flex-col gap-3 border-b border-line pb-4 sm:flex-row sm:items-center sm:justify-between">
      <div className="max-w-2xl">
        {back ? <div className="mb-2 text-[0.8125rem] text-muted">{back}</div> : null}
        <h1 className="text-[1.375rem] font-semibold leading-tight tracking-[-0.02em]">{title}</h1>
        {description ? <p className="mt-1 text-sm leading-relaxed text-muted">{description}</p> : null}
      </div>
      {actions ? <div className="flex shrink-0 flex-wrap gap-2">{actions}</div> : null}
    </header>
  );
}

type ButtonVariant = "primary" | "secondary" | "ghost" | "warning";

const buttonVariants: Record<ButtonVariant, string> = {
  primary: "bg-accent text-on-accent hover:bg-accent-strong active:translate-y-px disabled:bg-line-strong disabled:text-faint",
  secondary: "border border-line-strong bg-raised text-text hover:border-text/40 disabled:text-faint",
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
        "inline-flex items-center justify-center gap-2 rounded-full font-medium transition-[color,background-color,border-color,transform] disabled:cursor-not-allowed",
        size === "sm" && "h-8 px-3.5 text-xs",
        size === "md" && "h-9 px-4 text-[0.8125rem]",
        size === "lg" && "h-11 px-6 text-sm",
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
      <p className="text-[0.75rem] text-muted">{label}</p>
      <p className={cn("readout mt-1.5 text-[1.375rem] text-text", tone)}>{value}</p>
      {hint ? <p className="mt-1 text-[0.6875rem] text-faint">{hint}</p> : null}
    </div>
  );
}

export function Row({ label, value, className }: { label: string; value: React.ReactNode; className?: string }) {
  return (
    <div className={cn("flex items-baseline justify-between gap-4 py-1.5", className)}>
      <dt className="text-[0.8125rem] text-muted">{label}</dt>
      <dd className="tnum text-[0.78rem] text-text">{value}</dd>
    </div>
  );
}
