// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";

import {CrowdStakeFactory} from "../../src/CrowdStakeFactory.sol";
import {CrowdStakeDeployer} from "../../src/CrowdStakeDeployer.sol";
import {CycleModule} from "../../src/implementation/CycleModule.sol";
import {AbstractCycleModule} from "../../src/abstract/AbstractCycleModule.sol";
import {BasisPointsVotingModule} from "../../src/base/BasisPointsVotingModule.sol";
import {BaseDistributionManager} from "../../src/base/BaseDistributionManager.sol";
import {MultiStrategyDistributionManager} from "../../src/base/MultiStrategyDistributionManager.sol";
import {AbstractDistributionManager} from "../../src/abstract/AbstractDistributionManager.sol";
import {VotingDistributionStrategy} from "../../src/implementation/strategies/VotingDistributionStrategy.sol";
import {EqualDistributionStrategy} from "../../src/implementation/strategies/EqualDistributionStrategy.sol";
import {AdminRecipientRegistry} from "../../src/implementation/registries/AdminRecipientRegistry.sol";
import {VotingRecipientRegistry} from "../../src/implementation/registries/VotingRecipientRegistry.sol";
import {AlphaFixedBeacon} from "../../src/implementation/alpha/AlphaFixedBeacon.sol";
import {AlphaStableYield} from "../../src/implementation/alpha/AlphaStableYield.sol";
import {AlphaPoolStableYield} from "../../src/implementation/alpha/AlphaPoolStableYield.sol";
import {AbstractToken} from "../../src/abstract/AbstractToken.sol";
import {IStakePool} from "../../src/interfaces/IStakePool.sol";

import {MockUSDC, MockStableVault} from "../StableYield.t.sol";

/// @notice Benign local alpha wiring checks through the exact frontend distribution entrypoint.
contract AlphaDeployerIntegrationTest is Test {
    CrowdStakeDeployer internal deployer;
    MockUSDC internal usdc;
    MockStableVault internal vault;

    address internal constant OWNER = address(0xABCD);
    address internal recipientA = address(0xA1);
    address internal recipientB = address(0xB2);

    uint256 internal aliceKey = 0xA11CE;
    uint256 internal bobKey = 0xB0B;
    address internal alice;
    address internal bob;

    uint256 internal constant ONE = 1e6; // 1 USDC
    uint256 internal constant CYCLE = 100;
    uint256 internal constant MAX_POINTS = 100;

    function setUp() public {
        alice = vm.addr(aliceKey);
        bob = vm.addr(bobKey);

        usdc = new MockUSDC();
        vault = new MockStableVault(address(usdc));

        CrowdStakeFactory factory = new CrowdStakeFactory(address(this));

        // Both TOKEN and POOL beacons use the STABLE (USDC + 4626) impls so one deployer can build
        // both modes over the same underlying for an apples-to-apples comparison.
        address[] memory beacons = new address[](10);
        beacons[0] = address(new UpgradeableBeacon(address(new CycleModule()), address(this)));
        beacons[1] = address(new UpgradeableBeacon(address(new AdminRecipientRegistry()), address(this)));
        beacons[2] = address(new UpgradeableBeacon(address(new VotingRecipientRegistry()), address(this)));
        beacons[3] = address(new AlphaFixedBeacon(address(new AlphaStableYield(address(usdc), address(vault)))));
        beacons[4] = address(new AlphaFixedBeacon(address(new AlphaPoolStableYield(address(usdc), address(vault)))));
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

        usdc.mintTo(alice, 10_000 * ONE);
        usdc.mintTo(bob, 10_000 * ONE);
    }

    function _params(bytes32 salt, bool issueToken) internal pure returns (CrowdStakeDeployer.Params memory) {
        return CrowdStakeDeployer.Params({
            owner: OWNER,
            cycleLength: CYCLE,
            tokenName: "Integration",
            tokenSymbol: "INTG",
            maxVotingPoints: MAX_POINTS,
            salt: salt,
            registryKind: 0, // admin
            initialRecipients: new address[](0),
            proposalExpiry: 0,
            distributionKind: 0, // proportional
            tokenImageURI: "",
            bannerImageURI: "",
            crossChain: false,
            issueToken: issueToken
        });
    }

    /// @dev Adds two recipients through the admin registry (owned by OWNER).
    function _seedRecipients(address registry) internal {
        // Recipients must be queued in strictly-ascending address order.
        (address r0, address r1) =
            uint160(recipientA) < uint160(recipientB) ? (recipientA, recipientB) : (recipientB, recipientA);
        vm.startPrank(OWNER);
        AdminRecipientRegistry(registry).queueRecipientAddition(r0);
        AdminRecipientRegistry(registry).queueRecipientAddition(r1);
        vm.stopPrank();
        AdminRecipientRegistry(registry).processQueue();
    }

    function _checkAlphaEntry(bool tokenMode) internal {
        CrowdStakeDeployer.Params memory p = _params("alpha", tokenMode);
        p.distributionKind = 1; // Equal: real manager without a vote prerequisite.
        CrowdStakeDeployer.Instance memory i = deployer.deploy(p);
        _seedRecipients(i.registry);
        vm.startPrank(alice);
        usdc.approve(i.token, 100 * ONE);
        IStakePool(i.token).mint(alice, 100 * ONE);
        vm.stopPrank();
        vault.setRateBps(11_000);
        vm.roll(block.number + CYCLE);
        vm.warp(block.timestamp + 90 days);
        assertEq(address(AbstractDistributionManager(i.distributionManager).yieldModule()), i.token);
        assertEq(
            address(AbstractDistributionManager(i.distributionManager).baseToken()), tokenMode ? i.token : address(usdc)
        );
        assertEq(IStakePool(i.token).yieldClaimer(), i.distributionManager);
        assertEq(IStakePool(i.token).yieldAccrued(), 0, "aged surplus is still unproven");
        MultiStrategyDistributionManager manager = MultiStrategyDistributionManager(i.distributionManager);
        assertFalse(manager.isDistributionReady());
        vm.expectRevert();
        manager.claimAndDistribute(); // Same selector as src/hooks/use-distribution.ts.
        assertEq(IStakePool(i.token).balanceOf(alice), 100 * ONE);
        assertEq(usdc.balanceOf(recipientA), 0);
        vm.prank(OWNER);
        AbstractCycleModule(i.cycleModule).updateCycleLength(1);
        assertEq(IStakePool(i.token).yieldAccrued(), 0, "voting cycle cannot change custody policy");
        vm.prank(alice);
        IStakePool(i.token).burn(100 * ONE, alice);
        assertEq(IStakePool(i.token).balanceOf(alice), 0);
    }

    function test_PoolAlphaFrontendDistributionEntrypoint() public {
        _checkAlphaEntry(false);
    }

    function test_TokenAlphaFrontendDistributionEntrypoint() public {
        _checkAlphaEntry(true);
    }
}
