"use client";

import { LinkProvider } from "@astryxdesign/core/Link";
import { Theme } from "@astryxdesign/core/theme";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import Link from "next/link";
import { createContext, useContext, useState, type ReactNode } from "react";

import { restaurantTheme } from "@/themes/restaurant";

export type ColorMode = "light" | "dark";

const ColorModeContext = createContext<{
  mode: ColorMode;
  setMode: (mode: ColorMode) => void;
} | null>(null);

export function useColorMode() {
  const value = useContext(ColorModeContext);
  if (!value) {
    throw new Error("useColorMode must be used inside Providers");
  }
  return value;
}

export function Providers({
  children,
  initialMode,
}: {
  children: ReactNode;
  initialMode: ColorMode | null;
}) {
  const [mode, setModeState] = useState<ColorMode>(initialMode ?? "light");
  const [client] = useState(
    () =>
      new QueryClient({
        defaultOptions: {
          queries: {
            staleTime: 30_000,
          },
        },
      }),
  );

  function setMode(next: ColorMode) {
    setModeState(next);
    document.cookie = `pos-theme=${next}; Path=/; Max-Age=31536000; SameSite=Lax`;
  }

  return (
    <ColorModeContext.Provider value={{ mode, setMode }}>
      <Theme theme={restaurantTheme} mode={mode}>
        <LinkProvider component={Link}>
          <QueryClientProvider client={client}>{children}</QueryClientProvider>
        </LinkProvider>
      </Theme>
    </ColorModeContext.Provider>
  );
}
