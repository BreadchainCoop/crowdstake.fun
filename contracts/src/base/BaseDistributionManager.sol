// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AbstractDistributionManager} from "../abstract/AbstractDistributionManager.sol";
import {IDistributionStrategy} from "../interfaces/IDistributionStrategy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

/// @title BaseDistributionManager
/// @notice Concrete implementation of AbstractDistributionManager that distributes to a single strategy
/// @dev Simple manager that distributes all yield to one configured strategy
contract BaseDistributionManager is AbstractDistributionManager, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    // ============ EIP-7201 Namespaced Storage ============

    /// @custom:storage-location erc7201:crowdstake.storage.BaseDistributionManager
    struct BaseDistributionManagerStorage {
        /// @notice The single strategy that receives all claimed yield
        IDistributionStrategy distributionStrategy;
        /// @notice Strategy scheduled to replace the current one
        IDistributionStrategy pendingStrategy;
        /// @notice Timestamp after which the pending strategy can be applied (0 = none)
        uint256 pendingStrategyEta;
    }

    // keccak256(abi.encode(uint256(keccak256("crowdstake.storage.BaseDistributionManager")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant BASE_DISTRIBUTION_MANAGER_STORAGE =
        0xdffeca75c540883db4848c7547f16b9c4c134c1e52e1c95508e75190ee0d2100;

    function _getBaseDistributionManagerStorage() private pure returns (BaseDistributionManagerStorage storage $) {
        assembly {
            $.slot := BASE_DISTRIBUTION_MANAGER_STORAGE
        }
    }

    // ============ Public Getters ============

    /// @notice The single strategy that receives all claimed yield
    function distributionStrategy() public view returns (IDistributionStrategy) {
        return _getBaseDistributionManagerStorage().distributionStrategy;
    }

    /// @notice Strategy scheduled to replace the current one (address(0) if none)
    function pendingStrategy() public view returns (IDistributionStrategy) {
        return _getBaseDistributionManagerStorage().pendingStrategy;
    }

    /// @notice Timestamp after which the pending strategy can be applied (0 if none)
    function pendingStrategyEta() public view returns (uint256) {
        return _getBaseDistributionManagerStorage().pendingStrategyEta;
    }

    // ============ Errors ============

    /// @notice Thrown when no distribution strategy has been configured
    error StrategyNotSet();

    // ============ Events ============

    /// @notice Emitted when the distribution strategy is set or changed
    event StrategySet(address indexed strategy);

    /// @notice Emitted when a strategy change is scheduled
    event StrategyScheduled(address indexed strategy, uint256 eta);

    /// @notice Emitted when a scheduled strategy change is cancelled
    event StrategyCancelled(address indexed strategy);

    /// @notice Initializes the BaseDistributionManager with a single distribution strategy.
    /// @dev Classic token path: the yield module defaults to the base token. Byte-identical to
    ///      the pre-pool-mode initializer — existing beacons/instances are unaffected.
    /// @param _cycleManager Address of the cycle manager
    /// @param _recipientRegistry Address of the recipient registry
    /// @param _baseToken Address of the base token with yield
    /// @param _votingModule Address of the voting module
    /// @param _strategy Address of the distribution strategy to use
    /// @param _owner Address that will own this contract (receives onlyOwner privileges)
    function initialize(
        address _cycleManager,
        address _recipientRegistry,
        address _baseToken,
        address _votingModule,
        address _strategy,
        address _owner
    ) external initializer {
        // yieldModule defaults to baseToken (token mode), exactly as before.
        _initialize(_cycleManager, _recipientRegistry, _baseToken, _votingModule, address(0), _strategy, _owner);
    }

    /// @notice Initializes the BaseDistributionManager with the yield module fixed at construction.
    /// @dev POOL MODE overload: the deployer passes the pool as `_yieldModule` at proxy creation, so
    ///      the yield source is immutable for the life of the proxy — there is NO post-init owner
    ///      setter to repoint it (review S1). Passing address(0) is identical to the classic
    ///      initializer (yieldModule = baseToken).
    /// @param _yieldModule Address of the yield module; address(0) defaults to _baseToken.
    function initialize(
        address _cycleManager,
        address _recipientRegistry,
        address _baseToken,
        address _votingModule,
        address _yieldModule,
        address _strategy,
        address _owner
    ) external initializer {
        _initialize(_cycleManager, _recipientRegistry, _baseToken, _votingModule, _yieldModule, _strategy, _owner);
    }

    /// @dev Shared initializer body for both overloads.
    function _initialize(
        address _cycleManager,
        address _recipientRegistry,
        address _baseToken,
        address _votingModule,
        address _yieldModule,
        address _strategy,
        address _owner
    ) private {
        // Initialize parent AbstractDistributionManager
        __AbstractDistributionManager_init(
            _cycleManager, _recipientRegistry, _baseToken, _votingModule, _yieldModule, _owner
        );
        __ReentrancyGuard_init();

        // Set the single strategy
        if (_strategy != address(0)) {
            _getBaseDistributionManagerStorage().distributionStrategy = IDistributionStrategy(_strategy);
            emit StrategySet(_strategy);
        }
    }

    /// @notice Sets the distribution strategy immediately (only while no config delay is enabled)
    /// @param _strategy Address of the strategy contract
    function setDistributionStrategy(address _strategy) external onlyOwner onlyWithoutDelay {
        _setStrategy(_strategy);
    }

    /// @notice Schedules a distribution strategy change, applicable after {configDelay} (requires a delay)
    /// @dev Replaces any change already scheduled (restarting the delay)
    /// @param _strategy Address of the new strategy contract
    function scheduleDistributionStrategy(address _strategy) external onlyOwner {
        if (_strategy == address(0)) revert ZeroAddress();
        BaseDistributionManagerStorage storage $ = _getBaseDistributionManagerStorage();
        uint256 eta = _scheduleEta();
        $.pendingStrategy = IDistributionStrategy(_strategy);
        $.pendingStrategyEta = eta;
        emit StrategyScheduled(_strategy, eta);
    }

    /// @notice Applies the scheduled strategy once its delay has elapsed (callable by anyone)
    function executeDistributionStrategy() external {
        BaseDistributionManagerStorage storage $ = _getBaseDistributionManagerStorage();
        uint256 eta = $.pendingStrategyEta;
        if (eta == 0) revert NothingScheduled();
        if (block.timestamp < eta) revert TimelockNotElapsed();
        address next = address($.pendingStrategy);
        $.pendingStrategy = IDistributionStrategy(address(0));
        $.pendingStrategyEta = 0;
        _setStrategy(next);
    }

    /// @notice Cancels the scheduled strategy change
    function cancelDistributionStrategy() external onlyOwner {
        BaseDistributionManagerStorage storage $ = _getBaseDistributionManagerStorage();
        if ($.pendingStrategyEta == 0) revert NothingScheduled();
        address cancelled = address($.pendingStrategy);
        $.pendingStrategy = IDistributionStrategy(address(0));
        $.pendingStrategyEta = 0;
        emit StrategyCancelled(cancelled);
    }

    function _setStrategy(address _strategy) private {
        if (_strategy == address(0)) revert ZeroAddress();
        _getBaseDistributionManagerStorage().distributionStrategy = IDistributionStrategy(_strategy);
        emit StrategySet(_strategy);
    }

    /// @notice Checks if distribution is ready based on cycle completion, votes, and yield
    /// @return ready True if cycle is complete, there are votes, recipients, and sufficient yield
    function isDistributionReady() public view override returns (bool ready) {
        if (cycleManager().distributionManager() != address(this)) return false;
        if (!cycleManager().isCycleComplete()) return false;

        uint256 totalVotes = getTotalCurrentVotingPower();
        if (totalVotes == 0) return false;

        uint256 recipientCount = recipientRegistry().getRecipientCount();
        if (recipientCount == 0) return false;

        return yieldModule().yieldAccrued() >= recipientCount;
    }

    /// @notice Claims yield and distributes to the configured strategy
    function claimAndDistribute() external override nonReentrant {
        if (!isDistributionReady()) revert DistributionNotReady();
        IDistributionStrategy strategy = _getBaseDistributionManagerStorage().distributionStrategy;
        if (address(strategy) == address(0)) revert StrategyNotSet();

        // Get the amount of yield available
        uint256 yieldAmount = yieldModule().yieldAccrued();
        if (yieldAmount == 0) revert NoYieldAvailable();

        // Claim yield to this contract
        yieldModule().claimYield(yieldAmount, address(this));
        emit YieldClaimed(yieldAmount);

        // Transfer tokens to strategy
        baseToken().safeTransfer(address(strategy), yieldAmount);

        // Trigger distribution in strategy
        strategy.distribute(yieldAmount);

        emit YieldDistributed(address(strategy), yieldAmount);

        // Advance cycle atomically with distribution
        cycleManager().startNewCycle();
    }
}
