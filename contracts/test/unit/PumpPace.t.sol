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

    // 7. Rate shell CANNOT be rented (days-left merge prevents a 1-day-left shell from speeding up whale coins).
    function test_PumpPace_RateShellCannotBeRented() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // Shell buys 3M (pace = 100K/day, daysLeft = 30) and sells down to 100K over 29 days -> daysLeft = 1 day.
        address shell = makeAddr("rate_shell");
        _buyExactOut(shell, key, 3_000_000e18, 1 ether);
        assertEq(token.pumpPace(shell), 100_000e18);
        for (uint256 day = 1; day <= 29; day++) {
            _sellExactIn(shell, token, key, 100_000e18);
            skip(24 hours);
        }
        assertEq(token.balanceOf(shell), 100_000e18);
        assertEq(token.pumpPace(shell), 100_000e18);
        assertEq(token.pumpPaceDaysLeft(shell), 1);

        // Whale buys 20M (pace = 333,333/day, daysLeft = 60).
        address whale = makeAddr("whale");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);
        uint256 sumBefore = token.pumpPace(shell) + token.pumpPace(whale);

        // Whale transfers 100K (60-day coins) into the 1-day-left shell.
        vm.prank(whale);
        token.transfer(shell, 100_000e18);

        uint256 sumAfter = token.pumpPace(shell) + token.pumpPace(whale);
        assertLe(sumAfter, sumBefore, "sum of paces must never increase");

        // Shell is forced onto the whale's ~60-day pace (~3,333/day), NOT 100K/day!
        uint256 shellPaceAfter = token.pumpPace(shell);
        assertApproxEqAbs(shellPaceAfter, 3_333e18, 2e18);
        assertLt(shellPaceAfter, 4_000e18, "shell must not sell whale coins at 100K/day");

        // Trying to dump 100K via the shell reverts!
        _expectSellRevert(shell, token, key, 100_000e18);
    }

    // 8. Tiny-balance (101-token) shell also cannot rent its rate to whale coins.
    function test_PumpPace_TinyRateShellCannotBeRented() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        address shell = makeAddr("tiny_shell");
        _buyExactOut(shell, key, 3_000_000e18, 1 ether);
        for (uint256 day = 1; day <= 29; day++) {
            _sellExactIn(shell, token, key, 100_000e18);
            skip(24 hours);
        }
        // Leave 101 tokens (just above dust threshold)
        _sellExactIn(shell, token, key, 99_899e18);
        skip(24 hours);
        assertEq(token.balanceOf(shell), 101e18);
        assertEq(token.pumpPace(shell), 100_000e18);

        address whale = makeAddr("whale_tiny");
        _buyExactOut(whale, key, 20_000_000e18, 4 ether);
        vm.prank(whale);
        token.transfer(shell, 100_000e18);

        // Merged at 60 days: 100,101 / 60 ~= 1,668/day (NOT 100,000/day!)
        assertApproxEqAbs(token.pumpPace(shell), 1_668e18, 2e18);
        _expectSellRevert(shell, token, key, 10_000e18);
    }

    // 9. Documented trade-off: buying more when holder has < 30 daysLeft stretches their existing bag back to 30 days.
    function test_PumpPace_TradeOff_LatePositionAddStretchesTo30Days() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 3_000_000e18, 1 ether);
        for (uint256 day = 1; day <= 29; day++) {
            _sellExactIn(alice, token, key, 100_000e18);
            skip(24 hours);
        }
        // Alice has 100K left at 100K/day (1 day left)
        assertEq(token.pumpPace(alice), 100_000e18);

        // Alice buys 1M fresh tokens (daysLeft = 30) -> merged = 1.1M / 30 ~= 36,666/day
        _buyExactOut(alice, key, 1_000_000e18, 1 ether);
        assertApproxEqAbs(token.pumpPace(alice), uint256(1_100_000e18) / 30, 2);
        // ceil(1.1M / floor(1.1M / 30)) == 31 due to 20-wei floor remainder (clears via dust exit on Day 30).
        assertEq(token.pumpPaceDaysLeft(alice), 31);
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
