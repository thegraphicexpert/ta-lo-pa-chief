import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "Ta lo pa Chief? — Who is the Impostor?",
  description: "A private-room social deduction game for 10–20 friends."
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return <html lang="en"><body>{children}</body></html>;
}
