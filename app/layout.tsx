import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "Ta lo pa Chief? — Office Murder Mystery",
  description: "A private-room multiplayer office murder mystery for 10–20 friends. Find the Killers before they take over."
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return <html lang="en"><body>{children}</body></html>;
}
