// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/interfaces/callback/IUnlockCallback.sol";
import {IERC20Minimal} from "@uniswap/v4-core/interfaces/external/IERC20Minimal.sol";

import {PPPTestBase} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";

/// @dev Mock router resembling UniversalRouter: has a permissionless sweep() function.
contract MockSweepableRouter is IUnlockCallback {
    IPoolManager public immutable manager;

    constructor(IPoolManager m) {
        manager = m;
    }

    receive() external payable {}

    function buyAndForward(PoolKey memory key, uint256 ethIn, address recipient) external payable returns (uint256 out) {
        bytes memory res = manager.unlock(abi.encode(key, ethIn, recipient));
        out = abi.decode(res, (uint256));
    }

    function sweep(address token, address to) external {
        uint256 bal = IERC20Minimal(token).balanceOf(address(this));
        if (bal > 0) IERC20Minimal(token).transfer(to, bal);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "not PM");
        (PoolKey memory key, uint256 ethIn, address recipient) = abi.decode(data, (PoolKey, uint256, address));
        BalanceDelta delta = manager.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            ""
        );
        if (delta.amount0() < 0) manager.settle{value: uint256(uint128(-delta.amount0()))}();
        uint256 tokOut = uint256(uint128(delta.amount1()));
        manager.take(key.currency1, address(this), tokOut);
        IERC20Minimal(Currency.unwrap(key.currency1)).transfer(recipient, tokOut);
        return abi.encode(tokOut);
    }
}

/// @dev Mock router that pulls tokens from originator and sells only a partial amount, keeping leftovers.
contract PartialSellRouter is IUnlockCallback {
    IPoolManager public immutable manager;

    constructor(IPoolManager m) {
        manager = m;
    }

    receive() external payable {}

    function pullAndPartialSell(PoolKey memory key, address seller, uint256 pullAmt, uint256 sellAmt) external {
        IERC20Minimal(Currency.unwrap(key.currency1)).transferFrom(seller, address(this), pullAmt);
        manager.unlock(abi.encode(key, sellAmt, seller));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "not PM");
        (PoolKey memory key, uint256 sellAmt, address recipient) = abi.decode(data, (PoolKey, uint256, address));
        BalanceDelta delta = manager.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(sellAmt), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            ""
        );
        if (delta.amount1() < 0) {
            manager.sync(key.currency1);
            IERC20Minimal(Currency.unwrap(key.currency1)).transfer(address(manager), uint256(uint128(-delta.amount1())));
            manager.settle();
        }
        if (delta.amount0() > 0) manager.take(key.currency0, recipient, uint256(uint128(delta.amount0())));
        return "";
    }
}

/// @title PumpPaceTest
/// @notice Comprehensive local test suite for "Pump Pace: everyone DCAs out over 30 days" (no per-wallet hard cap).
contract PumpPaceTest is PPPTestBase {
    function setUp() public {
        _setUpForkAndProtocol();
    }

    function _buyExactOut(address user, PoolKey memory key, uint256 tokOut, uint256 maxEthIn) internal {
        vm.deal(user, user.balance + maxEthIn);
        vm.prank(user);
        directRouter.swap{value: maxEthIn}(
            key,
            SwapParams({zeroForOne: true, amountSpecified: int256(tokOut), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            user,
            user
        );
    }

    function _expectSellRevert(address user, PPPToken token, PoolKey memory key, uint256 amt) internal {
        vm.startPrank(user);
        token.approve(address(directRouter), amt);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(amt), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            user,
            user
        );
        vm.stopPrank();
    }

    function _run30DaySingleWalletExit(uint256 bagSize, uint256 maxEthIn) internal {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, bagSize, maxEthIn);

        uint256 pace = bagSize / 30;
        assertEq(token.pumpPace(alice), pace);
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0);

        for (uint256 day = 1; day <= 30; day++) {
            _sellExactIn(alice, token, key, pace);
            assertEq(token.pumpPace(alice), pace, "linear pace stays constant");
            if (day < 30) {
                _expectSellRevert(alice, token, key, 1);
                skip(24 hours);
            }
        }

        // Rounding remainder (< 30 wei) is within the daily pace, so it clears on day 31 (no dust exemption).
        uint256 rem = token.balanceOf(alice);
        assertLt(rem, 30);
        if (rem > 0) {
            _expectSellRevert(alice, token, key, rem); // day 30 allowance already used
            skip(24 hours);
            assertGe(token.pumpPaceRemaining(alice), rem, "remainder <= pace on day 31");
            _sellExactIn(alice, token, key, rem);
        }
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
    }

    // 1a. 10M single wallet exits in 30 days.
    function test_PumpPace_SingleWallet10M_ExitsIn30Days() public {
        _run30DaySingleWalletExit(10_000_000e18, 2 ether);
    }

    // 1b. 20M single wallet exits in 30 days.
    function test_PumpPace_SingleWallet20M_ExitsIn30Days() public {
        _run30DaySingleWalletExit(20_000_000e18, 4 ether);
    }

    // 1c. 40M single wallet exits in 30 days (no cap: 40M/30 = 1,333,333.33/day).
    function test_PumpPace_SingleWallet40M_ExitsIn30Days() public {
        _run30DaySingleWalletExit(40_000_000e18, 10 ether);
    }

    // 2. 40M split into 20 wallets of 2M each still totals 40M/30 per day combined and exits in 30 days, never faster.
    function test_PumpPace_40MSplitInto20x2M_Totals40MOver30PerDay() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 totalBag = 40_000_000e18;
        uint256 expectedDaily = totalBag / 30;
        _buyExactOut(alice, key, totalBag, 10 ether);

        address[20] memory wallets;
        uint256 sumPace;
        for (uint256 i = 0; i < 20; i++) {
            wallets[i] = makeAddr(string.concat("split40_", vm.toString(i)));
            vm.prank(alice);
            token.transfer(wallets[i], 2_000_000e18);
            sumPace += token.pumpPace(wallets[i]);
        }

        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
        assertLe(sumPace, expectedDaily);
        assertApproxEqAbs(sumPace, expectedDaily, 20);

        for (uint256 day = 1; day <= 30; day++) {
            uint256 dayTotal;
            for (uint256 i = 0; i < 20; i++) {
                uint256 p = token.pumpPace(wallets[i]);
                uint256 bal = token.balanceOf(wallets[i]);
                uint256 sellAmt = p < bal ? p : bal;
                _sellExactIn(wallets[i], token, key, sellAmt);
                dayTotal += sellAmt;
            }
            assertLe(dayTotal, expectedDaily);
            if (day < 30) assertEq(dayTotal, sumPace);
            if (day < 30) {
                _expectSellRevert(wallets[0], token, key, 1);
                skip(24 hours);
            }
        }

        // Each wallet's rounding remainder (< 100 tokens) is within its daily pace and clears on day 31.
        skip(24 hours);
        for (uint256 i = 0; i < 20; i++) {
            uint256 remBal = token.balanceOf(wallets[i]);
            assertLe(remBal, 100e18);
            if (remBal > 0) {
                assertGe(token.pumpPaceRemaining(wallets[i]), remBal, "remainder <= pace on day 31");
                _sellExactIn(wallets[i], token, key, remBal);
            }
            assertEq(token.balanceOf(wallets[i]), 0);
            assertEq(token.pumpPace(wallets[i]), 0);
        }
    }

    // 3. Transferring 1M from a 10M bag moves exactly 10% of the pace (1M/30); sender keeps 90% (9M/30).
    function test_PumpPace_Transfer1MFrom10M_MovesExact10Percent() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        uint256 totalPace = token.pumpPace(alice); // floor(10M / 30)
        vm.prank(alice);
        token.transfer(bob, 1_000_000e18);

        assertEq(token.pumpPace(bob), totalPace / 10);
        assertEq(token.pumpPace(alice), totalPace - totalPace / 10);
        assertEq(token.pumpPace(alice) + token.pumpPace(bob), totalPace);
    }

    // 4. Round-trip A -> B -> A and mid-window transfer cannot bypass Pump Pace allowance.
    function test_PumpPace_NoBypass_RoundTripAndMidWindowTransfers() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        uint256 pace = token.pumpPace(alice);
        _sellExactIn(alice, token, key, pace);
        assertEq(token.pumpPaceRemaining(alice), 0);

        // Partial transfer to fresh Bob mid-window: Bob inherits exhausted window
        vm.prank(alice);
        token.transfer(bob, 4_833_333e18);
        assertEq(token.pumpPaceRemaining(bob), 0);
        _expectSellRevert(bob, token, key, 1e18);

        // Round-trip back to Alice: Alice still has 0 remaining
        vm.prank(bob);
        token.transfer(alice, 4_833_333e18);
        assertEq(token.pumpPaceRemaining(alice), 0);
        assertEq(token.pumpPace(bob), 0);
        _expectSellRevert(alice, token, key, 1e18);

        // Partial sell then split: sum of remaining allowances <= A's remaining before transfer
        skip(24 hours);
        _sellExactIn(alice, token, key, 100_000e18);
        uint256 remBefore = token.pumpPaceRemaining(alice);
        uint256 halfBal = token.balanceOf(alice) / 2;
        vm.prank(alice);
        token.transfer(bob, halfBal);
        uint256 remSumAfter = token.pumpPaceRemaining(alice) + token.pumpPaceRemaining(bob);
        assertLe(remSumAfter, remBefore);
        assertApproxEqAbs(remSumAfter, remBefore, 2);
    }

    // 5. Router buy path leaves 0 Pump Pace on mock sweepable router even after sweep().
    function test_PumpPace_MockRouterBuyAndSweep_LeavesZeroPaceOnRouter() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        MockSweepableRouter mockRouter = new MockSweepableRouter(POOL_MANAGER);

        vm.prank(alice);
        uint256 bought = mockRouter.buyAndForward{value: 0.08 ether}(key, 0.08 ether, alice);
        assertGt(bought, 10_000_000e18);

        assertEq(token.balanceOf(address(mockRouter)), 0);
        assertEq(token.pumpPace(address(mockRouter)), 0, "router must hold 0 Pump Pace");
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0, "PoolManager must hold 0 Pump Pace");
        assertEq(token.pumpPace(alice), bought / token.PACE_DAYS(), "final recipient must receive bag/30 Pump Pace");

        mockRouter.sweep(address(token), bob);
        assertEq(token.balanceOf(bob), 0);
        assertEq(token.pumpPace(bob), 0);
        assertEq(token.pumpPace(address(mockRouter)), 0);

        vm.prank(carol);
        uint256 smallBuy = mockRouter.buyAndForward{value: 0.0003 ether}(key, 0.0003 ether, carol);
        assertEq(token.pumpPace(carol), smallBuy / token.PACE_DAYS());
        assertEq(token.pumpPace(address(mockRouter)), 0);
    }

    // Helper: buy 3M and sell 100K/day for 29 days to create a 100K / 1-day-left shell.
    function _make100kOneDayShell(address shell, PPPToken token, PoolKey memory key) internal {
        _buyExactOut(shell, key, 3_000_000e18, 1 ether);
        assertEq(token.pumpPace(shell), 100_000e18);
        for (uint256 day = 1; day <= 29; day++) {
            _sellExactIn(shell, token, key, 100_000e18);
            skip(24 hours);
        }
        assertEq(token.balanceOf(shell), 100_000e18);
        assertEq(token.pumpPace(shell), 100_000e18);
        assertEq(token.pumpPaceDaysLeft(shell), 1);
    }

    // 6a. Rate shell (100K / 1-day) + 10M whale coins at 30 days: ~+1.98% speedup, sum(pace) drops sharply.
    function test_PumpPace_RateShell_100kPlus10M_Under2PctSpeedup() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("rate_shell_10m");
        _make100kOneDayShell(shell, token, key);

        address whale = makeAddr("whale_10m");
        _buyExactOut(whale, key, 40_000_000e18, 10 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);
        uint256 movedExpected = (token.pumpPace(whale) * 10_000_000e18) / 40_000_000e18; // ~333,333.33/day

        vm.prank(whale);
        token.transfer(shell, 10_000_000e18);

        uint256 sumAfter = token.pumpPace(shell) + token.pumpPace(whale);
        uint256 shellPaceAfter = token.pumpPace(shell);
        assertLe(sumAfter, sumBefore, "sum of paces must never increase");

        // dl_new = (100K*1 + 10M*30) / 10.1M = 29.7129 days => ~339,920/day (+1.98% vs 333,333)
        emit log_named_uint("shellPaceAfter (100K + 10M)", shellPaceAfter);
        emit log_named_uint("movedExpected", movedExpected);
        emit log_named_uint("sumDrop", sumBefore - sumAfter);
        assertApproxEqAbs(shellPaceAfter, 339_920e18, 10e18);
        assertLe(shellPaceAfter, (movedExpected * 10_200) / 10_000, "speedup must be <= 2%");
    }

    // 6b. Quantify 100K / 1-day shell + small 100K whale chunk (weighted average trade-off).
    function test_PumpPace_RateShell_100kPlus100k_Quantified() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("rate_shell_100k");
        _make100kOneDayShell(shell, token, key);

        address whale = makeAddr("whale_100k");
        _buyExactOut(whale, key, 40_000_000e18, 10 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);

        vm.prank(whale);
        token.transfer(shell, 100_000e18);

        uint256 sumAfter = token.pumpPace(shell) + token.pumpPace(whale);
        uint256 shellPaceAfter = token.pumpPace(shell);
        assertLe(sumAfter, sumBefore, "sum of paces must never increase");

        // dl_new = (100K*1 + 100K*30) / 200K = 15.5 days => ~12,903/day
        emit log_named_uint("shellPaceAfter (100K + 100K)", shellPaceAfter);
        emit log_named_uint("shellDaysLeftAfter", token.pumpPaceDaysLeft(shell));
        assertApproxEqAbs(shellPaceAfter, 12_903e18, 5e18);
        assertEq(token.pumpPaceDaysLeft(shell), 16); // ceil(15.5)
        _expectSellRevert(shell, token, key, 100_000e18);
    }

    // 7. Tiny-balance (101-token) shell + 100K whale coins: weighted merge gives ~0.10% speedup.
    function test_PumpPace_TinyRateShell_NegligibleSpeedup() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("tiny_shell");
        _make100kOneDayShell(shell, token, key);
        _sellExactIn(shell, token, key, 99_899e18);
        skip(24 hours);
        assertEq(token.balanceOf(shell), 101e18);

        address whale = makeAddr("whale_tiny");
        _buyExactOut(whale, key, 40_000_000e18, 10 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);

        vm.prank(whale);
        token.transfer(shell, 100_000e18);

        assertLe(token.pumpPace(shell) + token.pumpPace(whale), sumBefore);
        // dl_new ~= 29.970 days => ~3,340/day (+0.20% vs 3,333/day)
        emit log_named_uint("tinyShellPaceAfter", token.pumpPace(shell));
        assertApproxEqAbs(token.pumpPace(shell), 3_340e18, 10e18);
        _expectSellRevert(shell, token, key, 10_000e18);
    }

    // 8a. 60-wei grief (carries 2 wei pace at 30 daysLeft) and 1,000x 60-wei griefs barely move a 1-day holder.
    function test_PumpPace_Grief60Wei_And1000Transfers_NoStretch() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address victim = makeAddr("victim_1day");
        _make100kOneDayShell(victim, token, key);
        uint256 victimPaceBefore = token.pumpPace(victim); // 100_000e18

        address whale = makeAddr("grief_whale");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);

        // Single 60-wei grief transfer (carries 2 wei pace at 30 daysLeft)
        vm.prank(whale);
        token.transfer(victim, 60);
        uint256 afterOne = token.pumpPace(victim);
        uint256 deltaOne = victimPaceBefore - afterOne;
        emit log_named_uint("60-wei grief pace drop (wei)", deltaOne);
        assertLt(deltaOne, 1e10, "60-wei grief must change pace by ~0");

        vm.startPrank(whale);
        for (uint256 i = 0; i < 999; i++) {
            token.transfer(victim, 60);
        }
        vm.stopPrank();
        uint256 afterThousand = token.pumpPace(victim);
        uint256 deltaThousand = victimPaceBefore - afterThousand;
        emit log_named_uint("1000x 60-wei grief pace drop (wei)", deltaThousand);
        assertLt(deltaThousand, 1e13, "1000x 60-wei griefs must still change pace by ~0");
        assertEq(token.pumpPaceDaysLeft(victim), 2);
    }

    // 8b. 1-token grief (and 1,000x 1-token griefs) from a 30-day whale to a 100K/1-day holder.
    function test_PumpPace_Grief1Token_And1000Tokens_Quantified() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address victim = makeAddr("victim_1tok");
        _make100kOneDayShell(victim, token, key);

        address whale = makeAddr("grief_whale_1tok");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);

        // Single 1-token grief -> dl_new = (100K*1 + 1*30)/100,001 => ~99,972/day (-0.028%)
        vm.prank(whale);
        token.transfer(victim, 1e18);
        uint256 afterOneTok = token.pumpPace(victim);
        emit log_named_uint("1-token grief paceAfter", afterOneTok);
        assertApproxEqAbs(afterOneTok, 99_972e18, 5e18);

        // 999 more 1-token transfers (1,000 tokens gifted) -> ~78,295/day (dl_new ~= 1.29 days)
        vm.startPrank(whale);
        for (uint256 i = 0; i < 999; i++) {
            token.transfer(victim, 1e18);
        }
        vm.stopPrank();
        uint256 afterThousandTok = token.pumpPace(victim);
        emit log_named_uint("1000x 1-token grief paceAfter", afterThousandTok);
        assertGt(afterThousandTok, 75_000e18);
    }

    // 9. Weighted merge preserves late-add UX AND never adds more than newly minted X/30.
    function test_PumpPace_WeightedPoolBuy_LateAddUX_And30DayWhale() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _make100kOneDayShell(alice, token, key);

        _buyExactOut(alice, key, 10_000e18, 1 ether);
        uint256 paceAfterTopUp = token.pumpPace(alice);
        emit log_named_uint("paceAfter10kTopUp", paceAfterTopUp);
        assertApproxEqAbs(paceAfterTopUp, 30_250e18, 50e18);

        // Adding 5M to 5M (both at 30 days) produces exact 10M / 30.
        address wHolder = makeAddr("wHolder30");
        _buyExactOut(wHolder, key, 5_000_000e18, 2 ether);
        uint256 before = token.pumpPace(wHolder);
        _buyExactOut(wHolder, key, 5_000_000e18, 2 ether);
        uint256 afterBuy = token.pumpPace(wHolder);
        assertApproxEqAbs(afterBuy, uint256(10_000_000e18) / 30, 2);
        assertLe(afterBuy, before + uint256(5_000_000e18) / 30);
    }

    // 10. Hook fee burns (PoolManager -> DEAD) create NO bag/Pump Pace on DEAD or PoolManager.
    function test_PumpPace_HookFeeBurns_CreateNoBagOrPace() public {
        (PPPToken token, PoolKey memory key,) = _launch(300, IPPPHook.CreatorTaxMode.HOLDERS_BURN);
        address dead = token.DEAD();

        _buyExactIn(alice, key, 0.05 ether);
        assertGt(token.balanceOf(dead), 0, "HOLDERS_BURN must send tokens to DEAD");
        assertEq(token.pumpPace(dead), 0, "DEAD must never hold Pump Pace");
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0, "PoolManager must never hold Pump Pace");

        _sellExactIn(alice, token, key, 100_000e18);
        assertEq(token.pumpPace(dead), 0, "DEAD must still hold 0 Pump Pace after sell burn");
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0, "PoolManager must still hold 0 Pump Pace");
    }

    // 11. Partial router sell conserves remaining allowance across originator + router with zero leak.
    function test_PumpPace_PartialRouterSell_ConservesAllowance() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        PartialSellRouter pRouter = new PartialSellRouter(POOL_MANAGER);

        _buyExactOut(alice, key, 10_000_000e18, 2 ether);
        uint256 startPace = token.pumpPace(alice);
        vm.prank(alice);
        token.approve(address(pRouter), type(uint256).max);

        pRouter.pullAndPartialSell(key, alice, startPace, 100_000e18);

        uint256 remSum = token.pumpPaceRemaining(alice) + token.pumpPaceRemaining(address(pRouter));
        assertLe(remSum, startPace - 100_000e18);
        assertApproxEqAbs(remSum, startPace - 100_000e18, 2);
    }

    // 12. Fuzz: sum of Pump Pace across wallets NEVER increases from transfers (up to 100M bags).
    function testFuzz_SumOfPumpPaceNeverIncreasesOnTransfer(
        uint256 balA,
        uint256 balB,
        uint256 transferAmt
    ) public {
        balA = bound(balA, 1_000e18, 100_000_000e18);
        balB = bound(balB, 1_000e18, 100_000_000e18);
        transferAmt = bound(transferAmt, 1, balA);

        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, balA, 50 ether);
        _buyExactOut(bob, key, balB, 50 ether);

        uint256 sumBefore = token.pumpPace(alice) + token.pumpPace(bob);
        vm.prank(alice);
        token.transfer(bob, transferAmt);
        uint256 sumAfter = token.pumpPace(alice) + token.pumpPace(bob);

        assertLe(sumAfter, sumBefore, "sum of Pump Pace increased after transfer");
    }

    // 13. Wallet-to-wallet transfers never revert due to Pump Pace; over-balance emits standard revert.
    function test_PumpPace_TransfersNeverBlocked() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);
        _sellExactIn(alice, token, key, token.pumpPace(alice));
        assertEq(token.pumpPaceRemaining(alice), 0);

        vm.prank(alice);
        token.transfer(bob, 5_000_000e18);
        vm.prank(bob);
        token.transfer(carol, 2_500_000e18);
        assertEq(token.balanceOf(carol), 2_500_000e18);

        address broke = makeAddr("broke");
        vm.prank(broke);
        vm.expectRevert();
        token.transfer(carol, 1e18);
    }
}
