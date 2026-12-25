// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/libraries/StateLibrary.sol";

import {PPPTestBase} from "../helpers/PPPTestBase.sol";
import {IPPPFactory} from "../../src/interfaces/IPPPFactory.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";
import {PPPFactory} from "../../src/PPPFactory.sol";
import {PPPFeeVault} from "../../src/PPPFeeVault.sol";
import {PPPToken} from "../../src/PPPToken.sol";

contract PPPV2UpgradesTest is PPPTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    function setUp() public {
        _setUpForkAndProtocol();
    }

    function _assertVaultAccountingExact() internal view {
        uint256 sum = feeVault.treasuryBalance() + feeVault.pppBuyBurnPot() + feeVault.dailyPumpPot()
            + feeVault.totalCreatorPending();
        assertEq(sum, address(feeVault).balance, "vault balance accounting mismatch");
    }

    // =========================================================================
    // Upgrade 1: Optional Atomic Dev Buy
    // =========================================================================

    function test_AtomicDevBuy_BuysTenPercent_RefundsExcess_EnforcesDailySellCap() public {
        uint256 launchFee = factory.getLaunchFeeWei();
        // At $4,500 starting FDV, buying ~10% of 1B supply (~100M tokens) costs roughly $500 in ETH (~0.35 ETH).
        uint256 ethPrice8 = factory.getEthPriceUsd8();
        uint256 devBuyEth = (500e8 * 1e18) / ethPrice8; // ~$500 worth of ETH
        uint256 excessEth = 0.25 ether;

        uint256 creatorEthBefore = creator.balance;
        uint256 treasuryEthBefore = treasury.balance;

        vm.prank(creator);
        (address tokAddr, PoolId pid, uint256 devTokensOut) = factory.launchToken{
            value: launchFee + devBuyEth + excessEth
        }(
            IPPPFactory.LaunchParams({
                name: "DevBuyCoin",
                symbol: "DBC",
                metadataURI: "ipfs://dbc",
                creatorTaxBps: 0,
                taxMode: IPPPHook.CreatorTaxMode.NONE
            }),
            devBuyEth,
            1 // minDevTokensOut
        );

        PPPToken token = PPPToken(tokAddr);
        PoolKey memory key = factory.getPoolKey(tokAddr);
        assertEq(PoolId.unwrap(pid), PoolId.unwrap(key.toId()));
        assertTrue(factory.isLaunchedToken(tokAddr));

        // 1. Zero free tokens: factory holds 0 tokens, creator paid exact launchFee + devBuyEth, excess refunded.
        assertEq(token.balanceOf(address(factory)), 0, "factory must hold 0 tokens");
        assertEq(treasury.balance - treasuryEthBefore, launchFee, "treasury receives $3 launch fee");
        assertEq(creatorEthBefore - creator.balance, launchFee + devBuyEth, "excess ETH must be refunded");

        // 2. Creator bought ~10% of supply (~90M-120M tokens depending on curve & 1% fee)
        assertEq(token.balanceOf(creator), devTokensOut);
        assertGt(devTokensOut, 70_000_000e18, "dev should hold substantial bag (~10%)");
        assertLt(devTokensOut, 200_000_000e18, "dev bag sanity upper bound");

        // 3. Dev buy paid the normal 1% PPP protocol fee into PPPFeeVault (split 50/30/20)
        uint256 expectedProtocolFee = (devBuyEth * 100) / 10_000;
        assertEq(
            feeVault.treasuryBalance() + feeVault.pppBuyBurnPot() + feeVault.dailyPumpPot(),
            expectedProtocolFee,
            "dev buy must pay 1% PPP protocol fee"
        );
        _assertVaultAccountingExact();

        // 4. Creator tokens immediately receive Pump Pace = devTokensOut / 30 (no cap; 30-day DCA out).
        uint256 expectedPace = devTokensOut / token.PACE_DAYS();
        assertEq(token.pumpPace(creator), expectedPace, "dev tokens must get bag/30 Pump Pace");
        emit log_named_uint("devTokensOut", devTokensOut);
        emit log_named_uint("devDailyPace (1/30)", expectedPace);

        // 5. Creator has ZERO exemption from the rolling 24h Pump Pace (bag / 30).
        vm.startPrank(creator);
        token.approve(address(directRouter), type(uint256).max);
        vm.stopPrank();

        // Attempting to sell expectedPace + 1 token MUST revert with DailySellCapExceeded
        vm.prank(creator);
        vm.expectRevert(
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, creator, expectedPace + 1, expectedPace)
        );
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(expectedPace + 1), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            creator,
            creator
        );

        // Selling exact expectedPace succeeds
        uint256 ethOut = _sellExactIn(creator, token, key, expectedPace);
        assertGt(ethOut, 0, "selling 1/30 should succeed");
        emit log_named_uint("devDay1EthOut", ethOut);

        // Selling even 1 token more in the same 24h window MUST revert
        vm.prank(creator);
        token.approve(address(directRouter), 1e18);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, creator, 1e18, 0));
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(1e18), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            creator,
            creator
        );

        // After 24h window resets, creator can sell another expectedPace
        vm.warp(block.timestamp + 24 hours);
        uint256 ethOutDay2 = _sellExactIn(creator, token, key, expectedPace);
        assertGt(ethOutDay2, 0, "day 2 sell should succeed");
    }

    function test_AtomicDevBuy_SlippageAndInsufficientEthRevert() public {
        uint256 launchFee = factory.getLaunchFeeWei();
        IPPPFactory.LaunchParams memory p = IPPPFactory.LaunchParams({
            name: "SlipCoin",
            symbol: "SLP",
            metadataURI: "ipfs://slp",
            creatorTaxBps: 0,
            taxMode: IPPPHook.CreatorTaxMode.NONE
        });

        // 1. Insufficient msg.value (< launchFee + devBuyEth) reverts
        vm.prank(creator);
        vm.expectRevert(
            abi.encodeWithSelector(PPPFactory.InsufficientLaunchFee.selector, launchFee + 0.05 ether, launchFee + 0.1 ether)
        );
        factory.launchToken{value: launchFee + 0.05 ether}(p, 0.1 ether, 0);

        // 2. Unreachable minDevTokensOut reverts with SlippageExceeded
        vm.prank(creator);
        vm.expectRevert();
        factory.launchToken{value: launchFee + 0.05 ether}(p, 0.05 ether, 900_000_000e18);

        // 3. devBuyEth == 0 with minDevTokensOut > 0 reverts
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(PPPFactory.SlippageExceeded.selector, 0, 1));
        factory.launchToken{value: launchFee}(p, 0, 1);
    }

    // =========================================================================
    // Upgrade 2: 50% / 30% / 20% Split Accounting & Trustlessness
    // =========================================================================

    function test_FeeSplit50_30_20_ExactWeiFuzz(uint96 rawBuyEth) public {
        uint256 buyEth = bound(uint256(rawBuyEth), 0.001 ether, 5 ether);
        (, PoolKey memory key,) = _launch(300, IPPPHook.CreatorTaxMode.CREATOR); // 3% creator + 1% PPP

        _buyExactIn(alice, key, buyEth);

        uint256 totalFee = (buyEth * 400) / 10_000;
        uint256 expectedCreator = (totalFee * 300) / 400;
        uint256 expectedProtocol = totalFee - expectedCreator;

        uint256 expectedBurn = (expectedProtocol * 3_000) / 10_000;
        uint256 expectedPump = (expectedProtocol * 2_000) / 10_000;
        uint256 expectedTreasury = expectedProtocol - expectedBurn - expectedPump;

        assertEq(feeVault.treasuryBalance(), expectedTreasury, "50% treasury exact");
        assertEq(feeVault.pppBuyBurnPot(), expectedBurn, "30% burn pot exact");
        assertEq(feeVault.dailyPumpPot(), expectedPump, "20% pump pot exact");
        assertEq(feeVault.creatorBalances(creator), expectedCreator, "creator fee exact");
        assertEq(feeVault.totalCreatorPending(), expectedCreator, "totalCreatorPending exact");
        _assertVaultAccountingExact();
    }

    function test_Trustlessness_TreasuryCannotTouchBurnOrPumpPots_AccessControl() public {
        (PPPToken coinA, PoolKey memory keyA,) = _launch(200, IPPPHook.CreatorTaxMode.CREATOR);
        _buyExactIn(alice, keyA, 1 ether);

        uint256 tBal = feeVault.treasuryBalance();
        uint256 bPot = feeVault.pppBuyBurnPot();
        uint256 pPot = feeVault.dailyPumpPot();
        assertGt(tBal, 0);
        assertGt(bPot, 0);
        assertGt(pPot, 0);

        // 1. Treasury CANNOT withdraw even 1 wei above treasuryBalance (cannot touch burn/pump/creator pots)
        vm.prank(treasury);
        vm.expectRevert(PPPFeeVault.InvalidAmount.selector);
        feeVault.withdrawTreasury(payable(treasury), tBal + 1);

        // 2. Partial withdrawTreasury works and leaves pots untouched
        uint256 half = tBal / 2;
        uint256 bobBefore = bob.balance;
        vm.prank(treasury);
        feeVault.withdrawTreasury(payable(bob), half);
        assertEq(bob.balance - bobBefore, half);
        assertEq(feeVault.treasuryBalance(), tBal - half);
        assertEq(feeVault.pppBuyBurnPot(), bPot);
        assertEq(feeVault.dailyPumpPot(), pPot);
        _assertVaultAccountingExact();

        // 3. Non-treasury cannot withdrawTreasury, withdrawTreasuryFees, setPppToken, or executeDailyPump
        vm.startPrank(alice);
        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.withdrawTreasury(payable(alice), 1);

        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.withdrawTreasuryFees();

        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.setPppToken(address(coinA));

        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.executeDailyPump(address(coinA), 0);
        vm.stopPrank();

        // 4. setPppToken rejects non-PPP token and is permanently one-time
        address fakeToken = makeAddr("fakeToken");
        vm.startPrank(treasury);
        vm.expectRevert(abi.encodeWithSelector(PPPFeeVault.NotLaunchedToken.selector, fakeToken));
        feeVault.setPppToken(fakeToken);

        feeVault.setPppToken(address(coinA));
        assertEq(feeVault.pppToken(), address(coinA));

        vm.expectRevert(PPPFeeVault.PppTokenAlreadySet.selector);
        feeVault.setPppToken(address(coinA));

        // 5. executeDailyPump rejects before 24h elapsed
        uint256 nextTs = feeVault.nextPumpTime();
        vm.expectRevert(abi.encodeWithSelector(PPPFeeVault.PumpTooEarly.selector, block.timestamp, nextTs));
        feeVault.executeDailyPump(address(coinA), 0);

        // 6. After 24h, executeDailyPump rejects non-PPP token
        vm.warp(nextTs);
        vm.expectRevert(abi.encodeWithSelector(PPPFeeVault.NotLaunchedToken.selector, fakeToken));
        feeVault.executeDailyPump(fakeToken, 0);
        vm.stopPrank();

        // 7. unlockCallback rejects direct calls from non-PoolManager
        vm.prank(alice);
        vm.expectRevert(PPPFeeVault.OnlyPoolManager.selector);
        feeVault.unlockCallback("");
    }

    // =========================================================================
    // Upgrade 2: 30% $PPP Buy & Burn Execution
    // =========================================================================

    function test_PppBuyAndBurn_TreasuryOnly_Manual_PumpsPrice_BurnsToDead_NoReentrancy() public {
        // Launch flagship $PPP token and two other coins
        (PPPToken pppTok, PoolKey memory pppKey,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        (, PoolKey memory coinBKey,) = _launch(200, IPPPHook.CreatorTaxMode.CREATOR);
        (, PoolKey memory coinCKey,) = _launch(200, IPPPHook.CreatorTaxMode.HOLDERS_BURN);

        // Before setPppToken, executePppBuyAndBurn reverts
        vm.prank(treasury);
        vm.expectRevert(PPPFeeVault.PppTokenNotSet.selector);
        feeVault.executePppBuyAndBurn(0);

        // Accumulate fees across all 3 coins before setting $PPP (30% safely accumulates)
        _buyExactIn(alice, pppKey, 0.5 ether);
        _buyExactIn(bob, coinBKey, 1.0 ether);
        _buyExactIn(carol, coinCKey, 0.5 ether);

        uint256 potBefore = feeVault.pppBuyBurnPot();
        uint256 pumpPotBefore = feeVault.dailyPumpPot();
        uint256 treasuryBefore = feeVault.treasuryBalance();
        assertGt(potBefore, 0);

        // Lock in $PPP token once
        vm.prank(treasury);
        feeVault.setPppToken(address(pppTok));

        (uint160 sqrtPriceBefore,,,) = POOL_MANAGER.getSlot0(pppKey.toId());
        uint256 deadBefore = pppTok.balanceOf(DEAD);

        // SECURITY: non-treasury callers cannot trigger the buyback & burn (blocks sandwich / price-manipulation timing)
        vm.startPrank(bob);
        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.executePppBuyAndBurn(0);
        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.executePppBuyAndBurn(1);
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.executePppBuyAndBurn(0);
        assertEq(feeVault.pppBuyBurnPot(), potBefore, "pot untouched by rejected callers");

        // Slippage check reverts when minTokensOut is unreachable (treasury caller)
        vm.prank(treasury);
        vm.expectRevert();
        feeVault.executePppBuyAndBurn(999_000_000e18);

        // Manual execution by treasury
        vm.prank(treasury);
        (uint256 ethSpent, uint256 tokensBurned) = feeVault.executePppBuyAndBurn(1);

        (uint160 sqrtPriceAfter,,,) = POOL_MANAGER.getSlot0(pppKey.toId());
        uint256 deadAfter = pppTok.balanceOf(DEAD);

        assertEq(ethSpent, potBefore, "full burn pot spent");
        assertGt(tokensBurned, 0, "tokens must be bought and burned");
        assertEq(deadAfter - deadBefore, tokensBurned, "bought $PPP must land in DEAD");
        assertEq(feeVault.pppBuyBurnPot(), 0, "burn pot emptied");
        assertEq(feeVault.totalPppEthBurned(), ethSpent);
        assertEq(feeVault.totalPppTokensBurned(), tokensBurned);

        // Price of token1 ($PPP) in terms of currency0 (ETH) went UP => token1/token0 (sqrtPriceX96) decreased!
        assertLt(sqrtPriceAfter, sqrtPriceBefore, "$PPP price in ETH must rise");

        // Zero recursive fee taken on buyback swap: treasuryBalance & dailyPumpPot unchanged!
        assertEq(feeVault.treasuryBalance(), treasuryBefore, "no recursive treasury fee");
        assertEq(feeVault.dailyPumpPot(), pumpPotBefore, "no recursive pump fee");
        _assertVaultAccountingExact();

        // Non-treasury caller still rejected even when pot is empty (access check runs first)
        vm.prank(bob);
        vm.expectRevert(PPPFeeVault.OnlyTreasury.selector);
        feeVault.executePppBuyAndBurn(0);

        // Treasury calling again with empty pot reverts
        vm.prank(treasury);
        vm.expectRevert(PPPFeeVault.EmptyPot.selector);
        feeVault.executePppBuyAndBurn(0);
    }

    // =========================================================================
    // Upgrade 2: 20% Hand-Picked 24-Hour Community Pump
    // =========================================================================

    function test_DailyCommunityPump_24hInterval_PumpsWinner_BurnsToDead_NoReentrancy() public {
        (, PoolKey memory coinAKey,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        (PPPToken coinB, PoolKey memory coinBKey,) = _launch(300, IPPPHook.CreatorTaxMode.CREATOR);

        // Trade on both coins to fill the 20% dailyPumpPot
        _buyExactIn(alice, coinAKey, 1.0 ether);
        _buyExactIn(bob, coinBKey, 1.0 ether);

        uint256 pumpPotBefore = feeVault.dailyPumpPot();
        uint256 burnPotBefore = feeVault.pppBuyBurnPot();
        uint256 treasuryBefore = feeVault.treasuryBalance();
        uint256 creatorBefore = feeVault.creatorBalances(creator);
        assertEq(pumpPotBefore, 0.004 ether, "20% of 0.02 ETH total 1% protocol fees");

        // Warp 24 hours to nextPumpTime
        uint256 pumpTs = feeVault.nextPumpTime();
        vm.warp(pumpTs);

        (uint160 sqrtPriceBefore,,,) = POOL_MANAGER.getSlot0(coinBKey.toId());
        uint256 deadBefore = coinB.balanceOf(DEAD);

        // Curator (treasury) hand-picks coinB as the 24h winner
        vm.prank(treasury);
        (uint256 ethSpent, uint256 tokensBurned) = feeVault.executeDailyPump(address(coinB), 1);

        (uint160 sqrtPriceAfter,,,) = POOL_MANAGER.getSlot0(coinBKey.toId());
        uint256 deadAfter = coinB.balanceOf(DEAD);

        assertEq(ethSpent, pumpPotBefore, "full daily pump pot spent");
        assertGt(tokensBurned, 0, "winning coin tokens bought & burned");
        assertEq(deadAfter - deadBefore, tokensBurned, "bought tokens must land in DEAD");
        assertEq(feeVault.dailyPumpPot(), 0, "daily pump pot emptied");
        assertEq(feeVault.lastPumpWinner(), address(coinB));
        assertEq(feeVault.lastPumpEth(), ethSpent);
        assertEq(feeVault.lastPumpTokensBurned(), tokensBurned);
        assertEq(feeVault.lastPumpTime(), pumpTs);
        assertEq(feeVault.nextPumpTime(), pumpTs + 24 hours);
        assertEq(feeVault.pumpCount(), 1);

        // Winning coin's price in ETH went UP (sqrtPriceX96 = sqrt(token1/token0) decreased)
        assertLt(sqrtPriceAfter, sqrtPriceBefore, "winning coin price in ETH must rise");

        // Zero recursive fee (neither protocol nor creator fee charged on FeeVault's pump swap)
        assertEq(feeVault.treasuryBalance(), treasuryBefore, "no recursive treasury fee");
        assertEq(feeVault.pppBuyBurnPot(), burnPotBefore, "no recursive burn fee");
        assertEq(feeVault.creatorBalances(creator), creatorBefore, "no recursive creator fee");
        _assertVaultAccountingExact();

        // Refill pot with another trade and verify immediate second pump reverts until next 24h!
        _buyExactIn(carol, coinAKey, 0.5 ether);
        assertGt(feeVault.dailyPumpPot(), 0);

        vm.prank(treasury);
        vm.expectRevert(
            abi.encodeWithSelector(PPPFeeVault.PumpTooEarly.selector, pumpTs, pumpTs + 24 hours)
        );
        feeVault.executeDailyPump(address(coinB), 0);

        // After another 24h, second pump succeeds
        vm.warp(pumpTs + 24 hours);
        vm.prank(treasury);
        (, uint256 burned2) = feeVault.executeDailyPump(address(coinB), 1);
        assertGt(burned2, 0);
        assertEq(feeVault.pumpCount(), 2);
        _assertVaultAccountingExact();
    }
}
