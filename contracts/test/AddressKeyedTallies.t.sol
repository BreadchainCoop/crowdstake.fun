// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {BasisPointsVotingModule} from "../src/base/BasisPointsVotingModule.sol";
import {RecipientRegistry} from "../src/implementation/registries/RecipientRegistry.sol";
import {AdminRecipientRegistry} from "../src/implementation/registries/AdminRecipientRegistry.sol";
import {VotingDistributionStrategy} from "../src/implementation/strategies/VotingDistributionStrategy.sol";
import {IVotingPowerStrategy} from "../src/interfaces/IVotingPowerStrategy.sol";
import {IRecipientRegistry} from "../src/interfaces/IRecipientRegistry.sol";
import {ICycleModule} from "../src/interfaces/ICycleModule.sol";
import {IVotingModule} from "../src/interfaces/IVotingModule.sol";
import {MockCycleModule} from "./mocks/MockCycleModule.sol";

/// @dev Every voter has exactly 1000 voting power, so allocations are exact integers.
contract FixedPower is IVotingPowerStrategy {
    function getCurrentVotingPower(address) external pure returns (uint256) {
        return 1000;
    }
}

contract YieldToken is ERC20 {
    constructor() ERC20("Yield", "YLD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Minimal manager: serves the registry/cycle/voting module the voting module and the
///      strategy read, and pushes yield into the strategy like the real managers do.
contract MiniManager {
    IRecipientRegistry public recipientRegistry;
    ICycleModule public cycleManager;
    IVotingModule public votingModule;

    constructor(IRecipientRegistry registry_, ICycleModule cycle_) {
        recipientRegistry = registry_;
        cycleManager = cycle_;
    }

    function setVotingModule(IVotingModule module_) external {
        votingModule = module_;
    }

    function distribute(YieldToken token, VotingDistributionStrategy strategy, uint256 amount) external {
        token.mint(address(strategy), amount);
        strategy.distribute(amount);
    }
}

/// @dev Exposes a writer for the pre-upgrade (index-keyed) storage shape so the legacy
///      migration path can be exercised.
contract LegacyVotingHarness is BasisPointsVotingModule {
    function seedLegacyVote(address voter, uint256 votingPower, uint256[] calldata allocations) external {
        uint256 cycle = cycleModule().getCurrentCycle();
        BasisPointsVotingModuleStorage storage $ = _getBasisPointsVotingModuleStorage();
        $.voterCyclePower[cycle][voter] = votingPower;
        _getAbstractVotingModuleStorage().totalCycleVotingPower[cycle] += votingPower;
        for (uint256 i = 0; i < allocations.length; i++) {
            $.voterCycleAllocations[cycle][voter].push(allocations[i]);
            if (i >= $.projectDistributions[cycle].length) $.projectDistributions[cycle].push(allocations[i]);
            else $.projectDistributions[cycle][i] += allocations[i];
        }
    }
}

/// @notice Regression tests: mid-cycle recipient changes must never move votes onto a
///         different recipient or brick distribution (vote tallies are keyed by address).
contract AddressKeyedTalliesTest is Test {
    address internal constant A = address(0xA1);
    address internal constant B = address(0xB1);
    address internal constant C = address(0xC1);
    address internal constant D = address(0xD1);
    address internal constant VOTER = address(0x111);
    address internal constant ANYONE = address(0xBAD);

    RecipientRegistry internal reg;
    MockCycleModule internal cycle;
    MiniManager internal manager;
    BasisPointsVotingModule internal voting;
    VotingDistributionStrategy internal strategy;
    YieldToken internal token;

    function setUp() public {
        reg = RecipientRegistry(
            address(
                new ERC1967Proxy(
                    address(new RecipientRegistry()), abi.encodeCall(RecipientRegistry.initialize, (address(this)))
                )
            )
        );
        reg.queueRecipientAddition(A);
        reg.queueRecipientAddition(B);
        reg.queueRecipientAddition(C);
        reg.processQueue();

        cycle = new MockCycleModule();
        manager = new MiniManager(IRecipientRegistry(address(reg)), ICycleModule(address(cycle)));
        voting = _deployVoting(address(new BasisPointsVotingModule()));
        manager.setVotingModule(IVotingModule(address(voting)));

        token = new YieldToken();
        strategy = VotingDistributionStrategy(
            address(
                new ERC1967Proxy(
                    address(new VotingDistributionStrategy()),
                    abi.encodeCall(
                        VotingDistributionStrategy.initialize, (address(token), address(manager), address(this))
                    )
                )
            )
        );
        vm.roll(100);
    }

    function _deployVoting(address impl) internal returns (BasisPointsVotingModule) {
        IVotingPowerStrategy[] memory strategies = new IVotingPowerStrategy[](1);
        strategies[0] = new FixedPower();
        return BasisPointsVotingModule(
            address(
                new ERC1967Proxy(
                    impl,
                    abi.encodeWithSignature(
                        "initialize(uint256,address[],address,address)",
                        10_000,
                        strategies,
                        address(manager),
                        address(this)
                    )
                )
            )
        );
    }

    /// @dev Points in the registry's CURRENT order, looked up by recipient address.
    function _points(address[3] memory who, uint256[3] memory pts) internal view returns (uint256[] memory out) {
        address[] memory live = reg.getRecipients();
        out = new uint256[](live.length);
        for (uint256 i = 0; i < live.length; i++) {
            for (uint256 j = 0; j < 3; j++) {
                if (live[i] == who[j]) out[i] = pts[j];
            }
        }
    }

    function _voteABC(address voter) internal {
        uint256[] memory pts = _points([A, B, C], [uint256(10), 0, 90]);
        vm.prank(voter);
        voting.voteWithData(pts, "");
    }

    function _tallyOf(address recipient) internal view returns (uint256) {
        address[] memory live = reg.getRecipients();
        uint256[] memory dist = voting.getCurrentVotingDistribution();
        assertEq(dist.length, live.length, "distribution aligned to live registry");
        for (uint256 i = 0; i < live.length; i++) {
            if (live[i] == recipient) return dist[i];
        }
        return 0;
    }

    function test_DistributionBeforeAnyVote_IsZeroPerRecipient() public view {
        uint256[] memory dist = voting.getCurrentVotingDistribution();
        assertEq(dist.length, 3);
        for (uint256 i = 0; i < dist.length; i++) {
            assertEq(dist[i], 0);
        }
    }

    /// @dev The reviewer's PoC: votes [A=10, B=0, C=90]; "remove A, add D" queued for next
    ///      cycle and processed mid-cycle by anyone. D must not inherit C's votes.
    function test_RemoveAndAddMidCycle_VotesStayWithTheirRecipient() public {
        _voteABC(VOTER);

        reg.queueRecipientRemoval(A);
        reg.queueRecipientAddition(D);
        vm.prank(ANYONE);
        reg.processQueue();

        assertEq(_tallyOf(B), 0);
        assertEq(_tallyOf(C), 900, "C keeps its votes");
        assertEq(_tallyOf(D), 0, "D gets nothing it was not voted");
        assertEq(voting.recipientTally(voting.cycleModule().getCurrentCycle(), A), 100, "A's tally kept by address");

        manager.distribute(token, strategy, 1000);
        assertEq(token.balanceOf(C), 1000, "all yield follows the only remaining votes");
        assertEq(token.balanceOf(D), 0);
        assertEq(token.balanceOf(B), 0);
        assertEq(token.balanceOf(A), 0, "removed recipient is not paid");
    }

    /// @dev Removal only used to leave the tally array longer than the registry, so
    ///      VotingDistributionStrategy reverted InvalidVotesLength and the cycle froze.
    function test_RemovalOnlyMidCycle_DistributionDoesNotRevert() public {
        _voteABC(VOTER);

        reg.queueRecipientRemoval(B);
        vm.prank(ANYONE);
        reg.processQueue();

        assertEq(voting.getCurrentVotingDistribution().length, 2);
        manager.distribute(token, strategy, 1000);
        assertEq(token.balanceOf(A), 100);
        assertEq(token.balanceOf(C), 900);
    }

    /// @dev A vote cast after the registry changed uses the new list; earlier votes keep
    ///      their original recipients.
    function test_VoteAfterRegistryChange_UsesNewList() public {
        _voteABC(VOTER);
        uint256 cycleNum = voting.cycleModule().getCurrentCycle();

        reg.queueRecipientRemoval(A);
        reg.queueRecipientAddition(D);
        reg.processQueue();

        address other = address(0x222);
        uint256[] memory pts = _points([B, C, D], [uint256(0), 0, 100]);
        vm.prank(other);
        voting.voteWithData(pts, "");

        assertEq(voting.recipientTally(cycleNum, A), 100);
        assertEq(voting.recipientTally(cycleNum, C), 900);
        assertEq(voting.recipientTally(cycleNum, D), 1000);
        assertEq(_tallyOf(C), 900);
        assertEq(_tallyOf(D), 1000);
        assertEq(voting.totalCycleVotingPower(cycleNum), 2000);
    }

    /// @dev A recast (signature path) after the registry changed subtracts the exact old
    ///      allocations from A/B/C by address and applies the new ones to the new list.
    function test_SignedRecastAfterRegistryChange_IsExact() public {
        uint256 pk = 0xA11CE;
        address voter = vm.addr(pk);
        uint256 cycleNum = voting.cycleModule().getCurrentCycle();

        _castSigned(pk, voter, _points([A, B, C], [uint256(10), 0, 90]), 1);
        assertEq(voting.recipientTally(cycleNum, A), 100);
        assertEq(voting.recipientTally(cycleNum, C), 900);

        reg.queueRecipientRemoval(A);
        reg.queueRecipientAddition(D);
        reg.processQueue();

        _castSigned(pk, voter, _points([B, C, D], [uint256(0), 50, 50]), 2);
        assertEq(voting.recipientTally(cycleNum, A), 0, "old allocation removed from A");
        assertEq(voting.recipientTally(cycleNum, C), 500);
        assertEq(voting.recipientTally(cycleNum, D), 500);
        assertEq(voting.totalCycleVotingPower(cycleNum), 1000);
        assertEq(_tallyOf(C) + _tallyOf(D) + _tallyOf(B), 1000);
    }

    function _castSigned(uint256 pk, address voter, uint256[] memory points, uint256 nonce) internal {
        bytes32 structHash =
            keccak256(abi.encode(voting.VOTE_TYPEHASH(), voter, keccak256(abi.encodePacked(points)), nonce));
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", voting.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        voting.castVoteWithSignature(voter, points, nonce, abi.encodePacked(r, s, v));
    }

    /// @dev A vote recorded in the pre-upgrade index-keyed layout still counts (positionally,
    ///      as before) and a recast moves it cleanly onto address-keyed tallies.
    function test_LegacyVote_CountsAndMigratesOnRecast() public {
        LegacyVotingHarness harness = LegacyVotingHarness(address(_deployVoting(address(new LegacyVotingHarness()))));
        manager.setVotingModule(IVotingModule(address(harness)));
        uint256 cycleNum = harness.cycleModule().getCurrentCycle();

        uint256[] memory legacyAlloc = new uint256[](3);
        legacyAlloc[0] = 100;
        legacyAlloc[2] = 900;
        harness.seedLegacyVote(VOTER, 1000, legacyAlloc);

        uint256[] memory dist = harness.getCurrentVotingDistribution();
        assertEq(dist[0] + dist[1] + dist[2], 1000, "legacy votes still counted");

        // The seed writes no accountLastVotedBlock, so voteWithData acts as VOTER's recast.
        uint256[] memory pts = _points([A, B, C], [uint256(0), 100, 0]);
        vm.prank(VOTER);
        harness.voteWithData(pts, "");

        dist = harness.getCurrentVotingDistribution();
        assertEq(harness.getProjectDistributions(cycleNum).length, 3);
        assertEq(harness.recipientTally(cycleNum, B), 1000, "new vote is address-keyed");
        assertEq(dist[0] + dist[1] + dist[2], 1000, "legacy allocation fully subtracted");
        assertEq(harness.totalCycleVotingPower(cycleNum), 1000);
    }

    uint256 internal constant FAMILY_OWNER_PK = 0xBEEF;
    address internal constant R1 = address(0x1111111111111111111111111111111111111111);
    address internal constant R2 = address(0x2222222222222222222222222222222222222222);
    address internal constant R3 = address(0x3333333333333333333333333333333333333333);
    address internal constant R4 = address(0x4444444444444444444444444444444444444444);
    uint256 internal constant FAR_DEADLINE = 4102444800;

    function _deployFamilyRegistry() internal returns (AdminRecipientRegistry fam) {
        address owner = vm.addr(FAMILY_OWNER_PK);
        fam = AdminRecipientRegistry(
            address(
                new ERC1967Proxy(
                    address(new AdminRecipientRegistry()),
                    abi.encodeWithSignature("initialize(address,bytes32)", owner, keccak256("test.family"))
                )
            )
        );
        vm.startPrank(owner);
        fam.queueRecipientAddition(R1);
        fam.queueRecipientAddition(R2);
        fam.queueRecipientAddition(R3);
        vm.stopPrank();
        fam.processQueue();
    }

    function _signDesiredSet(AdminRecipientRegistry fam, address[] memory desired, uint256 nonce)
        internal
        view
        returns (bytes memory)
    {
        bytes32 structHash = keccak256(
            abi.encode(
                fam.CROSS_CHAIN_REGISTRY_UPDATE_TYPEHASH(),
                vm.addr(FAMILY_OWNER_PK),
                keccak256(abi.encodePacked(desired)),
                nonce,
                FAR_DEADLINE
            )
        );
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", fam.crossChainDomainSeparator(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(FAMILY_OWNER_PK, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Family admin registry: applyCrossChainRegistryUpdate applies its queue in the same
    ///      transaction (no attacker needed). Tallies must still follow addresses.
    function test_CrossChainRegistryUpdateMidCycle_DoesNotMisattribute() public {
        AdminRecipientRegistry fam = _deployFamilyRegistry();
        reg = RecipientRegistry(address(fam)); // helpers only call getRecipients()
        manager = new MiniManager(IRecipientRegistry(address(fam)), ICycleModule(address(cycle)));
        voting = _deployVoting(address(new BasisPointsVotingModule()));
        uint256 cycleNum = voting.cycleModule().getCurrentCycle();

        uint256[] memory pts = _points([R1, R2, R3], [uint256(10), 0, 90]);
        vm.prank(VOTER);
        voting.voteWithData(pts, "");

        // Owner signs the desired set {R2, R3, R4}: removes R1, adds R4, applied immediately.
        address[] memory desired = new address[](3);
        desired[0] = R2;
        desired[1] = R3;
        desired[2] = R4;
        bytes memory sig = _signDesiredSet(fam, desired, 1);
        vm.prank(ANYONE);
        fam.applyCrossChainRegistryUpdate(vm.addr(FAMILY_OWNER_PK), desired, 1, FAR_DEADLINE, sig);

        assertEq(_tallyOf(R3), 900, "R3 keeps its votes");
        assertEq(_tallyOf(R4), 0, "R4 does not inherit R3's votes");
        assertEq(_tallyOf(R2), 0);
        assertEq(voting.recipientTally(cycleNum, R1), 100);
    }
}
