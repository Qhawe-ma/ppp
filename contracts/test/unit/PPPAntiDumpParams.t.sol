// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";

import {PPPTestBase} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";

/// @notice Explicit coverage for the Pump Pace parameters:
///         1/30 daily Pump Pace capped at 333,333 / 24h, 100-token dust exit, no 48h transfer-in lock.
contract PPPAntiDumpParamsTest is PPPTestBase {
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
        returns (uint256 pace, uint256 sold, uint256 rem, bool dust)
    {
        (, pace, sold, rem,, dust) = token.getDailySellStatus(u);
    }

    function test_Constants_PumpPace() public {
        (PPPToken token,,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        assertEq(token.PACE_DAYS(), 30, "1/30 per day");
        assertEq(token.PACE_CAP(), 333_333e18, "333,333/day cap replaces 200k");
        assertEq(token.DUST_THRESHOLD(), 100e18);
        assertEq(token.DAILY_WINDOW(), 24 hours, "sell window stays rolling 24h");
    }

    function test_PumpPace_HolderUnder10M() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bought = _buyExactIn(alice, key, 0.0003 ether); // ~98k tokens
        assertGt(bought, 100e18);
        assertLt(bought, 10_000_000e18);

        uint256 pace = bought / token.PACE_DAYS();
        (uint256 sPace, uint256 sold, uint256 rem, bool dust) = _status(token, alice);
        assertEq(sPace, pace);
        assertEq(sold, 0);
        assertEq(rem, pace);
        assertFalse(dust);

        _expectSellRevert(
            alice, token, key, pace + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, pace + 1, pace)
        );
        _sellExactIn(alice, token, key, pace);
        assertEq(token.pumpPaceRemaining(alice), 0);
    }

    function testFuzz_PumpPace_HolderUnder10M(uint256 bal) public {
        bal = bound(bal, 101e18, 9_999_990e18);
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, bal, 1 ether);
        assertEq(token.balanceOf(alice), bal);

        uint256 pace = bal / token.PACE_DAYS();
        assertEq(token.pumpPace(alice), pace);

        _expectSellRevert(
            alice, token, key, pace + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, pace + 1, pace)
        );
        _sellExactIn(alice, token, key, pace);
        // Linear exit: pace remains unchanged after selling (as long as bal > 0)
        assertEq(token.pumpPace(alice), pace);
    }

    function test_PumpPaceCapBoundary_At10M() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 10_000_000e18, 2 ether);

        assertEq(token.pumpPace(alice), 333_333e18);
        _expectSellRevert(
            alice,
            token,
            key,
            333_333e18 + 1,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, 333_333e18 + 1, 333_333e18)
        );
        _sellExactIn(alice, token, key, 333_333e18);
        assertEq(token.pumpPace(alice), 333_333e18);
    }

    function testFuzz_FlatPaceCap_HolderAtOrAbove10M(uint256 bal) public {
        bal = bound(bal, 10_000_000e18, 50_000_000e18);
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, bal, 10 ether);

        assertEq(token.pumpPace(alice), 333_333e18);
        _expectSellRevert(
            alice,
            token,
            key,
            333_333e18 + 1,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, 333_333e18 + 1, 333_333e18)
        );
        _sellExactIn(alice, token, key, 333_333e18);
    }

    function test_DustExit_Exactly100_SellsEverything() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 100e18, 0.01 ether);

        (,,, bool dust) = _status(token, alice);
        assertTrue(dust);
        assertEq(token.pumpPaceRemaining(alice), 100e18);

        _sellExactIn(alice, token, key, 100e18);
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
    }

    function test_DustExit_Above100_EnforcesPumpPace() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        uint256 bal = 100e18 + 1;
        _buyExactOut(alice, key, bal, 0.01 ether);

        (,,, bool dust) = _status(token, alice);
        assertFalse(dust);
        uint256 pace = bal / token.PACE_DAYS();

        _expectSellRevert(
            alice, token, key, bal, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, bal, pace)
        );
        _expectSellRevert(
            alice, token, key, pace + 1, abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, alice, pace + 1, pace)
        );
        _sellExactIn(alice, token, key, pace);
    }

    function testFuzz_DustExit_AtOrBelow100(uint256 bal) public {
        bal = bound(bal, 1, 100e18);
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, bal, 0.01 ether);

        (,,, bool dust) = _status(token, alice);
        assertTrue(dust);
        _sellExactIn(alice, token, key, bal);
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.pumpPace(alice), 0);
    }

    function test_TransferredTokens_No48hLock_SellAtInheritedPace() public {
        (PPPToken token, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);
        _buyExactOut(alice, key, 1_000_000e18, 1 ether);

        vm.prank(alice);
        token.transfer(bob, 1_000_000e18);

        uint256 expectedPace = uint256(1_000_000e18) / token.PACE_DAYS();
        assertEq(token.pumpPace(alice), 0);
        assertEq(token.pumpPace(bob), expectedPace);

        // Immediately sellable at inherited pace (no 48h lock!)
        _expectSellRevert(
            bob,
            token,
            key,
            expectedPace + 1,
            abi.encodeWithSelector(PPPToken.DailySellCapExceeded.selector, bob, expectedPace + 1, expectedPace)
        );
        _sellExactIn(bob, token, key, expectedPace);
    }
}
