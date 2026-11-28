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

/// @notice Opt-in config delay: by default the instance owner can change the voting module and
///         strategies immediately; a deployer (or owner) can enable a delay, after which those changes
///         must be scheduled and wait it out. The delay can be raised but never lowered.
contract DistributionManagerTimelockTest is Test {
    CrowdStakeDeployer internal deployer;

    address internal constant WXDAI = address(0x11dA1);
    address internal constant SXDAI = address(0x5DA1);
    address internal constant OWNER = address(0xABCD);
    address internal constant ATTACKER_STRATEGY = address(0xBAD);
    address internal constant ANYONE = address(0xA11CE);

    uint256 internal constant DELAY = 14 days;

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

    /// A freshly initialized BaseDistributionManager owned by this test (no config delay).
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

    // ============ default: no delay ============

    function test_FreshManager_NoDelay_SettersImmediate() public {
        BaseDistributionManager dm = _freshBaseDM();
        assertEq(dm.configDelay(), 0, "opt-in: no delay by default");

        dm.setDistributionStrategy(address(0x51));
        dm.setVotingModule(address(0x52));
        assertEq(address(dm.distributionStrategy()), address(0x51));
        assertEq(address(dm.votingModule()), address(0x52));
    }

    function test_NoDelay_SchedulingReverts() public {
        BaseDistributionManager dm = _freshBaseDM();
        vm.expectRevert(AbstractDistributionManager.NoTimelock.selector);
        dm.scheduleDistributionStrategy(address(0x51));
        vm.expectRevert(AbstractDistributionManager.NoTimelock.selector);
        dm.scheduleVotingModule(address(0x52));
    }

    function test_DefaultDeploy_HasNoDelay_OwnerSettersImmediate() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("default", 0));
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);
        assertEq(dm.configDelay(), 0);
        assertEq(dm.owner(), OWNER);

        vm.prank(OWNER);
        dm.setDistributionStrategy(address(0x5EED));
        assertEq(address(dm.distributionStrategy()), address(0x5EED));
    }

    // ============ enabling / raising the delay ============

    function test_IncreaseConfigDelay_OnlyOwner_OneWay_Capped() public {
        BaseDistributionManager dm = _freshBaseDM();

        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.increaseConfigDelay(DELAY);

        uint256 max = dm.MAX_CONFIG_DELAY();
        vm.expectRevert(AbstractDistributionManager.InvalidConfigDelay.selector);
        dm.increaseConfigDelay(max + 1);
        vm.expectRevert(AbstractDistributionManager.InvalidConfigDelay.selector);
        dm.increaseConfigDelay(0);

        dm.increaseConfigDelay(7 days);
        assertEq(dm.configDelay(), 7 days);

        // Never lowered, never re-set to the same value.
        vm.expectRevert(AbstractDistributionManager.InvalidConfigDelay.selector);
        dm.increaseConfigDelay(1 days);
        vm.expectRevert(AbstractDistributionManager.InvalidConfigDelay.selector);
        dm.increaseConfigDelay(7 days);

        dm.increaseConfigDelay(max);
        assertEq(dm.configDelay(), max);
    }

    function test_DelayEnabled_ImmediateSettersRevert() public {
        BaseDistributionManager dm = _freshBaseDM();
        dm.increaseConfigDelay(DELAY);

        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setDistributionStrategy(ATTACKER_STRATEGY);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setVotingModule(ATTACKER_STRATEGY);
    }

    // ============ deployer opt-in ============

    function test_DeployWithDelay_OwnerCannotSwapStrategyInstantly() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("prop", 0), DELAY);
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);
        assertEq(dm.configDelay(), DELAY, "deployer enabled the delay");
        assertEq(dm.owner(), OWNER);

        vm.startPrank(OWNER);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setDistributionStrategy(ATTACKER_STRATEGY);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setVotingModule(ATTACKER_STRATEGY);
        vm.stopPrank();
        assertEq(address(dm.distributionStrategy()), i.distributionStrategy, "strategy unchanged");
    }

    function test_DeployWithDelay_Multi_OwnerCannotSwapStrategiesInstantly() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("equal", 1), DELAY);
        MultiStrategyDistributionManager dm = MultiStrategyDistributionManager(i.distributionManager);
        assertEq(dm.configDelay(), DELAY);

        vm.prank(OWNER);
        vm.expectRevert(AbstractDistributionManager.TimelockRequired.selector);
        dm.setStrategies(_one(ATTACKER_STRATEGY));
        assertEq(address(dm.strategies(0)), i.distributionStrategy, "strategy unchanged");
    }

    function test_DeployerAdvertisesConfigDelaySupport() public view {
        assertTrue(deployer.supportsConfigDelay());
    }

    function test_DeployWithDelay_AboveMaxReverts() public {
        uint256 tooLong = 91 days;
        vm.expectRevert(AbstractDistributionManager.InvalidConfigDelay.selector);
        deployer.deploy(_params("toolong", 0), tooLong);
    }

    // ============ schedule / execute / cancel: single strategy ============

    function test_ScheduleStrategy_ExecutesOnlyAfterDelay_ByAnyone() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("sched", 0), DELAY);
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(address(0x5EED));
        assertEq(address(dm.pendingStrategy()), address(0x5EED));
        assertEq(dm.pendingStrategyEta(), block.timestamp + DELAY);

        vm.warp(block.timestamp + DELAY - 1);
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
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("guards", 0), DELAY);
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.scheduleDistributionStrategy(ATTACKER_STRATEGY);

        vm.prank(OWNER);
        vm.expectRevert(IDistributionManager.ZeroAddress.selector);
        dm.scheduleDistributionStrategy(address(0));
    }

    function test_CancelStrategy_OnlyOwner_ClearsPending() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("cancel", 0), DELAY);
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(address(0x5EED));

        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.cancelDistributionStrategy();

        vm.prank(OWNER);
        dm.cancelDistributionStrategy();
        assertEq(dm.pendingStrategyEta(), 0);

        vm.warp(block.timestamp + DELAY);
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeDistributionStrategy();
        assertEq(address(dm.distributionStrategy()), i.distributionStrategy, "unchanged after cancel");

        vm.prank(OWNER);
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.cancelDistributionStrategy();
    }

    function test_RescheduleStrategy_RestartsDelay() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("resched", 0), DELAY);
        BaseDistributionManager dm = BaseDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(address(0x5EED));
        vm.warp(block.timestamp + DELAY - 1);
        vm.prank(OWNER);
        dm.scheduleDistributionStrategy(ATTACKER_STRATEGY);

        vm.warp(block.timestamp + 1);
        vm.expectRevert(AbstractDistributionManager.TimelockNotElapsed.selector);
        dm.executeDistributionStrategy();
    }

    // ============ schedule / execute / cancel: voting module ============

    function test_ScheduleVotingModule_ExecutesAfterDelay() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("vm", 0), DELAY);
        AbstractDistributionManager dm = AbstractDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleVotingModule(address(0x707E));
        assertEq(dm.pendingVotingModule(), address(0x707E));

        vm.expectRevert(AbstractDistributionManager.TimelockNotElapsed.selector);
        dm.executeVotingModule();

        vm.warp(block.timestamp + DELAY);
        vm.prank(ANYONE);
        dm.executeVotingModule();
        assertEq(address(dm.votingModule()), address(0x707E));
        assertEq(dm.pendingVotingModule(), address(0));
        assertEq(dm.pendingVotingModuleEta(), 0);
    }

    function test_CancelVotingModule_OnlyOwner() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("vmc", 0), DELAY);
        AbstractDistributionManager dm = AbstractDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleVotingModule(address(0x707E));
        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.cancelVotingModule();

        vm.prank(OWNER);
        dm.cancelVotingModule();
        vm.warp(block.timestamp + DELAY);
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeVotingModule();
        assertEq(address(dm.votingModule()), i.votingModule);
    }

    // ============ schedule / execute / cancel: strategy set ============

    function test_ScheduleStrategies_ValidatesAndExecutesAfterDelay() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("multi", 2), DELAY);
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

        vm.warp(block.timestamp + DELAY);
        vm.prank(ANYONE);
        dm.executeStrategies();
        assertEq(dm.getStrategyCount(), 1);
        assertEq(address(dm.strategies(0)), address(0x5EED));
        assertEq(dm.getPendingStrategies().length, 0);
        assertEq(dm.pendingStrategiesEta(), 0);
    }

    function test_CancelStrategies_OnlyOwner() public {
        CrowdStakeDeployer.Instance memory i = deployer.deploy(_params("multic", 1), DELAY);
        MultiStrategyDistributionManager dm = MultiStrategyDistributionManager(i.distributionManager);

        vm.prank(OWNER);
        dm.scheduleStrategies(_one(ATTACKER_STRATEGY));
        vm.prank(ANYONE);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, ANYONE));
        dm.cancelStrategies();

        vm.prank(OWNER);
        dm.cancelStrategies();
        vm.warp(block.timestamp + DELAY);
        vm.expectRevert(AbstractDistributionManager.NothingScheduled.selector);
        dm.executeStrategies();
        assertEq(address(dm.strategies(0)), i.distributionStrategy);
    }
}
