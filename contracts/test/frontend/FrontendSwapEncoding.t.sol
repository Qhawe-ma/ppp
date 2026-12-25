// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {PPPTestBase} from "../helpers/PPPTestBase.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";

struct ExactInputSingleParams {
    PoolKey poolKey;
    bool zeroForOne;
    uint128 amountIn;
    uint128 amountOutMinimum;
    bytes hookData;
}

interface IPermit2Like {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

interface IUniversalRouterLike {
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
}

interface IV4QuoterLike {
    struct PoolKeyQ {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }
    struct QuoteExactSingleParams {
        PoolKeyQ poolKey;
        bool zeroForOne;
        uint128 exactAmount;
        bytes hookData;
    }
    function quoteExactInputSingle(QuoteExactSingleParams memory params)
        external
        returns (uint256 amountOut, uint256 gasEstimate);
}

/// @notice Verifies the exact calldata layout produced by src/lib/swap.ts against the LIVE
///         UniversalRouter and V4Quoter on a Robinhood Chain mainnet fork.
contract FrontendSwapEncodingTest is PPPTestBase {
    address constant UR = 0x8876789976dEcBfCbBbe364623C63652db8C0904;
    address constant PERMIT_2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    IV4QuoterLike constant QUOTER_ = IV4QuoterLike(0x8Dc178eFB8111BB0973Dd9d722ebeFF267c98F94);

    function setUp() public {
        _setUpForkAndProtocol();
    }

    function _key(address token) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: 0,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
    }

    /// @dev Mirrors buildV4ExactInSwap(): command 0x10, actions 0x06 0x0c 0x0f,
    ///      params (PoolKey, zeroForOne, amountIn, amountOutMin, hookData), SETTLE_ALL, TAKE_ALL.
    function _build(address token, bool zeroForOne, uint128 amountIn, uint128 minOut)
        internal
        view
        returns (bytes memory commands, bytes[] memory inputs)
    {
        PoolKey memory key = _key(token);
        bytes memory actions = abi.encodePacked(uint8(0x06), uint8(0x0c), uint8(0x0f));
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(ExactInputSingleParams({poolKey: key, zeroForOne: zeroForOne, amountIn: amountIn, amountOutMinimum: minOut, hookData: ""}));
        if (zeroForOne) {
            params[1] = abi.encode(address(0), uint256(amountIn));
            params[2] = abi.encode(token, uint256(minOut));
        } else {
            params[1] = abi.encode(token, uint256(amountIn));
            params[2] = abi.encode(address(0), uint256(minOut));
        }
        inputs = new bytes[](1);
        inputs[0] = abi.encode(actions, params);
        commands = abi.encodePacked(uint8(0x10));
    }

    function _quote(address token, bool zeroForOne, uint128 amountIn) internal returns (uint256 out) {
        (out,) = QUOTER_.quoteExactInputSingle(
            IV4QuoterLike.QuoteExactSingleParams({
                poolKey: IV4QuoterLike.PoolKeyQ(address(0), token, 0, 60, address(hook)),
                zeroForOne: zeroForOne,
                exactAmount: amountIn,
                hookData: ""
            })
        );
    }

    function test_FrontendEncoding_BuyAndSellThroughLiveUniversalRouter() public {
        (PPPToken token,,) = _launch(300, IPPPHook.CreatorTaxMode.CREATOR);

        uint128 buyIn = 0.05 ether;
        uint256 quoted = _quote(address(token), true, buyIn);
        emit log_named_uint("quoter buy out", quoted);

        (bytes memory cmds, bytes[] memory inputs) = _build(address(token), true, buyIn, uint128((quoted * 99) / 100));
        vm.prank(alice, alice);
        IUniversalRouterLike(UR).execute{value: buyIn}(cmds, inputs, block.timestamp + 600);
        uint256 got = token.balanceOf(alice);
        emit log_named_uint("buy received", got);
        assertGt(got, 0, "buy failed");
        assertApproxEqRel(got, quoted, 1e15, "buy differs from quote");
        assertEq(token.pumpPace(alice), got / token.PACE_DAYS() > token.PACE_CAP() ? token.PACE_CAP() : got / token.PACE_DAYS(), "router buy must credit Pump Pace to recipient");
        assertEq(token.pumpPace(UR), 0, "UniversalRouter must hold 0 Pump Pace after buy");
        assertEq(token.pumpPace(address(POOL_MANAGER)), 0, "PoolManager must hold 0 Pump Pace");

        uint128 sellIn = uint128(got / 100); // 1% of bag, inside 1/30 Pump Pace
        vm.startPrank(alice, alice);
        IERC20(address(token)).approve(PERMIT_2, type(uint256).max);
        IPermit2Like(PERMIT_2).approve(address(token), UR, type(uint160).max, uint48(block.timestamp + 30 days));
        vm.stopPrank();

        uint256 quotedSell = _quote(address(token), false, sellIn);
        uint256 ethBefore = alice.balance;
        (cmds, inputs) = _build(address(token), false, sellIn, uint128((quotedSell * 99) / 100));
        vm.prank(alice, alice);
        IUniversalRouterLike(UR).execute(cmds, inputs, block.timestamp + 600);
        emit log_named_uint("sell ETH received", alice.balance - ethBefore);
        emit log_named_uint("quoter sell out ", quotedSell);
        assertGt(alice.balance, ethBefore, "sell failed");
        assertEq(token.balanceOf(alice), got - sellIn);
    }
}
