# Local validation and reproduction

Source base: [main `e5e208bf382c37aaac9319e07b4a5ff41fc34d90`](https://github.com/BreadchainCoop/crowdstake.fun/commit/e5e208bf382c37aaac9319e07b4a5ff41fc34d90), review branch `alpha/defensive-custody-review`.

## Results

| Check                                | Outcome                                                                                                                                                                                                                                    |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `forge fmt --check`                  | Pass                                                                                                                                                                                                                                       |
| `forge build --sizes`                | Pass; all four alpha custody runtimes below EIP-170 (13,260–19,084 bytes); fixed beacon 162 bytes                                                                                                                                          |
| Local non-fork contract suite        | **395 passed, 0 failed**, 41 suites; 34 property tests ran 1,000 inputs each                                                                                                                                                               |
| New alpha tests                      | 19 tests within that total; two new generated specifications each ran 1,000 inputs                                                                                                                                                         |
| `pnpm lint`                          | Pass, no ESLint warnings/errors                                                                                                                                                                                                            |
| Production static export / typecheck | Pass with `NODE_OPTIONS=--max-old-space-size=6144 NEXT_TELEMETRY_DISABLED=1 pnpm build`                                                                                                                                                    |
| Whole-repo `pnpm format:check`       | Two pre-existing, unchanged failures: `e2e/docs-gifs/capture.cjs` and `e2e/docs-gifs/README.md`; changed files separately checked                                                                                                          |
| Built deployment page browser check  | **Not completed**: system Chromium launcher points to a missing binary; matching Playwright browser download is blocked by the environment's CDN access policy. Download retries were stopped. Test script is supplied but has not passed. |

Compiler warnings include unreachable post-native-deposit checks on stable variants whose native path always reverts, plus existing lint warnings. The frontend build reports dynamic-dependency warnings in the installed ox/viem/Privy dependency tree. An initial build exhausted the default Node heap; the 6-GB retry passed. A design-system prop type error found during implementation was corrected before the passing build.

Four suites inherit a constructor that requires a remote fork: `BreadKitTest`, `AdminRecipientRegistryTest`, `RecipientRegistryTest`, `VotingRecipientRegistryTest`. All are excluded from the final run. An earlier run excluding only BreadKit stopped those other three at missing `ETH_RPC_URL`; no fork URL was supplied and no deployment RPC was called. Do not interpret those excluded suites as passing.

## What the new tests exercise

`contracts/test/alpha/AlphaCustody.t.sol`: stable token/pool, native token/pool, 6/18 decimals, shared two-user redemption capacity, UTC day reset, delayed bounded settings, settings preserving usage, owner-only proposals, zero-cap atomicity, long-idle unproven surplus, claimer rotation, principal loss/recovery, partial personal claims, underlying rescue sharing capacity, and period amount/expiry/cooldown specification. The vault fixture is the actual pinned OZ ERC4626 code, including upward withdrawal-share rounding. Positive dated evidence exists only in a test-only specification contract, not a shipped adapter.

`contracts/test/alpha/AlphaDeployerIntegration.t.sol`: builds a full local instance with the real `CrowdStakeFactory` and `CrowdStakeDeployer`, proposed fixed custody beacons and replaceable distribution modules. Both pool and token modes exercise **`claimAndDistribute()`**, the selector used by `src/hooks/use-distribution.ts`; accrued but unproven yield remains unavailable, a cycle length change cannot enable it, and principal redemption remains available. This uses synthetic local assets and the Equal strategy so voting is not an unrelated readiness prerequisite. It does not prove a live wallet/browser/chain journey or positive monthly payout integration.

The broad regression includes existing personal-yield conservation, transfer/split changes, rounding, loss recovery, manager, cycle, factory and deployment tests. It is not a formal proof or independent audit.

`e2e/alpha-gate/gate.cjs` is a pending reproducible browser smoke check of the actual built `/app/deploy/` route. It blocks every non-local HTTP request, disables service workers, and supplies a synthetic provider that cannot sign or send transactions. It checks the visible deployment notice and disabled single/family actions. Its browser prerequisite is unavailable here; do not report it as executed successfully.

## Reproduction

Tools used: Foundry `1.4.4` commit `05794498bf47257b144e2e2789a1d5bf8566be0e`, solc `0.8.30`, Node `v24.24.0`, pnpm `11.25.0`, Playwright `1.61.1`. The repository's packageManager field says pnpm `9.15.4`, while AGENTS.md describes pnpm 11; local package/lock files were not changed. Reproduce CI/toolchain differences explicitly before release.

```sh
cd contracts
forge fmt --check
forge build --sizes
forge test --no-match-contract '^(BreadKitTest|AdminRecipientRegistryTest|RecipientRegistryTest|VotingRecipientRegistryTest)$' -vv
cd ..
pnpm lint
NODE_OPTIONS=--max-old-space-size=6144 NEXT_TELEMETRY_DISABLED=1 pnpm build
pnpm format:check
```

For the pending browser check, install Playwright 1.61.1 and its matching Chromium into isolated test tooling, serve `out/` on loopback port 4179, then run:

```sh
NODE_PATH=<tooling>/node_modules PLAYWRIGHT_BROWSERS_PATH=<browser-cache> node e2e/alpha-gate/gate.cjs
```

The test intentionally accepts only localhost/127.0.0.1 origins. Do not substitute the production website, a wallet with keys, the forked onchain journey harness, or deployment scripts.

Dependency gitlinks preserved exactly: forge-std `0c71116a218268ee8c0157be8efcb13af0f7beaf`; OZ-upgradeable `62164b46517484f5b734d2c0e7e647de058685bf`; nested OZ contracts `4a67c6f3ab2be41487889a020c99e11dedbd6eb4`; Solady `834bbc4fd366ca8bce8c532a0e3b34eca6be709c`; Chainlink `b54dfa99b7f6e0d33098315a189ab98e10dca67c`.

The draft branch CI uses the same offline suite exclusion above. Its branch-specific condition leaves main and other branches unchanged, and does not supply an RPC secret to the offline test step. The existing fork suites remain excluded evidence, not passing evidence.

## Explicit limits

No live state, wallet, transaction, secret, fork or deployed contract was used. Safe provisioning, nested signing, official Safe runtime configuration, future period-accrual adapters, partial-claim UI, chain-wide aggregation and production deployment wiring remain unverified/unimplemented as identified in the release/design notes. The browser download was blocked; there is no unresolved or uncertain transaction outcome. No tag, release or deployment was made. These are local validation results; remote draft PR checks must be assessed separately.
