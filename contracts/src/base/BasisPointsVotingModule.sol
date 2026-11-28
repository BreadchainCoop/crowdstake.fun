// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AbstractVotingModule} from "../abstract/AbstractVotingModule.sol";
import {IVotingPowerStrategy} from "../interfaces/IVotingPowerStrategy.sol";

/// @title BasisPointsVotingModule
/// @author BreadKit
/// @notice Concrete implementation of voting module using basis points for vote allocation
/// @dev Extends AbstractVotingModule to provide basis points-based voting functionality.
///      This module allows users to allocate voting points across multiple recipients
///      using signature-based voting for gas efficiency and better UX.
/// @custom:security-contact security@breadchain.xyz
contract BasisPointsVotingModule is AbstractVotingModule {
    // ============ EIP-7201 Namespaced Storage ============

    /// @custom:storage-location erc7201:crowdstake.storage.BasisPointsVotingModule
    struct BasisPointsVotingModuleStorage {
        /// @notice Maximum points that can be allocated to a single recipient
        /// @dev Configurable per implementation to control vote distribution
        uint256 maxPoints;
        /// @notice LEGACY index-keyed vote tallies (cycle => weighted votes by registry position)
        /// @dev No longer written. Kept in place for storage-layout safety and so votes cast
        ///      before the upgrade to address-keyed tallies (see recipientTallies) still count
        ///      and can be recast. Read only through _alignedDistribution.
        mapping(uint256 => uint256[]) projectDistributions;
        /// @notice Tracks voting power used by each voter in each cycle
        /// @dev cycle => voter => voting power used
        mapping(uint256 => mapping(address => uint256)) voterCyclePower;
        /// @notice Tracks points allocated by each voter in each cycle
        /// @dev cycle => voter => points array
        mapping(uint256 => mapping(address => uint256[])) voterCyclePoints;
        /// @notice Exact per-recipient allocations applied to projectDistributions
        /// @dev cycle => voter => allocations. Recasts subtract these stored values (never a
        ///      recomputation), eliminating integer-rounding underflow on recast.
        mapping(uint256 => mapping(address => uint256[])) voterCycleAllocations;
        // ---- Appended: address-keyed tallies (layout-safe; new fields go at the end) ----
        /// @notice Weighted votes per recipient ADDRESS for each cycle
        /// @dev cycle => recipient => weighted votes. Keyed by address so a registry change
        ///      mid-cycle can never shift votes onto a different recipient.
        mapping(uint256 => mapping(address => uint256)) recipientTallies;
        /// @notice The recipient each of a voter's stored allocations was applied to
        /// @dev cycle => voter => recipients (parallel to voterCycleAllocations). Empty for a
        ///      vote cast before the upgrade, which marks it as a legacy index-keyed vote.
        mapping(uint256 => mapping(address => address[])) voterCycleRecipients;
    }

    // keccak256(abi.encode(uint256(keccak256("crowdstake.storage.BasisPointsVotingModule")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant BASIS_POINTS_VOTING_MODULE_STORAGE =
        0x36e581454c484c4e200212d5304c93307b309208c9d5c05d80ca836f1eed6600;

    function _getBasisPointsVotingModuleStorage() internal pure returns (BasisPointsVotingModuleStorage storage $) {
        assembly {
            $.slot := BASIS_POINTS_VOTING_MODULE_STORAGE
        }
    }

    // ============ Public Getters ============

    /// @notice Maximum points that can be allocated to a single recipient
    /// @dev Configurable per implementation to control vote distribution
    function maxPoints() public view returns (uint256) {
        return _getBasisPointsVotingModuleStorage().maxPoints;
    }

    /// @notice Weighted votes for the recipient at `index` in the LIVE registry order
    /// @dev Same alignment as getProjectDistributions(cycle)[index]. Reverts if `index` is
    ///      outside the current recipient list.
    function projectDistributions(uint256 cycle, uint256 index) public view returns (uint256) {
        return _alignedDistribution(cycle)[index];
    }

    /// @notice Weighted votes cast for `recipient` in `cycle` (address-keyed tally)
    /// @dev Excludes any legacy index-keyed votes from a cycle that straddled the upgrade.
    function recipientTally(uint256 cycle, address recipient) public view returns (uint256) {
        return _getBasisPointsVotingModuleStorage().recipientTallies[cycle][recipient];
    }

    /// @notice The recipient a voter's `index`-th stored allocation was applied to
    /// @dev cycle => voter => recipients (parallel to voterCycleAllocations)
    function voterCycleRecipients(uint256 cycle, address voter, uint256 index) public view returns (address) {
        return _getBasisPointsVotingModuleStorage().voterCycleRecipients[cycle][voter][index];
    }

    /// @notice Tracks voting power used by each voter in each cycle
    /// @dev cycle => voter => voting power used
    function voterCyclePower(uint256 cycle, address voter) public view returns (uint256) {
        return _getBasisPointsVotingModuleStorage().voterCyclePower[cycle][voter];
    }

    /// @notice Tracks points allocated by each voter in each cycle
    /// @dev cycle => voter => points array
    function voterCyclePoints(uint256 cycle, address voter, uint256 index) public view returns (uint256) {
        return _getBasisPointsVotingModuleStorage().voterCyclePoints[cycle][voter][index];
    }

    /// @notice Exact per-recipient allocation applied by a voter in a cycle
    /// @dev cycle => voter => allocations array (as applied to projectDistributions)
    function voterCycleAllocations(uint256 cycle, address voter, uint256 index) public view returns (uint256) {
        return _getBasisPointsVotingModuleStorage().voterCycleAllocations[cycle][voter][index];
    }

    // ============ Constructor ============

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    // ============ Initialization ============

    /// @notice Initializes the basis points voting module
    /// @dev Sets up the voting module with strategies and external dependencies.
    ///      Can only be called once due to initializer modifier.
    ///      Derives recipientRegistry and cycleModule from the distribution module.
    /// @param _maxPoints Maximum points that can be allocated per recipient (e.g., 100 for percentage-based)
    /// @param _strategies Array of voting power strategy contracts to use for power calculation
    /// @param _distributionModule Address of the distribution module (recipientRegistry and cycleModule are derived from it)
    /// @param _owner Address that will own this contract (receives onlyOwner privileges)
    function initialize(
        uint256 _maxPoints,
        IVotingPowerStrategy[] calldata _strategies,
        address _distributionModule,
        address _owner
    ) external initializer {
        _getBasisPointsVotingModuleStorage().maxPoints = _maxPoints;
        __AbstractVotingModule_init(_strategies, _distributionModule, _owner);
    }

    /// @notice Initializes the basis points voting module as a cross-chain family instance
    /// @dev Overload of the classic initializer with a familyId. When _familyId != 0 the five
    ///      legacy vote entrypoints are disabled (CrossChainOnly) and castCrossChainVote is the
    ///      single vote path. _familyId = 0 behaves exactly like the 4-arg initializer.
    /// @param _maxPoints Maximum points that can be allocated per recipient
    /// @param _strategies Array of voting power strategy contracts to use for power calculation
    /// @param _distributionModule Address of the distribution module (recipientRegistry and cycleModule are derived from it)
    /// @param _owner Address that will own this contract (receives onlyOwner privileges)
    /// @param _familyId Cross-chain family identity from CrowdStakeDeployer.familyIdOf
    function initialize(
        uint256 _maxPoints,
        IVotingPowerStrategy[] calldata _strategies,
        address _distributionModule,
        address _owner,
        bytes32 _familyId
    ) external initializer {
        _getBasisPointsVotingModuleStorage().maxPoints = _maxPoints;
        __AbstractVotingModule_init(_strategies, _distributionModule, _owner, _familyId);
    }

    // ============ Modifiers ============

    /// @dev Family instances (familyId != 0) accept votes ONLY via castCrossChainVote — the
    ///      legacy paths would let a chain-bound vote silently diverge from the family ballot.
    modifier onlyClassic() {
        if (familyId() != bytes32(0)) revert CrossChainOnly();
        _;
    }

    // ============ External Functions ============

    /// @notice Casts a cross-chain family vote authorized by a chain-agnostic EIP-712 signature
    /// @dev Permissionless delivery: anyone (relay, listener, the voter) can submit. The signed
    ///      recipient set is identity-mapped onto the local registry order, so points land on
    ///      the correct recipients regardless of per-chain ordering; membership drift reverts.
    /// @param voter The voter who signed the ballot
    /// @param points Points per signed recipient (parallel to `recipients`)
    /// @param recipients The recipient set as seen on the signing chain
    /// @param nonce Monotonic cross-chain nonce (must exceed lastCrossChainNonce)
    /// @param deadline Unix timestamp after which the signature is invalid
    /// @param signature Chain-agnostic EIP-712 signature over the family domain
    function castCrossChainVote(
        address voter,
        uint256[] calldata points,
        address[] calldata recipients,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) external {
        AbstractVotingModuleStorage storage base = _getAbstractVotingModuleStorage();
        if (base.familyId == bytes32(0)) revert CrossChainNotEnabled();
        if (block.timestamp > deadline) revert SignatureExpired();
        if (nonce <= base.lastCrossChainNonce[voter]) revert StaleNonce();

        uint256[] memory localPoints = _mapPointsToLocalRecipients(points, recipients);
        _validateCrossChainVotePoints(localPoints);

        if (!validateCrossChainSignature(voter, points, recipients, nonce, deadline, signature)) {
            revert InvalidSignature();
        }

        uint256 votingPower = _calculateTotalVotingPower(voter);
        if (votingPower == 0) revert ZeroVotingPower();

        base.lastCrossChainNonce[voter] = nonce;

        _processVote(voter, localPoints, votingPower);

        // Re-emit the full signed payload so any listener can re-deliver it to siblings.
        emit CrossChainVoteCast(voter, points, recipients, votingPower, nonce, deadline, signature);
        emit VoteCast(voter, localPoints, votingPower, nonce, signature);
    }

    /// @notice Casts a vote with an EIP-712 signature
    /// @dev Validates the signature and processes the vote using the voter's current voting power.
    ///      The signature must be valid and the nonce must not have been used.
    /// @param voter The address of the voter casting the vote
    /// @param points Array of basis points to allocate to each recipient (must sum to <= maxPoints per recipient)
    /// @param nonce Unique nonce for this vote to prevent replay attacks
    /// @param signature EIP-712 signature authorizing this vote
    function castVoteWithSignature(address voter, uint256[] calldata points, uint256 nonce, bytes calldata signature)
        external
        onlyClassic
    {
        _castSingleVote(voter, points, nonce, signature);
    }

    /// @notice Casts a vote with an EIP-712 signature and additional bytes parameters
    /// @dev Same as castVoteWithSignature but also passes arbitrary bytes data to downstream
    ///      implementations (e.g., multiplier indices, metadata, conditional voting params).
    ///      See _handleAdditionalVoteData for the downstream hook.
    /// @param voter The address of the voter casting the vote
    /// @param points Array of basis points to allocate to each recipient
    /// @param nonce Unique nonce for this vote to prevent replay attacks
    /// @param signature EIP-712 signature authorizing this vote
    /// @param additionalData Arbitrary bytes data passed to downstream implementations
    function castVoteWithSignatureAndParams(
        address voter,
        uint256[] calldata points,
        uint256 nonce,
        bytes calldata signature,
        bytes calldata additionalData
    ) external onlyClassic {
        _castSingleVoteWithParams(voter, points, nonce, signature, additionalData);
    }

    /// @notice Casts a direct vote with additional bytes data (no EIP-712 signature required)
    /// @dev msg.sender is the voter. Validates points, records the vote, and invokes the
    ///      _handleAdditionalVoteData hook. Reverts if the caller already voted this cycle.
    ///      Emits VoteWithData. See Issue #62.
    /// @param points Array of basis points to allocate to each recipient
    /// @param data Arbitrary bytes data forwarded to _handleAdditionalVoteData
    function voteWithData(uint256[] calldata points, bytes calldata data) external onlyClassic {
        if (hasVotedInCurrentCycle(msg.sender)) revert AlreadyVotedInCurrentCycle();
        if (!_validateVotePoints(points)) revert InvalidPointsDistribution();

        uint256 votingPower = _calculateTotalVotingPower(msg.sender);
        _processVoteWithParams(msg.sender, points, votingPower, data);

        emit VoteWithData(msg.sender, points, data);
    }

    /// @notice Casts multiple direct votes with additional data in a single transaction
    /// @dev Processes each (voter, points, data) tuple atomically. If any entry fails, the
    ///      entire batch reverts. Limited to MAX_BATCH_SIZE entries. Does NOT require
    ///      EIP-712 signatures — suitable for keeper / relayer flows where voting power is
    ///      determined by on-chain token holdings. See Issue #62.
    /// @param voters Array of voter addresses
    /// @param points Array of point allocations per voter
    /// @param data Array of arbitrary bytes data per voter
    function voteWithDataBatch(address[] calldata voters, uint256[][] calldata points, bytes[] calldata data)
        external
        onlyOwner
        onlyClassic
    {
        if (voters.length != points.length) revert ArrayLengthMismatch();
        if (voters.length != data.length) revert ArrayLengthMismatch();
        if (voters.length > MAX_BATCH_SIZE) revert BatchTooLarge();

        for (uint256 i = 0; i < voters.length; i++) {
            if (hasVotedInCurrentCycle(voters[i])) revert AlreadyVotedInCurrentCycle();
            if (!_validateVotePoints(points[i])) revert InvalidPointsDistribution();
            uint256 votingPower = _calculateTotalVotingPower(voters[i]);
            _processVoteWithParams(voters[i], points[i], votingPower, data[i]);
            emit VoteWithData(voters[i], points[i], data[i]);
        }
    }

    /// @notice Casts multiple votes in a single transaction for gas efficiency
    /// @dev Processes multiple votes atomically. If any vote fails, the entire batch reverts.
    ///      Limited to MAX_BATCH_SIZE votes per transaction to prevent gas limit issues.
    /// @param voters Array of voter addresses
    /// @param points Array of point allocations for each voter
    /// @param nonces Array of nonces for each vote
    /// @param signatures Array of EIP-712 signatures for each vote
    function castBatchVotesWithSignature(
        address[] calldata voters,
        uint256[][] calldata points,
        uint256[] calldata nonces,
        bytes[] calldata signatures
    ) external onlyClassic {
        // Validate array lengths match
        if (voters.length != points.length) revert ArrayLengthMismatch();
        if (voters.length != nonces.length) revert ArrayLengthMismatch();
        if (voters.length != signatures.length) revert ArrayLengthMismatch();

        // Check batch size limit
        if (voters.length > MAX_BATCH_SIZE) {
            revert BatchTooLarge();
        }

        // Process each vote
        for (uint256 i = 0; i < voters.length; i++) {
            _castSingleVote(voters[i], points[i], nonces[i], signatures[i]);
        }

        emit BatchVotesCast(voters, nonces);
    }

    // ============ View Functions ============

    /// @notice Gets the current voting distribution for the active cycle
    /// @dev Returns one entry per recipient in the LIVE registry order, so its length always
    ///      equals getRecipientCount(). Tallies are keyed by recipient address: votes for a
    ///      recipient removed mid-cycle drop out of this cycle's distribution, and a recipient
    ///      added mid-cycle only receives votes cast after it was added. Before anyone votes,
    ///      every entry is 0.
    /// @return Array of vote weights, aligned with recipientRegistry().getRecipients()
    function getCurrentVotingDistribution() external view returns (uint256[] memory) {
        return _alignedDistribution(cycleModule().getCurrentCycle());
    }

    /// @notice Gets the vote distribution for a specific cycle
    /// @dev Aligned with the LIVE registry order (see getCurrentVotingDistribution). For a past
    ///      cycle, recipients removed since then are omitted; use recipientTally for an exact
    ///      per-address lookup.
    /// @param cycle The cycle number to check
    /// @return Array of weighted vote totals, aligned with recipientRegistry().getRecipients()
    function getProjectDistributions(uint256 cycle) external view returns (uint256[] memory) {
        return _alignedDistribution(cycle);
    }

    // ============ Admin Functions ============

    /// @notice Sets the maximum points that can be allocated per recipient
    /// @dev Only callable by owner
    /// @param _maxPoints The new maximum points value
    function setMaxPoints(uint256 _maxPoints) external onlyOwner {
        _getBasisPointsVotingModuleStorage().maxPoints = _maxPoints;
        emit MaxPointsSet(_maxPoints);
    }

    // ============ Internal Functions ============

    /// @notice Processes and records a vote
    /// @dev Points are positional against the registry AT VOTE TIME; each allocation is
    ///      recorded against that recipient's ADDRESS (recipientTallies), so later registry
    ///      changes in the same cycle cannot move it onto another recipient. Handles recasts by
    ///      subtracting the EXACT stored allocations from the recipients they were applied to
    ///      (never a recomputation), so rounding can never underflow a tally.
    /// @param voter Address of the voter
    /// @param points Array of points allocated to each recipient (registry order)
    /// @param votingPower Total voting power of the voter
    function _processVote(address voter, uint256[] memory points, uint256 votingPower) internal virtual override {
        AbstractVotingModuleStorage storage base = _getAbstractVotingModuleStorage();
        BasisPointsVotingModuleStorage storage $ = _getBasisPointsVotingModuleStorage();
        uint256 currentCycle = base.cycleModule.getCurrentCycle();

        address[] memory recipients = base.recipientRegistry.getRecipients();
        if (points.length != recipients.length) revert InvalidPointsDistribution();

        // Check if voter has already voted in this cycle and revert their previous vote
        uint256 previousVotingPower = $.voterCyclePower[currentCycle][voter];
        if (previousVotingPower > 0) {
            // Revert previous vote's impact on total voting power
            base.totalCycleVotingPower[currentCycle] -= previousVotingPower;
            _revertPreviousAllocations($, currentCycle, voter);
        }

        // Apply new vote
        base.totalCycleVotingPower[currentCycle] += votingPower;

        // Compute total points for proportional allocation
        uint256 totalPoints;
        for (uint256 i = 0; i < points.length; i++) {
            totalPoints += points[i];
        }

        // Store voter's current voting power, points, exact allocations and the recipient
        // each allocation went to, and update the address-keyed tallies
        $.voterCyclePower[currentCycle][voter] = votingPower;
        delete $.voterCyclePoints[currentCycle][voter]; // Clear previous points array
        delete $.voterCycleAllocations[currentCycle][voter]; // Clear previous allocations array
        delete $.voterCycleRecipients[currentCycle][voter]; // Clear previous recipients array
        for (uint256 i = 0; i < points.length; i++) {
            $.voterCyclePoints[currentCycle][voter].push(points[i]);

            uint256 allocation = (points[i] * votingPower * PRECISION) / totalPoints / PRECISION;
            $.voterCycleAllocations[currentCycle][voter].push(allocation);
            $.voterCycleRecipients[currentCycle][voter].push(recipients[i]);
            $.recipientTallies[currentCycle][recipients[i]] += allocation;
        }

        // Update last voted block number
        base.accountLastVotedBlock[voter] = block.number;
    }

    /// @dev Subtracts a voter's previously applied allocations for `cycle`. Address-keyed
    ///      votes are subtracted from the recipients they were applied to. A vote cast before
    ///      the upgrade (allocations stored, no recipients stored) is subtracted positionally
    ///      from the legacy index-keyed array it was added to.
    function _revertPreviousAllocations(BasisPointsVotingModuleStorage storage $, uint256 cycle, address voter)
        private
    {
        uint256[] storage previousAllocations = $.voterCycleAllocations[cycle][voter];
        address[] storage previousRecipients = $.voterCycleRecipients[cycle][voter];
        if (previousRecipients.length == previousAllocations.length) {
            for (uint256 i = 0; i < previousAllocations.length; i++) {
                $.recipientTallies[cycle][previousRecipients[i]] -= previousAllocations[i];
            }
        } else {
            uint256[] storage legacy = $.projectDistributions[cycle];
            for (uint256 i = 0; i < previousAllocations.length; i++) {
                legacy[i] -= previousAllocations[i];
            }
        }
    }

    /// @dev Weighted votes for `cycle`, one entry per recipient in the LIVE registry order.
    ///      Adds any legacy index-keyed votes from a cycle that straddled the upgrade by
    ///      position (exactly how they were counted before the upgrade).
    function _alignedDistribution(uint256 cycle) internal view returns (uint256[] memory out) {
        BasisPointsVotingModuleStorage storage $ = _getBasisPointsVotingModuleStorage();
        address[] memory recips = _getAbstractVotingModuleStorage().recipientRegistry.getRecipients();
        uint256[] storage legacy = $.projectDistributions[cycle];
        uint256 legacyLength = legacy.length;

        out = new uint256[](recips.length);
        for (uint256 i = 0; i < recips.length; i++) {
            out[i] = $.recipientTallies[cycle][recips[i]];
            if (i < legacyLength) out[i] += legacy[i];
        }
    }

    /// @dev Identity-maps the signed (recipients, points) pairs onto the LOCAL registry order.
    ///      Every local recipient must match exactly one signed recipient (and lengths must be
    ///      equal), so any membership drift, duplicate or unknown entry reverts loudly instead
    ///      of landing points on the wrong recipient.
    function _mapPointsToLocalRecipients(uint256[] calldata points, address[] calldata recipients)
        private
        view
        returns (uint256[] memory localPoints)
    {
        address[] memory local = _getAbstractVotingModuleStorage().recipientRegistry.getRecipients();
        if (recipients.length != local.length || points.length != recipients.length) revert RecipientSetMismatch();

        localPoints = new uint256[](local.length);
        for (uint256 i = 0; i < local.length; i++) {
            bool found = false;
            for (uint256 j = 0; j < recipients.length; j++) {
                if (recipients[j] == local[i]) {
                    if (found) revert RecipientSetMismatch();
                    found = true;
                    localPoints[i] = points[j];
                }
            }
            if (!found) revert RecipientSetMismatch();
        }
    }

    /// @dev _validateVotePoints semantics for the memory-mapped local points: the length is
    ///      correct by construction, so only per-recipient max and non-zero sum are checked.
    function _validateCrossChainVotePoints(uint256[] memory localPoints) private view {
        uint256 _maxPoints = _getBasisPointsVotingModuleStorage().maxPoints;
        uint256 totalPoints;
        for (uint256 i = 0; i < localPoints.length; i++) {
            if (localPoints[i] > _maxPoints) revert ExceedsMaxPoints();
            totalPoints += localPoints[i];
        }
        if (totalPoints == 0) revert ZeroVotePoints();
    }

    /// @notice Validates vote points distribution
    /// @dev Checks if points array is valid according to basis points rules
    /// @param points Array of points to validate
    /// @return True if points are valid, false otherwise
    function _validateVotePoints(uint256[] calldata points) internal view override returns (bool) {
        if (points.length == 0) return false;

        // Validate array length against recipient registry
        uint256 recipientCount = _getAbstractVotingModuleStorage().recipientRegistry.getRecipientCount();
        if (points.length != recipientCount) return false;

        uint256 _maxPoints = _getBasisPointsVotingModuleStorage().maxPoints;
        uint256 totalPoints;
        for (uint256 i = 0; i < points.length; i++) {
            if (points[i] > _maxPoints) revert ExceedsMaxPoints();
            totalPoints += points[i];
        }

        if (totalPoints == 0) revert ZeroVotePoints();

        return true;
    }

    /// @notice Processes a single vote with additional data for downstream implementations
    /// @dev Mirrors _castSingleVote but calls _processVoteWithParams to invoke the additionalData hook.
    /// @param voter Address of the voter
    /// @param points Array of points to allocate to each recipient
    /// @param nonce Unique nonce for replay protection
    /// @param signature EIP-712 signature from the voter
    /// @param additionalData Arbitrary bytes data for downstream implementations
    function _castSingleVoteWithParams(
        address voter,
        uint256[] calldata points,
        uint256 nonce,
        bytes calldata signature,
        bytes calldata additionalData
    ) internal {
        AbstractVotingModuleStorage storage $ = _getAbstractVotingModuleStorage();

        if (isNonceUsed(voter, nonce)) revert NonceAlreadyUsed();
        if (!_validateVotePoints(points)) revert InvalidPointsDistribution();
        if (!validateSignature(voter, points, nonce, signature)) revert InvalidSignature();

        $.usedNonces[voter][nonce] = true;

        uint256 votingPower = _calculateTotalVotingPower(voter);
        _processVoteWithParams(voter, points, votingPower, additionalData);

        emit VoteCastWithParams(voter, points, votingPower, nonce, signature, additionalData);
    }

    /// @notice Hook for downstream implementations to act on additional vote data
    /// @dev BasisPointsVotingModule does not use additionalData — override this in
    ///      downstream implementations that need it (e.g., multiplier indices, metadata).
    ///      Marked virtual so that subclasses can override without mutability restrictions.
    function _handleAdditionalVoteData(address, uint256[] calldata, uint256, bytes calldata) internal virtual override {
        // BasisPointsVotingModule: no-op. Override in downstream implementations.
    }

    // Issue #43: Store required votes at proposal creation in VotingRecipientRegistry
    // https://github.com/BreadchainCoop/breadkit/issues/43
    // TODO: Implement when VotingRecipientRegistry is added
    // /// @notice Gets the required number of votes for a proposal
    // /// @dev Returns the stored required votes for proposal execution
    // /// @param proposalId The ID of the proposal
    // /// @return The number of required votes
    // function getRequiredVotes(uint256 proposalId) external view override returns (uint256) {
    //     // Will be implemented when VotingRecipientRegistry is added
    //     // return votingRecipientRegistry.getRequiredVotes(proposalId);
    // }
}
