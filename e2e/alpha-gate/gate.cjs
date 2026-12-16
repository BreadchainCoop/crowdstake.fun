/* Local static-export check only. No RPC, wallet signing, or transaction transport.
 * Serve out/ on localhost, install playwright 1.61.1 in test tooling, then run with
 * NODE_PATH=<tooling>/node_modules node e2e/alpha-gate/gate.cjs.
 */
const { chromium } = require("playwright");
const assert = require("node:assert/strict");
const base = process.env.TEST_BASE_URL || "http://127.0.0.1:4179";
assert.ok(["localhost", "127.0.0.1"].includes(new URL(base).hostname));

(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.PW_EXECUTABLE_PATH,
    headless: true,
    args: ["--no-sandbox"],
  });
  try {
    const context = await browser.newContext({
      viewport: { width: 1280, height: 1000 },
      serviceWorkers: "block",
    });
    let blockedExternalRequests = 0;
    await context.route("**/*", async (route) => {
      if (new URL(route.request().url()).origin === new URL(base).origin)
        return route.continue();
      blockedExternalRequests++;
      return route.abort();
    });
    await context.addInitScript(() => {
      const account = "0x1111111111111111111111111111111111111111";
      const id = "fun.crowdstake.alpha.readonly";
      window.__alphaWriteAttempts = [];
      const listeners = {};
      const provider = {
        isConnected: () => true,
        on(event, fn) {
          (listeners[event] ||= []).push(fn);
          return this;
        },
        removeListener(event, fn) {
          listeners[event] = (listeners[event] || []).filter((f) => f !== fn);
          return this;
        },
        async request({ method }) {
          if (method === "eth_chainId") return "0x64";
          if (["eth_accounts", "eth_requestAccounts"].includes(method))
            return [account];
          if (method === "wallet_getPermissions")
            return [{ parentCapability: "eth_accounts" }];
          if (/send|sign/i.test(method))
            window.__alphaWriteAttempts.push(method);
          throw new Error(`Read-only alpha fixture rejects ${method}`);
        },
      };
      window.ethereum = provider;
      const announce = () =>
        window.dispatchEvent(
          new CustomEvent("eip6963:announceProvider", {
            detail: {
              info: {
                uuid: "11111111-1111-4111-8111-111111111111",
                name: "Read-only alpha fixture",
                icon: "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'/>",
                rdns: id,
              },
              provider,
            },
          }),
        );
      window.addEventListener("eip6963:requestProvider", announce);
      announce();
      localStorage.setItem("wagmi.recentConnectorId", JSON.stringify(id));
      localStorage.setItem(
        "wagmi.store",
        JSON.stringify({
          state: {
            chainId: 100,
            current: id,
            connections: {
              __type: "Map",
              value: [
                [
                  id,
                  {
                    accounts: [account],
                    chainId: 100,
                    connector: {
                      id,
                      uid: id,
                      name: "Read-only alpha fixture",
                      type: "injected",
                    },
                  },
                ],
              ],
            },
          },
          version: 2,
        }),
      );
    });
    const page = await context.newPage();
    await page.goto(base + "/app/deploy/", { waitUntil: "domcontentloaded" });
    await page
      .getByRole("status")
      .filter({ hasText: "Alpha deployments are paused" })
      .waitFor();
    const connect = page
      .getByRole("button", { name: "Connect wallet", exact: true })
      .first();
    if (await connect.isVisible()) await connect.click();
    await page
      .getByPlaceholder("Acme Community Stake")
      .fill("Local alpha specification");
    const symbol = page.getByPlaceholder("ACME", { exact: true });
    if (await symbol.isVisible()) await symbol.fill("ALPHA");
    const deploy = page.getByRole("button", {
      name: "Deploy instance",
      exact: true,
    });
    await deploy.waitFor({ timeout: 20000 });
    assert.ok(
      await deploy.isDisabled(),
      "single-chain submission stays disabled",
    );
    await page.screenshot({
      path: process.env.TEST_SCREENSHOT || "/tmp/crowdstake-alpha-gate.png",
      fullPage: true,
    });
    await page
      .getByRole("checkbox", { name: /Make this a multi-chain community/ })
      .check();
    // The same form validity gate controls family start; no active deploy action may appear.
    const activeDeploys = page.getByRole("button", { name: /deploy|start/i });
    const buttons = [];
    for (const button of await activeDeploys.all()) {
      if (!(await button.isVisible())) continue;
      const label = await button.innerText();
      // Navigation buttons are links; any visible action in this form must be disabled.
      assert.ok(
        await button.isDisabled(),
        `family action must be disabled: ${label}`,
      );
      buttons.push(label);
    }
    assert.ok(buttons.length > 0, "family deployment action was rendered");
    assert.deepEqual(
      await page.evaluate(() => window.__alphaWriteAttempts),
      [],
    );
    console.log(
      JSON.stringify(
        {
          result: "PASS",
          route: "/app/deploy/",
          singleDeployDisabled: true,
          familyActionsDisabled: buttons,
          blockedExternalRequests,
          walletWriteAttempts: 0,
        },
        null,
        2,
      ),
    );
  } finally {
    await browser.close();
  }
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
