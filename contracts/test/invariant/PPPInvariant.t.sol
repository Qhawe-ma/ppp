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
    mapping(address => uint256) public ghostWindowStart;
    mapping(address => uint256) public ghostWindowSold;
    mapping(address => uint256) public ghostWindowCap;
    bool public violatedCap;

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
    }

    function sell(uint256 actorSeed, uint256 rawAmt, bool viaInterRouter) external {
        address u = actors[actorSeed % 4];
        uint256 bal = token.balanceOf(u);
        if (bal == 0) return;

        uint256 amt = bound(rawAmt, 1, bal);
        uint256 preBal = bal;
        uint256 preElig = token.eligibleBalance(u);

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
            // Dust exit: preBal <= 100 tokens and amt <= preElig is explicitly allowed
            if (preBal <= token.DUST_THRESHOLD()) {
                if (amt > preElig) violatedCap = true;
                return;
            }
            if (ghostWindowStart[u] == 0 || block.timestamp >= ghostWindowStart[u] + 86_400) {
                ghostWindowStart[u] = block.timestamp;
                uint256 tenPct = (preElig * 1000) / 10_000;
                ghostWindowCap[u] = tenPct < 200_000e18 ? tenPct : 200_000e18;
                ghostWindowSold[u] = 0;
            }
            ghostWindowSold[u] += amt;
            if (ghostWindowSold[u] > ghostWindowCap[u] || ghostWindowSold[u] > 200_000e18) {
                violatedCap = true;
            }
        }
    }

    function transferBetween(uint256 fromSeed, uint256 toSeed, uint256 rawAmt) external {
        address f = actors[fromSeed % 4];
        address t = actors[toSeed % 4];
        uint256 bal = token.balanceOf(f);
        if (bal == 0 || f == t) return;
        uint256 amt = bound(rawAmt, 1, bal);
        vm.prank(f);
        token.transfer(t, amt);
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

    // Test #19a: Stateful invariant — no single wallet ever exceeds min(10% eligible, 200k) per 24h
    function invariant_SingleWalletNeverExceedsDailyCap() public view {
        assertFalse(handler.violatedCap(), "single wallet exceeded daily sell cap");
        for (uint256 i = 0; i < 4; i++) {
            address a = handler.actors(i);
            assertLe(invToken.lockedTransferInBalance(a), invToken.balanceOf(a), "locked > balance");
        }
        assertEq(invToken.balanceOf(address(factory)), 0, "factory must hold 0 tokens");
        assertEq(invToken.balanceOf(address(hook)), 0, "hook must hold 0 tokens");
    }

    // Test #19b: Empirical documentation of the block-0 multi-wallet Sybil launch-buy bound (Section 6.1)
    function test_SybilSplitEmpiricalBound() public {
        (PPPToken tok, PoolKey memory key,) = _launch(0, IPPPHook.CreatorTaxMode.NONE);

        // 10 distinct Sybil wallets each buy directly from the pool at block 0 -> each gets immediate eligibility
        uint256 numWallets = 10;
        uint256 totalSoldDay0;
        for (uint256 i = 0; i < numWallets; i++) {
            address sybil = makeAddr(string.concat("sybil_", vm.toString(i)));
            vm.deal(sybil, 1 ether);
            uint256 bought = _buyExactIn(sybil, key, 0.05 ether);
            assertGt(bought, 4_000_000e18); // each hits 200k hard cap
            _sellExactIn(sybil, tok, key, 200_000e18);
            totalSoldDay0 += 200_000e18;
        }
        // Documented theoretical bound: N wallets buying directly at launch can sell N * 200,000 tokens on Day 0
        assertEq(totalSoldDay0, numWallets * 200_000e18);
    }
}
