// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {StateLibrary} from "@uniswap/v4-core/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";

import {PPPTestBase, RevertingCreator} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {PPPMath} from "../../src/libraries/PPPMath.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";
import {IPPPFactory} from "../../src/interfaces/IPPPFactory.sol";

contract PPPUnitTest is PPPTestBase {
    using StateLibrary for IPoolManager;

    function setUp() public {
        _setUpForkAndProtocol();
    }

    // Test #2: Single-sided LP tick direction, 0 ETH required, 1B supply, tick moves DOWN on buy
    function test_InitialSingleSidedLP_TickDirectionAndAmounts() public {
        uint256 pmEthBefore = address(POOL_MANAGER).balance;
        uint256 treasuryBefore = treasury.balance;
        uint256 fee = factory.getLaunchFeeWei();
        uint256 ethPrice8 = factory.getEthPriceUsd8();

        // Sanity-check live Chainlink ETH/USD price ($100 .. $1,000,000) and ~$3 launch fee
        assertGt(ethPrice8, 100e8);
        assertLt(ethPrice8, 1_000_000e8);
        uint256 feeUsd8 = (fee * ethPrice8) / 1e18;
        assertApproxEqAbs(feeUsd8, 3e8, 100); // within $0.000001

        (PPPToken token, PoolKey memory key, PoolId poolId) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        assertEq(address(POOL_MANAGER).balance, pmEthBefore, "LP add must require 0 ETH");
        assertEq(treasury.balance - treasuryBefore, fee, "treasury must receive $3 launch fee");
        assertEq(token.balanceOf(address(factory)), 0, "factory must hold 0 tokens");
        assertApproxEqRel(token.balanceOf(address(POOL_MANAGER)), PPPMath.TOTAL_SUPPLY, 1e10, "PM holds ~1B tokens");

        (uint160 sqrtPriceBefore, int24 tickBefore,,) = POOL_MANAGER.getSlot0(poolId);
        (int24 expectedTick,) = PPPMath.computeStartPrice(ethPrice8);
        assertEq(tickBefore, expectedTick, "startTick mismatch");
        assertGt(sqrtPriceBefore, 0);

        // ETH buy must move tick DOWN
        uint256 bought = _buyExactIn(alice, key, 0.1 ether);
        assertGt(bought, 0);
        (, int24 tickAfter,,) = POOL_MANAGER.getSlot0(poolId);
        assertLt(tickAfter, tickBefore, "ETH buy must push tick DOWN");
    }

    // Test #3: Normal buy and multiple partial sells within 24h totaling windowCap; +1 wei reverts
    function test_NormalBuyAndPartialSellsWithin24h() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // Buy a modest bag (~100k tokens so 10% < 200k hard cap)
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether);
        assertGt(bought, 10_000e18);
        assertLt(bought, 4_000_000e18);

        uint256 cap = (bought * 1000) / 10_000;
        uint256 part1 = cap / 3;
        uint256 part2 = cap / 3;
        uint256 part3 = cap - part1 - part2;

        _sellExactIn(alice, token, key, part1);
        _sellExactIn(alice, token, key, part2);
        _sellExactIn(alice, token, key, part3);

        // +1 wei must revert
        vm.startPrank(alice);
        token.approve(address(directRouter), 1);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            alice,
            alice
        );
        vm.stopPrank();
    }

    // Test #4: Hard cap 200,000 tokens/day enforcement for whale holding > 4M tokens
    function test_HardCap200kEnforcement() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // Buy > 50M tokens
        uint256 bought = _buyExactIn(alice, key, 0.25 ether);
        assertGt(bought, 50_000_000e18, "whale should hold > 50M tokens");

        // Selling 200,001 tokens reverts
        vm.startPrank(alice);
        token.approve(address(directRouter), 200_001e18);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(200_001e18), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            alice,
            alice
        );
        vm.stopPrank();

        // Selling exactly 200,000 tokens succeeds
        uint256 ethOut = _sellExactIn(alice, token, key, 200_000e18);
        assertGt(ethOut, 0);
    }

    // Test #5: Mid-window buy does NOT inflate snapshotted windowCap
    function test_MidWindowBuyDoesNotInflateWindowCap() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        uint256 initialBuy = _buyExactIn(alice, key, 0.0003 ether); // ~100k tokens
        uint256 expectedCap = (initialBuy * 1000) / 10_000;

        // First partial sell snapshots windowCap
        _sellExactIn(alice, token, key, 1e18);

        // Buy 10M more tokens mid-window
        _buyExactIn(alice, key, 0.05 ether);
        assertGt(token.balanceOf(alice), 10_000_000e18);

        // Trying to sell more than original snapshotted cap reverts
        uint256 rem = expectedCap - 1e18;
        vm.startPrank(alice);
        token.approve(address(directRouter), rem + 1);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(rem + 1), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            alice,
            alice
        );
        vm.stopPrank();

        // Selling exact remaining cap succeeds
        _sellExactIn(alice, token, key, rem);
    }

    // Test #6: Window reset after 24h + 1s and ZERO rollover / stacking after 10 days
    function test_WindowResetAndNoRollover() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether); // > 50M tokens

        _sellExactIn(alice, token, key, 200_000e18);

        // Still blocked at 24h - 1s
        vm.warp(block.timestamp + 86_399);
        vm.startPrank(alice);
        token.approve(address(directRouter), 1e18);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(1e18), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            alice,
            alice
        );
        vm.stopPrank();

        // Skip 10 days -> cap is still 200,000, NOT 2,000,000
        vm.warp(block.timestamp + 10 days);
        vm.startPrank(alice);
        token.approve(address(directRouter), 200_001e18);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(200_001e18), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            alice,
            alice
        );
        vm.stopPrank();

        _sellExactIn(alice, token, key, 200_000e18);
    }

    // Test #7: Dust exit (<= 100 tokens total balance sells 100%; > 100 capped at 10%; transferred-in 100 blocked for 48h)
    function test_DustExit() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // Alice buys a small bag (<= 100 tokens) directly from the pool
        uint256 dustBuy = _buyExactIn(alice, key, 0.0000002 ether); // ~65 tokens
        assertGt(dustBuy, 0);
        assertLe(dustBuy, 100e18);

        // Alice sells 100% in one swap via dust exit
        _sellExactIn(alice, token, key, dustBuy);
        assertEq(token.balanceOf(alice), 0);

        // Bob buys > 100 tokens (~656 tokens) -> NOT eligible for dust exit, capped at 10%
        uint256 bobBuy = _buyExactIn(bob, key, 0.000002 ether);
        assertGt(bobBuy, 100e18);
        vm.startPrank(bob);
        token.approve(address(directRouter), bobBuy);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(bobBuy), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            bob,
            bob
        );
        vm.stopPrank();

        // Bob transfers 100 tokens to fresh Carol -> Carol CANNOT instant-sell via dust exit (48h lock!)
        vm.prank(bob);
        token.transfer(carol, 100e18);
        assertEq(token.eligibleBalance(carol), 0);

        vm.startPrank(carol);
        token.approve(address(directRouter), 100e18);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(100e18), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            carol,
            carol
        );
        vm.stopPrank();

        // Still locked at 24h and 47h
        vm.warp(block.timestamp + 47 hours);
        assertEq(token.eligibleBalance(carol), 0, "transferred-in dust still locked at 47h");

        // After 48h, Carol's 100 tokens unlock and she can dust-exit 100%
        vm.warp(block.timestamp + 1 hours);
        assertEq(token.eligibleBalance(carol), 100e18);
        _sellExactIn(carol, token, key, 100e18);
        assertEq(token.balanceOf(carol), 0);
    }

    // Test #8: Wallet-to-wallet transfers are ALWAYS open (before and after hitting daily sell cap)
    function test_WalletToWalletTransferAlwaysOpen() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether);

        vm.prank(alice);
        token.transfer(bob, 1_000_000e18);
        assertEq(token.balanceOf(bob), 1_000_000e18);

        // Alice hits her full 200k daily sell cap
        _sellExactIn(alice, token, key, 200_000e18);

        // Transfers still succeed immediately after hitting cap
        vm.prank(alice);
        token.transfer(carol, 5_000_000e18);
        assertEq(token.balanceOf(carol), 5_000_000e18);
    }

    // Test #12: Direct pool buy is immediately eligible in the next block
    function test_DirectPoolBuyImmediatelyEligible() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether); // ~100k tokens
        assertEq(token.eligibleBalance(alice), bought);
        assertEq(token.lockedTransferInBalance(alice), 0);

        vm.roll(block.number + 1);
        uint256 tenPct = (bought * 1000) / 10_000;
        uint256 ethOut = _sellExactIn(alice, token, key, tenPct);
        assertGt(ethOut, 0);
    }

    // Bonus Unit Test: Pull-based FeeVault & reverting creator contract never blocks swaps
    function test_FeeVaultPullClaimsAndRevertingCreatorNeverBlocksSwaps() public {
        RevertingCreator revCreator = new RevertingCreator();
        vm.deal(address(revCreator), 1 ether);
        uint256 fee = factory.getLaunchFeeWei();

        (address tokAddr,) = revCreator.launch{value: fee}(
            factory,
            IPPPFactory.LaunchParams({
                name: "RevCoin",
                symbol: "REV",
                metadataURI: "ipfs://rev",
                creatorTaxBps: 300, // 3% creator ETH tax
                taxMode: IPPPHook.CreatorTaxMode.CREATOR
            })
        );
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(tokAddr),
            fee: 0,
            tickSpacing: PPPMath.TICK_SPACING,
            hooks: IHooks(address(hook))
        });

        // Swap succeeds even though creator contract reverts on ETH push
        _buyExactIn(alice, key, 1 ether);
        // 1% PPP fee (0.01 ETH) splits 50% treasury / 30% $PPP buy-burn / 20% 24h daily pump
        assertEq(feeVault.treasuryBalance(), 0.005 ether);
        assertEq(feeVault.pppBuyBurnPot(), 0.003 ether);
        assertEq(feeVault.dailyPumpPot(), 0.002 ether);
        assertEq(feeVault.creatorBalances(address(revCreator)), 0.03 ether); // 3% creator tax

        // Treasury can only withdraw its 50% share, never creator's 3%, $PPP burn pot, or daily pump pot
        uint256 tBefore = treasury.balance;
        vm.prank(treasury);
        feeVault.withdrawTreasuryFees();
        assertEq(treasury.balance - tBefore, 0.005 ether);
        assertEq(feeVault.pppBuyBurnPot(), 0.003 ether);
        assertEq(feeVault.dailyPumpPot(), 0.002 ether);
        assertEq(feeVault.creatorBalances(address(revCreator)), 0.03 ether);
    }

    // Bonus Unit Test: Frontend Live Daily Sell Gauge view helper
    function test_GetDailySellStatusGauge() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether); // ~100k tokens
        uint256 cap = (bought * 1000) / 10_000;

        (
            uint256 tot,
            uint256 elig,
            uint256 locked,
            uint256 wCap,
            uint256 sold,
            uint256 rem,
            uint256 resetAt,
            bool dust
        ) = token.getDailySellStatus(alice);

        assertEq(tot, bought);
        assertEq(elig, bought);
        assertEq(locked, 0);
        assertEq(wCap, cap);
        assertEq(sold, 0);
        assertEq(rem, cap);
        assertEq(resetAt, 0);
        assertFalse(dust);

        _sellExactIn(alice, token, key, cap / 2);
        (,,, wCap, sold, rem, resetAt,) = token.getDailySellStatus(alice);
        assertEq(wCap, cap);
        assertEq(sold, cap / 2);
        assertEq(rem, cap - cap / 2);
        assertEq(resetAt, block.timestamp + 86_400);
    }

    // Bonus Unit Test: Launch fee refund & excess ETH handling
    function test_FactoryRefundsExcessEth() public {
        uint256 fee = factory.getLaunchFeeWei();
        uint256 creatorBefore = creator.balance;
        vm.prank(creator);
        factory.launchToken{value: fee + 0.5 ether}(
            IPPPFactory.LaunchParams({
                name: "RefundCoin",
                symbol: "RFC",
                metadataURI: "ipfs://rfc",
                creatorTaxBps: 0,
                taxMode: IPPPHook.CreatorTaxMode.NONE
            })
        );
        assertEq(creatorBefore - creator.balance, fee, "excess ETH must be refunded");
        assertEq(factory.launchedTokensCount(), 1);
    }
}
