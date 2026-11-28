// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {TimeWeightedVotingPower} from "../src/implementation/TimeWeightedVotingPower.sol";
import {IVotesCheckpoints} from "../src/interfaces/IVotesCheckpoints.sol";
import {ICycleModule} from "../src/interfaces/ICycleModule.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Votes} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Votes.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {Nonces} from "@openzeppelin/contracts/utils/Nonces.sol";
import {CycleModule} from "../src/implementation/CycleModule.sol";
import {AbstractCycleModule} from "../src/abstract/AbstractCycleModule.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {TokenBasedVotingPower} from "../src/implementation/strategies/TokenBasedVotingPower.sol";
import {IVotes} from "@openzeppelin/contracts/governance/utils/IVotes.sol";

/// @dev Cycle module from before previousCycleStartBlock existed (no getter).
contract LegacyCycleModule {
    uint256 public lastCycleStartBlock;
    uint256 public cycleLength;

    constructor(uint256 start, uint256 len) {
        lastCycleStartBlock = start;
        cycleLength = len;
    }
}

/// @dev ERC20Votes token that supports getPastVotes with proper checkpointing
contract MockVotesToken is ERC20, ERC20Votes, ERC20Permit {
    constructor() ERC20("Mock Token", "MOCK") ERC20Permit("Mock Token") {}

    function mint(address account, uint256 amount) external {
        if (delegates(account) == address(0)) {
            _delegate(account, account);
        }
        _mint(account, amount);
    }

    function burn(address account, uint256 amount) external {
        _burn(account, amount);
    }

    function _update(address from, address to, uint256 amount) internal override(ERC20, ERC20Votes) {
        super._update(from, to, amount);
    }

    function nonces(address owner) public view override(ERC20Permit, Nonces) returns (uint256) {
        return ERC20Permit.nonces(owner);
    }
}

contract TimeWeightedVotingPowerTest is Test {
    TimeWeightedVotingPower public strategy;
    MockVotesToken public token;
    CycleModule public cycleModule;

    address public user1 = address(0xBEEF);
    address public user2 = address(0xCAFE);
    address public owner;
    address public distManager = address(0xD15D);

    uint256 constant CYCLE_LENGTH = 1000; // 1000 blocks per cycle

    function setUp() public {
        owner = address(this);

        token = new MockVotesToken();

        // Start at block 1 so getPastVotes works (can't query block 0)
        vm.roll(1);

        // Deploy and initialize cycle module via proxy
        CycleModule cycleImpl = new CycleModule();
        bytes memory cycleInit =
            abi.encodeWithSelector(AbstractCycleModule.initialize.selector, CYCLE_LENGTH, address(this));
        cycleModule = CycleModule(address(new ERC1967Proxy(address(cycleImpl), cycleInit)));

        cycleModule.setDistributionManager(distManager);

        strategy = new TimeWeightedVotingPower(IVotesCheckpoints(address(token)), ICycleModule(address(cycleModule)));
    }

    // ============ when constructing ============

    function test_WhenConstructing_ItShouldSetVotingTokenAndCycleModule() public view {
        assertEq(address(strategy.votingToken()), address(token));
        assertEq(address(strategy.cycleModule()), address(cycleModule));
    }

    function test_RevertWhen_Constructing_InvalidToken() public {
        vm.expectRevert(TimeWeightedVotingPower.InvalidToken.selector);
        new TimeWeightedVotingPower(IVotesCheckpoints(address(0)), ICycleModule(address(cycleModule)));
    }

    function test_RevertWhen_Constructing_InvalidCycleModule() public {
        vm.expectRevert(TimeWeightedVotingPower.InvalidCycleModule.selector);
        new TimeWeightedVotingPower(IVotesCheckpoints(address(token)), ICycleModule(address(0)));
    }

    // ============ when calculating exact checkpoint integration ============

    function test_WhenCalculatingExactCheckpointIntegration_ItShouldComputeCorrectTimeWeightedAverage() public {
        vm.roll(10);
        token.mint(user1, 1_000_000);

        // Advance 3 blocks
        vm.roll(13);
        // Mint another 1_000_000 (total 2_000_000)
        token.mint(user1, 1_000_000);

        // Advance 1 more block so we can query
        vm.roll(14);

        // Period [10, 14): 4 blocks
        // Block 10-12: 1M (3 blocks) = 3M
        // Block 13:    2M (1 block)  = 2M
        // Total area = 5M, avg = 5M/4 = 1_250_000
        uint256 power = strategy.getVotingPowerForPeriod(user1, 10, 14);
        assertEq(power, 1_250_000);
    }

    // ============ when balance is constant for full cycle ============

    function test_WhenBalanceIsConstantForFullCycle_ItShouldReturnProportionalPower() public {
        // Fallback mode (first cycle): area over the elapsed blocks / full cycle length
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(500);

        uint256 power = strategy.getCurrentVotingPower(user1);
        // Elapsed window [1, 500): 0 for blocks 1-9, 100 ether for blocks 10-499 (490 blocks)
        // power = (490 * 100 ether) / CYCLE_LENGTH
        assertEq(power, (uint256(490) * 100 ether) / CYCLE_LENGTH);
    }

    function test_WhenBalanceIsConstantForFullPreviousCycle_ItShouldReturnFullBalance() public {
        // Closed-window mode: held for the whole previous cycle -> full balance
        token.mint(user1, 100 ether); // block 1 == cycle 1 start
        _startNewCycle(1 + CYCLE_LENGTH);

        vm.roll(1 + CYCLE_LENGTH + 1);
        assertEq(strategy.getCurrentVotingPower(user1), 100 ether);
    }

    // ============ when a flash loan occurs ============

    function test_WhenFlashLoanOccurs_ItShouldDiluteFlashLoanPower() public {
        // Fallback mode: a one-block spike is divided by the full cycle length
        vm.roll(10);
        token.mint(user1, 1 ether);

        vm.roll(500);
        token.mint(user1, 1000 ether);

        vm.roll(501);

        uint256 power = strategy.getCurrentVotingPower(user1);

        // Blocks 10-499: 1 ether (490 blocks), block 500: 1001 ether (1 block)
        // power = (490 + 1001) ether / CYCLE_LENGTH
        uint256 expected = (490 * 1 ether + 1 * 1001 ether) / CYCLE_LENGTH;
        assertEq(power, expected);
        assertLt(power, 10 ether, "Flash loan should not give significant power");
    }

    function test_WhenFlashLoanOccurs_ItShouldComputeExactAreaUnderCurve() public {
        vm.roll(10);
        token.mint(user1, 10 ether);

        vm.roll(100);
        token.mint(user1, 990 ether);

        vm.roll(101);

        // Blocks 10-99: 10 ether (90 blocks) = 900 ether; block 100: 1000 ether = 1000 ether
        // Total area = 1900 ether, divided by the full cycle length (1000) = 1.9 ether
        uint256 power = strategy.getCurrentVotingPower(user1);
        assertEq(power, 1.9 ether);
    }

    function test_WhenFlashLoanOccursInClosedWindowMode_ItShouldGiveNoPower() public {
        vm.roll(10);
        token.mint(user1, 10 ether);
        _startNewCycle(1 + CYCLE_LENGTH);

        uint256 before = strategy.getCurrentVotingPower(user1);
        vm.roll(1500);
        token.mint(user1, 1_000_000 ether);
        vm.roll(1501);

        assertEq(strategy.getCurrentVotingPower(user1), before, "current-cycle balance changes are ignored");
    }

    // ============ when balance is zero ============

    function test_WhenBalanceIsZero_ItShouldReturnZeroPower() public {
        vm.roll(200);
        uint256 power = strategy.getCurrentVotingPower(user1);
        assertEq(power, 0);
    }

    // ============ when at cycle start ============

    function test_WhenAtCycleStart_ItShouldReturnZeroPower() public {
        vm.roll(1);
        uint256 power = strategy.getCurrentVotingPower(user1);
        assertEq(power, 0, "Power should be 0 at cycle start");
    }

    // ============ when querying power for a specific period ============

    function test_WhenQueryingPowerForSpecificPeriod_ItShouldReturnCorrectPowerForFullPeriod() public {
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(200);

        uint256 power = strategy.getVotingPowerForPeriod(user1, 50, 150);
        // User had 100 ether for the entire period [50, 150)
        assertEq(power, 100 ether);
    }

    function test_RevertWhen_QueryingPowerForSpecificPeriod_StartEqualsEnd() public {
        vm.roll(100);
        vm.expectRevert(TimeWeightedVotingPower.StartAfterEnd.selector);
        strategy.getVotingPowerForPeriod(user1, 50, 50);
    }

    function test_RevertWhen_QueryingPowerForSpecificPeriod_FuturePeriod() public {
        vm.roll(100);
        vm.expectRevert(TimeWeightedVotingPower.FuturePeriod.selector);
        strategy.getVotingPowerForPeriod(user1, 50, 200);
    }

    // ============ when balance changes mid-period ============

    function test_WhenBalanceChangesMidPeriod_ItShouldComputeWeightedAverage() public {
        vm.roll(10);
        token.mint(user1, 50 ether);

        vm.roll(60);
        token.mint(user1, 50 ether); // now 100 ether

        vm.roll(110);
        // Period [10, 110) = 100 blocks
        // Blocks 10-59: 50 ether (50 blocks) = 2500 ether
        // Blocks 60-109: 100 ether (50 blocks) = 5000 ether
        // Total = 7500, avg = 75 ether
        uint256 power = strategy.getVotingPowerForPeriod(user1, 10, 110);
        assertEq(power, 75 ether);
    }

    // ============ when multiple checkpoints exist in period ============

    function test_WhenMultipleCheckpointsExistInPeriod_ItShouldWalkAllCheckpointsCorrectly() public {
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(30);
        token.mint(user1, 100 ether); // 200

        vm.roll(50);
        token.mint(user1, 100 ether); // 300

        vm.roll(70);
        // Period [10, 70) = 60 blocks
        // Blocks 10-29: 100 (20 blocks) = 2000
        // Blocks 30-49: 200 (20 blocks) = 4000
        // Blocks 50-69: 300 (20 blocks) = 6000
        // Total = 12000, avg = 200 ether
        uint256 power = strategy.getVotingPowerForPeriod(user1, 10, 70);
        assertEq(power, 200 ether);
    }

    // ============ when checkpoint is before period start ============

    function test_WhenCheckpointIsBeforePeriodStart_ItShouldUseBalanceAtPeriodStart() public {
        // Token acquired well before the period -- should count as constant
        vm.roll(5);
        token.mint(user1, 100 ether);

        vm.roll(200);
        // Period [100, 200) -- user had 100 ether the whole time
        uint256 power = strategy.getVotingPowerForPeriod(user1, 100, 200);
        assertEq(power, 100 ether);
    }

    // ============ when checkpoint is after period start ============

    function test_WhenCheckpointIsAfterPeriodStart_ItShouldWeightFromCheckpointOnward() public {
        // No tokens at period start, acquired mid-period
        vm.roll(50);
        token.mint(user1, 100 ether);

        vm.roll(110);
        // Period [10, 110) = 100 blocks
        // Blocks 10-49: 0 (40 blocks)
        // Blocks 50-109: 100 ether (60 blocks) = 6000 ether
        // avg = 6000/100 = 60 ether
        uint256 power = strategy.getVotingPowerForPeriod(user1, 10, 110);
        assertEq(power, 60 ether);
    }

    // ============ when balance decreases in period ============

    function test_WhenBalanceDecreasesInPeriod_ItShouldAccountForDecreasedBalance() public {
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(60);
        // Transfer half away
        vm.prank(user1);
        token.transfer(address(0xDEAD), 50 ether);

        vm.roll(110);
        // Period [10, 110) = 100 blocks
        // Blocks 10-59: 100 ether (50 blocks) = 5000 ether
        // Blocks 60-109: 50 ether (50 blocks)  = 2500 ether
        // avg = 7500/100 = 75 ether
        uint256 power = strategy.getVotingPowerForPeriod(user1, 10, 110);
        assertEq(power, 75 ether);
    }

    // ============ when crossing cycle boundaries ============

    function test_WhenCrossingCycleBoundaries_ItShouldUsePreviousCycleAsClosedWindow() public {
        vm.roll(10);
        token.mint(user1, 100 ether);

        // Complete cycle 1 and start cycle 2
        _startNewCycle(1001);

        vm.roll(1010);

        // Window is the previous cycle [1, 1001): 0 for blocks 1-9, 100 ether for 991 blocks
        uint256 power = strategy.getCurrentVotingPower(user1);
        assertEq(power, (uint256(991) * 100 ether) / 1000);

        // The value is fixed for the whole cycle
        vm.roll(1900);
        assertEq(strategy.getCurrentVotingPower(user1), power);
    }

    function test_WhenCrossingCycleBoundaries_ItShouldGrowOverTheFirstCycle() public {
        // Fallback mode: power accrues over the cycle as blocks pass
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(500);
        uint256 power1 = strategy.getCurrentVotingPower(user1);

        vm.roll(900);
        uint256 power2 = strategy.getCurrentVotingPower(user1);

        assertEq(power1, 49 ether); // 490 blocks * 100 ether / 1000
        assertEq(power2, 89 ether); // 890 blocks * 100 ether / 1000
    }

    function test_WhenCycleOverruns_ItShouldDivideByElapsedBlocks() public {
        token.mint(user1, 100 ether); // block 1, held throughout

        // Distribution is late: the first cycle runs to twice its length
        vm.roll(1 + 2 * CYCLE_LENGTH);
        assertEq(strategy.getCurrentVotingPower(user1), 100 ether, "never exceeds the balance");
    }

    // ============ when multiple users hold tokens ============

    function test_WhenMultipleUsersHoldTokens_ItShouldCalculateIndependentPowerPerUser() public {
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(50);
        token.mint(user2, 200 ether);

        vm.roll(200);

        uint256 power1 = strategy.getCurrentVotingPower(user1);
        uint256 power2 = strategy.getCurrentVotingPower(user2);

        // Fallback mode, divided by the full cycle length (1000)
        // user1: 100 ether for 190 blocks; user2: 200 ether for 150 blocks
        assertEq(power1, (uint256(190) * 100 ether) / CYCLE_LENGTH);
        assertEq(power2, (uint256(150) * 200 ether) / CYCLE_LENGTH);
    }

    // ============ regression: transfer-and-revote amplification ============

    /// @dev One balance votes, moves to a fresh address, which votes, and so on. Summed
    ///      recorded power must never exceed the balance.
    function test_WhenTokensHopBetweenVotersInClosedWindowMode_ItShouldNotAmplifyPower() public {
        address[] memory voters = _voters(50);
        token.mint(voters[0], 100 ether); // held since cycle 1 start
        _startNewCycle(1 + CYCLE_LENGTH);

        uint256 sum;
        uint256 blk = 1 + CYCLE_LENGTH;
        for (uint256 i = 0; i < voters.length; i++) {
            vm.roll(++blk);
            sum += strategy.getCurrentVotingPower(voters[i]);
            if (i + 1 < voters.length) {
                vm.prank(voters[i]);
                token.transfer(voters[i + 1], 100 ether);
            }
        }
        // The last holder waits until the end of the cycle and votes again
        vm.roll(1 + 2 * CYCLE_LENGTH);
        sum += strategy.getCurrentVotingPower(voters[voters.length - 1]);

        assertLe(sum, 100 ether, "summed power bounded by balance");
        assertEq(sum, 100 ether, "only the previous-cycle holder has power");
    }

    function test_WhenTokensHopBetweenVotersInFallbackMode_ItShouldNotAmplifyPower() public {
        address[] memory voters = _voters(50);
        token.mint(voters[0], 100 ether); // block 1 == cycle 1 start

        uint256 sum;
        uint256 blk = 1;
        for (uint256 i = 0; i < voters.length; i++) {
            vm.roll(++blk);
            sum += strategy.getCurrentVotingPower(voters[i]);
            if (i + 1 < voters.length) {
                vm.prank(voters[i]);
                token.transfer(voters[i + 1], 100 ether);
            }
        }
        vm.roll(1 + CYCLE_LENGTH);
        sum += strategy.getCurrentVotingPower(voters[voters.length - 1]);

        assertLe(sum, 100 ether, "summed power bounded by balance");
    }

    function test_WhenDepositingAtOrAfterCycleStart_ItShouldGiveZeroPowerThisCycle() public {
        token.mint(user1, 100 ether); // keeps the window non-trivial
        _startNewCycle(1 + CYCLE_LENGTH);

        token.mint(user2, 500 ether); // in the cycle-start block
        vm.roll(1500);
        token.mint(user2, 500 ether); // mid-cycle
        vm.roll(1600);

        assertEq(strategy.getCurrentVotingPower(user2), 0);
    }

    function test_WhenPreviousCycleHolderTransfersMidCycle_ItShouldKeepFullPower() public {
        token.mint(user1, 100 ether);
        _startNewCycle(1 + CYCLE_LENGTH);

        vm.roll(1 + CYCLE_LENGTH + 1);
        assertEq(strategy.getCurrentVotingPower(user1), 100 ether, "early in the cycle");

        vm.roll(1100);
        vm.prank(user1);
        token.transfer(user2, 100 ether);

        vm.roll(1900);
        assertEq(strategy.getCurrentVotingPower(user1), 100 ether, "after transferring away");
        assertEq(strategy.getCurrentVotingPower(user2), 0, "recipient gets nothing this cycle");
    }

    function test_WhenCycleModuleLacksPreviousCycleGetter_ItShouldUseFallbackMode() public {
        LegacyCycleModule legacy = new LegacyCycleModule(1, CYCLE_LENGTH);
        TimeWeightedVotingPower s =
            new TimeWeightedVotingPower(IVotesCheckpoints(address(token)), ICycleModule(address(legacy)));

        token.mint(user1, 100 ether); // block 1
        vm.roll(501);
        assertEq(s.getCurrentVotingPower(user1), 50 ether); // 500 blocks * 100 / 1000
    }

    // ============ TokenBasedVotingPower snapshot ============

    function test_WhenUsingTokenBasedPower_ItShouldIgnoreSameCycleBalanceChanges() public {
        TokenBasedVotingPower tb = new TokenBasedVotingPower(IVotes(address(token)), ICycleModule(address(cycleModule)));

        vm.roll(10);
        token.mint(user1, 10 ether);
        _startNewCycle(1 + CYCLE_LENGTH);

        assertEq(tb.getCurrentVotingPower(user1), 10 ether, "snapshot before cycle start");

        // Flash-sized balance during the cycle changes nothing
        vm.roll(1500);
        token.mint(user1, 1_000_000 ether);
        vm.roll(1501);
        assertEq(tb.getCurrentVotingPower(user1), 10 ether, "flash balance ignored");

        // Moving the snapshotted balance to another address gives it no power this cycle
        vm.prank(user1);
        token.transfer(user2, 10 ether);
        vm.roll(1502);
        assertEq(tb.getCurrentVotingPower(user2), 0, "recipient has no snapshot power");
    }

    // ============ helpers ============

    function _startNewCycle(uint256 atBlock) internal {
        vm.roll(atBlock);
        vm.prank(distManager);
        cycleModule.startNewCycle();
    }

    function _voters(uint256 n) internal pure returns (address[] memory voters) {
        voters = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            voters[i] = address(uint160(0x10000 + i));
        }
    }

    // ============ when measuring gas ============

    function test_WhenMeasuringGas_ItShouldUseLowGasWithFewCheckpoints() public {
        vm.roll(10);
        token.mint(user1, 100 ether);

        vm.roll(200);

        uint256 gasBefore = gasleft();
        strategy.getCurrentVotingPower(user1);
        uint256 gasUsed = gasBefore - gasleft();

        // With exact checkpoint walking and only 1 checkpoint, gas should be very low
        assertLt(gasUsed, 30_000, "Gas should be very low with few checkpoints");
    }
}
