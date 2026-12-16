# Per-instance Safe provisioning — reviewable design, not activated

**Provisional policy: 2-of-2 with the deploying wallet and an approved same-chain BREAD cooperative Safe.** Provisioning is not implemented or enrolled. The local frontend gate blocks both `useDeployInstance` and `useDeployFamily` before transaction submission and disables the deploy form. There is no legacy or user-only fallback. This is a release block, not a successful multisig deployment feature.

## Primary evidence and chain gates

The [pinned CrowdStake chain configuration](https://github.com/BreadchainCoop/crowdstake.fun/blob/e5e208bf382c37aaac9319e07b4a5ff41fc34d90/src/lib/chains.ts) enables Gnosis 100, Arbitrum 42161 and Optimism 10. Ethereum 1 becomes deployable only with configuration.

| Chain          | Official same-chain BREAD evidence               | Alpha status                                                     |
| -------------- | ------------------------------------------------ | ---------------------------------------------------------------- |
| Gnosis 100     | Two distinct officially documented Safes below   | Disabled: intended co-owner and runtime configuration unresolved |
| Arbitrum 42161 | No same-chain official cooperative Safe verified | Disabled                                                         |
| Optimism 10    | No same-chain official cooperative Safe verified | Disabled                                                         |
| Ethereum 1     | No same-chain official cooperative Safe verified | Disabled, including configured frontend deployments              |

Bread's [finances documentation at `bfb19854b01af2fe8aeba05b9e23c8cd4175c2a9`](https://github.com/BreadchainCoop/bread-docs/blob/bfb19854b01af2fe8aeba05b9e23c8cd4175c2a9/src/content/docs/cooperative/governance/finances.md) identifies these Gnosis accounts:

- Core: `0x918dEf5d593F46735f74F9E2B280Fe51AF3A99ad`.
- Shared Treasury: `0x6A148b997e6651237F2fCfc9E30330a6480519f0`.

They have different roles. Core is a provisional candidate because [Bread's own proxy-upgrade documentation](https://github.com/BreadchainCoop/solidarity-fund/blob/e82eea5c4812a4efe1c59581e561f80ae34d359d/script/upgrades/README.md) identifies it as the proxy admin. That evidence does not establish the approved co-owner or authorize enrollment/signing requests. Do not reuse either address on an L2 merely because the hex string is valid there.

Safe's official registry at `908626e65ba37ef518a37a9dcd73c8f3dc3624da` lists canonical v1.4.1 infrastructure for 1, 10, 100 and 42161:

| Component             | Address                                      | Primary registry                                                                                                                                                    |
| --------------------- | -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Proxy factory         | `0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67` | [factory JSON](https://github.com/safe-global/safe-deployments/blob/908626e65ba37ef518a37a9dcd73c8f3dc3624da/src/assets/v1.4.1/safe_proxy_factory.json)             |
| Safe singleton        | `0x41675C099F32341bf84BFc5382aF534df5C7461a` | [singleton JSON](https://github.com/safe-global/safe-deployments/blob/908626e65ba37ef518a37a9dcd73c8f3dc3624da/src/assets/v1.4.1/safe.json)                         |
| SafeL2 singleton      | `0x29fcB43b46531BcA003ddC8FCB67FFE91900C762` | [SafeL2 JSON](https://github.com/safe-global/safe-deployments/blob/908626e65ba37ef518a37a9dcd73c8f3dc3624da/src/assets/v1.4.1/safe_l2.json)                         |
| Compatibility handler | `0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99` | [handler JSON](https://github.com/safe-global/safe-deployments/blob/908626e65ba37ef518a37a9dcd73c8f3dc3624da/src/assets/v1.4.1/compatibility_fallback_handler.json) |

This establishes published registry records, **not current chain runtime or account configuration**. No RPC deployment probes were performed. Before activation, authorized verification must establish the selected BREAD Safe's code, singleton/version, handler, owners/threshold, modules and guard, and the infrastructure's expected runtime hashes on each chain. The explorer was inaccessible during research; no missing state is assumed.

## Proposed atomic deployer contract

Use a separate enforcing alpha deployer or carefully override **both** current and `LegacyParams` selectors of the existing deployer. They presently accept arbitrary owners; adding only a new Safe entrypoint would leave a bypass. The generic public factory can still create other instances, so approved alpha identity must bind the enforcing deployer and fixed custody implementation. A frontend-only rule does not bind direct contract callers.

Proposed transaction sequence:

1. Resolve a fixed, approved chain manifest; reject unsupported chains, wrong chain identity, unverified BREAD account or infrastructure, and unapproved custody beacons.
2. Derive `creator` from the authenticated direct caller. Construct exactly `[creator, breadSafe]`, threshold 2. Reject zero, Safe sentinel address, duplicates, creator equal to breadSafe, and self ownership. Do not accept arbitrary owner/threshold/setup/module/payment parameters from the frontend.
3. Derive a new Safe salt from chain, alpha deployer, creator, complete configuration hash and user salt. Call the pinned Safe proxy factory with **nonempty initialization calldata**: selected singleton, approved compatibility handler, setup target zero, empty setup data, zero payment. No temporary owner, delegatecall setup, recovery module or hidden signer.
4. Set instance owner to the created Safe internally and call the existing internal `_deploy(p, creator)` logic, using NEW fixed custody beacons. Hand every per-instance owner role directly to the Safe; verify final owner/claimer/wiring invariants. The cooperative is an owner of the instance Safe, not a direct custody rescue role.
5. Emit creator, instance Safe, chain, configuration hash and all instance addresses. Any setup or instance failure reverts the entire transaction, including the new Safe creation. There is no partially initialized success path.

A wrapper calling the current external deployer changes `msg.sender` to the wrapper, changing salts and cross-chain family identity. Preserve the original authenticated creator in the internal call; never substitute `tx.origin`. Initially disable generic relaying. Any later relayer path requires a creator signature binding chain, verifying deployer, complete parameters, nonce and expiry. The existing Privy/EIP-7702 sponsored path needs a separate benign integration test of actual caller semantics before enablement.

Receipt-loss recovery must resolve the exact emitted deployment identity before retry. A public Safe factory permits pre-creation of a predicted initialized Safe; do not trust an existing address without complete validation. A fresh salt retry after confirming the failed/absent result is a simpler default than silently accepting an existing Safe. Retries should never create a user-only instance.

No real Safe proxy setup, nested-signature execution or transaction was performed here. Local integration tests still needed: atomic rollback, duplicate/sentinel owners, owner/threshold exactness, modules/guard/payment absence, both legacy/current selectors, relayer identity, receipt-loss recovery and selected canonical Safe version behavior. The source reference is [Safe v1.4.1 `bf943f80fec5ac647159d26161446ac5d716a294`](https://github.com/safe-fndn/safe-smart-account/tree/bf943f80fec5ac647159d26161446ac5d716a294), LGPL-3.0-only. Its [audit metadata](https://github.com/safe-fndn/safe-smart-account/blob/bf943f80fec5ac647159d26161446ac5d716a294/docs/audit_1_4_0.md) references an earlier revision and a later fix; this proposed integration is not audited by association.

## Nested signing and recovery

The deploying wallet contributes one authorization. The BREAD Safe contributes the other under its **own** threshold; one cooperative signer is not automatically the Safe's authorization. Official [nested Safe UI guidance](https://help.safe.global/articles/5578582438-nested-safes) describes the workflow, but this exact cooperative account and UI flow remain unverified.

The selected [Safe implementation](https://github.com/safe-fndn/safe-smart-account/blob/bf943f80fec5ac647159d26161446ac5d716a294/contracts/Safe.sol) checks contract-owner signatures using legacy `isValidSignature(bytes,bytes)`. Modern bytes32 EIP-1271 support alone is insufficient. The BREAD Safe's handler and signed message envelope must match; use official signature tooling. See the [handler source](https://github.com/safe-fndn/safe-smart-account/blob/bf943f80fec5ac647159d26161446ac5d716a294/contracts/handler/CompatibilityFallbackHandler.sol) and [Safe signature documentation](https://docs.safe.global/advanced/smart-account-signatures).

Alternatively, the BREAD Safe can execute `approveHash(instanceSafeTxHash)` on the instance Safe, followed by execution with that contract-owner approval and the user's signature. That adds a cooperative transaction and still requires the BREAD Safe's own threshold. Neither path was signed or submitted.

2-of-2 requires mutual approval but either unavailable party can stop administration. Loss of the user's key, deadlock within BREAD's Safe or loss of its own threshold can strand admin powers. Ordinary owner replacement also requires the existing threshold. 1-of-2 allows either party to act alone, including changing owners; it does not implement mutual approval. Do not add unilateral recovery implicitly. Standard Safe owners can jointly change their owner set/threshold later: “exactly two” is an **initialization** guarantee unless an additional enduring policy is designed and approved.

## What the Safe controls

The instance Safe would control instance owner settings, including claimer rotation, bounded daily proposals, allowed rescues, cycle/configuration and relevant registry administration. Donated monthly duration/evidence rules have no owner setter. The Safe would **not** own the existing shared factory or beacons; the current deployment script assigns shared upgrades to its broadcaster.

An upgradeable token/pool beacon could remove custody policy regardless of Safe ownership. The defensible local alpha option is the new `AlphaFixedBeacon` (no owner or upgrade function), expressly for new alpha custody only. Distribution modules may remain replaceable because custody enforces its limits independently. External vault upgrades remain a separate trust dependency. Existing deployments and shared ownership are untouched.

## Decisions before implementation/activation

Select Core versus Shared Treasury (or provide an official alternative); approve 2-of-2 and its deadlock/recovery policy; approve fixed custody for new alpha instances; decide whether the “exactly two” rule must persist after setup; verify supported chain/runtime manifests; approve direct-wallet-only launch or validate sponsored callers; complete atomic/nested-signing local tests and frontend partial-claim/cap UX. Until then all alpha deployment networks remain disabled.
