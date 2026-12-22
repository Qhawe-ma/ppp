// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";

import {PPPTestBase} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";

/// @notice Explicit coverage for the anti-dump parameters:
///         min(10% eligible, 200,000) per rolling 24h, 100-token dust exit, 48h transfer-in sell lock.
contract PPPAntiDumpParamsTest is PPPTestBase {
    function setUp() public {
        _setUpForkAndProtocol();
    }

    function _expectSellRevert(address user, PPPToken token, PoolKey memory key, uint256 amt, bytes memory err)
        internal
    {
        vm.startPrank(user);
        token.approve(address(directRouter), amt);
        if (err.length > 0) vm.expectRevert(err);
        else vm.expectRevert();
        directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(amt), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            user,
            user
        );
        vm.stopPrank();
    }

    function _status(PPPToken token, address u)
        internal
        view
        returns (uint256 wCap, uint256 sold, uint256 rem, bool dust)
    {
        (,,, wCap, sold, rem,, dust) = token.getDailySellStatus(u);
    }

    // ---------------------------------------------------------------- Constants

    function test_Constants_Are10Pct_200k_100Dust_48hLock() public {
        (PPPToken token,,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        assertEq(token.CAP_BPS(), 1000, "10%");
        assertEq(token.HARD_CAP(), 200_000e18);
        assertEq(token.DUST_THRESHOLD(), 100e18);
        assertEq(token.DAILY_WINDOW(), 24 hours, "sell window stays rolling 24h");
        assertEq(token.TRANSFER_LOCK_DURATION(), 48 hours);
    }

    // ---------------------------------------------------------------- 10% vs 200k

    /// Holder under 2M tokens: daily cap is exactly 10% of eligible balance.
    function test_TenPercentCap_HolderUnder2M() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether); // ~98k tokens
        assertGt(bought, 100e18);
        assertLt(bought, 2_000_000e18);

        uint256 cap = (bought * 1000) / 10_000;
        (uint256 wCap,,, bool dust) = _status(token, alice);
        assertEq(wCap, cap, "gauge shows 10% cap");
        assertFalse(dust);

        _expectSellRevert(
            alice, token, key, cap + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, cap + 1, cap)
        );
        _sellExactIn(alice, token, key, cap);
        (, uint256 sold, uint256 rem,) = _status(token, alice);
        assertEq(sold, cap);
        assertEq(rem, 0);
    }

    /// Fuzz: for any holder with 100 < balance < 2M, the cap is exactly 10% (and > 10 tokens, so above dust).
    function testFuzz_TenPercentCap_HolderUnder2M(uint256 bal) public {
        bal = bound(bal, 101e18, 2_000_000e18 - 1);
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(carol, key, 0.01 ether); // move price so sells have liquidity
        deal(address(token), alice, bal, true);

        uint256 cap = (bal * 1000) / 10_000;
        assertLt(cap, 200_000e18);
        (uint256 wCap,,,) = _status(token, alice);
        assertEq(wCap, cap);

        _expectSellRevert(
            alice, token, key, cap + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, cap + 1, cap)
        );
        _sellExactIn(alice, token, key, cap);
        assertEq(token.balanceOf(alice), bal - cap);
    }

    /// Boundary: exactly 2,000,000 tokens -> 10% == 200,000 == hard cap. 2,000,000 - 1 wei -> 10% binds.
    function test_CapBoundary_At2M() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(carol, key, 0.01 ether);
        deal(address(token), alice, 2_000_000e18, true);
        deal(address(token), bob, 2_000_000e18 - 1, true);

        (uint256 aCap,,,) = _status(token, alice);
        (uint256 bCap,,,) = _status(token, bob);
        assertEq(aCap, 200_000e18);
        assertEq(bCap, 199_999_999999999999999999);

        _expectSellRevert(
            alice,
            token,
            key,
            200_000e18 + 1,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, 200_000e18 + 1, 200_000e18)
        );
        _sellExactIn(alice, token, key, 200_000e18);
    }

    /// Holders at/above 2M tokens: flat 200,000 hard cap (10% would be larger).
    function testFuzz_FlatHardCap_HolderAtOrAbove2M(uint256 bal) public {
        bal = bound(bal, 2_000_000e18, 100_000_000e18);
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(carol, key, 0.01 ether); // move price so sells have liquidity
        deal(address(token), alice, bal, true);

        (uint256 wCap,,,) = _status(token, alice);
        assertEq(wCap, 200_000e18, "flat 200k cap");

        _expectSellRevert(
            alice,
            token,
            key,
            200_000e18 + 1,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, 200_000e18 + 1, 200_000e18)
        );
        _sellExactIn(alice, token, key, 200_000e18);
        assertEq(token.balanceOf(alice), bal - 200_000e18);
    }

    // ---------------------------------------------------------------- 100-token dust exit

    /// Balance == 100 tokens: sells 100% in one go, and does not open a sell window.
    function test_DustExit_Exactly100_SellsEverything() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(carol, key, 0.01 ether);
        deal(address(token), alice, 100e18, true);

        (,,, bool dust) = _status(token, alice);
        assertTrue(dust, "dust exit available at exactly 100");
        (,,,,, uint256 rem,,) = token.getDailySellStatus(alice);
        assertEq(rem, 100e18, "gauge remaining = full dust balance");

        _sellExactIn(alice, token, key, 100e18);
        assertEq(token.balanceOf(alice), 0);
    }

    /// Balance == 100 tokens + 1 wei: dust exit gone, 10% cap enforced.
    function test_DustExit_Above100_EnforcesTenPercent() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bal = 100e18 + 1;
        _buyExactIn(carol, key, 0.01 ether); // move price so sells have liquidity
        deal(address(token), alice, bal, true);

        (uint256 wCap,,, bool dust) = _status(token, alice);
        assertFalse(dust, "no dust exit above 100");
        uint256 cap = (bal * 1000) / 10_000; // 10e18
        assertEq(wCap, cap);

        // Selling the whole bag reverts
        _expectSellRevert(
            alice, token, key, bal, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, bal, cap)
        );
        // Even the old 1,000-token dust amount is irrelevant; cap + 1 reverts
        _expectSellRevert(
            alice, token, key, cap + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, cap + 1, cap)
        );
        _sellExactIn(alice, token, key, cap);
    }

    /// Old 1,000-token dust is no longer dust: a 1,000-token holder is capped at 10% = 100.
    function test_DustExit_Old1000ThresholdNowCappedAtTenPercent() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(carol, key, 0.01 ether);
        deal(address(token), alice, 1_000e18, true);
        (uint256 wCap,,, bool dust) = _status(token, alice);
        assertFalse(dust);
        assertEq(wCap, 100e18);
        _expectSellRevert(
            alice,
            token,
            key,
            1_000e18,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, 1_000e18, 100e18)
        );
        _sellExactIn(alice, token, key, 100e18);
    }

    function testFuzz_DustExit_AtOrBelow100(uint256 bal) public {
        bal = bound(bal, 1, 100e18);
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(carol, key, 0.01 ether); // move price so sells have liquidity
        deal(address(token), alice, bal, true);
        _sellExactIn(alice, token, key, bal);
        assertEq(token.balanceOf(alice), 0);
    }

    // ---------------------------------------------------------------- 48h transfer-in lock

    function test_TransferInLock_48h_BlockedAt0h_24h_47h_UnlocksAt48h() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether); // whale

        uint256 t0 = vm.getBlockTimestamp();
        vm.prank(alice);
        token.transfer(bob, 1_000_000e18);
        assertEq(token.lockedTransferInBalance(bob), 1_000_000e18);

        bytes memory lockedErr =
            abi.encodeWithSelector(PPPToken.InsufficientEligibleBalance.selector, bob, 1e18, 0);

        // 0h
        assertEq(token.eligibleBalance(bob), 0, "locked at 0h");
        _expectSellRevert(bob, token, key, 1e18, lockedErr);

        // 24h
        vm.warp(t0 + 24 hours);
        assertEq(token.eligibleBalance(bob), 0, "locked at 24h");
        assertEq(token.lockedTransferInBalance(bob), 1_000_000e18);
        _expectSellRevert(bob, token, key, 1e18, lockedErr);

        // 47h
        vm.warp(t0 + 47 hours);
        assertEq(token.eligibleBalance(bob), 0, "locked at 47h");
        _expectSellRevert(bob, token, key, 1e18, lockedErr);

        // 48h - 1s: still locked (exact boundary)
        vm.warp(t0 + 48 hours - 1);
        assertEq(token.eligibleBalance(bob), 0, "locked at 48h - 1s");
        _expectSellRevert(bob, token, key, 1e18, lockedErr);

        // 48h: unlocked cleanly
        vm.warp(t0 + 48 hours);
        assertEq(token.lockedTransferInBalance(bob), 0, "unlocked at 48h");
        assertEq(token.eligibleBalance(bob), 1_000_000e18);

        // 1,000,000 < 2M so 10% applies: 100,000
        _expectSellRevert(
            bob,
            token,
            key,
            100_000e18 + 1,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, bob, 100_000e18 + 1, 100_000e18)
        );
        _sellExactIn(bob, token, key, 100_000e18);
    }

    /// Normal pool buyers are NOT subject to the transfer-in lock: they can sell up to 10% immediately.
    function test_PoolBuyer_SellsImmediatelyUpToTenPercent() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether);
        assertLt(bought, 2_000_000e18);
        assertEq(token.lockedTransferInBalance(alice), 0);
        assertEq(token.eligibleBalance(alice), bought);

        uint256 cap = (bought * 1000) / 10_000;
        _expectSellRevert(
            alice, token, key, cap + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, cap + 1, cap)
        );
        uint256 ethOut = _sellExactIn(alice, token, key, cap);
        assertGt(ethOut, 0, "pool buyer sells 10% in the same block");
    }

    /// Ring-buffer: 9 buckets x 6h. Transfers every 6h for 4 days must never unlock early or collide,
    /// and each tranche unlocks exactly 48h after it arrived.
    function test_RingBuffer_StaggeredTransfers_NoBucketCollision_ExactUnlock() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether);

        uint256 t0 = vm.getBlockTimestamp();
        uint256 n = 16; // 16 transfers spaced 6h apart = 90h span, wraps the 9-bucket ring ~1.8x
        uint256 amt = 10_000e18;
        for (uint256 i = 0; i < n; i++) {
            vm.warp(t0 + i * 6 hours);
            vm.prank(alice);
            token.transfer(bob, amt);
        }

        // Forward-only checks (never warp backwards): from the last transfer onward, hour by hour.
        // At time t, tranche i (arrived at t0 + 6h*i) is locked iff t < t0 + 6h*i + 48h.
        uint256 lastTransfer = t0 + (n - 1) * 6 hours;
        for (uint256 t = lastTransfer; t <= t0 + (n - 1) * 6 hours + 48 hours + 6 hours; t += 1 hours) {
            vm.warp(t);
            uint256 unlocked;
            for (uint256 i = 0; i < n; i++) {
                if (t >= t0 + i * 6 hours + 48 hours) unlocked++;
            }
            assertEq(token.balanceOf(bob), n * amt);
            assertEq(token.lockedTransferInBalance(bob), (n - unlocked) * amt, "locked mismatch (bucket collision?)");
            assertEq(token.eligibleBalance(bob), unlocked * amt);
        }
    }

    /// Ring-buffer worst case: new transfer lands in the bucket of a lock that expired 1s earlier
    /// (minimum reuse gap = 8 * 6h + 1s = 48h + 1s). The stale bucket must be overwritten, not merged.
    function test_RingBuffer_StaleBucketReuse_OneSecondAfterExpiry() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether);

        // Align so the first lock's expiry sits exactly on a 6h bucket boundary.
        uint256 e0 = ((vm.getBlockTimestamp() + 48 hours) / 21_600 + 1) * 21_600;
        uint256 t0 = e0 - 48 hours;
        vm.warp(t0);
        vm.prank(alice);
        token.transfer(bob, 5_000e18);
        assertEq(token.lockedTransferInBalance(bob), 5_000e18);

        // Second transfer whose expiry is exactly 9 buckets (54h) after e0 -> same bucket index.
        // It arrives at e0 + 54h - 48h = e0 + 6h = first expiry + 6h. Use the earliest same-index case instead:
        // expiry = e0 + 8*6h = e0 + 48h -> arrival = e0 + 1s? expiry2 = arrival2 + 48h; want floor(expiry2/6h) = floor(e0/6h) + 8
        // => expiry2 >= e0 + 48h => arrival2 >= e0.
        vm.warp(e0); // first lock expires exactly now
        assertEq(token.lockedTransferInBalance(bob), 0, "first lock expired at 48h");
        vm.prank(alice);
        token.transfer(bob, 7_000e18);
        assertEq(token.lockedTransferInBalance(bob), 7_000e18, "stale bucket overwritten, amounts not merged");
        assertEq(token.balanceOf(bob), 12_000e18);

        vm.warp(e0 + 48 hours - 1);
        assertEq(token.lockedTransferInBalance(bob), 7_000e18, "second lock held full 48h");
        vm.warp(e0 + 48 hours);
        assertEq(token.lockedTransferInBalance(bob), 0);
        assertEq(token.eligibleBalance(bob), 12_000e18);
    }

    /// Same-bucket merge just BEFORE reuse would be stale: a transfer 1s before the first lock expires
    /// maps to a different bucket, so the first tranche still unlocks on time.
    function test_RingBuffer_AdjacentBucket_NoEarlyOrLateUnlock() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactIn(alice, key, 0.25 ether);

        uint256 e0 = ((vm.getBlockTimestamp() + 48 hours) / 21_600 + 1) * 21_600;
        uint256 t0 = e0 - 48 hours;
        vm.warp(t0);
        vm.prank(alice);
        token.transfer(bob, 5_000e18);

        vm.warp(e0 - 1); // 1s before first expiry; expiry2 = e0 - 1 + 48h -> bucket index differs by 8
        vm.prank(alice);
        token.transfer(bob, 7_000e18);
        assertEq(token.lockedTransferInBalance(bob), 12_000e18);

        vm.warp(e0);
        assertEq(token.lockedTransferInBalance(bob), 7_000e18, "first tranche unlocked exactly at 48h");
        vm.warp(e0 - 1 + 48 hours - 1);
        assertEq(token.lockedTransferInBalance(bob), 7_000e18);
        vm.warp(e0 - 1 + 48 hours);
        assertEq(token.lockedTransferInBalance(bob), 0, "second tranche unlocked exactly at its 48h");
    }
}
