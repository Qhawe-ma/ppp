// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";

import {PPPTestBase, SmartContractWallet} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {PPPMath} from "../../src/libraries/PPPMath.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";
import {IPPPFactory} from "../../src/interfaces/IPPPFactory.sol";

contract PPPSecurityTest is PPPTestBase {
    function setUp() public {
        _setUpForkAndProtocol();
    }

    // Test #9: Wallet-hopping mid-window blocked (soldInWindow travels with Pump Pace -> B has 0 remaining today)
    function test_Bypass_WalletHoppingBlocked() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether); // > 50M tokens

        uint256 pace = token.pumpPace(alice);
        _sellExactIn(alice, token, key, pace);

        // Alice transfers 10M to fresh Bob mid-window: Bob inherits both pace and soldInWindow (0 remaining!)
        vm.prank(alice);
        token.transfer(bob, 10_000_000e18);
        assertEq(token.pumpPaceRemaining(bob), 0, "fresh wallet must inherit exhausted window");

        // Bob tries to sell immediately -> reverts
        vm.startPrank(bob);
        token.approve(address(directRouter), 1e18);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(1e18), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            bob,
            bob
        );
        vm.stopPrank();

        // After 24h window resets, Bob can sell up to his inherited Pump Pace (no 48h lock!)
        vm.warp(block.timestamp + 24 hours);
        uint256 bobPace = token.pumpPace(bob);
        assertGt(bobPace, 0);
        _sellExactIn(bob, token, key, bobPace);
    }

    // Test #10: Attacker sending small tokens to Whale does not block or shrink Whale's 30-day sell pace
    function test_NoDustGriefingSurface() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bobBought = _buyExactIn(bob, key, 0.25 ether); // Innocent whale Bob (> 50M)
        _buyExactIn(alice, key, 0.01 ether); // Attacker Alice

        uint256 bobPaceBefore = token.pumpPace(bob);
        assertEq(bobPaceBefore, bobBought / token.PACE_DAYS());

        // Attacker sends 1 token and 500 tokens to Bob
        vm.startPrank(alice);
        token.transfer(bob, 1e18);
        token.transfer(bob, 500e18);
        vm.stopPrank();

        // Bob keeps his ~30-day pace and sells cleanly
        assertGe(token.pumpPace(bob), bobPaceBefore);
        uint256 ethOut = _sellExactIn(bob, token, key, bobPaceBefore);
        assertGt(ethOut, 0);
    }

    // Test #11: Borrow-to-inflate blocked (Small Wallet C gets 4M from whale -> weighted merge preserves 30-day DCA, cannot dump)
    function test_Bypass_BorrowToInflateBlocked() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether); // Whale lender (> 50M, 30-day pace)
        uint256 carolBuy = _buyExactIn(carol, key, 0.00015 ether); // ~50k tokens
        uint256 carolPaceBefore = token.pumpPace(carol);
        assertLt(carolPaceBefore, 10_000e18);

        // Alice lends 4M tokens to Carol via wallet-to-wallet transfer
        uint256 alicePaceBefore = token.pumpPace(alice);
        vm.prank(alice);
        token.transfer(carol, 4_000_000e18);

        // Sum of paces never increases; Carol gets (carolBuy + 4M) / 30 (~135K/day), nowhere near dumping 4M.
        uint256 carolPaceAfter = token.pumpPace(carol);
        assertLe(token.pumpPace(alice) + carolPaceAfter, alicePaceBefore + carolPaceBefore);
        assertApproxEqAbs(carolPaceAfter, (carolBuy + 4_000_000e18) / token.PACE_DAYS(), 10);

        // Carol tries to sell carolPaceAfter + 1 -> reverts
        vm.startPrank(carol);
        token.approve(address(directRouter), carolPaceAfter + 1);
        vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(carolPaceAfter + 1), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            carol,
            carol
        );
        vm.stopPrank();

        // Carol can sell immediately at her merged Pump Pace (no 48h lock)
        _sellExactIn(carol, token, key, carolPaceAfter);
    }

    // Test #13: Smart-contract wallet (Gnosis Safe / ERC-4337) holding across txs hits exact same min(10%, 200k) cap
    function test_Bypass_SmartContractWalletDumpBlocked() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        SmartContractWallet safe = new SmartContractWallet();
        vm.deal(address(safe), 10 ether);

        // Safe buys > 10M tokens
        safe.buy(directRouter, key, 0.1 ether);
        assertGt(token.balanceOf(address(safe)), 10_000_000e18);

        uint256 safePace = token.pumpPace(address(safe));
        assertEq(safePace, token.balanceOf(address(safe)) / token.PACE_DAYS());

        // Next tx/block: Safe tries to dump safePace + 1 -> reverts
        vm.roll(block.number + 1);
        safe.approveToken(address(token), address(directRouter), type(uint256).max);
        vm.expectRevert();
        safe.sell(directRouter, key, safePace + 1);

        // Selling exact bag/30 pace succeeds
        safe.sell(directRouter, key, safePace);
    }

    // Test #14: Selling into an unauthorized shadow Uniswap v4 pool on PoolManager is STILL capped
    function test_Bypass_ShadowV4PoolSellCapped() public {
        (PPPToken token, PoolKey memory officialKey,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, officialKey, 0.25 ether); // > 50M tokens

        // Attacker creates a hookless shadow v4 pool on PoolManager
        PoolKey memory shadowKey = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(token)),
            fee: 3000,
            tickSpacing: 60,
            hooks: IHooks(address(0))
        });
        // Initialize shadow pool near the real token price (~344M tokens/ETH) with enough ETH to absorb > 500k tokens
        (int24 shadowTick, uint160 shadowSqrt) = PPPMath.computeStartPrice(factory.getEthPriceUsd8());
        POOL_MANAGER.initialize(shadowKey, shadowSqrt);

        vm.deal(address(liqHelper), 50 ether);
        liqHelper.addLiquidity{value: 50 ether}(
            shadowKey,
            ModifyLiquidityParams({
                tickLower: shadowTick + 60,
                tickUpper: shadowTick + 60_000,
                liquidityDelta: 1e23,
                salt: bytes32(0)
            })
        );

        uint256 alicePace = token.pumpPace(alice);
        assertEq(alicePace, token.balanceOf(alice) / token.PACE_DAYS());

        // Alice tries to sell alicePace + 1 into the shadow v4 pool -> STILL hits to == PoolManager -> REVERTS!
        vm.startPrank(alice);
        token.approve(address(directRouter), alicePace + 1);
        vm.expectRevert();
        directRouter.swap(
            shadowKey,
            SwapParams({zeroForOne: false, amountSpecified: -int256(alicePace + 1), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            alice,
            alice
        );
        vm.stopPrank();
    }

    // Test #15: Non-factory call to beforeAddLiquidity reverts (single-sided LP dump blocked)
    function test_Bypass_SingleSidedLPDumpBlocked() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.1 ether);

        vm.prank(alice);
        token.transfer(address(liqHelper), 1_000_000e18);
        vm.deal(address(liqHelper), 2 ether);

        vm.expectRevert();
        liqHelper.addLiquidity{value: 1 ether}(
            key,
            ModifyLiquidityParams({tickLower: PPPMath.MIN_TICK_ALIGNED, tickUpper: 0, liquidityDelta: 1e15, salt: bytes32(uint256(1))})
        );
    }

    // Test #16: Any call to beforeRemoveLiquidity ALWAYS reverts (permanent LP lock)
    function test_Bypass_LiquidityRugBlocked() public {
        (, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        vm.expectRevert();
        liqHelper.removeLiquidity(
            key,
            ModifyLiquidityParams({tickLower: PPPMath.MIN_TICK_ALIGNED, tickUpper: 0, liquidityDelta: -1e10, salt: bytes32(0)})
        );
    }

    // Test #17: All CreatorTaxModes (0%, 3% Creator, 3% Holders Burn) + 4-way exactIn/exactOut x buy/sell fuzz + 301 bps revert
    function test_CreatorTaxModesAndHoldersBurnFuzzBothDirections(uint96 rawEthBuy) public {
        uint256 ethBuy = bound(uint256(rawEthBuy), 0.005 ether, 0.5 ether);

        // 1. 301 bps must revert (max creator tax is 3% = 300 bps)
        uint256 launchFee = factory.getLaunchFeeWei();
        vm.prank(creator);
        vm.expectRevert();
        factory.launchToken{value: launchFee}(
            IPPPFactory.LaunchParams({
                name: "BadTax",
                symbol: "BAD",
                metadataURI: "",
                creatorTaxBps: 301,
                taxMode: IPPPHook.CreatorTaxMode.CREATOR
            })
        );

        // 2. Mode CREATOR (3% = 300 bps): verify 1% PPP fee (50/30/20 split) + 3% creator claimable in PPPFeeVault
        {
            (PPPToken tokC, PoolKey memory keyC,) = _launch(300, IPPPHook.CreatorTaxMode.CREATOR);
            uint256 tBefore = feeVault.treasuryBalance();
            uint256 bBefore = feeVault.pppBuyBurnPot();
            uint256 pBefore = feeVault.dailyPumpPot();
            uint256 cBefore = feeVault.creatorBalances(creator);

            _buyExactIn(alice, keyC, ethBuy);
            uint256 tDiff = feeVault.treasuryBalance() - tBefore;
            uint256 bDiff = feeVault.pppBuyBurnPot() - bBefore;
            uint256 pDiff = feeVault.dailyPumpPot() - pBefore;
            uint256 cDiff = feeVault.creatorBalances(creator) - cBefore;
            assertApproxEqAbs(tDiff + bDiff + pDiff, (ethBuy * 100) / 10_000, 2, "1% PPP fee total");
            assertApproxEqAbs(tDiff, ((ethBuy * 100) / 10_000) * 5000 / 10_000, 2, "50% treasury");
            assertApproxEqAbs(bDiff, ((ethBuy * 100) / 10_000) * 3000 / 10_000, 2, "30% burn pot");
            assertApproxEqAbs(pDiff, ((ethBuy * 100) / 10_000) * 2000 / 10_000, 2, "20% daily pump pot");
            assertApproxEqAbs(cDiff, (ethBuy * 300) / 10_000, 2, "3% creator fee");

            // Creator pulls fees
            uint256 creatorEthBefore = creator.balance;
            vm.prank(creator);
            feeVault.claimCreatorFees();
            assertEq(creator.balance - creatorEthBefore, cBefore + cDiff);
            assertEq(feeVault.creatorBalances(creator), 0);
            assertGt(tokC.balanceOf(alice), 0);
        }

        // 3. Mode HOLDERS_BURN (3% = 300 bps): test ALL 4 Uniswap v4 swap combinations!
        {
            (PPPToken tokH, PoolKey memory keyH,) = _launch(300, IPPPHook.CreatorTaxMode.HOLDERS_BURN);
            uint256 dead0 = tokH.balanceOf(DEAD);

            // (a) Buy ExactIn
            uint256 bought1 = _buyExactIn(alice, keyH, ethBuy);
            uint256 dead1 = tokH.balanceOf(DEAD);
            assertGt(bought1, 0);
            assertGt(dead1, dead0, "Buy ExactIn must burn tokens");

            // (b) Buy ExactOut (exact 100,000 tokens out)
            uint256 exactTokOut = 100_000e18;
            vm.prank(bob);
            directRouter.swap{value: 1 ether}(
                keyH,
                SwapParams({
                    zeroForOne: true,
                    amountSpecified: int256(exactTokOut),
                    sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
                }),
                bob,
                bob
            );
            uint256 dead2 = tokH.balanceOf(DEAD);
            assertEq(tokH.balanceOf(bob), exactTokOut, "Buy ExactOut user receives exact tokens");
            assertGt(dead2, dead1, "Buy ExactOut must burn tokens");

            // (c) Sell ExactIn (sell 1,000 tokens from alice, well under cap)
            uint256 sellIn = 1_000e18;
            _sellExactIn(alice, tokH, keyH, sellIn);
            uint256 dead3 = tokH.balanceOf(DEAD);
            assertEq(dead3 - dead2, (sellIn * 300) / 10_000, "Sell ExactIn burns exact 3%");

            // (d) Sell ExactOut (exact small ETH out from bob, under bob's 10% = 10,000 token cap)
            uint256 exactEthOut = 1e12; // tiny ETH amount requiring << 5,000 tokens
            uint256 bobEthBefore = bob.balance;
            vm.startPrank(bob);
            tokH.approve(address(directRouter), 5_000e18);
            directRouter.swap(
                keyH,
                SwapParams({
                    zeroForOne: false,
                    amountSpecified: int256(exactEthOut),
                    sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
                }),
                bob,
                bob
            );
            vm.stopPrank();
            uint256 dead4 = tokH.balanceOf(DEAD);
            assertEq(bob.balance - bobEthBefore, exactEthOut, "Sell ExactOut user receives exact ETH");
            assertGt(dead4, dead3, "Sell ExactOut must burn tokens");
        }
    }

    // Test #18: Flash take() + settle() edge cases (fuzz)
    function test_FlashTakeAndSettleEdgeCases(uint96 rawAmt) public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.1 ether);

        uint256 flashAmt = bound(uint256(rawAmt), 1, 50_000_000e18);

        // No dust exemption: the helper takes flashAmt (a pool buy, pace = flashAmt / 30, min 1 wei) and settles
        // by selling all of it back. That only succeeds when flashAmt fits within that pace.
        uint256 pace = flashAmt / 30;
        if (pace == 0) pace = 1;
        if (flashAmt <= pace) {
            liqHelper.flashTakeAndSettle(Currency.wrap(address(token)), flashAmt);
            assertEq(token.balanceOf(address(liqHelper)), 0);
            assertEq(token.pumpPace(address(liqHelper)), 0);
        } else {
            vm.expectRevert();
            liqHelper.flashTakeAndSettle(Currency.wrap(address(token)), flashAmt);
        }
    }

    // -------------------------------------------------------------------------
    // Intermediate-Router Pass-Through & Multicall Security Tests (Phase 1 Finding)
    // -------------------------------------------------------------------------

    function test_IntermediateRouter_SellPassThrough_EnforcesOriginatorCap() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether); // ~100k tokens
        uint256 cap = bought / token.PACE_DAYS();

        // Selling > cap via intermediate router (User -> Router -> PoolManager) reverts
        vm.startPrank(alice);
        token.approve(address(interRouter), type(uint256).max);
        vm.expectRevert();
        interRouter.sellViaRouter(key, cap + 1, alice, alice);
        vm.stopPrank();

        // Selling exact cap via intermediate router succeeds and charges Alice's window!
        uint256 ethOut = interRouter.sellViaRouter(key, cap, alice, alice);
        assertGt(ethOut, 0);
        assertEq(token.balanceOf(address(interRouter)), 0);
        assertEq(token.pumpPace(address(interRouter)), 0);

        // Alice now has 0 remaining today (cannot also sell directly)
        (,, uint256 sold, uint256 rem,,) = token.getDailySellStatus(alice);
        assertEq(sold, cap);
        assertEq(rem, 0);
    }

    function test_IntermediateRouter_BuyPassThrough_ImmediatelyEligible() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // Buy via intermediate router (PoolManager -> Router -> Alice)
        vm.prank(alice);
        uint256 bought = interRouter.buyViaRouter{value: 0.0003 ether}(key, 0.0003 ether, alice);
        assertGt(bought, 0);
        assertEq(token.balanceOf(alice), bought);
        uint256 expectedPace = bought / token.PACE_DAYS();
        assertEq(token.pumpPace(alice), expectedPace, "aggregator buy must credit Pump Pace to recipient");
        assertEq(token.pumpPace(address(interRouter)), 0, "aggregator router must hold 0 Pump Pace");

        // Alice can immediately sell her full 1/30 Pump Pace in the next block
        vm.roll(block.number + 1);
        uint256 ethOut = _sellExactIn(alice, token, key, expectedPace);
        assertGt(ethOut, 0);
    }

    function test_IntermediateRouter_SequentialMulticallClearsTransientState() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 aliceBought = _buyExactIn(alice, key, 0.0003 ether);
        uint256 bobBought = _buyExactIn(bob, key, 0.0003 ether);

        vm.prank(alice);
        token.approve(address(interRouter), type(uint256).max);
        vm.prank(bob);
        token.approve(address(interRouter), type(uint256).max);

        // Both Alice and Bob sell sequentially through the SAME router in ONE transaction!
        interRouter.sequentialMulticallSell(
            key, alice, aliceBought / token.PACE_DAYS(), bob, bobBought / token.PACE_DAYS()
        );

        (,,, uint256 aliceRem,,) = token.getDailySellStatus(alice);
        (,,, uint256 bobRem,,) = token.getDailySellStatus(bob);
        assertEq(aliceRem, 0);
        assertEq(bobRem, 0);
    }

    function test_IntermediateRouter_MixedOriginatorReverts() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.01 ether);
        _buyExactIn(bob, key, 0.01 ether);

        vm.prank(alice);
        token.approve(address(interRouter), type(uint256).max);
        vm.prank(bob);
        token.approve(address(interRouter), type(uint256).max);

        // Interleaved User1 -> Router, User2 -> Router, then Router -> PoolManager MUST REVERT
        vm.expectRevert(PPPToken.MixedRouterOriginator.selector);
        interRouter.mixedOriginatorSell(key, alice, 1_000e18, bob, 1_000e18);
    }

    function test_IntermediateRouter_TransferredTokensEnforceInheritedPace() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.1 ether);

        // Alice transfers 1,000 tokens to fresh Bob (inherits proportional Pump Pace, << 1,000)
        vm.prank(alice);
        token.transfer(bob, 1_000e18);
        uint256 bobPace = token.pumpPace(bob);
        assertLt(bobPace, 1_000e18);

        // Bob tries to sell all 1,000 tokens via intermediate router -> MUST REVERT!
        vm.startPrank(bob);
        token.approve(address(interRouter), 1_000e18);
        vm.expectRevert();
        interRouter.sellViaRouter(key, 1_000e18, bob, bob);
        vm.stopPrank();
        assertEq(token.pumpPace(address(interRouter)), 0);
    }
}
