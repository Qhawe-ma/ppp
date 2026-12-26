// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {console2} from "forge-std/console2.sol";

import {PPPTestBase} from "./helpers/PPPTestBase.sol";
import {PPPToken} from "../src/PPPToken.sol";
import {IPPPHook} from "../src/interfaces/IPPPHook.sol";

/// @title PPPExitProofsTest
/// @notice Proof tests verifying the 3 user-requested PPP Exit (1/30 daily sell pace) properties
///         against the real Robinhood Chain Mainnet (4663) Uniswap v4 PoolManager fork.
contract PPPExitProofsTest is PPPTestBase {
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

    // =========================================================================
    // Proof 1: What can a wallet sell per day if it only received tokens by transfer?
    // =========================================================================

    function test_Proof1a_TransferOnlyReceiver_GetsProportionalPace_No48hLock() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        uint256 buyAmt = 10_000_000e18;
        uint256 sendAmt = 3_000_000e18; // 30%
        _buyExactOut(alice, key, buyAmt, 5 ether);

        uint256 alicePaceBefore = token.pumpPace(alice);
        assertEq(alicePaceBefore, buyAmt / 30, "alice initial pace = buyAmt / 30");

        vm.prank(alice);
        token.transfer(bob, sendAmt);

        uint256 expectedBobPace = (alicePaceBefore * sendAmt) / buyAmt;
        uint256 bobPace = token.pumpPace(bob);
        uint256 bobRem = token.pumpPaceRemaining(bob);
        uint256 alicePaceAfter = token.pumpPace(alice);

        console2.log("=== Proof 1a: Transfer-only receiver (30% of 10M buy) ===");
        console2.log("alicePaceBefore:", alicePaceBefore);
        console2.log("bobBalance:", token.balanceOf(bob));
        console2.log("bobPace:", bobPace);
        console2.log("bobRemainingToday:", bobRem);
        console2.log("alicePaceAfter:", alicePaceAfter);

        assertEq(bobPace, expectedBobPace, "bob receives exact proportional pace");
        assertEq(bobRem, expectedBobPace, "bob can sell immediately (no 48h lock)");
        assertEq(alicePaceAfter + bobPace, alicePaceBefore, "total pace conserved");

        // Bob sells his full daily slice immediately, and 1 wei over reverts.
        _sellExactIn(bob, token, key, bobRem);
        _expectSellRevert(bob, token, key, 1);

        // Mid-window transfer: Alice exhausts her daily sell quota first, then transfers 1M to Carol.
        uint256 aliceRem = token.pumpPaceRemaining(alice);
        _sellExactIn(alice, token, key, aliceRem);
        uint256 aliceBalMid = token.balanceOf(alice);
        uint256 aliceSoldMid = token.pumpPace(alice); // exhausted
        assertEq(token.pumpPaceRemaining(alice), 0, "alice exhausted today");

        uint256 sendToCarol = 1_000_000e18;
        vm.prank(alice);
        token.transfer(carol, sendToCarol);

        (, uint256 cPace, uint256 cSold, uint256 cRem,,) = token.getDailySellStatus(carol);
        uint256 expectedCSoldCeil = (aliceSoldMid * sendToCarol + aliceBalMid - 1) / aliceBalMid;
        console2.log("=== Proof 1a (mid-window): Transfer after sender sold today ===");
        console2.log("carolPace:", cPace);
        console2.log("carolSoldInherited:", cSold);
        console2.log("carolRemainingTodayBeforeReset:", cRem);

        assertEq(cSold, expectedCSoldCeil, "carol inherits proportional soldInWindow (rounded up)");
        assertEq(cRem, 0, "carol cannot bypass sender's exhausted 24h window");
        _expectSellRevert(carol, token, key, 1);

        skip(24 hours);
        uint256 cRemAfter = token.pumpPaceRemaining(carol);
        console2.log("carolRemainingAfter24h:", cRemAfter);
        assertEq(cRemAfter, cPace, "after 24h carol can sell her inherited pace");
        _sellExactIn(carol, token, key, cRemAfter);
    }

    function test_Proof1b_TransferFromZeroPaceHolder() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        // Seed ETH liquidity on the single-sided pool so sells actually invoke token transferFrom.
        _buyExactOut(alice, key, 1_000_000e18, 2 ether);

        // Create a holder with balance > 0 and pumpPace == 0 (e.g. exempt mint/transfer/state edge).
        address zeroHolder = makeAddr("zeroHolder");
        deal(address(token), zeroHolder, 10_050e18);
        assertEq(token.pumpPace(zeroHolder), 0, "zeroHolder starts with 0 pace");

        // Transfer > DUST_THRESHOLD (10_000e18) to bob.
        vm.prank(zeroHolder);
        token.transfer(bob, 10_000e18);

        // Transfer <= DUST_THRESHOLD (50e18) to carol.
        vm.prank(zeroHolder);
        token.transfer(carol, 50e18);

        console2.log("=== Proof 1b: Transfer from zero-pace holder ===");
        console2.log("bobBalance:", token.balanceOf(bob));
        console2.log("bobPace:", token.pumpPace(bob));
        console2.log("bobRemainingToday:", token.pumpPaceRemaining(bob));
        console2.log("carolBalance:", token.balanceOf(carol));
        console2.log("carolPace:", token.pumpPace(carol));
        console2.log("carolRemainingToday:", token.pumpPaceRemaining(carol));

        // Stuck-wallet fix: a receiver of >100 zero-pace tokens is treated as starting a fresh 30-day exit,
        // so it can sell 1/30 a day even before buying or receiving more, but not more than that.
        assertEq(token.pumpPace(bob), 0, "stored pace stays 0 until bob's first sell");
        uint256 bobFresh = uint256(10_000e18) / 30;
        assertEq(token.pumpPaceRemaining(bob), bobFresh, "stuck receiver can sell 1/30 of its balance today");
        _expectSellRevert(bob, token, key, bobFresh + 1);

        // Dust loophole fix: 50 tokens received by transfer are not the tail of carol's own exit,
        // so they sell at 1/30 a day instead of exiting in full.
        assertEq(token.pumpPace(carol), 0);
        assertEq(token.pumpPaceRemaining(carol), uint256(50e18) / 30, "transferred-in dust sells at 1/30 a day");
        _expectSellRevert(carol, token, key, 50e18);
        _sellExactIn(carol, token, key, uint256(50e18) / 30);
        assertEq(token.balanceOf(carol), 50e18 - uint256(50e18) / 30, "carol sold one day's slice of transferred dust");

        // Bob (10,000 zero-pace tokens) buys 10,000 fresh tokens from pool.
        // Zero-pace lock-up fix: his 10,000 zero-pace tokens count as a fresh 30-day bag (10,000 / 30),
        // merged with the buy's 10,000 / 30, so he is no longer stuck at 0.
        _buyExactOut(bob, key, 10_000e18, 1 ether);
        console2.log("bobBalanceAfterFreshBuy:", token.balanceOf(bob));
        console2.log("bobPaceAfterFreshBuy:", token.pumpPace(bob));
        assertEq(token.balanceOf(bob), 20_000e18);
        assertApproxEqAbs(token.pumpPace(bob), uint256(20_000e18) / 30, 1e6 wei, "zero-pace holder gets ~1/30 of merged balance after buying");
        assertGt(token.pumpPaceRemaining(bob), 0, "zero-pace holder can sell again after buying");
    }

    // =========================================================================
    // Proof 2: Buy, transfer out, buy again — can daily limit beat 1/30 of total held?
    // =========================================================================

    function test_Proof2_BuyTransferOutBuyAgain() public {
        uint256 lot = 10_000_000e18;

        // Control: single wallet buys 20M directly.
        {
            (PPPToken tokC, PoolKey memory keyC,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(carol, keyC, lot * 2, 10 ether);
            uint256 controlPace = tokC.pumpPace(carol);
            console2.log("=== Proof 2 Control: Single wallet buys 20M ===");
            console2.log("controlPace:", controlPace);
            assertEq(controlPace, (lot * 2) / 30);

            // 2a: Buy 10M, transfer ALL 10M to Bob, buy 10M again in Alice.
            (PPPToken tokA, PoolKey memory keyA,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(alice, keyA, lot, 5 ether);
            vm.prank(alice);
            tokA.transfer(bob, lot);
            _buyExactOut(alice, keyA, lot, 5 ether);

            uint256 sumBalA = tokA.balanceOf(alice) + tokA.balanceOf(bob);
            uint256 sumPaceA = tokA.pumpPace(alice) + tokA.pumpPace(bob);
            console2.log("=== Proof 2a: Buy 10M, transfer 10M out, buy 10M again ===");
            console2.log("sumBal:", sumBalA);
            console2.log("sumPace:", sumPaceA);
            console2.log("sumBalDiv30:", sumBalA / 30);
            assertEq(sumBalA, lot * 2);
            assertLe(sumPaceA, sumBalA / 30, "cannot beat 1/30 of held balance");
            assertEq(sumPaceA, controlPace, "exact match to single wallet buying 20M");
        }

        // 2b: Buy 10M, transfer 9,999,950 (leaving 50e18 dust), buy 10M again.
        {
            (PPPToken tokB, PoolKey memory keyB,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(alice, keyB, lot, 5 ether);
            vm.prank(alice);
            tokB.transfer(bob, lot - 50e18);
            _buyExactOut(alice, keyB, lot, 5 ether);

            uint256 sumBalB = tokB.balanceOf(alice) + tokB.balanceOf(bob);
            uint256 sumPaceB = tokB.pumpPace(alice) + tokB.pumpPace(bob);
            console2.log("=== Proof 2b: Buy 10M, transfer 9,999,950 out (leave 50 dust), buy 10M again ===");
            console2.log("alicePace:", tokB.pumpPace(alice));
            console2.log("bobPace:", tokB.pumpPace(bob));
            console2.log("sumPace:", sumPaceB);
            console2.log("sumBalDiv30:", sumBalB / 30);
            assertLe(sumPaceB, sumBalB / 30, "cannot beat 1/30 of held balance with dust remainder");
        }

        // 2c: Buy 10M, transfer 5M out, buy 10M again.
        {
            (PPPToken tokC2, PoolKey memory keyC2,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(alice, keyC2, lot, 5 ether);
            vm.prank(alice);
            tokC2.transfer(bob, lot / 2);
            _buyExactOut(alice, keyC2, lot, 5 ether);

            uint256 sumBalC2 = tokC2.balanceOf(alice) + tokC2.balanceOf(bob);
            uint256 sumPaceC2 = tokC2.pumpPace(alice) + tokC2.pumpPace(bob);
            console2.log("=== Proof 2c: Buy 10M, transfer 5M out, buy 10M again ===");
            console2.log("alicePace:", tokC2.pumpPace(alice));
            console2.log("bobPace:", tokC2.pumpPace(bob));
            console2.log("sumPace:", sumPaceC2);
            console2.log("sumBalDiv30:", sumBalC2 / 30);
            assertLe(sumPaceC2, sumBalC2 / 30, "cannot beat 1/30 of held balance with 50% transfer");
        }

        // 2d: Same-day sell + transfer out + buy again (mid-window).
        {
            uint256 smallLot = 3_000_000e18; // pace = 100_000e18
            (PPPToken tokD, PoolKey memory keyD,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(alice, keyD, smallLot, 2 ether);
            uint256 firstSell = tokD.pumpPaceRemaining(alice);
            _sellExactIn(alice, tokD, keyD, firstSell);
            uint256 aliceBalD = tokD.balanceOf(alice);
            vm.prank(alice);
            tokD.transfer(bob, aliceBalD);
            _buyExactOut(alice, keyD, smallLot, 2 ether);

            uint256 aliceRem = tokD.pumpPaceRemaining(alice);
            uint256 bobRem = tokD.pumpPaceRemaining(bob);
            uint256 totalSoldDay1 = firstSell + aliceRem + bobRem;
            uint256 sumBalD = tokD.balanceOf(alice) + tokD.balanceOf(bob);
            uint256 sumPaceD = tokD.pumpPace(alice) + tokD.pumpPace(bob);

            // Single-wallet comparison: Carol buys 3M, sells 100K, buys 3M into same wallet.
            (PPPToken tokCtrl, PoolKey memory keyCtrl,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(carol, keyCtrl, smallLot, 2 ether);
            uint256 ctrlFirstSell = tokCtrl.pumpPaceRemaining(carol);
            _sellExactIn(carol, tokCtrl, keyCtrl, ctrlFirstSell);
            _buyExactOut(carol, keyCtrl, smallLot, 2 ether);
            uint256 ctrlTotalDay1 = ctrlFirstSell + tokCtrl.pumpPaceRemaining(carol);

            console2.log("=== Proof 2d: Buy 3M, sell 100K on Day 1, transfer 2.9M out, buy 3M again ===");
            console2.log("splitTotalSoldDay1:", totalSoldDay1);
            console2.log("singleWalletTotalDay1:", ctrlTotalDay1);
            console2.log("totalBoughtDiv30:", (smallLot * 2) / 30);
            console2.log("splitSumPace:", sumPaceD);
            console2.log("heldBalDiv30:", sumBalD / 30);

            assertEq(totalSoldDay1, (smallLot * 2) / 30, "day-1 total sold equals (total bought)/30");
            assertEq(sumPaceD, (smallLot * 2) / 30, "split pace equals (total bought)/30, NOT more than initial purchase pace");
            assertGe(totalSoldDay1, ctrlTotalDay1, "single wallet is slightly lower due to 29d+30d harmonic merge");
        }

        // 2e: Aged bag (waited 15 days selling 100K/day), transfer out, buy 3M fresh.
        // Shows honest nuance: separating an already-aged 1.5M lot (15d left) from a fresh 3M lot (30d left)
        // preserves sum of paces (200K/day) vs single-wallet merged pace (180K/day) and vs current held/30 (150K/day).
        {
            uint256 smallLot = 3_000_000e18; // pace = 100_000e18
            (PPPToken tokE, PoolKey memory keyE,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            (PPPToken tokECtrl, PoolKey memory keyECtrl,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
            _buyExactOut(alice, keyE, smallLot, 2 ether);
            _buyExactOut(carol, keyECtrl, smallLot, 2 ether);
            for (uint256 d = 1; d <= 15; d++) {
                _sellExactIn(alice, tokE, keyE, tokE.pumpPaceRemaining(alice));
                _sellExactIn(carol, tokECtrl, keyECtrl, tokECtrl.pumpPaceRemaining(carol));
                skip(24 hours);
            }
            uint256 agedBal = tokE.balanceOf(alice);
            uint256 agedPace = tokE.pumpPace(alice);
            vm.prank(alice);
            tokE.transfer(bob, agedBal);
            _buyExactOut(alice, keyE, smallLot, 2 ether);

            uint256 sumBalE = tokE.balanceOf(alice) + tokE.balanceOf(bob);
            uint256 sumPaceE = tokE.pumpPace(alice) + tokE.pumpPace(bob);

            // Single-wallet comparison: Carol buys 3M, sells 15 days, buys 3M in same wallet.
            _buyExactOut(carol, keyECtrl, smallLot, 2 ether);
            uint256 ctrlPaceE = tokECtrl.pumpPace(carol);

            console2.log("=== Proof 2e: Aged bag (15d sold) + transfer out + fresh 3M buy ===");
            console2.log("agedBal:", agedBal);
            console2.log("agedPace:", agedPace);
            console2.log("splitSumBal:", sumBalE);
            console2.log("splitSumPace:", sumPaceE);
            console2.log("singleWalletMergedPace:", ctrlPaceE);
            console2.log("currentHeldDiv30:", sumBalE / 30);

            assertEq(agedBal, 1_500_000e18);
            assertEq(sumPaceE, agedPace + (smallLot / 30), "sumPace equals agedPace + freshPace (no free pace minted)");
            assertGt(sumPaceE, ctrlPaceE, "honest nuance: split avoids 15d+30d harmonic merge");
            assertGt(sumPaceE, sumBalE / 30, "honest nuance: aged bag already burned 15 days of its 30-day clock");
        }
    }

    // =========================================================================
    // Proof 3: Splitting across N new wallets (2, 10, 50) never exits faster than 30 days
    // =========================================================================

    function _simulateSplitExit(uint256 totalBag, uint256 numWallets) internal {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, totalBag, 10 ether);

        uint256 perWallet = totalBag / numWallets;
        address[] memory wallets = new address[](numWallets);
        uint256 sumPace;

        for (uint256 i = 0; i < numWallets; i++) {
            wallets[i] = makeAddr(string.concat("p3_n", vm.toString(numWallets), "_", vm.toString(i)));
            vm.prank(alice);
            token.transfer(wallets[i], perWallet);
            sumPace += token.pumpPace(wallets[i]);
        }

        // Send any remainder wei (0 for divisible amounts) to wallet 0.
        uint256 aliceLeft = token.balanceOf(alice);
        if (aliceLeft > 0) {
            vm.prank(alice);
            token.transfer(wallets[0], aliceLeft);
            sumPace = 0;
            for (uint256 i = 0; i < numWallets; i++) {
                sumPace += token.pumpPace(wallets[i]);
            }
        }

        assertEq(token.balanceOf(alice), 0);
        assertLe(sumPace, totalBag / 30, "split sumPace never exceeds totalBag / 30");

        uint256 day1Sold;
        uint256 cumSold;
        uint256 exitDay;
        uint256 day29Remaining;

        for (uint256 day = 1; day <= 35; day++) {
            uint256 soldToday;
            uint256 remBal;

            for (uint256 i = 0; i < numWallets; i++) {
                uint256 remToday = token.pumpPaceRemaining(wallets[i]);
                if (remToday > 0) {
                    _sellExactIn(wallets[i], token, key, remToday);
                    soldToday += remToday;
                }
                remBal += token.balanceOf(wallets[i]);
            }

            if (day == 1) day1Sold = soldToday;
            cumSold += soldToday;

            if (day == 29) {
                day29Remaining = remBal;
                assertGt(remBal, 0, "cannot fully exit before day 30");
                // Confirm quota exhausted for day 29
                _expectSellRevert(wallets[0], token, key, 1);
            }

            if (remBal == 0 && exitDay == 0) {
                exitDay = day;
                break;
            }

            skip(24 hours);
        }

        console2.log("=== Proof 3: Split exit across N wallets ===");
        console2.log("numWallets:", numWallets);
        console2.log("perWallet:", perWallet);
        console2.log("sumPace:", sumPace);
        console2.log("day1Sold:", day1Sold);
        console2.log("day29Remaining:", day29Remaining);
        console2.log("cumSoldTotal:", cumSold);
        console2.log("exitDay:", exitDay);

        assertEq(cumSold, totalBag, "all tokens eventually exited");
        assertGe(exitDay, 30, "full exit takes >= 30 days");
    }

    function test_Proof3a_SplitAcross2Wallets() public {
        _simulateSplitExit(30_000_000e18, 2);
    }

    function test_Proof3b_SplitAcross10Wallets() public {
        _simulateSplitExit(30_000_000e18, 10);
    }

    function test_Proof3c_SplitAcross50Wallets() public {
        _simulateSplitExit(30_000_000e18, 50);
    }

    function test_Proof3d_SplitAndReMergeIntoOneWallet() public {
        uint256 totalBag = 30_000_000e18;
        uint256 n = 10;
        uint256 perWallet = totalBag / n;

        // Launch both pools before advancing time so Chainlink ETH/USD stays fresh.
        (PPPToken tokenFresh, PoolKey memory keyFresh,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        (PPPToken tokenAsym, PoolKey memory keyAsym,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // Immediate split -> re-merge (zero days elapsed).
        {
            PPPToken token = tokenFresh;
            PoolKey memory key = keyFresh;
            _buyExactOut(alice, key, totalBag, 10 ether);
            address merged = makeAddr("remerged");

            address[] memory wallets = new address[](n);
            for (uint256 i = 0; i < n; i++) {
                wallets[i] = makeAddr(string.concat("rm_", vm.toString(i)));
                vm.prank(alice);
                token.transfer(wallets[i], perWallet);
            }
            for (uint256 i = 0; i < n; i++) {
                uint256 wb = token.balanceOf(wallets[i]);
                vm.prank(wallets[i]);
                token.transfer(merged, wb);
            }

            uint256 mergedPace = token.pumpPace(merged);
            uint256 exitDay;
            uint256 day29Rem;
            for (uint256 day = 1; day <= 35; day++) {
                uint256 remToday = token.pumpPaceRemaining(merged);
                if (remToday > 0) _sellExactIn(merged, token, key, remToday);
                uint256 remBal = token.balanceOf(merged);
                if (day == 29) {
                    day29Rem = remBal;
                    assertGt(remBal, 0, "re-merged cannot exit before day 30");
                }
                if (remBal == 0) {
                    exitDay = day;
                    break;
                }
                skip(24 hours);
            }

            console2.log("=== Proof 3d (fresh): Split 30M into 10, re-merge into 1 ===");
            console2.log("mergedPace:", mergedPace);
            console2.log("day29Remaining:", day29Rem);
            console2.log("exitDay:", exitDay);

            assertLe(mergedPace, totalBag / 30);
            assertGe(exitDay, 30);
        }

        // Asymmetric re-merge: 5 wallets sell 5 days (2.5M each, 25d left), 5 wallets hold untouched (3M each, 30d left).
        {
            PPPToken token = tokenAsym;
            PoolKey memory key = keyAsym;
            _buyExactOut(alice, key, totalBag, 10 ether);
            address asymMerged = makeAddr("asymMerged");

            address[] memory wallets = new address[](n);
            for (uint256 i = 0; i < n; i++) {
                wallets[i] = makeAddr(string.concat("arm_", vm.toString(i)));
                vm.prank(alice);
                token.transfer(wallets[i], perWallet);
            }
            for (uint256 d = 1; d <= 5; d++) {
                for (uint256 i = 0; i < 5; i++) {
                    _sellExactIn(wallets[i], token, key, token.pumpPaceRemaining(wallets[i]));
                }
                skip(24 hours);
            }
            uint256 sumPreMergeBal;
            uint256 sumPreMergePace;
            for (uint256 i = 0; i < n; i++) {
                uint256 b = token.balanceOf(wallets[i]);
                sumPreMergeBal += b;
                sumPreMergePace += token.pumpPace(wallets[i]);
                vm.prank(wallets[i]);
                token.transfer(asymMerged, b);
            }

            uint256 asymPace = token.pumpPace(asymMerged);
            uint256 asymDaysLeft = token.pumpPaceDaysLeft(asymMerged);
            uint256 exitDay;
            for (uint256 day = 1; day <= 35; day++) {
                uint256 remToday = token.pumpPaceRemaining(asymMerged);
                if (remToday > 0) _sellExactIn(asymMerged, token, key, remToday);
                if (token.balanceOf(asymMerged) == 0) {
                    exitDay = day;
                    break;
                }
                skip(24 hours);
            }

            console2.log("=== Proof 3d (asymmetric): 5 wallets aged 5d + 5 fresh, re-merged ===");
            console2.log("sumPreMergeBal:", sumPreMergeBal);
            console2.log("sumPreMergePace:", sumPreMergePace);
            console2.log("asymMergedPace:", asymPace);
            console2.log("asymDaysLeft:", asymDaysLeft);
            console2.log("exitDayAfterMerge:", exitDay);

            assertLe(asymPace, sumPreMergePace, "harmonic merge never exceeds sum of pre-merge paces");
            assertLe(asymPace, totalBag / 30, "never exceeds original 1M/day pace");
            assertGe(exitDay, 28, "takes >= 28 days (balance-weighted ~27.73 days)");
        }
    }

    function test_Proof3e_DustThresholdBoundary() public {
        // Was the dust loophole: splitting a tiny 4,000-token bag into 50 wallets of 80 tokens each
        // put every wallet <= DUST_THRESHOLD (100e18), so all 50 exited on Day 1.
        // Now transfer-split dust sells at its inherited pace, so the split takes ~30 days.
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 tinyBag = 4_000e18;
        uint256 n = 50;
        _buyExactOut(alice, key, tinyBag, 1 ether);

        uint256 soldDay1;
        for (uint256 i = 0; i < n; i++) {
            address w = makeAddr(string.concat("dust_", vm.toString(i)));
            vm.prank(alice);
            token.transfer(w, tinyBag / n);
            uint256 rem = token.pumpPaceRemaining(w);
            _sellExactIn(w, token, key, rem);
            soldDay1 += rem;
        }
        console2.log("=== Proof 3e (dust split closed): 4,000 tokens split 50x80 ===");
        console2.log("soldDay1:", soldDay1);
        console2.log("aliceRemaining:", token.balanceOf(alice));
        assertLe(soldDay1, tinyBag / 30 + n, "dust split sells at most ~1/30 on day 1");

        uint256 exitDay = 1;
        for (uint256 day = 2; day <= 40; day++) {
            skip(24 hours);
            uint256 left;
            for (uint256 i = 0; i < n; i++) {
                address w = makeAddr(string.concat("dust_", vm.toString(i)));
                uint256 rem = token.pumpPaceRemaining(w);
                if (rem > 0) _sellExactIn(w, token, key, rem);
                left += token.balanceOf(w);
            }
            if (day == 29) assertGt(left, 0, "dust split cannot fully exit before day 30");
            if (left == 0) {
                exitDay = day;
                break;
            }
        }
        console2.log("exitDay:", exitDay);
        assertGe(exitDay, 30, "dust split exits in ~30 days, not faster");
        assertLe(exitDay, 31, "dust split exits in ~30 days");
    }

    // =========================================================================
    // Regression: zero-pace lock-up. A holder with pace 0 and balance > 100 who buys or
    // receives more used to stay at pace 0 forever. Now they start a fresh 30-day exit.
    // =========================================================================

    function _makeZeroPaceHolder(PPPToken token, string memory name, uint256 amt) internal returns (address h) {
        h = makeAddr(name);
        deal(address(token), h, amt);
        assertEq(token.pumpPace(h), 0, "starts with 0 pace");
        assertGt(amt, 100e18);
    }

    function _sellOutDaily(address user, PPPToken token, PoolKey memory key) internal returns (uint256 exitDay) {
        for (uint256 day = 1; day <= 40; day++) {
            uint256 rem = token.pumpPaceRemaining(user);
            if (rem > 0) _sellExactIn(user, token, key, rem);
            if (token.balanceOf(user) == 0) return day;
            skip(24 hours);
        }
        revert("not exited within 40 days");
    }

    function test_Regression_ZeroPaceHolder_BuysAndExitsIn30Days() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether); // seed ETH so sells work

        address stuck = _makeZeroPaceHolder(token, "stuckBuyer", 10_000e18);
        assertEq(token.pumpPaceRemaining(stuck), uint256(10_000e18) / 30, "stuck wallet shows fresh 1/30 exit");

        _buyExactOut(stuck, key, 10_000e18, 1 ether);
        uint256 bal = token.balanceOf(stuck);
        uint256 pace = token.pumpPace(stuck);
        console2.log("=== Regression: zero-pace holder buys ===");
        console2.log("balance:", bal);
        console2.log("pace:", pace);
        assertEq(bal, 20_000e18);
        assertGt(pace, 0, "no longer stuck at pace 0");
        assertApproxEqAbs(pace, bal / 30, 1e6 wei, "pace is ~1/30 of merged balance");

        // Cannot dump more than the daily pace.
        _expectSellRevert(stuck, token, key, pace + 1);
        uint256 day1 = token.pumpPaceRemaining(stuck);
        _sellExactIn(stuck, token, key, day1);

        // Day 1 was already sold above; the helper's first pass is still day 1 (nothing left today), so its
        // returned day number is the calendar exit day.
        uint256 exitDay = _sellOutDaily(stuck, token, key);
        console2.log("day1Sold:", day1);
        console2.log("exitDay:", exitDay);
        assertEq(token.balanceOf(stuck), 0, "fully exited");
        assertGe(exitDay, 30, "exit takes >= 30 days");
        assertLe(exitDay, 31, "exit takes ~30 days");
    }

    function test_Regression_ZeroPaceHolder_ReceivesTransferAndExitsIn30Days() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether);

        address stuck = _makeZeroPaceHolder(token, "stuckReceiver", 10_000e18);
        vm.prank(alice);
        token.transfer(stuck, 20_000e18);

        uint256 bal = token.balanceOf(stuck);
        uint256 pace = token.pumpPace(stuck);
        console2.log("=== Regression: zero-pace holder receives transfer ===");
        console2.log("balance:", bal);
        console2.log("pace:", pace);
        assertEq(bal, 30_000e18);
        assertGt(pace, 0, "no longer stuck at pace 0");
        assertLe(pace, bal / 30 + 1e6, "pace does not exceed 1/30 of merged balance");
        assertGe(pace, bal / 31, "pace is about 1/30 of merged balance");

        // Wallet-to-wallet transfer out is still never blocked.
        vm.prank(stuck);
        token.transfer(carol, 3_000e18);
        assertEq(token.balanceOf(carol), 3_000e18);
        vm.prank(carol);
        token.transfer(stuck, 3_000e18);

        uint256 exitDay = _sellOutDaily(stuck, token, key);
        console2.log("exitDay:", exitDay);
        assertEq(token.balanceOf(stuck), 0, "fully exited");
        assertGe(exitDay, 29, "exit takes ~30 days, not faster");
        assertLe(exitDay, 31, "exit takes ~30 days");
    }

    function test_Regression_ZeroPaceHolder_ReceivesZeroPaceTokensAndUnsticks() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether);

        address stuck = _makeZeroPaceHolder(token, "stuckZero", 10_000e18);
        address other = _makeZeroPaceHolder(token, "otherZero", 5_000e18);
        vm.prank(other);
        token.transfer(stuck, 5_000e18);

        uint256 pace = token.pumpPace(stuck);
        console2.log("=== Regression: zero-pace holder receives zero-pace tokens ===");
        console2.log("pace:", pace);
        assertEq(token.balanceOf(stuck), 15_000e18);
        assertApproxEqAbs(pace, uint256(15_000e18) / 30, 1e6 wei, "both zero-pace bags start a fresh 30-day exit");

        uint256 exitDay = _sellOutDaily(stuck, token, key);
        console2.log("exitDay:", exitDay);
        assertGe(exitDay, 30, "exit takes >= 30 days");
        assertLe(exitDay, 31, "exit takes ~30 days");
    }

    // =========================================================================
    // Regression: stuck wallet sells on its own (no buy, no incoming transfer)
    // =========================================================================

    function _sellViaInterRouter(address user, PPPToken token, PoolKey memory key, uint256 amt) internal {
        vm.startPrank(user);
        token.approve(address(interRouter), amt);
        interRouter.sellViaRouter(key, amt, user, user);
        vm.stopPrank();
    }

    function _stuckWalletExit(bool viaRouter) internal {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether); // seed ETH so sells work

        address stuck = _makeZeroPaceHolder(token, viaRouter ? "stuckRouter" : "stuckDirect", 9_000e18);
        uint256 daily = uint256(9_000e18) / 30;
        assertEq(token.pumpPaceRemaining(stuck), daily, "stuck wallet can sell 1/30 on day 1");

        // Cannot dump the whole bag on day 1.
        _expectSellRevert(stuck, token, key, 9_000e18);
        _expectSellRevert(stuck, token, key, daily + 1);

        uint256 exitDay;
        uint256 day1Sold;
        for (uint256 day = 1; day <= 40; day++) {
            uint256 rem = token.pumpPaceRemaining(stuck);
            if (rem > 0) {
                if (viaRouter) _sellViaInterRouter(stuck, token, key, rem);
                else _sellExactIn(stuck, token, key, rem);
            }
            if (day == 1) {
                day1Sold = rem;
                assertGt(token.pumpPace(stuck), 0, "first sell stores the fresh 30-day pace");
                // Same day: nothing more can be sold.
                _expectSellRevert(stuck, token, key, 1);
            }
            if (day == 29) assertGt(token.balanceOf(stuck), 0, "cannot fully exit before day 30");
            if (token.balanceOf(stuck) == 0) {
                exitDay = day;
                break;
            }
            skip(24 hours);
        }
        console2.log(viaRouter ? "=== Stuck wallet exit via router ===" : "=== Stuck wallet exit direct ===");
        console2.log("day1Sold:", day1Sold);
        console2.log("exitDay:", exitDay);
        assertEq(day1Sold, daily, "day 1 sells exactly 1/30");
        assertEq(token.balanceOf(stuck), 0, "fully exited");
        assertGe(exitDay, 30, "exit takes >= 30 days");
        assertLe(exitDay, 31, "exit takes ~30 days");
    }

    function test_Regression_StuckWallet_DirectSell_ExitsIn30Days() public {
        _stuckWalletExit(false);
    }

    function test_Regression_StuckWallet_RouterSell_ExitsIn30Days() public {
        _stuckWalletExit(true);
    }

    // =========================================================================
    // Regression: dust loophole closed for splits into 2, 10, 50 and 200 wallets
    // =========================================================================

    function _dustSplitExit(uint256 n) internal {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 perWallet = 80e18; // <= 100 tokens
        uint256 bag = perWallet * n;
        _buyExactOut(alice, key, bag, 5 ether);

        address[] memory ws = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            ws[i] = makeAddr(string.concat("ds_", vm.toString(n), "_", vm.toString(i)));
            vm.prank(alice);
            token.transfer(ws[i], perWallet);
        }
        assertEq(token.balanceOf(alice), 0);

        uint256 soldDay1;
        uint256 exitDay;
        for (uint256 day = 1; day <= 40; day++) {
            uint256 left;
            for (uint256 i = 0; i < n; i++) {
                uint256 rem = token.pumpPaceRemaining(ws[i]);
                if (rem > 0) {
                    // Half the wallets sell through an intermediate router, half directly.
                    if (i % 2 == 0) _sellViaInterRouter(ws[i], token, key, rem);
                    else _sellExactIn(ws[i], token, key, rem);
                }
                left += token.balanceOf(ws[i]);
            }
            if (day == 1) soldDay1 = bag - left;
            if (day == 29) assertGt(left, 0, "dust split cannot fully exit before day 30");
            if (left == 0) {
                exitDay = day;
                break;
            }
            skip(24 hours);
        }
        console2.log("=== Dust split exit ===");
        console2.log("wallets:", n);
        console2.log("soldDay1:", soldDay1);
        console2.log("bagDiv30:", bag / 30);
        assertLe(soldDay1, bag / 30 + n, "day 1 sells at most ~1/30 of the bag");
        assertGe(exitDay, 30, "dust split exits in ~30 days, never faster");
        assertLe(exitDay, 31, "dust split exits in ~30 days");
    }

    function test_Regression_DustSplit_2Wallets() public {
        _dustSplitExit(2);
    }

    function test_Regression_DustSplit_10Wallets() public {
        _dustSplitExit(10);
    }

    function test_Regression_DustSplit_50Wallets() public {
        _dustSplitExit(50);
    }

    /// @dev 1,000 wallets x 31 daily sells exceeds the per-test gas limit, so 200 wallets are used, and the
    ///      schedule is shortened: missed days never stack, so selling on day 1 and again on day 29 leaves
    ///      the same balance as selling every day. Day 29 must still hold tokens; then daily sells finish it.
    function test_Regression_DustSplit_200Wallets() public {
        uint256 n = 200;
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 perWallet = 80e18;
        uint256 bag = perWallet * n;
        _buyExactOut(alice, key, bag, 5 ether);
        address[] memory ws = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            ws[i] = makeAddr(string.concat("ds200_", vm.toString(i)));
            vm.prank(alice);
            token.transfer(ws[i], perWallet);
        }

        // Nobody can dump a dust wallet on day 1.
        _expectSellRevert(ws[0], token, key, perWallet);
        _expectSellRevert(ws[199], token, key, perWallet);

        uint256 soldDay1 = _sellAllDust(ws, token, key);
        skip(28 days); // now day 29
        uint256 soldDay29 = _sellAllDust(ws, token, key);
        uint256 left = _dustLeft(ws, token);

        // Full daily exit of 200 wallets exceeds the per-test gas limit; the 2/10/50-wallet tests run it fully.
        // Here: after day 29 the wallets still hold most of the bag, and each later day sells only ~1/30.
        skip(24 hours); // day 30
        uint256 soldDay30 = _sellAllDust(ws, token, key);
        uint256 leftDay30 = _dustLeft(ws, token);

        console2.log("=== Dust split exit: 200 wallets ===");
        console2.log("soldDay1:", soldDay1);
        console2.log("soldDay29:", soldDay29);
        console2.log("leftAfterDay29:", left);
        console2.log("bagDiv30:", bag / 30);
        console2.log("soldDay30:", soldDay30);
        console2.log("leftAfterDay30:", leftDay30);
        assertLe(soldDay1, bag / 30 + n, "day 1 sells at most ~1/30 of the bag");
        assertLe(soldDay30, bag / 30 + n, "day 30 sells at most ~1/30 of the bag");
        assertGt(leftDay30, 0, "still not fully exited on day 30");
        assertLe(soldDay29, bag / 30 + n, "missed days do not stack");
        assertGt(left, 0, "200 dust wallets cannot fully exit before day 30");
        assertGe(left, bag / 30, "about 28/30 of the bag is still held after day 29");
    }

    function _sellAllDust(address[] memory ws, PPPToken token, PoolKey memory key) internal returns (uint256 sold) {
        for (uint256 i = 0; i < ws.length; i++) {
            uint256 rem = token.pumpPaceRemaining(ws[i]);
            if (rem > 0) {
                _sellExactIn(ws[i], token, key, rem);
                sold += rem;
            }
        }
    }

    function _dustLeft(address[] memory ws, PPPToken token) internal view returns (uint256 left) {
        for (uint256 i = 0; i < ws.length; i++) {
            left += token.balanceOf(ws[i]);
        }
    }

    // Splitting into dust and re-merging into one wallet does not unlock a full exit either.
    function test_Regression_DustSplit_ReMergeDoesNotUnlockFullExit() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000e18, 1 ether);
        for (uint256 i = 0; i < 10; i++) {
            vm.prank(alice);
            token.transfer(bob, 80e18);
        }
        assertEq(token.balanceOf(bob), 800e18);
        vm.prank(alice);
        token.transfer(bob, 200e18);
        assertLe(token.pumpPaceRemaining(bob), uint256(1_000e18) / 30 + 10, "re-merged bag still sells ~1/30 a day");
    }

    // =========================================================================
    // Regression: honest leftover crumbs still exit in full
    // =========================================================================

    function test_Regression_OwnLeftoverCrumbs_StillFullExit() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 3_000e18, 2 ether);

        // Alice sells her daily slice until only crumbs (<= 100) remain.
        uint256 day;
        while (token.balanceOf(alice) > 100e18 && day < 40) {
            uint256 rem = token.pumpPaceRemaining(alice);
            if (rem > token.balanceOf(alice) - 100e18) rem = token.balanceOf(alice) - 90e18;
            _sellExactIn(alice, token, key, rem);
            skip(24 hours);
            day++;
        }
        uint256 crumbs = token.balanceOf(alice);
        console2.log("=== Own leftover crumbs ===");
        console2.log("crumbs:", crumbs);
        console2.log("daysSold:", day);
        assertLe(crumbs, 100e18);
        assertGt(crumbs, 0);
        (,,,,, bool dustOk) = token.getDailySellStatus(alice);
        assertFalse(dustOk, "no dust exemption any more");
        // Crumbs are <= the daily pace (pace stays at 1/30 of the original bag), so they clear in one sell.
        assertLe(crumbs, token.pumpPace(alice), "final crumbs <= daily pace");
        assertEq(token.pumpPaceRemaining(alice), crumbs);
        _sellExactIn(alice, token, key, crumbs);
        assertEq(token.balanceOf(alice), 0, "crumbs sold in full");
    }

    function test_Regression_OwnLeftoverCrumbs_ViaRouter_StillFullExit() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 3_000e18, 2 ether);
        for (uint256 d = 0; d < 29; d++) {
            uint256 rem = token.pumpPaceRemaining(alice);
            if (token.balanceOf(alice) - rem <= 100e18) break;
            _sellViaInterRouter(alice, token, key, rem);
            skip(24 hours);
        }
        // Sell down to crumbs through the router, never more than today's allowance.
        uint256 bal = token.balanceOf(alice);
        if (bal > 90e18) {
            uint256 want = bal - 90e18;
            uint256 allowed = token.pumpPaceRemaining(alice);
            _sellViaInterRouter(alice, token, key, want < allowed ? want : allowed);
        }
        skip(24 hours);
        bal = token.balanceOf(alice);
        if (bal > 100e18) {
            uint256 allowed2 = token.pumpPaceRemaining(alice);
            uint256 want2 = bal - 90e18;
            _sellViaInterRouter(alice, token, key, want2 < allowed2 ? want2 : allowed2);
            skip(24 hours);
        }
        uint256 crumbs = token.balanceOf(alice);
        assertLe(crumbs, 100e18);
        assertEq(token.pumpPaceRemaining(alice), crumbs, "router seller keeps crumb exit");
        _sellViaInterRouter(alice, token, key, crumbs);
        assertEq(token.balanceOf(alice), 0, "crumbs sold in full via router");
    }

    function test_Regression_SmallBoughtBag_NoDustExit_ExitsIn30Days() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether);
        _buyExactOut(bob, key, 60e18, 0.1 ether);
        assertEq(token.pumpPaceRemaining(bob), 2e18, "a bag bought at <= 100 tokens sells 1/30 a day");
        _expectSellRevert(bob, token, key, 60e18);
        uint256 exitDay = _sellOutDaily(bob, token, key);
        assertEq(token.balanceOf(bob), 0);
        assertGe(exitDay, 30);
        assertLe(exitDay, 31);
    }

    // Crumbs that a holder moves to a fresh wallet are transfer-split dust: they sell at 1/30 a day.
    function test_Regression_CrumbsMovedToFreshWallet_SellAtPace() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 3_000e18, 2 ether);
        vm.prank(alice);
        token.transfer(bob, 90e18);
        assertLt(token.pumpPaceRemaining(bob), 90e18, "fresh wallet receiving crumbs cannot dump them");
        _expectSellRevert(bob, token, key, 90e18);
    }

    // =========================================================================
    // Refill attack: whale arms a helper, then refills it with 99 tokens over and over on day 1.
    // =========================================================================

    function _trySell(address user, PPPToken token, PoolKey memory key, uint256 amt) internal returns (bool ok) {
        if (amt == 0) return false;
        vm.startPrank(user);
        token.approve(address(directRouter), amt);
        try directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(amt), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            user,
            user
        ) {
            ok = true;
        } catch {
            ok = false;
        }
        vm.stopPrank();
    }

    function test_RefillAttack_WhaleRefillsHelperWith99_BlockedOnDay1() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bag = 1_000_000e18;
        _buyExactOut(alice, key, bag, 20 ether); // whale
        address whale = alice;
        address helper = bob;

        // Arm the helper: it receives > 100 tokens, sells once, then sells down over the next days.
        vm.prank(whale);
        token.transfer(helper, 1_000e18);
        _sellExactIn(helper, token, key, token.pumpPaceRemaining(helper));
        for (uint256 d = 0; d < 25; d++) {
            skip(24 hours);
            uint256 rem = token.pumpPaceRemaining(helper);
            if (rem > 0) _sellExactIn(helper, token, key, rem);
        }
        skip(24 hours);
        // Helper sells down to a small leftover so each 99-token refill lands in a nearly empty wallet.
        uint256 hb = token.balanceOf(helper);
        if (hb > 1e18) {
            uint256 rem = token.pumpPaceRemaining(helper);
            uint256 want = hb - 1e18;
            if (want > rem) want = rem;
            if (want > 0) _sellExactIn(helper, token, key, want);
        }
        skip(24 hours); // fresh window for the attack day

        // Attack day: whale sells its own daily slice, then refills the helper with 99 tokens 200 times.
        uint256 whaleSold;
        uint256 helperSold;
        uint256 wrem = token.pumpPaceRemaining(whale);
        if (_trySell(whale, token, key, wrem)) whaleSold += wrem;

        uint256 refill = 99e18;
        for (uint256 i = 0; i < 200; i++) {
            if (token.balanceOf(whale) < refill) break;
            vm.prank(whale);
            token.transfer(helper, refill);
            uint256 hbal = token.balanceOf(helper);
            // helper tries to dump everything it holds, then its allowed remainder
            if (_trySell(helper, token, key, hbal)) {
                helperSold += hbal;
            } else {
                uint256 hrem = token.pumpPaceRemaining(helper);
                if (_trySell(helper, token, key, hrem)) helperSold += hrem;
            }
        }
        // helper also tries to dump whatever is left at the end
        uint256 hleft = token.balanceOf(helper);
        if (_trySell(helper, token, key, hleft)) helperSold += hleft;

        uint256 totalDay1 = whaleSold + helperSold;
        console2.log("=== Refill attack: 1M whale, 99-token refills ===");
        console2.log("whaleSoldDay1:", whaleSold);
        console2.log("helperSoldDay1:", helperSold);
        console2.log("totalSoldDay1:", totalDay1);
        console2.log("bagDiv30:", bag / 30);
        assertLe(totalDay1, bag / 30 + 1e18, "refill attack cannot beat the 1/30 daily limit");
    }

    // Normal holders of any size exit fully by day 31.
    function _holderExitDay(uint256 bag) internal returns (uint256 exitDay) {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether);
        address h = carol;
        if (bag >= 1e18) {
            _buyExactOut(h, key, bag, 5 ether);
        } else {
            deal(address(token), h, bag); // wei-sized bag (pool buys cannot be that small)
        }
        assertEq(token.balanceOf(h), bag);
        for (uint256 day = 1; day <= 40; day++) {
            uint256 rem = token.pumpPaceRemaining(h);
            if (rem > 0) _sellExactIn(h, token, key, rem);
            if (token.balanceOf(h) == 0) return day;
            skip(24 hours);
        }
        revert("not exited");
    }

    function test_NoDustRule_Holder_1M_ExitsByDay31() public {
        assertLe(_holderExitDay(1_000_000e18), 31);
    }

    function test_NoDustRule_Holder_1000_ExitsByDay31() public {
        assertLe(_holderExitDay(1_000e18), 31);
    }

    function test_NoDustRule_Holder_50_ExitsByDay31() public {
        assertLe(_holderExitDay(50e18), 31);
    }

    function test_NoDustRule_Holder_1Token_ExitsByDay31() public {
        assertLe(_holderExitDay(1e18), 31);
    }

    function test_NoDustRule_Holder_10Wei_ExitsByDay31() public {
        assertLe(_holderExitDay(10), 31);
    }

    // Stuck zero-pace wallet holding only a few wei can still sell (1-wei pace floor).
    function test_ZeroPaceWeiBalance_CanSellWithOneWeiFloor() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 2 ether);
        address tiny = makeAddr("tinyZero");
        deal(address(token), tiny, 10);
        assertEq(token.pumpPaceRemaining(tiny), 1, "1-wei floor");
        uint256 d = _sellOutDaily(tiny, token, key);
        assertEq(token.balanceOf(tiny), 0);
        assertEq(d, 10);
    }
}
