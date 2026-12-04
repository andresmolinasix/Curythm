import type { Metadata } from "next";
import { Geist, Instrument_Sans } from "next/font/google";
import { BRAND } from "@/config/brand";
import { Providers } from "@/components/providers";
import "./globals.css";

/** Instrument Sans for the interface text. */
const instrument = Instrument_Sans({ variable: "--font-instrument", subsets: ["latin"] });

/** Figures (prices, amounts, ticks): Geist has even, open digits with tabular widths. */
const figures = Geist({ variable: "--font-figures", subsets: ["latin"] });

export const metadata: Metadata = {
  title: { default: BRAND.name, template: `%s · ${BRAND.name}` },
  description: BRAND.description,
};

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en" className="dark">
      <body className={`${instrument.variable} ${figures.variable}`}>
        <Providers>
          {children}
        </Providers>
      </body>
    </html>
  );
}
