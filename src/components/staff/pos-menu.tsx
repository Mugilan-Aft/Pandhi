"use client";

import {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
  type ReactNode,
  type RefObject,
} from "react";

export type MenuDensity = "photo" | "compact";

const densityKey = "pos-menu-density";
const densityListeners = new Set<() => void>();

function subscribeDensity(listener: () => void) {
  densityListeners.add(listener);
  return () => {
    densityListeners.delete(listener);
  };
}

function readStoredDensity(): MenuDensity | null {
  const stored = window.localStorage.getItem(densityKey);
  return stored === "photo" || stored === "compact" ? stored : null;
}

function publishDensity(value: MenuDensity) {
  window.localStorage.setItem(densityKey, value);
  for (const listener of densityListeners) {
    listener();
  }
}

type PosMenu = {
  query: string;
  setQuery: (value: string) => void;
  inputRef: RefObject<HTMLInputElement | null>;
  claimed: boolean;
  claim: () => () => void;
  density: MenuDensity;
  setDensity: (value: MenuDensity) => void;
  setDefaultDensity: (value: MenuDensity) => void;
};

const PosMenuContext = createContext<PosMenu | null>(null);

export function PosMenuProvider({ children }: { children: ReactNode }) {
  const [query, setQuery] = useState("");
  const [claimed, setClaimed] = useState(false);
  const storedDensity = useSyncExternalStore(
    subscribeDensity,
    readStoredDensity,
    () => null,
  );
  const [fallbackDensity, setFallbackDensity] = useState<MenuDensity>("photo");
  const density = storedDensity ?? fallbackDensity;
  const inputRef = useRef<HTMLInputElement>(null);

  const claim = useCallback(() => {
    setClaimed(true);
    return () => setClaimed(false);
  }, []);

  const setDensity = useCallback((value: MenuDensity) => {
    publishDensity(value);
  }, []);

  const setDefaultDensity = useCallback((value: MenuDensity) => {
    setFallbackDensity((current) => (current === value ? current : value));
  }, []);

  const value = useMemo(
    () => ({
      query,
      setQuery,
      inputRef,
      claimed,
      claim,
      density,
      setDensity,
      setDefaultDensity,
    }),
    [query, claimed, claim, density, setDensity, setDefaultDensity],
  );

  return (
    <PosMenuContext.Provider value={value}>{children}</PosMenuContext.Provider>
  );
}

export function usePosMenu() {
  return useContext(PosMenuContext);
}
