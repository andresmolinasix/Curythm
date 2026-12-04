/** Fee in pips (1e6 = 100%) as a percentage: 3000 → "0.30%". */
export function pct(pips: number) {
  return `${(pips / 1e4).toFixed(2)}%`;
}

/** Share as a percentage with one decimal. */
export function share(part: number, whole: number) {
  return whole > 0 ? `${((part / whole) * 100).toFixed(1)}%` : "—";
}

export function usd(value: number, digits = 0) {
  return value.toLocaleString("en-US", {
    style: "currency",
    currency: "USD",
    minimumFractionDigits: digits,
    maximumFractionDigits: digits,
  });
}

/** Unix seconds → local hh:mm:ss. */
export function clock(t: number) {
  return new Date(t * 1000).toLocaleTimeString("en-GB", { hour12: false });
}

/** ETH amount; `signed` always shows + or − (a typographic minus). */
export function eth(value: number, digits = 2, signed = false) {
  const abs = Math.abs(value).toFixed(digits);
  const sign = value < 0 && Number(abs) !== 0 ? "−" : signed && Number(abs) !== 0 ? "+" : "";
  return `${sign}${abs} ETH`;
}

/** Signed USD: +$12.40 / −$3.10. */
export function usdSigned(value: number, digits = 2) {
  const abs = usd(Math.abs(value), digits);
  return value < 0 ? `−${abs}` : `+${abs}`;
}

/** Seconds as "42 s" or "3 min". */
export function ago(seconds: number) {
  const s = Math.max(0, Math.floor(seconds));
  return s < 120 ? `${s} s` : `${Math.floor(s / 60)} min`;
}
