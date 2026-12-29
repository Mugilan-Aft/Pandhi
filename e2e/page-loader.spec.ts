import { expect, test, type Page } from "@playwright/test";

import { signInStaff } from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

type Rect = { x: number; y: number; width: number; height: number };

const centre = (rect: Rect) => ({
  x: rect.x + rect.width / 2,
  y: rect.y + rect.height / 2,
});

/** A slow mobile-like link, and route data held long enough to measure. */
async function throttle(page: Page) {
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("Network.enable");
  await cdp.send("Network.emulateNetworkConditions", {
    offline: false,
    latency: 300,
    downloadThroughput: (750 * 1024) / 8,
    uploadThroughput: (250 * 1024) / 8,
  });
  await page.route("**/*", async (route) => {
    const headers = route.request().headers();
    const isRoutePayload =
      headers["rsc"] === "1" && !headers["next-router-prefetch"];
    if (isRoutePayload) {
      await new Promise((resolve) => setTimeout(resolve, 2_500));
    }
    await route.continue();
  });
}

/** Every visible text that is a bare "Loading" outside the shared loader. */
async function bareLoadingTexts(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const found: string[] = [];
    const walker = document.createTreeWalker(
      document.body,
      NodeFilter.SHOW_TEXT,
    );
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const text = node.textContent?.trim() ?? "";
      if (!/^loading(\.{3}|…)?$/i.test(text)) {
        continue;
      }
      const element = node.parentElement;
      if (!element || element.closest("[data-page-loader]")) {
        continue;
      }
      const style = getComputedStyle(element);
      if (style.display === "none" || style.visibility === "hidden") {
        continue;
      }
      const path: string[] = [];
      for (
        let current: Element | null = element;
        current && path.length < 4;
        current = current.parentElement
      ) {
        const name = current.tagName.toLowerCase();
        const cls = (current.getAttribute("class") ?? "")
          .split(/\s+/)
          .filter((part) => part && !/^x[0-9a-z]{5,}$/.test(part))
          .slice(0, 2)
          .join(".");
        path.unshift(cls ? `${name}.${cls}` : name);
      }
      found.push(`${location.pathname}: "${text}" in ${path.join(" > ")}`);
    }
    return found;
  });
}

/** The loader is shown, labelled, and centred in the page body. */
async function expectCentredLoader(page: Page, bare: string[]) {
  const loader = page.locator('[data-page-loader="content"]').first();
  await expect(loader).toBeVisible();
  await expect(loader).toHaveAttribute("role", "status");
  await expect(loader.getByText("Loading", { exact: true })).toBeVisible();
  // It fades in after ~150ms instead of flashing.
  await expect
    .poll(() => loader.evaluate((element) => getComputedStyle(element).opacity))
    .toBe("1");

  // The shell stays: top bar heading and rail are on screen while loading.
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  await expect(page.getByRole("navigation", { name: "Staff" })).toBeVisible();

  const boxes = await loader.evaluate((element) => {
    const plain = (rect: DOMRect) => ({
      x: rect.x,
      y: rect.y,
      width: rect.width,
      height: rect.height,
    });
    const indicator = element.firstElementChild;
    const container = element.parentElement;
    if (!indicator || !container) {
      throw new Error("PageLoader has no indicator or container");
    }
    const area = container.getBoundingClientRect();
    const style = getComputedStyle(container);
    // The container's content box: its padding is not part of the body.
    return {
      loader: plain(element.getBoundingClientRect()),
      indicator: plain(indicator.getBoundingClientRect()),
      container: {
        x: area.x + parseFloat(style.paddingLeft),
        y: area.y + parseFloat(style.paddingTop),
        width:
          area.width -
          parseFloat(style.paddingLeft) -
          parseFloat(style.paddingRight),
        height:
          area.height -
          parseFloat(style.paddingTop) -
          parseFloat(style.paddingBottom),
      },
    };
  });

  const indicator = centre(boxes.indicator);
  const loaderCentre = centre(boxes.loader);
  const container = centre(boxes.container);
  // The spinner and label sit in the middle of the loader...
  expect(Math.abs(indicator.x - loaderCentre.x)).toBeLessThanOrEqual(8);
  expect(Math.abs(indicator.y - loaderCentre.y)).toBeLessThanOrEqual(8);
  // ...and the loader is centred across its container.
  expect(Math.abs(loaderCentre.x - container.x)).toBeLessThanOrEqual(8);
  expect(Math.abs(indicator.x - container.x)).toBeLessThanOrEqual(8);

  bare.push(...(await bareLoadingTexts(page)));
}

test.describe("page loader", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("route changes show one centred loader inside the shell", async ({
    page,
  }, testInfo) => {
    test.setTimeout(180_000);
    const bare: string[] = [];

    await signInStaff(page, "owner.harbour@example.test", "Point of sale");
    await page.goto("/admin/menu");
    await expect(
      page.getByRole("heading", { name: "Menu", level: 1 }),
    ).toBeVisible();
    bare.push(...(await bareLoadingTexts(page)));

    await throttle(page);
    const rail = page.getByRole("navigation", { name: "Staff" });

    // /pos
    await rail.getByRole("link", { name: "POS", exact: true }).click();
    await expectCentredLoader(page, bare);
    await expect(
      page.getByRole("button", { name: /Continue \(Enter\)/ }),
    ).toBeVisible({
      timeout: 60_000,
    });
    await expect(page.locator("[data-page-loader]")).toHaveCount(0);
    bare.push(...(await bareLoadingTexts(page)));

    // /admin/menu
    await rail.getByRole("link", { name: "Menu", exact: true }).click();
    await expectCentredLoader(page, bare);
    await expect(page.getByRole("button", { name: "Add item" })).toBeVisible({
      timeout: 60_000,
    });
    await expect(page.locator("[data-page-loader]")).toHaveCount(0);
    bare.push(...(await bareLoadingTexts(page)));

    await testInfo.attach("bare-loading-report", {
      body: bare.length > 0 ? bare.join("\n") : "No bare Loading text found.",
      contentType: "text/plain",
    });
    expect(
      bare,
      `Bare "Loading" outside PageLoader:\n${bare.join("\n")}`,
    ).toEqual([]);
  });
});
