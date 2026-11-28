// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IVotingPowerStrategy} from "../../interfaces/IVotingPowerStrategy.sol";
import {ICycleModule} from "../../interfaces/ICycleModule.sol";
import {IVotes} from "@openzeppelin/contracts/governance/utils/IVotes.sol";

/// @title TokenBasedVotingPower
/// @author BreadKit
/// @notice Token balance-based voting power calculation strategy
/// @dev Implements IVotingPowerStrategy using ERC20Votes tokens.
///      Voting power is the delegated vote balance snapshotted at the block before the
///      current cycle started. Reading live votes would let a holder vote, transfer the
///      tokens, and vote again from the new address (or vote with a same-transaction flash
///      loan); a snapshot taken before voting opened gives each token one vote per cycle.
///      Users must delegate to themselves or another address to have voting power.
contract TokenBasedVotingPower is IVotingPowerStrategy {
    // ============ Errors ============

    /// @notice Thrown when attempting to initialize with zero address token
    error InvalidToken();

    /// @notice Thrown when attempting to initialize with zero address cycle module
    error InvalidCycleModule();

    // ============ Immutable Storage ============

    /// @notice The ERC20Votes token used for voting power calculation
    /// @dev Must implement the IVotes interface from OpenZeppelin
    IVotes public immutable VOTING_TOKEN;

    /// @notice The cycle module whose cycle start defines the snapshot block
    ICycleModule public immutable CYCLE_MODULE;

    /// @notice Constructs the token-based voting power strategy
    /// @dev Reverts if the token or cycle module address is zero
    /// @param _votingToken The ERC20Votes token to use for voting power calculation
    /// @param _cycleModule The cycle module providing the current cycle's start block
    constructor(IVotes _votingToken, ICycleModule _cycleModule) {
        if (address(_votingToken) == address(0)) revert InvalidToken();
        if (address(_cycleModule) == address(0)) revert InvalidCycleModule();
        VOTING_TOKEN = _votingToken;
        CYCLE_MODULE = _cycleModule;
    }

    /// @inheritdoc IVotingPowerStrategy
    /// @dev Delegated votes at the block before the current cycle started.
    function getCurrentVotingPower(address account) external view override returns (uint256) {
        uint256 cycleStart = CYCLE_MODULE.lastCycleStartBlock();
        if (cycleStart == 0) return 0;
        return VOTING_TOKEN.getPastVotes(account, cycleStart - 1);
    }
}
