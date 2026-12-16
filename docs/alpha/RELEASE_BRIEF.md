# CrowdStake alpha — draft review brief

**Defensive prototype for draft PR review; not ready for release or deployment.** Base: [main `e5e208bf382c37aaac9319e07b4a5ff41fc34d90`](https://github.com/BreadchainCoop/crowdstake.fun/commit/e5e208bf382c37aaac9319e07b4a5ff41fc34d90). Review branch: `alpha/defensive-custody-review`.

The patch adds opt-in token and pool custody implementations with a 500-underlying-unit daily outflow cap, shared by all users **of one custody address**, and a fixed monthly distribution policy. Current vault interfaces supply no reliable period accrual evidence, so donated distributions return zero/revert. This is deliberately not a working monthly payout release. Principal withdrawals and personal yield remain available subject to backing, liquidity and the daily cap; partial personal claims prevent balances above the cap becoming stuck.

The local default is fixed Unix-epoch 30-day periods, only the previous completed period eligible, no catch-up/carryover, and at least 30 days between payouts. Daily windows are UTC calendar days; cap changes take 48 hours, preserve usage and cannot exceed 500 units. These defaults need product approval.

New fixed custody beacons are provided as an explicit alpha option; existing deployments, beacons and deployment scripts are untouched. A compromised distributor remains a potential threat in every future eligible period; the mitigation is per-period, not a lifetime loss bound.

Both frontend deployment flows are blocked pending verified, atomic per-instance 2-of-2 Safe provisioning. The intended BREAD Safe is unresolved; no network is activated.

Review [policy/math](POLICY_REVIEW.md), [Safe design](SAFE_PROVISIONING.md), [reuse matrix](AUDITED_REUSE.md), and [validation](VALIDATION.md). The draft PR is a review artifact. No release, deployment, transaction or live setting change is authorized by it. January 6 is a planning target, not safety approval or permission to deploy.
