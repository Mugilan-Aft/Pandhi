"use client";

import { useEffect } from "react";

/**
 * Unregisters any previously installed service worker and clears Cache Storage
 * in development so localhost always serves the latest updated code and styles.
 */
export function SwDevCleanup() {
  useEffect(() => {
    if (typeof window === "undefined") {
      return;
    }
    if ("serviceWorker" in navigator) {
      void navigator.serviceWorker
        .getRegistrations()
        .then((registrations) =>
          Promise.all(registrations.map((reg) => reg.unregister())),
        )
        .catch(() => {});
    }
    if ("caches" in window) {
      void window.caches
        .keys()
        .then((names) => Promise.all(names.map((name) => caches.delete(name))))
        .catch(() => {});
    }
  }, []);

  return null;
}
