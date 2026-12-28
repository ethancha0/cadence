"use client";

import { usePathname } from "next/navigation";
import type { ReactNode } from "react";
import { ErrorBanner } from "@/components/ErrorBanner";
import { Nav } from "@/components/Nav";
import { SwitchOverlay } from "@/components/SwitchOverlay";
import { StoreProvider } from "@/lib/store";

const BARE_PATHS = ["/login", "/signup", "/forgot-password", "/reset-password", "/oauth/consent", "/privacy"];

/** App shell: data store, nav, and the hard-stop overlay (on every page except sign-in and the privacy policy). */
export function AppChrome({ children }: { children: ReactNode }) {
  const path = usePathname();
  if (BARE_PATHS.includes(path)) return children;
  // The desktop overlay is its own small window: no nav, and it shows the hard stop itself.
  if (path === "/overlay") return <StoreProvider poll={15_000}>{children}</StoreProvider>;
  return (
    <StoreProvider>
      <Nav />
      <ErrorBanner />
      <main className="main">{children}</main>
      <SwitchOverlay />
    </StoreProvider>
  );
}
