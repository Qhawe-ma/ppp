// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";

import {PPPTestBase, DirectV4Router, IntermediateV4Router} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";

/// @dev Stateful Foundry invariant handler exercising buys, direct sells, intermediate-router sells,
///      wallet-to-wallet transfers, and time warps across multiple actors.
contract PPPHandler is Test {
    PPPToken public immutable token;
    DirectV4Router public immutable directRouter;
    IntermediateV4Router public immutable interRouter;
    PoolKey public key;

    address[4] public actors;
    bool public violatedTransferPaceSum;
    bool public violatedSellCap;
    bool public violatedRouterPace;

    constructor(PPPToken token_, DirectV4Router dr_, IntermediateV4Router ir_, PoolKey memory key_) {
        token = token_;
        directRouter = dr_;
        interRouter = ir_;
        key = key_;

        actors[0] = makeAddr("inv_actor_0");
        actors[1] = makeAddr("inv_actor_1");
        actors[2] = makeAddr("inv_actor_2");
        actors[3] = makeAddr("inv_actor_3");
        for (uint256 i = 0; i < 4; i++) {
            vm.deal(actors[i], 50 ether);
            vm.startPrank(actors[i]);
            token.approve(address(directRouter), type(uint256).max);
            token.approve(address(interRouter), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _totalActorPace() internal view returns (uint256 sum) {
        for (uint256 i = 0; i < 4; i++) {
            sum += token.pumpPace(actors[i]);
        }
    }

    function buy(uint256 actorSeed, uint96 rawEth) external {
        address u = actors[actorSeed % 4];
        uint256 ethIn = bound(uint256(rawEth), 0.0001 ether, 0.2 ether);
        if (u.balance < ethIn) return;
        vm.prank(u);
        directRouter.swap{value: ethIn}(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            u,
            u
        );
        if (token.pumpPace(address(directRouter)) != 0) violatedRouterPace = true;
    }

    function sell(uint256 actorSeed, uint256 rawAmt, bool viaInterRouter) external {
        address u = actors[actorSeed % 4];
        uint256 bal = token.balanceOf(u);
        if (bal == 0) return;

        uint256 amt = bound(rawAmt, 1, bal);
        uint256 allowedBefore = token.pumpPaceRemaining(u);

        bool succeeded;
        if (viaInterRouter) {
            try interRouter.sellViaRouter(key, amt, u, u) {
                succeeded = true;
            } catch {}
        } else {
            vm.prank(u);
            try directRouter.swap(
                key,
                SwapParams({zeroForOne: false, amountSpecified: -int256(amt), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
                u,
                u
            ) {
                succeeded = true;
            } catch {}
        }

        if (succeeded) {
            if (amt > allowedBefore) violatedSellCap = true;
            if (token.pumpPace(address(interRouter)) != 0) violatedRouterPace = true;
        }
    }

    function transferBetween(uint256 fromSeed, uint256 toSeed, uint256 rawAmt) external {
        address f = actors[fromSeed % 4];
        address t = actors[toSeed % 4];
        uint256 bal = token.balanceOf(f);
        if (bal == 0 || f == t) return;
        uint256 amt = bound(rawAmt, 1, bal);

        uint256 sumBefore = _totalActorPace();
        vm.prank(f);
        token.transfer(t, amt);
        uint256 sumAfter = _totalActorPace();

        if (sumAfter > sumBefore) violatedTransferPaceSum = true;
    }

    function warpTime(uint32 delta) external {
        vm.warp(block.timestamp + bound(uint256(delta), 60, 2 days));
    }
}

contract PPPInvariantTest is PPPTestBase {
    PPPToken invToken;
    PoolKey invKey;
    PPPHandler handler;

    function setUp() public {
        _setUpForkAndProtocol();
        (invToken, invKey,) = _launch(200, IPPPHook.CreatorTaxMode.HOLDERS_BURN);
        handler = new PPPHandler(invToken, directRouter, interRouter, invKey);
        targetContract(address(handler));
        targetSender(address(this));
    }

    function invariant_PumpPaceCoreSafety() public view {
        assertFalse(handler.violatedSellCap(), "wallet exceeded pumpPaceRemaining");
        assertFalse(handler.violatedTransferPaceSum(), "sum of pumpPace increased via transfer");
        assertFalse(handler.violatedRouterPace(), "router held nonzero pumpPace");

        assertEq(invToken.pumpPace(address(POOL_MANAGER)), 0, "PoolManager must hold 0 pace");
        assertEq(invToken.pumpPace(invToken.DEAD()), 0, "DEAD must hold 0 pace");
        assertEq(invToken.pumpPace(address(factory)), 0, "factory must hold 0 pace");
        assertEq(invToken.pumpPace(address(hook)), 0, "hook must hold 0 pace");

        for (uint256 i = 0; i < 4; i++) {
            address a = handler.actors(i);
            if (invToken.balanceOf(a) == 0) {
                assertEq(invToken.pumpPace(a), 0, "zero balance must have zero pace");
            }
        }
        assertEq(invToken.balanceOf(address(factory)), 0, "factory must hold 0 tokens");
        assertEq(invToken.balanceOf(address(hook)), 0, "hook must hold 0 tokens");
    }

    function test_SybilSplitEmpiricalBound() public {
        (PPPToken tok, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // With no PACE_CAP, 10 wallets each get bought/30 — identical combined pace to 1 wallet buying the sum.
        uint256 numWallets = 10;
        uint256 totalBought;
        uint256 totalSoldDay0;
        for (uint256 i = 0; i < numWallets; i++) {
            address sybil = makeAddr(string.concat("sybil_", vm.toString(i)));
            vm.deal(sybil, 1 ether);
            uint256 bought = _buyExactIn(sybil, key, 0.08 ether);
            uint256 pace = bought / tok.PACE_DAYS();
            assertEq(tok.pumpPace(sybil), pace);
            _sellExactIn(sybil, tok, key, pace);
            totalBought += bought;
            totalSoldDay0 += pace;
        }
        assertApproxEqAbs(totalSoldDay0, totalBought / tok.PACE_DAYS(), numWallets);
    }
}
