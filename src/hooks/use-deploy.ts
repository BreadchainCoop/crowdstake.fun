"use client";

import { useCallback, useMemo, useState } from "react";
import {
  BaseError,
  ContractFunctionRevertedError,
  decodeEventLog,
  type Address,
  type Hex,
  type Log,
} from "viem";
import {
  useChainId,
  useReadContract,
  useWaitForTransactionReceipt,
} from "wagmi";
import { deployerAbi } from "@/lib/abis";
import { CHAINS } from "@/lib/chains";
import { parseTxError } from "@/hooks/use-tx";
import { useWalletActions } from "@/components/wallet/wallet-actions";
import type { InstanceAddresses } from "@/lib/instance";

/** True when a read failed because the contract REVERTED (vs a flaky RPC). */
function isRevert(error: unknown): boolean {
  return (
    error instanceof BaseError &&
    error.walk((e) => e instanceof ContractFunctionRevertedError) !== null
  );
}

export interface DeployerPoolSupport {
  /** true = deployer exposes supportsPoolMode() (a 14-field pool deploy works);
   *  false = it predates pool mode (deploys MUST issue a token); undefined while
   *  the probe is in flight or on a chain with no deployer. */
  supported: boolean | undefined;
  /** The probe is still resolving (hydration-safe: undefined until it lands). */
  isPending: boolean;
}

/**
 * Feature-detect whether a chain's pinned deployer understands pool mode.
 *
 * Appending `issueToken` to deploy()'s Params changed its SELECTOR, so the
 * new 14-field call REVERTS on the OLD live deployers. Until pool-capable
 * deployers ship, the wizard must probe first: `supportsPoolMode()` reads true
 * on a capable deployer and REVERTS on an old one (the same probe-and-revert
 * pattern as useYieldSplit's `supported`). A revert IS the answer (unsupported
 * — don't retry it), but a transient RPC failure isn't: without retry it would
 * wrongly report "supported" on a capable chain and let a reverting deploy
 * through, so classify with BaseError.walk and retry non-revert errors.
 */
export function useDeployerPoolSupport(chainId: number): DeployerPoolSupport {
  return useDeployerCapability(chainId, "supportsPoolMode");
}

/**
 * Feature-detect whether a chain's pinned deployer has the opt-in config delay
 * overload, deploy(Params, uint256 configDelay). Same probe-and-revert pattern
 * as useDeployerPoolSupport: older deployers lack supportsConfigDelay() and the
 * read reverts, so the wizard hides the delay option and deploys without one.
 */
export function useDeployerConfigDelaySupport(
  chainId: number,
): DeployerPoolSupport {
  return useDeployerCapability(chainId, "supportsConfigDelay");
}

/** Shared capability probe: true / false (reverted) / undefined (pending). */
function useDeployerCapability(
  chainId: number,
  functionName: "supportsPoolMode" | "supportsConfigDelay",
): DeployerPoolSupport {
  const deployer = CHAINS[chainId]?.deployer ?? undefined;
  const read = useReadContract({
    address: deployer,
    abi: deployerAbi,
    functionName,
    chainId,
    query: {
      enabled: Boolean(deployer),
      retry: (failureCount, error) => !isRevert(error) && failureCount < 2,
      staleTime: Infinity,
    },
  });
  // No deployer on this chain → nothing to probe (undefined, not pending).
  if (!deployer) return { supported: undefined, isPending: false };
  const supported = read.isError
    ? false
    : read.data !== undefined
      ? Boolean(read.data)
      : undefined;
  return { supported, isPending: read.isPending };
}

export interface DeployParams {
  owner: Address;
  cycleLength: bigint;
  tokenName: string;
  tokenSymbol: string;
  maxVotingPoints: bigint;
  salt: Hex;
  // 0 = admin registry, 1 = democratic (recipient-voted).
  registryKind?: number;
  initialRecipients?: Address[];
  proposalExpiry?: bigint;
  // 0 = proportional (votes), 1 = equal, 2 = split (half votes / half equal).
  distributionKind?: number;
  // Instance artwork (off-chain URIs). Empty string = none.
  tokenImageURI?: string;
  bannerImageURI?: string;
  // Multi-chain family instance (see lib/families.ts). Default false = classic.
  crossChain?: boolean;
  // Issue a transferable ERC-20? Default FALSE = pool mode (a StakePool sits
  // at the instance's token slot — deposits tracked, no token minted).
  issueToken?: boolean;
  // Opt-in delay (seconds) on changing the instance's voting module /
  // distribution strategies. 0 / undefined = none (the classic deploy call).
  // Only send > 0 to a deployer where useDeployerConfigDelaySupport is true.
  configDelay?: bigint;
}

/** The 14-field Params tuple shared by both deploy() overloads. */
export function toDeployTuple(p: DeployParams) {
  return {
    owner: p.owner,
    cycleLength: p.cycleLength,
    tokenName: p.tokenName,
    tokenSymbol: p.tokenSymbol,
    maxVotingPoints: p.maxVotingPoints,
    salt: p.salt,
    registryKind: p.registryKind ?? 0,
    initialRecipients: p.initialRecipients ?? [],
    proposalExpiry: p.proposalExpiry ?? 0n,
    distributionKind: p.distributionKind ?? 0,
    tokenImageURI: p.tokenImageURI ?? "",
    bannerImageURI: p.bannerImageURI ?? "",
    crossChain: p.crossChain ?? false,
    // Default FALSE = pool mode (no token issued) — the struct's zero value,
    // matching the contract's own default.
    issueToken: p.issueToken ?? false,
  };
}

/** Decode the deployed instance out of a receipt's SystemDeployed event. */
export function decodeInstanceFromLogs(
  logs: readonly Log[],
): InstanceAddresses | null {
  for (const log of logs) {
    try {
      const ev = decodeEventLog({
        abi: deployerAbi,
        data: log.data,
        topics: log.topics,
      });
      if (ev.eventName === "SystemDeployed" && "instance" in ev.args) {
        // The event tuple names + order differ from InstanceAddresses
        // (notably `registry` -> `recipientRegistry`), so map explicitly.
        const i = ev.args.instance as {
          cycleModule: Address;
          registry: Address;
          token: Address;
          votingPowerStrategy: Address;
          distributionManager: Address;
          distributionStrategy: Address;
          secondaryDistributionStrategy: Address;
          votingModule: Address;
        };
        return {
          token: i.token,
          distributionManager: i.distributionManager,
          cycleModule: i.cycleModule,
          votingModule: i.votingModule,
          recipientRegistry: i.registry,
          distributionStrategy: i.distributionStrategy,
          votingPowerStrategy: i.votingPowerStrategy,
        };
      }
    } catch {
      // not our event — keep scanning
    }
  }
  return null;
}

/**
 * Deploy a full CrowdStake instance in one transaction via CrowdStakeDeployer,
 * then surface the resulting instance addresses (decoded from SystemDeployed).
 */
export function useDeployInstance() {
  // Deploying is a write on the wallet's CURRENT chain — use ITS deployer.
  // Look the chain up directly (NOT chainConfig, which falls back to the
  // default chain): on an unsupported chain we must have no deployer so the
  // tx isn't sent to the default-chain deployer address, and canDeploy is false.
  const chainId = useChainId();
  const cfg = CHAINS[chainId];
  const deployer = cfg?.deployer ?? null;
  // Deploys go through the wallet-actions layer like every other write: gas-
  // sponsored (gasless) on a Privy embedded wallet — which holds no native
  // token, so a raw self-paid write could never even estimate — else a normal
  // self-paid wallet tx.
  const { sendSponsored } = useWalletActions();
  const [hash, setHash] = useState<Hex | undefined>(undefined);
  const [isSigning, setIsSigning] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const {
    data: receipt,
    isLoading: isConfirming,
    isSuccess,
    error: receiptError,
  } = useWaitForTransactionReceipt({ hash, chainId });

  const reset = useCallback(() => {
    setHash(undefined);
    setIsSigning(false);
    setSubmitError(null);
  }, []);

  const instance = useMemo<InstanceAddresses | null>(
    () => (receipt ? decodeInstanceFromLogs(receipt.logs) : null),
    [receipt],
  );

  const deploy = async (p: DeployParams) => {
    if (!deployer) {
      throw new Error(
        `${cfg?.chain.name ?? `chain ${chainId}`} isn't supported for deploys yet — switch to a supported chain.`,
      );
    }
    setSubmitError(null);
    setHash(undefined);
    setIsSigning(true);
    try {
      const tuple = toDeployTuple(p);
      // No delay → the classic single-arg overload (works on every deployer);
      // a delay → the two-arg overload (only on supportsConfigDelay deployers).
      const h =
        p.configDelay && p.configDelay > 0n
          ? await sendSponsored({
              chainId,
              address: deployer,
              abi: deployerAbi,
              functionName: "deploy",
              args: [tuple, p.configDelay],
            })
          : await sendSponsored({
              chainId,
              address: deployer,
              abi: deployerAbi,
              functionName: "deploy",
              args: [tuple],
            });
      setHash(h);
      return h;
    } catch (e) {
      const message = parseTxError(e);
      setSubmitError(message);
      throw new Error(message);
    } finally {
      setIsSigning(false);
    }
  };

  const status: "idle" | "signing" | "confirming" | "success" | "error" =
    submitError || receiptError
      ? "error"
      : isSuccess
        ? "success"
        : isConfirming
          ? "confirming"
          : isSigning
            ? "signing"
            : "idle";

  return {
    deploy,
    hash,
    instance,
    /** The chain the instance is being deployed on (the wallet's chain). */
    chainId,
    /** Whether this chain has a deployer (else deploys are unavailable). */
    canDeploy: Boolean(deployer),
    status,
    isBusy: isSigning || isConfirming,
    isSuccess,
    error: submitError ?? (receiptError ? parseTxError(receiptError) : null),
    reset,
  };
}
