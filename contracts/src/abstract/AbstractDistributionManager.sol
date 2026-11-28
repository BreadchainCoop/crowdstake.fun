// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IDistributionManager} from "../interfaces/IDistributionManager.sol";
import {IYieldModule} from "../interfaces/IYieldModule.sol";
import {IVotingModule} from "../interfaces/IVotingModule.sol";
import {IRecipientRegistry} from "../interfaces/IRecipientRegistry.sol";
import {ICycleModule} from "../interfaces/ICycleModule.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

/// @title AbstractDistributionManager
/// @notice Abstract contract that manages yield claiming and distribution to strategies
/// @dev Claims yield from base token and distributes to the base strategy when conditions are met
abstract contract AbstractDistributionManager is Initializable, OwnableUpgradeable, IDistributionManager {
    using SafeERC20 for IERC20;

    // ============ EIP-7201 Namespaced Storage ============

    /// @custom:storage-location erc7201:crowdstake.storage.AbstractDistributionManager
    struct AbstractDistributionManagerStorage {
        /// @notice Module that exposes yield accrual on the base token
        IYieldModule yieldModule;
        /// @notice Module that tracks voting power and distribution weights
        IVotingModule votingModule;
        /// @notice Registry of eligible distribution recipients
        IRecipientRegistry recipientRegistry;
        /// @notice Cycle module that governs distribution timing
        ICycleModule cycleManager;
        /// @notice ERC-20 token from which yield is claimed and distributed
        IERC20 baseToken;
        /// @notice Off-chain URI (ipfs/https/data) for this instance's token image
        string tokenImageURI;
        /// @notice Off-chain URI (ipfs/https/data) for this instance's header/banner image
        string bannerImageURI;
        /// @notice Opt-in delay (seconds) on changing where yield is routed (voting module,
        ///         distribution strategies). 0 = no timelock: the owner's setters apply
        ///         immediately. Once set, it can only be raised (see {increaseConfigDelay}).
        uint256 configDelay;
        /// @notice Voting module scheduled to replace the current one
        address pendingVotingModule;
        /// @notice Timestamp after which the pending voting module can be applied (0 = none)
        uint256 pendingVotingModuleEta;
    }

    // keccak256(abi.encode(uint256(keccak256("crowdstake.storage.AbstractDistributionManager")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant ABSTRACT_DISTRIBUTION_MANAGER_STORAGE =
        0xc2850815a6e927da2b1ca8295fc9771026b76fea1a2c1c5ac7766e070eed3b00;

    function _getAbstractDistributionManagerStorage()
        internal
        pure
        returns (AbstractDistributionManagerStorage storage $)
    {
        assembly {
            $.slot := ABSTRACT_DISTRIBUTION_MANAGER_STORAGE
        }
    }

    // ============ Public Getters ============

    /// @notice Module that exposes yield accrual on the base token
    function yieldModule() public view returns (IYieldModule) {
        return _getAbstractDistributionManagerStorage().yieldModule;
    }

    /// @notice Module that tracks voting power and distribution weights
    function votingModule() public view returns (IVotingModule) {
        return _getAbstractDistributionManagerStorage().votingModule;
    }

    /// @notice Registry of eligible distribution recipients
    function recipientRegistry() public view returns (IRecipientRegistry) {
        return _getAbstractDistributionManagerStorage().recipientRegistry;
    }

    /// @notice Cycle module that governs distribution timing
    function cycleManager() public view returns (ICycleModule) {
        return _getAbstractDistributionManagerStorage().cycleManager;
    }

    /// @notice ERC-20 token from which yield is claimed and distributed
    function baseToken() public view returns (IERC20) {
        return _getAbstractDistributionManagerStorage().baseToken;
    }

    // ============ Instance Metadata (ERC-7572) ============

    /// @notice Off-chain URI for this instance's token image
    function tokenImageURI() public view returns (string memory) {
        return _getAbstractDistributionManagerStorage().tokenImageURI;
    }

    /// @notice Off-chain URI for this instance's header/banner image
    function bannerImageURI() public view returns (string memory) {
        return _getAbstractDistributionManagerStorage().bannerImageURI;
    }

    /// @notice ERC-7572 contract-level metadata: a data URI JSON pointing at the
    ///         instance's two image URIs (the distribution manager is the app's
    ///         canonical per-instance key; the token pulls this via its claimer).
    function contractURI() external view returns (string memory) {
        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        string memory json =
            string(abi.encodePacked('{"image":"', $.tokenImageURI, '","banner_image":"', $.bannerImageURI, '"}'));
        return string(abi.encodePacked("data:application/json;base64,", Base64.encode(bytes(json))));
    }

    /// @notice Upper bound on {configDelay}, so an owner cannot lock themselves out of
    ///         configuration changes by mistake.
    uint256 public constant MAX_CONFIG_DELAY = 90 days;

    /// @notice Opt-in delay on routing changes (0 = immediate setters, no timelock)
    function configDelay() public view returns (uint256) {
        return _getAbstractDistributionManagerStorage().configDelay;
    }

    /// @notice Voting module scheduled to replace the current one (address(0) if none)
    function pendingVotingModule() public view returns (address) {
        return _getAbstractDistributionManagerStorage().pendingVotingModule;
    }

    /// @notice Timestamp after which the pending voting module can be applied (0 if none)
    function pendingVotingModuleEta() public view returns (uint256) {
        return _getAbstractDistributionManagerStorage().pendingVotingModuleEta;
    }

    // ============ Errors ============

    /// @notice Thrown when an immediate setter is used while a config delay is enabled
    error TimelockRequired();
    /// @notice Thrown when scheduling a change on an instance with no config delay
    error NoTimelock();
    /// @notice Thrown when a new config delay is not above the current one or exceeds the max
    error InvalidConfigDelay();
    /// @notice Thrown when executing or cancelling with nothing scheduled
    error NothingScheduled();
    /// @notice Thrown when executing a scheduled change before its delay has elapsed
    error TimelockNotElapsed();

    // ============ Events ============

    /// @notice Emitted when the config delay is enabled or raised
    event ConfigDelaySet(uint256 oldDelay, uint256 newDelay);

    /// @notice Emitted when a voting module change is scheduled
    event VotingModuleScheduled(address indexed votingModule, uint256 eta);

    /// @notice Emitted when a scheduled voting module change is cancelled
    event VotingModuleCancelled(address indexed votingModule);

    /// @notice Emitted when the voting module is set or changed
    event VotingModuleSet(address indexed votingModule);

    /// @notice Emitted when the instance image metadata changes
    event InstanceMetadataSet(string tokenImageURI, string bannerImageURI);

    /// @notice ERC-7572: signals indexers/wallets to refresh contract metadata
    event ContractURIUpdated();

    // ============ Admin ============

    /// @dev Immediate setters only work while no config delay is enabled
    modifier onlyWithoutDelay() {
        if (_getAbstractDistributionManagerStorage().configDelay != 0) revert TimelockRequired();
        _;
    }

    /// @notice Enables or raises the delay on changing where yield is routed. Opt-in: an
    ///         instance with no delay keeps immediate owner setters. One-way: the delay can
    ///         never be lowered, so it cannot be switched off right before a change.
    /// @param newDelay New delay in seconds; must exceed the current one and be <= MAX_CONFIG_DELAY
    function increaseConfigDelay(uint256 newDelay) external onlyOwner {
        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        uint256 old = $.configDelay;
        if (newDelay <= old || newDelay > MAX_CONFIG_DELAY) revert InvalidConfigDelay();
        $.configDelay = newDelay;
        emit ConfigDelaySet(old, newDelay);
    }

    /// @dev Earliest execution time for a change scheduled now; reverts when no delay is enabled
    function _scheduleEta() internal view returns (uint256) {
        uint256 delay = _getAbstractDistributionManagerStorage().configDelay;
        if (delay == 0) revert NoTimelock();
        return block.timestamp + delay;
    }

    /// @notice Sets the voting module immediately (only while no config delay is enabled)
    /// @param _votingModule Address of the voting module
    function setVotingModule(address _votingModule) external onlyOwner onlyWithoutDelay {
        _setVotingModule(_votingModule);
    }

    /// @notice Schedules a voting module change, applicable after {configDelay}
    /// @dev Replaces any change already scheduled (restarting the delay). Requires a delay.
    /// @param _votingModule Address of the new voting module
    function scheduleVotingModule(address _votingModule) external onlyOwner {
        if (_votingModule == address(0)) revert ZeroAddress();
        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        uint256 eta = _scheduleEta();
        $.pendingVotingModule = _votingModule;
        $.pendingVotingModuleEta = eta;
        emit VotingModuleScheduled(_votingModule, eta);
    }

    /// @notice Applies the scheduled voting module once its delay has elapsed (callable by anyone)
    function executeVotingModule() external {
        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        uint256 eta = $.pendingVotingModuleEta;
        if (eta == 0) revert NothingScheduled();
        if (block.timestamp < eta) revert TimelockNotElapsed();
        address next = $.pendingVotingModule;
        $.pendingVotingModule = address(0);
        $.pendingVotingModuleEta = 0;
        _setVotingModule(next);
    }

    /// @notice Cancels the scheduled voting module change
    function cancelVotingModule() external onlyOwner {
        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        if ($.pendingVotingModuleEta == 0) revert NothingScheduled();
        address cancelled = $.pendingVotingModule;
        $.pendingVotingModule = address(0);
        $.pendingVotingModuleEta = 0;
        emit VotingModuleCancelled(cancelled);
    }

    function _setVotingModule(address _votingModule) private {
        if (_votingModule == address(0)) revert ZeroAddress();
        _getAbstractDistributionManagerStorage().votingModule = IVotingModule(_votingModule);
        emit VotingModuleSet(_votingModule);
    }

    /// @notice Set the instance's token + banner image URIs (owner only). The
    ///         deployer seeds these at deploy; the instance owner can update later.
    function setInstanceMetadata(string calldata tokenImageURI_, string calldata bannerImageURI_) external onlyOwner {
        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        $.tokenImageURI = tokenImageURI_;
        $.bannerImageURI = bannerImageURI_;
        emit InstanceMetadataSet(tokenImageURI_, bannerImageURI_);
        emit ContractURIUpdated();
    }

    // ============ Initialization ============

    /// @dev Initializes the distribution manager (classic token path). The yield module defaults
    ///      to the base token — byte-identical to the pre-pool-mode behavior. Kept so existing
    ///      concrete initializers and beacons stay unchanged.
    /// @param _cycleManager Address of the cycle manager
    /// @param _recipientRegistry Address of the recipient registry
    /// @param _baseToken Address of the base token with yield
    /// @param _votingModule Address of the voting module
    /// @param _owner Address that will own this contract (receives onlyOwner privileges)
    function __AbstractDistributionManager_init(
        address _cycleManager,
        address _recipientRegistry,
        address _baseToken,
        address _votingModule,
        address _owner
    ) internal onlyInitializing {
        // yieldModule == address(0) → defaults to baseToken, exactly as the classic token path did.
        __AbstractDistributionManager_init(
            _cycleManager, _recipientRegistry, _baseToken, _votingModule, address(0), _owner
        );
    }

    /// @dev Initializes the distribution manager with the yield module fixed at construction.
    /// @dev POOL MODE: the yield-bearing surface (the StakePool) is distinct from the base token
    ///      that gets distributed (the UNDERLYING asset), so the deployer wires them apart at init:
    ///      baseToken = underlying, yieldModule = pool. Fixing the yield module here (rather than
    ///      via a post-init owner setter) removes any owner-controlled lever to repoint yield after
    ///      deployment — the address is immutable for the life of the proxy (review S1).
    /// @param _yieldModule Address of the yield module; address(0) defaults to _baseToken (token mode).
    function __AbstractDistributionManager_init(
        address _cycleManager,
        address _recipientRegistry,
        address _baseToken,
        address _votingModule,
        address _yieldModule,
        address _owner
    ) internal onlyInitializing {
        __Ownable_init(_owner);
        __AbstractDistributionManager_init_unchained(
            _cycleManager, _recipientRegistry, _baseToken, _votingModule, _yieldModule
        );
    }

    function __AbstractDistributionManager_init_unchained(
        address _cycleManager,
        address _recipientRegistry,
        address _baseToken,
        address _votingModule,
        address _yieldModule
    ) internal onlyInitializing {
        if (_cycleManager == address(0)) revert ZeroAddress();
        if (_recipientRegistry == address(0)) revert ZeroAddress();
        if (_baseToken == address(0)) revert ZeroAddress();
        if (_votingModule == address(0)) revert ZeroAddress();

        AbstractDistributionManagerStorage storage $ = _getAbstractDistributionManagerStorage();
        $.cycleManager = ICycleModule(_cycleManager);
        $.recipientRegistry = IRecipientRegistry(_recipientRegistry);
        $.baseToken = IERC20(_baseToken);
        $.votingModule = IVotingModule(_votingModule);

        // Default (token path): the base token IS the yield module — byte-identical to before.
        // Pool mode: the deployer passes the pool explicitly, and it is now fixed for good.
        $.yieldModule = IYieldModule(_yieldModule == address(0) ? _baseToken : _yieldModule);
    }

    /// @notice Checks if distribution is ready
    /// @dev Must be implemented by child contracts with their own readiness criteria
    function isDistributionReady() public view virtual override returns (bool ready);

    /// @notice Claims yield from the base token and distributes
    /// @dev Must be implemented by child contracts
    function claimAndDistribute() external virtual;

    /// @notice Gets the total current voting power from voting module
    /// @dev This should sum up all active votes or return total voting power
    /// @return totalPower The total voting power currently active
    function getTotalCurrentVotingPower() public view virtual returns (uint256 totalPower) {
        // Get current voting distribution and sum it up
        uint256[] memory distribution =
            _getAbstractDistributionManagerStorage().votingModule.getCurrentVotingDistribution();
        for (uint256 i = 0; i < distribution.length; i++) {
            totalPower += distribution[i];
        }
    }
}
