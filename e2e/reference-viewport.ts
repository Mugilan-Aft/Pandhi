import type { BrowserContextOptions, Page } from "@playwright/test";

/** 1024×768 CSS pixels at 1.1016 device pixels, which is 1128×846. */
export const referenceContext = {
  viewport: { width: 1024, height: 768 },
  deviceScaleFactor: 1.1016,
} satisfies BrowserContextOptions;

export function referenceScreenshot(page: Page, path: string) {
  return page.screenshot({
    path,
    fullPage: false,
    animations: "disabled",
    scale: "device",
  });
}
