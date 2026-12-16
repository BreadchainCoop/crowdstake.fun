// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AlphaCustodyPolicy} from "../../src/implementation/alpha/AlphaCustodyPolicy.sol";
import {AlphaStableYield} from "../../src/implementation/alpha/AlphaStableYield.sol";
import {AlphaPoolStableYield} from "../../src/implementation/alpha/AlphaPoolStableYield.sol";
import {AlphaNativeYield} from "../../src/implementation/alpha/AlphaNativeYield.sol";
import {AlphaPoolNativeYield} from "../../src/implementation/alpha/AlphaPoolNativeYield.sol";

interface ICustody {
    function mint(address, uint256) external;
    function mint(address) external payable;
    function burn(uint256, address) external;
    function setYieldSplit(uint16) external;
    function claimKeptYield(address) external;
    function claimKeptYield(address, uint256) external;
    function keptYieldOf(address) external view returns (uint256);
    function yieldAccrued() external view returns (uint256);
    function totalYieldAccrued() external view returns (uint256);
    function claimYield(uint256, address) external;
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function setYieldClaimer(address) external;
    function prepareNewYieldClaimer(address) external;
    function finalizeNewYieldClaimer() external;
    function proposeDailyOutflowLimit(uint256) external;
}

/// Benign fixture: ordinary ERC20 with a native wrapper surface for 18-decimal cases.
contract SpecAsset is ERC20 {
    uint8 private immutable d;

    constructor(uint8 decimals_) ERC20("Specification asset", "SPEC") {
        d = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return d;
    }

    function fund(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function reduce(address from, uint256 amount) external {
        _burn(from, amount);
    }

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = msg.sender.call{value: amount}("");
        require(ok);
    }
}

/// Uses the repository-pinned OZ ERC4626 rounding, unlike MockStableVault's floor withdraw.
contract SpecVault is ERC4626 {
    constructor(IERC20 asset_) ERC20("Specification vault", "vSPEC") ERC4626(asset_) {}
}

/// TEST ONLY: explicit dated eligible amounts for testing the policy specification.
/// This is not an oracle or a shipped accrual adapter.
contract PeriodSpecification is AlphaCustodyPolicy {
    mapping(uint256 => uint256) public evidence;
    constructor(address asset_) AlphaCustodyPolicy(asset_) {}

    function setEvidence(uint256 period, uint256 amount) external {
        evidence[period] = amount;
    }

    function available(uint256 surplus) external view returns (uint256) {
        return _periodYieldAvailable(surplus);
    }

    function consume(uint256 amount, uint256 surplus) external {
        _useDistributionPeriod(amount, surplus);
    }

    function _provenDonatedYield(uint256 period) internal view override returns (uint256) {
        return evidence[period];
    }
}

contract AlphaCustodyTest is Test {
    SpecAsset asset;
    SpecVault vault;
    ICustody custody;
    AlphaCustodyPolicy policy;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    uint256 unit;

    function _setup(uint8 kind, uint8 decimals_) internal {
        vm.warp(100 days + 1 hours);
        unit = 10 ** uint256(decimals_);
        asset = new SpecAsset(decimals_);
        vault = new SpecVault(IERC20(address(asset)));
        address impl;
        if (kind == 0) impl = address(new AlphaStableYield(address(asset), address(vault)));
        else if (kind == 1) impl = address(new AlphaPoolStableYield(address(asset), address(vault)));
        else if (kind == 2) impl = address(new AlphaNativeYield(address(asset), address(vault)));
        else impl = address(new AlphaPoolNativeYield(address(asset), address(vault)));
        custody = ICustody(
            address(
                new ERC1967Proxy(
                    impl, abi.encodeWithSignature("initialize(string,string,address)", "Alpha", "ALPHA", address(this))
                )
            )
        );
        policy = AlphaCustodyPolicy(address(custody));
        custody.setYieldClaimer(address(this));
        vm.deal(address(asset), 10_000 ether);
        asset.fund(alice, 2000 * unit);
        asset.fund(bob, 2000 * unit);
        _deposit(alice, 1000 * unit);
        _deposit(bob, 1000 * unit);
    }

    function _deposit(address who, uint256 amount) internal {
        vm.startPrank(who);
        asset.approve(address(custody), amount);
        custody.mint(who, amount);
        vm.stopPrank();
    }

    function _redeem(address who, uint256 amount) internal {
        vm.prank(who);
        custody.burn(amount, who);
    }

    function _aggregate(uint8 kind, uint8 decimals_) internal {
        _setup(kind, decimals_);
        assertEq(policy.dailyOutflowLimit(), 500 * unit);
        (uint256 chain, address identity) = policy.outflowAssetIdentity();
        assertEq(chain, block.chainid);
        assertEq(identity, address(asset));
        _redeem(alice, 300 * unit);
        _redeem(bob, 200 * unit);
        assertEq(policy.dailyOutflowUsed(), 500 * unit);
        vm.expectRevert(AlphaCustodyPolicy.DailyOutflowExceeded.selector);
        _redeem(bob, unit);
        assertEq(custody.balanceOf(bob), 800 * unit, "failed withdrawal is atomic");
        vm.warp(101 days);
        _redeem(bob, unit);
        assertEq(policy.dailyOutflowUsed(), unit);
        assertGe(vault.convertToAssets(vault.balanceOf(address(custody))), custody.totalSupply());
    }

    function test_StableTokenAggregate6Decimals() public {
        _aggregate(0, 6);
    }

    function test_StablePoolAggregate6Decimals() public {
        _aggregate(1, 6);
    }

    function test_StablePoolAggregate18Decimals() public {
        _aggregate(1, 18);
    }

    function test_NativeTokenAggregate() public {
        _aggregate(2, 18);
    }

    function test_NativePoolAggregate() public {
        _aggregate(3, 18);
    }

    function test_NativeDepositAndRedemptionSurface() public {
        _setup(3, 18);
        vm.deal(alice, 10 ether);
        vm.prank(alice);
        custody.mint{value: 10 ether}(alice);
        assertEq(custody.balanceOf(alice), 1010 ether);
        _redeem(alice, 10 ether);
        assertEq(alice.balance, 10 ether);
    }

    function test_DailySettingDelayedBoundedAndDoesNotResetUsage() public {
        _setup(1, 6);
        vm.expectRevert(AlphaCustodyPolicy.InvalidDailyLimit.selector);
        custody.proposeDailyOutflowLimit(501 * unit);
        custody.proposeDailyOutflowLimit(100 * unit);
        vm.expectRevert(AlphaCustodyPolicy.DailyLimitNotReady.selector);
        policy.applyDailyOutflowLimit();
        vm.warp(block.timestamp + 2 days);
        _redeem(alice, 80 * unit);
        policy.applyDailyOutflowLimit();
        assertEq(policy.dailyOutflowUsed(), 80 * unit);
        _redeem(bob, 20 * unit);
        assertEq(policy.dailyOutflowRemaining(), 0);
        custody.proposeDailyOutflowLimit(500 * unit);
        vm.warp(block.timestamp + 2 days);
        _redeem(alice, 50 * unit);
        policy.applyDailyOutflowLimit();
        assertEq(policy.dailyOutflowUsed(), 50 * unit, "increase preserves today's usage");
        assertEq(policy.dailyOutflowRemaining(), 450 * unit);
    }

    function test_DailySettingOwnerOnlyAndZeroPausesWithoutBurn() public {
        _setup(1, 6);
        vm.prank(alice);
        vm.expectRevert();
        custody.proposeDailyOutflowLimit(1);
        custody.proposeDailyOutflowLimit(0);
        vm.warp(block.timestamp + 2 days);
        policy.applyDailyOutflowLimit();
        vm.expectRevert(AlphaCustodyPolicy.DailyOutflowExceeded.selector);
        _redeem(alice, unit);
        assertEq(custody.balanceOf(alice), 1000 * unit);
    }

    function testFuzz_UnprovenSurplusNeverBecomesPeriodEvidence(uint8 kind, uint32 daysLater) public {
        kind = uint8(bound(kind, 0, 3));
        _setup(kind, kind < 2 ? 6 : 18);
        asset.fund(address(vault), 100 * unit);
        vm.warp(block.timestamp + bound(daysLater, 0, 3650) * 1 days);
        assertGt(custody.totalYieldAccrued(), 0);
        assertEq(custody.yieldAccrued(), 0);
        vm.expectRevert();
        custody.claimYield(unit, bob);
        assertEq(policy.dailyOutflowUsed(), 0);
    }

    function test_ClaimerRotationCannotEnableUnprovenYield() public {
        _setup(0, 6);
        asset.fund(address(vault), 100 * unit);
        custody.prepareNewYieldClaimer(bob);
        vm.warp(block.timestamp + 14 days);
        custody.finalizeNewYieldClaimer();
        vm.prank(bob);
        vm.expectRevert();
        custody.claimYield(unit, bob);
        assertEq(custody.yieldAccrued(), 0);
    }

    function test_PoolPersonalYieldSharesCapAndCanBeClaimedInParts() public {
        _setup(1, 6);
        vm.prank(alice);
        custody.setYieldSplit(10_000);
        asset.fund(address(vault), 1400 * unit);
        uint256 kept = custody.keptYieldOf(alice);
        assertGt(kept, 500 * unit);
        vm.prank(alice);
        vm.expectRevert(AlphaCustodyPolicy.DailyOutflowExceeded.selector);
        custody.claimKeptYield(alice);
        _redeem(bob, 100 * unit);
        vm.prank(alice);
        custody.claimKeptYield(alice, 400 * unit);
        assertEq(policy.dailyOutflowUsed(), 500 * unit);
        assertEq(custody.keptYieldOf(alice), kept - 400 * unit);
        vm.warp(block.timestamp + 1 days);
        vm.prank(alice);
        custody.claimKeptYield(alice);
        assertEq(custody.keptYieldOf(alice), 0);
        assertGe(vault.convertToAssets(vault.balanceOf(address(custody))), custody.totalSupply());
    }

    function test_TokenPersonalMintCountsWhenRedeemedNotTwice() public {
        _setup(0, 6);
        vm.prank(alice);
        custody.setYieldSplit(10_000);
        asset.fund(address(vault), 100 * unit);
        vm.prank(alice);
        custody.claimKeptYield(alice);
        assertEq(policy.dailyOutflowUsed(), 0, "mint is not underlying outflow");
        _redeem(alice, 500 * unit);
        assertEq(policy.dailyOutflowUsed(), 500 * unit);
    }

    function testFuzz_AggregateRedemptionsRespectCap(uint256 a, uint256 b) public {
        _setup(1, 6);
        a = bound(a, 1, 500 * unit);
        b = bound(b, 1, 500 * unit);
        _redeem(alice, a);
        if (a + b > 500 * unit) vm.expectRevert(AlphaCustodyPolicy.DailyOutflowExceeded.selector);
        _redeem(bob, b);
        assertLe(policy.dailyOutflowUsed(), 500 * unit);
        assertEq(custody.totalSupply() + policy.dailyOutflowUsed(), 2000 * unit);
    }

    function test_VaultLossBlocksUnbackedRedemptionAndRecoveryResumes() public {
        _setup(1, 6);
        asset.reduce(address(vault), 100 * unit); // benign loss specification
        vm.expectRevert(AlphaCustodyPolicy.PrincipalNotBacked.selector);
        _redeem(alice, 100 * unit);
        assertEq(custody.balanceOf(alice), 1000 * unit);
        assertEq(policy.dailyOutflowUsed(), 0);
        asset.fund(address(vault), 100 * unit);
        _redeem(alice, 100 * unit);
        assertGe(vault.convertToAssets(vault.balanceOf(address(custody))), custody.totalSupply());
    }

    function test_PartialTokenKeptClaimsConserveRemainingEntitlement() public {
        _setup(0, 6);
        vm.prank(alice);
        custody.setYieldSplit(10_000);
        asset.fund(address(vault), 100 * unit);
        uint256 kept = custody.keptYieldOf(alice);
        vm.prank(alice);
        custody.claimKeptYield(alice, 20 * unit);
        assertEq(custody.balanceOf(alice), 1020 * unit);
        assertEq(custody.keptYieldOf(alice), kept - 20 * unit);
        vm.prank(alice);
        custody.claimKeptYield(alice);
        assertEq(custody.balanceOf(alice), 1000 * unit + kept);
        assertEq(policy.dailyOutflowUsed(), 0);
    }

    function test_UnderlyingRescueSharesDailyAllowance() public {
        _setup(1, 6);
        asset.fund(address(custody), 100 * unit);
        AlphaPoolStableYield(address(custody)).rescueToken(address(asset), 100 * unit);
        _redeem(alice, 400 * unit);
        assertEq(policy.dailyOutflowUsed(), 500 * unit);
        asset.fund(address(custody), unit);
        vm.expectRevert(AlphaCustodyPolicy.DailyOutflowExceeded.selector);
        AlphaPoolStableYield(address(custody)).rescueToken(address(asset), unit);
        vm.expectRevert();
        AlphaPoolStableYield(address(custody)).rescueToken(address(vault), 1);
    }

    function test_PeriodPolicyCapsExpiresAndRequiresThirtyDaysBetweenPayments() public {
        SpecAsset a = new SpecAsset(6);
        PeriodSpecification p = new PeriodSpecification(address(a));
        vm.warp(100 * 30 days + 1);
        p.setEvidence(98, 500);
        p.setEvidence(99, 30);
        assertEq(p.available(1000), 30, "old evidence cannot roll forward");
        assertEq(p.available(20), 20, "still capped by donated surplus");
        p.consume(10, 1000);
        assertEq(p.available(1000), 0, "partial claim consumes entire period");
        vm.expectRevert(AlphaCustodyPolicy.PeriodYieldUnavailable.selector);
        p.consume(1, 1000);
        p.setEvidence(100, 40);
        vm.warp(101 * 30 days);
        assertEq(p.available(1000), 0, "epoch boundary does not waive cooldown");
        vm.warp(101 * 30 days + 1);
        assertEq(p.available(1000), 40);
        vm.warp(104 * 30 days);
        assertEq(p.available(1000), 0, "missed evidence expires");
    }
}
