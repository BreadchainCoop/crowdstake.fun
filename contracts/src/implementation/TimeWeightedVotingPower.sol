// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IVotingPowerStrategy} from "../interfaces/IVotingPowerStrategy.sol";
import {IVotesCheckpoints} from "../interfaces/IVotesCheckpoints.sol";
import {ICycleModule} from "../interfaces/ICycleModule.sol";
import {Checkpoints} from "@openzeppelin/contracts/utils/structs/Checkpoints.sol";
import {Ownable} from "@solady/contracts/auth/Ownable.sol";

/// @title TimeWeightedVotingPower
/// @author BreadKit
/// @notice Lossless time-weighted voting power calculation using the breadchain pattern
/// @dev Walks the token's ERC20Votes checkpoint array to compute the exact
///      area-under-the-curve of delegated votes, then divides by a period length to
///      produce a time-weighted average. Every balance change is accounted for — no
///      sampling or approximation.
///
///      Voting power is measured over a window that cannot be gamed by moving tokens
///      during the cycle being voted on:
///
///      - Closed-window mode (normal operation, from the second cycle on): the average
///        balance over the previous cycle, [previousCycleStartBlock, lastCycleStartBlock).
///        That window has already closed when voting opens, so every voter's power is
///        fixed for the whole cycle and transfers made during the cycle earn nobody any
///        power. The sum of power across all addresses is bounded by token supply.
///        Trade-off: a new depositor gets a vote from the cycle after they deposit.
///
///      - Fallback mode (first cycle, or a cycle module that has not recorded a previous
///        cycle yet, e.g. right after an upgrade): the area over the elapsed part of the
///        current cycle, divided by the FULL cycle length (or the elapsed blocks if the
///        cycle has overrun). Holding intervals for the same tokens are disjoint across
///        addresses, so the sum of power across all addresses is again bounded by supply.
///        Power grows over the cycle, so voting later (or recasting) records more power.
///
///      Earlier versions divided the elapsed-window area by the elapsed blocks only, which
///      let one balance vote, move to a fresh address, and vote again with near-full
///      power, repeatedly.
contract TimeWeightedVotingPower is IVotingPowerStrategy, Ownable {
    // ============ Errors ============

    /// @notice Thrown when attempting to initialize with zero address token
    error InvalidToken();

    /// @notice Thrown when attempting to initialize with zero address cycle module
    error InvalidCycleModule();

    /// @notice Thrown when start block is not before end block
    error StartAfterEnd();

    /// @notice Thrown when end block is in the future
    error FuturePeriod();

    // ============ Immutable Storage ============

    /// @notice The ERC20Votes token used for voting power calculation
    IVotesCheckpoints public immutable votingToken;

    /// @notice The cycle module for period tracking and lookback derivation
    ICycleModule public immutable cycleModule;

    /// @notice Constructs the time-weighted voting power strategy
    /// @dev Reverts if either token or cycle module address is zero
    /// @param _votingToken The ERC20Votes token with checkpoint support
    /// @param _cycleModule The cycle module for period tracking
    constructor(IVotesCheckpoints _votingToken, ICycleModule _cycleModule) {
        if (address(_votingToken) == address(0)) revert InvalidToken();
        if (address(_cycleModule) == address(0)) revert InvalidCycleModule();

        votingToken = _votingToken;
        cycleModule = _cycleModule;

        _initializeOwner(msg.sender);
    }

    /// @inheritdoc IVotingPowerStrategy
    /// @dev See the contract-level notes for the closed-window and fallback modes.
    function getCurrentVotingPower(address account) external view override returns (uint256) {
        uint256 cycleStart = cycleModule.lastCycleStartBlock();
        uint256 prevStart = _previousCycleStart();

        // Closed-window mode: the previous cycle, which ended before this one opened.
        if (prevStart != 0 && prevStart < cycleStart) {
            return _calculateArea(account, prevStart, cycleStart) / (cycleStart - prevStart);
        }

        // Fallback mode: elapsed part of the current cycle, normalised by the full cycle length.
        if (block.number <= cycleStart) return 0;
        uint256 elapsed = block.number - cycleStart;
        uint256 len = cycleModule.cycleLength();
        uint256 divisor = elapsed > len ? elapsed : len;
        return _calculateArea(account, cycleStart, block.number) / divisor;
    }

    /// @notice Calculate time-weighted voting power for a specific period
    /// @param account The account to calculate voting power for
    /// @param startBlock The start block of the period
    /// @param endBlock The end block of the period (exclusive)
    /// @return The time-weighted average voting power
    function getVotingPowerForPeriod(address account, uint256 startBlock, uint256 endBlock)
        external
        view
        returns (uint256)
    {
        if (startBlock >= endBlock) revert StartAfterEnd();
        if (endBlock > block.number) revert FuturePeriod();
        return _calculateTimeWeightedPower(account, startBlock, endBlock);
    }

    /// @dev Reads the previous cycle's start block, tolerating cycle modules that predate
    ///      the getter (returns 0, which selects fallback mode).
    function _previousCycleStart() internal view returns (uint256) {
        try cycleModule.previousCycleStartBlock() returns (uint256 prev) {
            return prev;
        } catch {
            return 0;
        }
    }

    /// @dev Time-weighted average over [start, end): the area divided by the period length.
    function _calculateTimeWeightedPower(address account, uint256 start, uint256 end) internal view returns (uint256) {
        return _calculateArea(account, start, end) / (end - start);
    }

    /// @dev Walks the token's checkpoint array in reverse to compute the exact
    ///      integral of (delegated votes * blocks held) over [start, end).
    ///      This is the breadchain pattern — every balance change is accounted for.
    function _calculateArea(address account, uint256 start, uint256 end) internal view returns (uint256 totalArea) {
        uint32 numCkpts = votingToken.numCheckpoints(account);
        if (numCkpts == 0) return 0;

        uint256 upperBound = end;

        for (uint32 i = numCkpts; i > 0; i--) {
            Checkpoints.Checkpoint208 memory ckpt = votingToken.checkpoints(account, i - 1);
            uint256 key = uint256(ckpt._key);
            uint256 value = uint256(ckpt._value);

            // Checkpoint is at or after the period end — skip it
            if (key >= end) continue;

            if (key <= start) {
                // Checkpoint predates the period — its value covers [start, upperBound)
                totalArea += value * (upperBound - start);
                break;
            }

            // Checkpoint is within (start, end) — its value covers [key, upperBound)
            totalArea += value * (upperBound - key);
            upperBound = key;
        }
    }
}
