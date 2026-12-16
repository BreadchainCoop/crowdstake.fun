# Custody policy and personal-yield review

## Exact scope and invariant

Reviewed source is main `e5e208bf382c37aaac9319e07b4a5ff41fc34d90`: [AbstractToken](https://github.com/BreadchainCoop/crowdstake.fun/blob/e5e208bf382c37aaac9319e07b4a5ff41fc34d90/contracts/src/abstract/AbstractToken.sol), [AbstractStakePool](https://github.com/BreadchainCoop/crowdstake.fun/blob/e5e208bf382c37aaac9319e07b4a5ff41fc34d90/contracts/src/implementation/pool/AbstractStakePool.sol), both native/stable variants, [deployer](https://github.com/BreadchainCoop/crowdstake.fun/blob/e5e208bf382c37aaac9319e07b4a5ff41fc34d90/contracts/src/CrowdStakeDeployer.sol), factory, managers, and cycle module.

The new `AlphaStableYield`, `AlphaPoolStableYield`, `AlphaNativeYield`, and `AlphaPoolNativeYield` opt into policy at custody. The generic implementations keep their prior distribution behavior. Common changes are internal extension hooks, an additive partial personal-claim overload, and use of the existing OZ `Math.mulDiv` in four accumulator calculations per base. Existing method selectors remain available. There is no deployment migration or reinitializer.

For an honest supported vault and underlying, custody operations must not finish with `vault.convertToAssets(custodyShares) < totalSupply()`. This additional postcondition catches deposit/withdraw share-rounding shortfalls by reverting the whole operation. It does not insure a vault loss, force vault liquidity, or protect against a dishonest/upgraded vault reporting invented assets. Losses can freeze withdrawals until backing recovers; this is a conservative prototype, not an agreed socialized-loss redemption design.

The distribution claim is still restricted to the configured claimer and donated surplus. The alpha additionally requires an eligible completed period, an unconsumed payment window, and a 30-day cooldown. Neither a cycle-length update, distribution strategy change nor 14-day claimer rotation resets custody policy. The daily cap is independent.

## Period policy and missing evidence

`period = floor(block.timestamp / 30 days)`. Only `period - 1` can be paid, once. A partial payment consumes that whole eligible period. An unpaid period expires when its payment window ends. No past period or leftover amount can accumulate into a later entitlement. A second elapsed 30-day condition prevents two payments just across fixed-period boundaries. Delaying one payment can shorten or eliminate the following payment opportunity: expiry takes priority over liveness.

This is **not** a calendar month. Calendar months require UTC date arithmetic, variable 28–31-day durations and explicit boundary rules. A pure rolling 30-day cooldown alone is simpler but permits accumulated old surplus; it does not establish a period amount. The proposed fixed-period plus cooldown policy is stricter than either alone and needs approval.

Neither `ISXDAI` nor `IERC4626Yield` exposes dated accrual. A current `convertToAssets`, a recent snapshot, a manager-supplied number, or a scheduled call cannot prove a generic vault's newly reported harvest belongs to the latest month. The shipped `_provenDonatedYield` therefore returns zero; there is no owner setter, oracle input or enable switch. `yieldAccrued()` is zero for all alpha variants, while `totalYieldAccrued()` still reports current raw surplus and personal yield retains its existing ledger. Thus the amount safety property currently holds by denying payouts, not by claiming an implemented live period oracle.

Positive period amounts exist ONLY in a test specification fixture. A future source-specific adapter needs a new review: evidence must bind the actual custody, asset and dated interval, account for position/balance/split changes, subtract personal obligations and prior payments, reject stale/ambiguous evidence, and conservatively handle losses and fees. No such adapter was identified or approved here.

Expired/unproven donated funds remain backing in the vault. They are not automatically returned, carried over, reassigned to personal yield, swept, or released on claimer rotation. An eventual disposition is a separate product/migration decision. The current alpha effectively leaves all donated surplus locked.

## Aggregate daily outflow

Default and maximum are `500 * 10**underlyingDecimals`, supporting decimals 0–18. Stable 6-decimal and 18-decimal paths are tested. Identity is `(block.chainid, underlying asset address, custody address)`; symbols such as USDC or EURe are labels, not identities. Native redemption and its wrapped asset share one bucket.

The default is aggregate across **all users of one custody deployment**. Two instances holding the same chain/asset each have their own 500 allowance. Different chains have independent state. A genuinely chain-wide cap would require an unavoidable shared limiter with validated custody enrollment; a cross-chain global cap additionally requires synchronization and failure semantics. Neither is claimed or implemented.

| Operation                            | Daily usage                                                               |
| ------------------------------------ | ------------------------------------------------------------------------- |
| Token or pool `burn`                 | Underlying amount, including redemption of previously minted yield tokens |
| Pool personal or donated yield       | Underlying paid out                                                       |
| Token personal or donated yield mint | No underlying exit yet; count at redemption, once                         |
| Owner rescue of underlying           | Same bucket; vault-share rescue remains forbidden                         |
| Token transfer / deposit             | No underlying outflow                                                     |

UTC day is `floor(timestamp / 86400)`. This permits up to two daily allowances near midnight; it is not a rolling 24-hour bound. There is no queue, reservation, per-user fairness or priority for principal. Earlier withdrawals or pool personal-yield claims can consume capacity and delay others. A future eligible pool distribution would also compete with redemptions; if the manager requests more than remaining daily capacity, the whole call reverts and monthly usage rolls back. Fixed manager semantics are not silently changed to partial distributions.

The custody owner may propose 0–500 units (in raw asset units), with a 48-hour delay and one pending proposal. Anyone may apply the scheduled setting, but cannot alter it; usage is preserved on both increases and decreases. Zero pauses outflow. A decrease below current usage blocks further outflow for that UTC day. There is no cancellation/replacement of pending settings in this minimal prototype. The distributor has no cap-setting role unless it is separately made custody owner, which the proposed Safe wiring must prevent. No setter changes the monthly duration or creates period evidence.

`claimKeptYield(receiver,maxAmount)` lets a pool holder fit a claim into remaining capacity; the old all-at-once call remains. There is no new UI for partial claims because alpha provisioning is blocked. Activating the alpha requires that UI and clear capacity/next-window messages. Principal redemption already accepts an amount. Deposits are not capped; fund size can therefore greatly exceed daily redemption capacity.

## Personal yield conservation and semantics

Let backing be A, token/ledger supply P, raw surplus R=max(A−P,0), high-water accounted surplus H, precision Q=10^27, and basis points B=10000. When R>H and supply is positive, the index increments by floor((R−H)Q/P). With zero supply, H advances without assigning holder yield: that surplus stays donated under the generic implementations and ineligible in alpha.

Holder settlement remains `floor(floor(balance * indexDelta / Q) * keepBps / B)`. Balance and split changes settle at the old balance/split first; new deposits receive no historical entitlement, transfers settle both parties (self-transfer once), and burning principal leaves already earned personal entitlement. Changing a split does not retroactively donate or retain old yield. Token claims mint backed claims; pool claims withdraw underlying. Accounted surplus decreases by the amount claimed to avoid counting the same value again.

The global kept reserve is settled totals plus `floor((index * keepWeight − keepWeightIndex)/Q/B)`. It can exceed the sum of separately rounded personal entitlements; that is conservative for distribution. Settlement can release rounding dust into the generic donated pool. The two-stage per-holder floor can discard more fractional yield than a combined single floor. This patch preserves that existing behavior rather than changing economic ownership. With honest loss-free backing, existing and added conservation tests check kept plus donated amounts never exceed raw surplus.

`Math.mulDiv` prevents intermediate overflow in the per-token increment and the first holder product while preserving their floor results. It does not make the entire accounting unbounded: `keepWeight`, `keepWeightIndex`, `index * keepWeight`, and the subsequent bps product remain checked uint256 operations. Extremely large positions, rates or long-lived indexes can still revert. A wider algebra/storage redesign requires separate validation.

When R falls below H, the index freezes until recovery; no new yield is allocated merely on recovering the previous high-water value. Kept obligations are not proportionally written down. If losses leave raw surplus below aggregate kept obligations, claim ordering can matter: the existing individual claim checks its own amount, not a globally agreed loss allocation. The new backing check prevents a successful alpha claim consuming principal, but does not make the remaining yield creditors whole. Preserve this distinction in any product claim.

The original mock stable vault rounds withdrawal shares down. New policy tests use the actual pinned OZ ERC4626 implementation, which rounds the withdrawal share cost up. Even a standards-compliant vault can lose a smallest asset unit to position rounding; the previous source comment that round-down valuation automatically guarantees every round-up withdrawal preserves backing is too strong. Alpha postconditions fail conservatively, potentially rejecting dust-sensitive otherwise-normal operations. Fee-on-transfer/rebasing underlyings, arbitrary callbacks, dishonest valuation, and withdrawal fees are not supported merely by satisfying an interface.

## Authority and residual trust

Per-instance owners retain role rotation, metadata/configuration powers and allowed rescue. Cycle length remains a configurable voting/distribution-readiness input; it cannot waive the alpha custody period. Manager beacons can replace distribution logic but cannot reset custody counters. A persistent compromised manager could misdirect every future eligible period; the intended mitigation is per-period, not a permanent total loss bound.

An **upgradeable custody beacon owner can replace the whole policy**, including immutable constants and asset bindings. Instance Safe ownership does not control the shared beacon. The local tests therefore propose new `AlphaFixedBeacon` instances for alpha token/pool custody, with no owner or upgrade method; ordinary distribution module beacons remain replaceable. This is a visible architecture choice for new instances, requiring approval before release or deployment. Existing beacons, scripts and deployments remain unchanged. Fixed custody cannot be hot-fixed; replacement/migration would need an explicit new workflow and available redemptions.

Vault/underlying governance and upgrades, liquidity, price loss, chain timestamp/availability, verified frontend addresses and correct fixed-beacon wiring remain trusted. These tests are not an independent audit, formal proof, or statement about deployed state.
