// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

/// @notice Local alpha policy; opt-in through NEW custody implementations only.
/// @dev Scope is one custody address on one chain, NOT a cross-instance or cross-chain cap.
///      The custody beacon owner can replace this code: that authority remains trusted.
abstract contract AlphaCustodyPolicy {
    error DailyOutflowExceeded();
    error InvalidDailyLimit();
    error DailyLimitPending();
    error DailyLimitNotReady();
    error UnsupportedDecimals();
    error InvalidVaultAsset();
    error PeriodYieldUnavailable();
    error PrincipalNotBacked();

    uint256 public constant DISTRIBUTION_PERIOD = 30 days;
    uint256 public constant DAILY_LIMIT_DELAY = 2 days;
    address public immutable OUTFLOW_ASSET;
    uint256 public immutable MAX_DAILY_OUTFLOW;

    // Dedicated unstructured slot; no existing token or pool storage layout is changed.
    bytes32 private constant POLICY_STORAGE = keccak256("crowdstake.alpha.custody.policy.v1");

    struct PolicyStorage {
        uint256 day;
        uint256 used;
        uint256 limit;
        bool configured;
        uint256 pendingLimit;
        uint256 pendingAt;
        uint256 paidPeriodPlusOne;
        uint256 paidAt;
    }

    event DailyLimitProposed(uint256 limit, uint256 executableAt);
    event DailyLimitApplied(uint256 limit);
    event DailyOutflowConsumed(uint256 indexed day, uint256 amount, uint256 used);
    event DistributionPeriodConsumed(uint256 indexed accrualPeriod, uint256 amount);

    constructor(address asset_) {
        uint8 d = IERC20Metadata(asset_).decimals();
        if (d > 18) revert UnsupportedDecimals();
        OUTFLOW_ASSET = asset_;
        MAX_DAILY_OUTFLOW = 500 * 10 ** uint256(d);
    }

    function _policy() private pure returns (PolicyStorage storage s) {
        bytes32 slot = POLICY_STORAGE;
        assembly {
            s.slot := slot
        }
    }

    /// @notice Exact identity of the underlying; same symbols do not imply same asset.
    function outflowAssetIdentity() external view returns (uint256 chainId, address asset) {
        return (block.chainid, OUTFLOW_ASSET);
    }

    /// @notice Fixed UTC-day limit, shared by every user of this custody instance.
    function dailyOutflowLimit() public view returns (uint256) {
        PolicyStorage storage s = _policy();
        return s.configured ? s.limit : MAX_DAILY_OUTFLOW;
    }

    function dailyOutflowUsed() public view returns (uint256) {
        PolicyStorage storage s = _policy();
        return s.day == block.timestamp / 1 days ? s.used : 0;
    }

    function dailyOutflowRemaining() external view returns (uint256) {
        uint256 limit = dailyOutflowLimit();
        uint256 used = dailyOutflowUsed();
        return limit > used ? limit - used : 0;
    }

    function pendingDailyOutflowLimit() external view returns (uint256 limit, uint256 executableAt) {
        PolicyStorage storage s = _policy();
        return (s.pendingLimit, s.pendingAt);
    }

    /// @dev Derived contract exposes this only to its custody owner, never the distributor.
    function _proposeDailyOutflowLimit(uint256 limit) internal {
        if (limit > MAX_DAILY_OUTFLOW) revert InvalidDailyLimit();
        PolicyStorage storage s = _policy();
        if (s.pendingAt != 0) revert DailyLimitPending();
        s.pendingLimit = limit;
        s.pendingAt = block.timestamp + DAILY_LIMIT_DELAY;
        emit DailyLimitProposed(limit, s.pendingAt);
    }

    /// @notice Permissionless execution of an owner's bounded, delayed setting. Usage is preserved.
    function applyDailyOutflowLimit() external {
        PolicyStorage storage s = _policy();
        if (s.pendingAt == 0 || block.timestamp < s.pendingAt) revert DailyLimitNotReady();
        s.limit = s.pendingLimit;
        s.configured = true;
        s.pendingAt = 0;
        emit DailyLimitApplied(s.limit);
    }

    function _useDailyOutflow(uint256 amount) internal {
        PolicyStorage storage s = _policy();
        uint256 day = block.timestamp / 1 days;
        if (s.day != day) {
            s.day = day;
            s.used = 0;
        }
        uint256 limit = dailyOutflowLimit();
        if (s.used > limit || amount > limit - s.used) revert DailyOutflowExceeded();
        s.used += amount; // Before any external asset transfer. Reverts roll back usage.
        emit DailyOutflowConsumed(day, amount, s.used);
    }

    /// @notice Fixed 30-day epochs anchored at Unix epoch; not calendar months.
    function distributionPeriod() public view returns (uint256) {
        return block.timestamp / DISTRIBUTION_PERIOD;
    }

    /// @dev Only the immediately PREVIOUS completed period can be paid; missed periods expire.
    ///      A second 30-day cooldown avoids near-adjacent payouts at epoch boundaries.
    function _periodYieldAvailable(uint256 donatedSurplus) internal view returns (uint256) {
        PolicyStorage storage s = _policy();
        uint256 period = distributionPeriod();
        if (period == 0 || s.paidPeriodPlusOne == period) return 0;
        if (s.paidPeriodPlusOne != 0 && block.timestamp - s.paidAt < DISTRIBUTION_PERIOD) return 0;
        uint256 eligible = _provenDonatedYield(period - 1);
        return eligible < donatedSurplus ? eligible : donatedSurplus;
    }

    function _useDistributionPeriod(uint256 amount, uint256 donatedSurplus) internal {
        if (amount == 0 || amount > _periodYieldAvailable(donatedSurplus)) revert PeriodYieldUnavailable();
        PolicyStorage storage s = _policy();
        uint256 period = distributionPeriod();
        s.paidPeriodPlusOne = period;
        s.paidAt = block.timestamp;
        // A partial payment also consumes the whole period: no remainder/catch-up payout.
        emit DistributionPeriodConsumed(period - 1, amount);
    }

    /// @dev Generic ERC-4626 current valuation does NOT prove period accrual. No oracle,
    ///      owner setter, manager argument, or lazy surplus snapshot is accepted as evidence.
    ///      All shipped alpha variants therefore disable donated distributions. A future
    ///      source-specific implementation needs separate accounting review and approval.
    function _provenDonatedYield(uint256) internal view virtual returns (uint256) {
        return 0;
    }
}
