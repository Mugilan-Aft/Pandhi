"use client";

import dynamic from "next/dynamic";

export const ReferenceOverlay =
  process.env.NODE_ENV === "production"
    ? function HiddenOverlay() {
        return null;
      }
    : dynamic(() => import("./staff-overlay"));
