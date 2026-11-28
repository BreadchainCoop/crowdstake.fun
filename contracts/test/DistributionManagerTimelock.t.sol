// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {CrowdStakeFactory} from "../src/CrowdStakeFactory.sol";
import {CrowdStakeDeployer} from "../src/CrowdStakeDeployer.sol";
import {CycleModule} from "../src/implementation/CycleModule.sol";
import {BasisPointsVotingModule} from "../src/base/BasisPointsVotingModule.sol";
import {BaseDistributionManager} from "../src/base/BaseDistributionManager.sol";
import {MultiStrategyDistributionManager} from "../src/base/MultiStrategyDistributionManager.sol";
import {AbstractDistributionManager} from "../src/abstract/AbstractDistributionManager.sol";
import {VotingDistributionStrategy} from "../src/implementation/strategies/VotingDistributionStrategy.sol";
import {EqualDistributionStrategy} from "../src/implementation/strategies/EqualDistributionStrategy.sol";
import {AdminRecipientRegistry} from "../src/implementation/registries/AdminRecipientRegistry.sol";
import {VotingRecipientRegistry} from "../src/implementation/registries/VotingRecipientRegistry.sol";
import {SexyDaiYield} from "../src/implementation/token/SexyDaiYield.sol";
import {PoolNativeYield} from "../src/implementation/pool/PoolNativeYield.sol";
import {IDistributionStrategy} from "../src/interfaces/IDistributionStrategy.sol";
import {IDistributionManager} from "../src/interfaces/IDistributionManager.sol";

/// @notice The instance owner must not be able to redirect yield instantly: after initial wiring,
///         the voting module and distribution strategies only change through a CONFIG_DELAY timelock.
contract DistributionManagerTimelockTest is Test {
    CrowdStakeDeployer internal deployer;

    address internal constant WXDAI = address(0x11dA1);
    address internal constant SXDAI = address(0x5DA1);
    address internal constant OWNER = address(0xABCD);
    address internal constant ATTACKER_STRATEGY = address(0xBAD);
    address internal constant ANYONE = address(0xA11CE);

    // keccak256(abi.encode(uint256(keccak256("crowdstake.storage.AbstractDistributionManager")) - 1)) & ~0xff
    bytes32 internal constant DM_STORAGE = 0xc2850815a6e927da2b1ca8295fc9771026b76fea1a2c1c5ac7766e070eed3b00;

    function setUp() public {
        CrowdStakeFactory factory = new CrowdStakeFactory(address(this));
        address[] memory beacons = new address[](10);
        beacons[0] = address(new UpgradeableBeacon(address(new CycleModule()), address(this)));
        beacons[1] = address(new UpgradeableBeacon(address(new AdminRecipientRegistry()), address(this)));
        beacons[2] = address(new UpgradeableBeacon(address(new VotingRecipientRegistry()), address(this)));
        beacons[3] = address(new UpgradeableBeacon(address(new SexyDaiYield(WXDAI, SXDAI)), address(this)));
        beacons[4] = address(new UpgradeableBeacon(address(new PoolNativeYield(WXDAI, SXDAI)), address(this)));
        beacons[5] = address(new UpgradeableBeacon(address(new BaseDistributionManager()), address(this)));
        beacons[6] = address(new UpgradeableBeacon(address(new MultiStrategyDistributionManager()), address(this)));
        beacons[7] = address(new UpgradeableBeacon(address(new VotingDistributionStrategy()), address(this)));
        beacons[8] = address(new UpgradeableBeacon(address(new EqualDistributionStrategy()), address(this)));
        beacons[9] = address(new UpgradeableBeacon(address(new BasisPointsVotingModule()), address(this)));
        factory.allowlistBeacons(beacons);
        deployer = new CrowdStakeDeployer(
            address(factory),
            beacons[0],
            beacons[1],
            beacons[2],
            beacons[3],
            beacons[4],
            beacons[5],
            beacons[6],
            beacons[7],
            beacons[8],
            beacons[9]
        );
    }

    // ============ helpers ============

    function _params(bytes32 salt, uint8 distributionKind) internal pure returns (CrowdStakeDeployer.Params memory) {
        return CrowdStakeDeployer.Params({
            owner: OWNER,
            cycleLength: 100,
            tokenName: "Stake",
            tokenSymbol: "STK",
            maxVotingPoints: 10_000,
            salt: salt,
            registryKind: 0,
            initialRecipients: new address[](0),
            proposalExpiry: 0,
            distributionKind: distributionKind,
            tokenImageURI: "",
            bannerImageURI: "",
            crossChain: false,
            issueToken: true
        });
    }

    /// A freshly initialized BaseDistributionManager owned by this test (wiring still open).
    function _freshBaseDM() internal returns (BaseDistributionManager dm) {
        BaseDistributionManager impl = new BaseDistributionManager();
        bytes memory init = abi.encodeWithSignature(
            "initialize(address,address,address,address,address,address,address)",
            address(0xC1),
            address(0xC2),
            address(0xC3),
            address(0xC4),
            address(0),
            address(0),
            address(this)
        );
        dm = BaseDistributionManager(address(new ERC1967Proxy(address(impl), init)));
    }

    function _one(address s) internal pure returns (IDistributionStrategy[] memory arr) {
        arr = new IDistributionStrategy[](1);
        arr[0] = IDistributionStrategy(s);
    }

    // ============ initial wiring window ============

    function test_FreshManager_SettersImmediateDuringWiring() public {
        BaseDistributionManager dm = _freshBaseDM();
        assertTrue(dm.wiringOpen(), "fresh deployment starts open");

        dm.setDistributionStrategy(address(0x51));
        dm.setVotingModule(address(0x52));
        assertEq(address(dm.distributionStrategy()), address(0x51));
        assertEq(address(dm.votingModule()), address(0x52));
    }

    function test_FinalizeWiring_ClosesImmediateSetters() public {
        BaseDistributionManager dm = _freshBaseDM();
        dm.finalizeWiring();
        assertFalse(dm.wiringOpen());

        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setDistributionStrategy(ATTACKER_STRATEGY);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setVotingModule(ATTACKER_STRATEGY);
    }

    function test_FinalizeWiring_OnlyOwner() public {
        BaseDistributionManager dm = _freshBaseDM();
        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.finalizeWiring();
    }

    /// Instances upgraded through the beacon have no wiringOpen flag in storage (reads false),
    /// so the timelock applies to them without any action from the owner.
    function test_UpgradedInstance_StorageWithoutFlag_IsTimelocked() public {
        BaseDistributionManager dm = _freshBaseDM();
        // Field 7 of the struct packs wiringOpen + pendingVotingModule; zero it as pre-upgrade storage.
        vm.store(address(dm), bytes32(uint256(DM_STORAGE) + 7), bytes32(0));
        assertFalse(dm.wiringOpen());

        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setDistributionStrategy(ATTACKER_STRATEGY);
    }

    // ============ deployer-produced instances ============

    function test_DeployedInstance_OwnerCannotSwapStrategyInstantly() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("prop", 0));
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);
        assertFalse(dm.wiringOpen(), "deployer closes the wiring window");
        assertEq(dm.owner(), OWNER);

        vm.startPrank(OWNER);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setDistributionStrategy(ATTACKER_STRATEGY);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setVotingModule(ATTACKER_STRATEGY);
        vm.stopPrank();
        assertEq(address(dm.distributionStrategy()), i.distributionStrategy, "strategy unchanged");
    }

    function test_DeployedMultiInstance_OwnerCannotSwapStrategiesInstantly() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("equal", 1));
        MultiStrategyDistributionManager dm = MultiStrategyDistributionManager(i.distributionManager);
        assertFalse(dm.wiringOpen());

        vm.prank(OWNER);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setStrategies(_one(ATTACKER_STRATEGY));
        assertEq(address(dm.strategies(0)), i.distributionStrategy, "strategy unchanged");
    }

    // ============ schedule / execute / cancel: single strategy ============

    function test_ScheduleStrategy_ExecutesOnlyAfterDelay_ByAnyone() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("sched", 0));
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(address(0x5EED));
        assertEq(address(dm.pendingStrategy()), address(0x5EED));
        assertEq(dm.pendingStrategyEta(), block.timestamp + dm.CONFIG_DELAY());

        vm.warp(block.timestamp + dm.CONFIG_DELAY() - 1);
        vm.prank(ANYONE);
        vm.expectRevert(AbstractDistributionManager.TimelockNotElapsed.selector);
        dm.executeDistributionStrategy();

        vm.warp(block.timestamp + 1);
        vm.prank(ANYONE);
        dm.executeDistributionStrategy();
        assertEq(address(dm.distributionStrategy()), address(0x5EED), "applied after delay");
        assertEq(address(dm.pendingStrategy()), address(0));
        assertEq(dm.pendingStrategyEta(), 0);

        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeDistributionStrategy();
    }

    function test_ScheduleStrategy_OnlyOwner_NonZero() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("guards", 0));
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.scheduleDistributionStrategy(ATTACKER_STRATEGY);

        vm.prank(OWNER);
        vm.expectRevert(IDistributionManager.ZeroAddress.selector);
        dm.scheduleDistributionStrategy(address(0));
    }

    function test_CancelStrategy_OnlyOwner_ClearsPending() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("cancel", 0));
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(address(0x5EED));

        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.cancelDistributionStrategy();

        vm.prank(OWNER);
        dm.cancelDistributionStrategy();
        assertEq(dm.pendingStrategyEta(), 0);

        vm.warp(block.timestamp + dm.CONFIG_DELAY());
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeDistributionStrategy();
        assertEq(address(dm.distributionStrategy()), i.distributionStrategy, "unchanged after cancel");

        vm.prank(OWNER);
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.cancelDistributionStrategy();
    }

    function test_RescheduleStrategy_RestartsDelay() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("resched", 0));
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(address(0x5EED));
        vm.warp(block.timestamp + dm.CONFIG_DELAY() - 1);
        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(ATTACKER_STRATEGY);

        vm.warp(block.timestamp + 1);
        vm.expectRevert(AbstractDistributionManager.TimelockNotElapsed.selector);
        dm.executeDistributionStrategy();
    }

    // ============ schedule / execute / cancel: voting module ============

    function test_ScheduleVotingModule_ExecutesAfterDelay() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("vm", 0));
        AbstractDistributionManager dm = AbstractDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleVotingModule(address(0x707E));
        assertEq(dm.pendingVotingModule(), address(0x707E));

        vm.expectRevert(AbstractDistributionManager.TimelockNotElapsed.selector);
        dm.executeVotingModule();

        vm.warp(block.timestamp + dm.CONFIG_DELAY());
        vm.prank(ANYONE);
        dm.executeVotingModule();
        assertEq(address(dm.votingModule()), address(0x707E));
        assertEq(dm.pendingVotingModule(), address(0));
        assertEq(dm.pendingVotingModuleEta(), 0);
    }

    function test_CancelVotingModule_OnlyOwner() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("vmc", 0));
        AbstractDistributionManager dm = AbstractDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleVotingModule(address(0x707E));
        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.cancelVotingModule();

        vm.prank(OWNER);
        dm.cancelVotingModule();
        vm.warp(block.timestamp + dm.CONFIG_DELAY());
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeVotingModule();
        assertEq(address(dm.votingModule()), i.votingModule);
    }

    // ============ schedule / execute / cancel: strategy set ============

    function test_ScheduleStrategies_ValidatesAndExecutesAfterDelay() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("multi", 2));
        MultiStrategyDistributionManager dm = MultiStrategyDistributionManager(i.distributionManager);

        vm.startPrank(OWNER);
        vm.expectRevert(MultiStrategyDistributionManager.NoStrategies.selector);
        dm.scheduleStrategies(new IDistributionStrategy[](0));
        vm.expectRevert(IDistributionManager.ZeroAddress.selector);
        dm.scheduleStrategies(_one(address(0)));

        dm.scheduleStrategies(_one(address(0x5EED)));
        vm.stopPrank();
        assertEq(dm.getPendingStrategies().length, 1);
        assertEq(dm.getStrategyCount(), 2, "split still live until executed");

        vm.expectRevert(AbstractDistributionManager.TimelockNotElapsed.selector);
        dm.executeStrategies();

        vm.warp(block.timestamp + dm.CONFIG_DELAY());
        vm.prank(ANYONE);
        dm.executeStrategies();
        assertEq(dm.getStrategyCount(), 1);
        assertEq(address(dm.strategies(0)), address(0x5EED));
        assertEq(dm.getPendingStrategies().length, 0);
        assertEq(dm.pendingStrategiesEta(), 0);
    }

    function test_CancelStrategies_OnlyOwner() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("multic", 1));
        MultiStrategyDistributionManager dm = MultiStrategyDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleStrategies(_one(ATTACKER_STRATEGY));
        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.cancelStrategies();

        vm.prank(OWNER);
        dm.cancelStrategies();
        vm.warp(block.timestamp + dm.CONFIG_DELAY());
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeStrategies();
        assertEq(address(dm.strategies(0)), i.distributionStrategy);
    }
}
