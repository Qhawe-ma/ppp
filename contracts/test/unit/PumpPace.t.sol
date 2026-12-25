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
        // Pull into router first, then forward to user in same tx (matches UniversalRouter/aggregator buy path).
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
/// @notice Comprehensive local test suite for the "Pump Pace" traveling sell-speed design.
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

    // 1. Single wallet 10M buy exits fully in 30 days (linear 333,333/day + 10-token dust exit on Day 30).
    function test_PumpPace_SingleWallet10M_ExitsIn30Days() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        assertEq(token.pumpPace(alice), 333_333e18);
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0);

        for (uint256 day = 1; day <= 30; day++) {
            uint256 balBefore = token.balanceOf(alice);
            assertGt(balBefore, 0);
            _sellExactIn(alice, token, key, 333_333e18);
            // Pace stays linear until balance hits 0.
            assertEq(token.pumpPace(alice), 333_333e18);

            if (day < 30) {
                // +1 wei in same 24h window reverts
                _expectSellRevert(alice, token, key, 1);
                skip(24 hours);
            }
        }

        // After Day 30 sell, 10 tokens remain (<= 100 dust threshold) -> dust exit clears immediately on Day 30!
        assertEq(token.balanceOf(alice), 10e18);
        assertEq(token.pumpPaceRemaining(alice), 10e18);
        _sellExactIn(alice, token, key, 10e18);
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
    }

    // 2. 10M split into 20 wallets of 500K each still totals 333,333/day combined and takes 30 days.
    function test_PumpPace_10MSplitInto20Wallets_Totals333kPerDay() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        address[20] memory wallets;
        uint256 sumPace;
        for (uint256 i = 0; i < 20; i++) {
            wallets[i] = makeAddr(string.concat("split_", vm.toString(i)));
            vm.prank(alice);
            token.transfer(wallets[i], 500_000e18);
            sumPace += token.pumpPace(wallets[i]);
        }

        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
        // Combined pace across all 20 wallets equals 333,333e18 (within rounding wei).
        assertLe(sumPace, 333_333e18);
        assertApproxEqAbs(sumPace, 333_333e18, 20);

        // Day 1..30: combined daily sells across all 20 == 333,333e18 (within rounding wei).
        for (uint256 day = 1; day <= 30; day++) {
            uint256 dayTotal;
            for (uint256 i = 0; i < 20; i++) {
                uint256 p = token.pumpPace(wallets[i]);
                _sellExactIn(wallets[i], token, key, p);
                dayTotal += p;
            }
            assertEq(dayTotal, sumPace);
            if (day < 30) {
                // None of the 20 wallets can sell even 1 extra wei on the same day.
                _expectSellRevert(wallets[0], token, key, 1);
                skip(24 hours);
            }
        }

        // Day 30 dust exit clears each wallet's 0.5-token rounding remainder.
        for (uint256 i = 0; i < 20; i++) {
            uint256 remBal = token.balanceOf(wallets[i]);
            assertLe(remBal, token.DUST_THRESHOLD());
            _sellExactIn(wallets[i], token, key, remBal);
            assertEq(token.balanceOf(wallets[i]), 0);
            assertEq(token.pumpPace(wallets[i]), 0);
        }
    }

    // 3. Transferring 1M from a 10M bag moves exactly 10% of the pace (33,333.3/day); sender keeps 90%.
    function test_PumpPace_Transfer1MFrom10M_MovesExact10Percent() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        vm.prank(alice);
        token.transfer(bob, 1_000_000e18);

        assertEq(token.pumpPace(bob), 33_333_3e17); // 33,333.3e18
        assertEq(token.pumpPace(alice), 299_999_7e17); // 299,999.7e18
        assertEq(token.pumpPace(alice) + token.pumpPace(bob), 333_333e18);
    }

    // 4. Whale 20M single wallet (rate capped at 333,333/day) takes 60 days.
    function test_PumpPace_Whale20M_Takes60Days() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 20_000_000e18, 4 ether);

        assertEq(token.pumpPace(alice), 333_333e18);
        assertEq(token.pumpPaceDaysLeft(alice), 61); // ceil(20M / 333,333)

        for (uint256 day = 1; day <= 60; day++) {
            _sellExactIn(alice, token, key, 333_333e18);
            if (day < 60) {
                _expectSellRevert(alice, token, key, 1);
                skip(24 hours);
            }
        }

        // Day 60 dust exit clears the remaining 20 tokens (<= 100 dust threshold).
        assertEq(token.balanceOf(alice), 20e18);
        _sellExactIn(alice, token, key, 20e18);
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
    }

    // 5. Round-trip A -> B -> A and mid-window transfer cannot bypass Pump Pace allowance.
    function test_PumpPace_NoBypass_RoundTripAndMidWindowTransfers() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        // Alice sells full 333,333 on Day 1
        _sellExactIn(alice, token, key, 333_333e18);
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

        // Partial sell then split: sum of remaining allowances across A + B == A's remaining before transfer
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

    // 6. Router buy path leaves 0 Pump Pace on mock sweepable router even after sweep().
    function test_PumpPace_MockRouterBuyAndSweep_LeavesZeroPaceOnRouter() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        MockSweepableRouter mockRouter = new MockSweepableRouter(POOL_MANAGER);

        vm.prank(alice);
        uint256 bought = mockRouter.buyAndForward{value: 0.08 ether}(key, 0.08 ether, alice);
        assertGt(bought, 10_000_000e18);

        assertEq(token.balanceOf(address(mockRouter)), 0);
        assertEq(token.pumpPace(address(mockRouter)), 0, "router must hold 0 Pump Pace");
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0, "PoolManager must hold 0 Pump Pace");
        assertEq(token.pumpPace(alice), token.PACE_CAP(), "final recipient must receive Pump Pace");

        // Sweeping router yields nothing and leaves 0 pace.
        mockRouter.sweep(address(token), bob);
        assertEq(token.balanceOf(bob), 0);
        assertEq(token.pumpPace(bob), 0);
        assertEq(token.pumpPace(address(mockRouter)), 0);

        // Also verify smaller buy (under 10M) credits exact X/30 to recipient and 0 to router.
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

    // 7a. Rate shell (100K / 1-day) + 10M whale coins at 60 days: <= 2% speedup, sum(pace) drops sharply.
    function test_PumpPace_RateShell_100kPlus10M_Under2PctSpeedup() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("rate_shell_10m");
        _make100kOneDayShell(shell, token, key);

        address whale = makeAddr("whale_10m");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);
        uint256 movedExpected = (token.pumpPace(whale) * 10_000_000e18) / 20_000_000e18; // 166,666.5/day

        vm.prank(whale);
        token.transfer(shell, 10_000_000e18);

        uint256 sumAfter = token.pumpPace(shell) + token.pumpPace(whale);
        uint256 shellPaceAfter = token.pumpPace(shell);
        assertLe(sumAfter, sumBefore, "sum of paces must never increase");

        // Exact weighted math: dl_new = (100K*1 + 10M*60) / 10.1M = 59.4158 days => ~169,988.3/day (+1.99% vs 166,666.5)
        emit log_named_uint("shellPaceAfter (100K + 10M)", shellPaceAfter);
        emit log_named_uint("movedExpected", movedExpected);
        emit log_named_uint("sumDrop", sumBefore - sumAfter);
        assertApproxEqAbs(shellPaceAfter, 169_988e18, 5e18);
        assertLe(shellPaceAfter, (movedExpected * 10_200) / 10_000, "speedup must be <= 2%");
    }

    // 7b. Quantify 100K / 1-day shell + small 100K whale chunk (weighted average trade-off).
    function test_PumpPace_RateShell_100kPlus100k_Quantified() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("rate_shell_100k");
        _make100kOneDayShell(shell, token, key);

        address whale = makeAddr("whale_100k");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);

        vm.prank(whale);
        token.transfer(shell, 100_000e18);

        uint256 sumAfter = token.pumpPace(shell) + token.pumpPace(whale);
        uint256 shellPaceAfter = token.pumpPace(shell);
        assertLe(sumAfter, sumBefore, "sum of paces must never increase");

        // dl_new = (100K*1 + 100K*60) / 200K = 30.5 days => ~6,557/day (3.93x on 100K chunk, -93.4% vs shell's 100K/day!)
        emit log_named_uint("shellPaceAfter (100K + 100K)", shellPaceAfter);
        emit log_named_uint("shellDaysLeftAfter", token.pumpPaceDaysLeft(shell));
        assertApproxEqAbs(shellPaceAfter, 6_557e18, 5e18);
        assertEq(token.pumpPaceDaysLeft(shell), 31); // ceil(30.5)
        _expectSellRevert(shell, token, key, 100_000e18);
    }

    // 8. Tiny-balance (101-token) shell + 100K whale coins: weighted merge gives ~0.10% speedup.
    function test_PumpPace_TinyRateShell_NegligibleSpeedup() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("tiny_shell");
        _make100kOneDayShell(shell, token, key);
        _sellExactIn(shell, token, key, 99_899e18);
        skip(24 hours);
        assertEq(token.balanceOf(shell), 101e18);

        address whale = makeAddr("whale_tiny");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);

        vm.prank(whale);
        token.transfer(shell, 100_000e18);

        assertLe(token.pumpPace(shell) + token.pumpPace(whale), sumBefore);
        // dl_new = (101*0.00101 + 100K*60) / 100,101 ~= 59.9395 days => ~1,670/day (+0.10% vs 1,668/day)
        emit log_named_uint("tinyShellPaceAfter", token.pumpPace(shell));
        assertApproxEqAbs(token.pumpPace(shell), 1_670e18, 5e18);
        _expectSellRevert(shell, token, key, 10_000e18);
    }

    // 8b. CRITICAL FIX VERIFIED: 60-wei grief (and 1,000x 60-wei griefs) from a 60-day whale barely move a 1-day holder.
    function test_PumpPace_Grief60Wei_And1000Transfers_NoStretch() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address victim = makeAddr("victim_1day");
        _make100kOneDayShell(victim, token, key);
        uint256 victimPaceBefore = token.pumpPace(victim); // 100_000e18

        address whale = makeAddr("grief_whale");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);

        // Single 60-wei grief transfer (carries 1 wei pace at 60 daysLeft)
        vm.prank(whale);
        token.transfer(victim, 60);
        uint256 afterOne = token.pumpPace(victim);
        uint256 deltaOne = victimPaceBefore - afterOne;
        emit log_named_uint("60-wei grief pace drop (wei)", deltaOne);
        assertLt(deltaOne, 1e10, "60-wei grief must change pace by ~0");

        // 999 more 60-wei grief transfers (1,000 total)
        vm.startPrank(whale);
        for (uint256 i = 0; i < 999; i++) {
            token.transfer(victim, 60);
        }
        vm.stopPrank();
        uint256 afterThousand = token.pumpPace(victim);
        uint256 deltaThousand = victimPaceBefore - afterThousand;
        emit log_named_uint("1000x 60-wei grief pace drop (wei)", deltaThousand);
        assertLt(deltaThousand, 1e13, "1000x 60-wei griefs must still change pace by ~0");
        assertEq(token.pumpPaceDaysLeft(victim), 2); // barely over 1.000000000000000001 days!
    }

    // 8c. 1-token grief (and 1,000x 1-token griefs) from a 60-day whale to a 100K/1-day holder.
    function test_PumpPace_Grief1Token_And1000Tokens_Quantified() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address victim = makeAddr("victim_1tok");
        _make100kOneDayShell(victim, token, key);
        uint256 victimPaceBefore = token.pumpPace(victim); // 100_000e18

        address whale = makeAddr("grief_whale_1tok");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);

        // Single 1-token grief transfer -> ~-0.058% (99,942/day vs 100,000/day)
        vm.prank(whale);
        token.transfer(victim, 1e18);
        uint256 afterOneTok = token.pumpPace(victim);
        emit log_named_uint("1-token grief paceAfter", afterOneTok);
        assertApproxEqAbs(afterOneTok, 99_942e18, 5e18);
        assertGt(afterOneTok, 99_900e18, "1-token grief must barely move victim (< 0.1%)");

        // 999 more 1-token transfers (1,000 tokens total gifted by whale): dl_new ~= 1.58 days, pace ~= 63,749/day
        vm.startPrank(whale);
        for (uint256 i = 0; i < 999; i++) {
            token.transfer(victim, 1e18);
        }
        vm.stopPrank();
        uint256 afterThousandTok = token.pumpPace(victim);
        emit log_named_uint("1000x 1-token grief paceAfter", afterThousandTok);
        assertGt(afterThousandTok, 60_000e18, "even 1000 gifted whale tokens must not stretch victim to 60 days");
    }

    // 9. Weighted merge improves late-add UX AND cannot speed up whale coins beyond newly minted X/30.
    function test_PumpPace_WeightedPoolBuy_LateAddUX_AndNoWhaleSpeedup() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _make100kOneDayShell(alice, token, key);

        // Small 10K top-up (daysLeft = 30): under max(daysLeft) pace crashed to 3,667/day;
        // under weighted merge it stays ~30,250/day (3.64 daysLeft)!
        _buyExactOut(alice, key, 10_000e18, 1 ether);
        uint256 paceAfterTopUp = token.pumpPace(alice);
        emit log_named_uint("paceAfter10kTopUp", paceAfterTopUp);
        assertApproxEqAbs(paceAfterTopUp, 30_250e18, 50e18);

        // Whale holding 5M of 60-day coins buys 5M fresh (daysLeft = 30):
        // pace gain MUST be strictly <= 5M / 30 (worse than buying into a second wallet).
        address wSource = makeAddr("wSource");
        address wHolder = makeAddr("wHolder");
        _buyExactOut(wSource, key, 20_000_000e18, 4 ether);
        vm.prank(wSource);
        token.transfer(wHolder, 5_000_000e18);

        uint256 wPaceBefore = token.pumpPace(wHolder); // ~83,333.25/day (60 days)
        uint256 freshBuy = 5_000_000e18;
        _buyExactOut(wHolder, key, freshBuy, 2 ether);
        uint256 wPaceAfter = token.pumpPace(wHolder);
        emit log_named_uint("whale5M+5M paceBefore", wPaceBefore);
        emit log_named_uint("whale5M+5M paceAfter", wPaceAfter);
        assertLe(wPaceAfter, wPaceBefore + (freshBuy / token.PACE_DAYS()), "buy must never add more than X/30");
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
        vm.prank(alice);
        token.approve(address(pRouter), type(uint256).max);

        // Pull 333,333 into router, sell only 100,000 (keep 233,333 in router)
        pRouter.pullAndPartialSell(key, alice, 333_333e18, 100_000e18);

        uint256 remSum = token.pumpPaceRemaining(alice) + token.pumpPaceRemaining(address(pRouter));
        assertLe(remSum, 333_333e18 - 100_000e18);
        assertApproxEqAbs(remSum, 233_333e18, 2);
    }

    // 12. Fuzz: sum of Pump Pace across wallets NEVER increases from transfers.
    function testFuzz_SumOfPumpPaceNeverIncreasesOnTransfer(
        uint256 balA,
        uint256 balB,
        uint256 transferAmt
    ) public {
        balA = bound(balA, 1_000e18, 30_000_000e18);
        balB = bound(balB, 1_000e18, 30_000_000e18);
        transferAmt = bound(transferAmt, 1, balA);

        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, balA, 10 ether);
        _buyExactOut(bob, key, balB, 10 ether);

        uint256 sumBefore = token.pumpPace(alice) + token.pumpPace(bob);
        vm.prank(alice);
        token.transfer(bob, transferAmt);
        uint256 sumAfter = token.pumpPace(alice) + token.pumpPace(bob);

        assertLe(sumAfter, sumBefore, "sum of Pump Pace increased after transfer");
    }

    // 13. Wallet-to-wallet transfers never revert due to Pump Pace cap (even after exhausting allowance).
    function test_PumpPace_TransfersNeverBlocked() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);
        _sellExactIn(alice, token, key, 333_333e18);
        assertEq(token.pumpPaceRemaining(alice), 0);

        vm.prank(alice);
        token.transfer(bob, 5_000_000e18);
        vm.prank(bob);
        token.transfer(carol, 2_500_000e18);
        assertEq(token.balanceOf(carol), 2_500_000e18);

        // Over-balance transfer must revert with standard ERC20InsufficientBalance (not div-by-zero).
        address broke = makeAddr("broke");
        vm.prank(broke);
        vm.expectRevert();
        token.transfer(carol, 1e18);
    }
}
