// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {IERC20Minimal} from "@uniswap/v4-core/interfaces/external/IERC20Minimal.sol";

import {IAggregatorV3} from "../../src/interfaces/IAggregatorV3.sol";
import {IPPPHook} from "../../src/interfaces/IPPPHook.sol";
import {IPPPFactory} from "../../src/interfaces/IPPPFactory.sol";
import {PPPFeeVault} from "../../src/PPPFeeVault.sol";
import {PPPHook} from "../../src/PPPHook.sol";
import {PPPFactory} from "../../src/PPPFactory.sol";
import {PPPToken} from "../../src/PPPToken.sol";
import {PPPMath} from "../../src/libraries/PPPMath.sol";
import {HookMiner} from "../../src/libraries/HookMiner.sol";

/// @dev Models GMGN & direct UniversalRouter: User -> PoolManager on sells, PoolManager -> User on buys.
contract DirectV4Router is IUnlockCallback {
    IPoolManager public immutable manager;

    constructor(IPoolManager m) {
        manager = m;
    }

    receive() external payable {}

    function swap(PoolKey memory key, SwapParams memory params, address payer, address recipient)
        external
        payable
        returns (BalanceDelta delta)
    {
        bytes memory res = manager.unlock(abi.encode(key, params, payer, recipient));
        delta = abi.decode(res, (BalanceDelta));
        uint256 leftover = address(this).balance;
        if (leftover > 0) {
            (bool ok,) = msg.sender.call{value: leftover}("");
            require(ok, "refund failed");
        }
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "not PM");
        (PoolKey memory key, SwapParams memory params, address payer, address recipient) =
            abi.decode(data, (PoolKey, SwapParams, address, address));

        BalanceDelta delta = manager.swap(key, params, "");
        int128 a0 = delta.amount0();
        int128 a1 = delta.amount1();

        if (a0 < 0) {
            manager.settle{value: uint256(uint128(-a0))}();
        }
        if (a1 < 0) {
            manager.sync(key.currency1);
            IERC20Minimal(Currency.unwrap(key.currency1)).transferFrom(payer, address(manager), uint256(uint128(-a1)));
            manager.settle();
        }
        if (a0 > 0) {
            manager.take(key.currency0, recipient, uint256(uint128(a0)));
        }
        if (a1 > 0) {
            manager.take(key.currency1, recipient, uint256(uint128(a1)));
        }
        return abi.encode(delta);
    }
}

/// @dev Models intermediate-hop aggregators (wrapper 0xd6d35b -> UniversalRouter, OKX DexRouter, buy-side routers):
///      Sells: User -> Router -> PoolManager; Buys: PoolManager -> Router -> User.
contract IntermediateV4Router is IUnlockCallback {
    IPoolManager public immutable manager;

    constructor(IPoolManager m) {
        manager = m;
    }

    receive() external payable {}

    function buyViaRouter(PoolKey memory key, uint256 ethIn, address recipient) external payable returns (uint256 tokOut) {
        require(msg.value >= ethIn, "ethIn");
        bytes memory res = manager.unlock(
            abi.encode(
                uint8(0),
                abi.encode(
                    key,
                    SwapParams({
                        zeroForOne: true,
                        amountSpecified: -int256(ethIn),
                        sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
                    }),
                    msg.sender,
                    recipient
                )
            )
        );
        tokOut = abi.decode(res, (uint256));
    }

    function sellViaRouter(PoolKey memory key, uint256 tokIn, address seller, address recipient)
        external
        returns (uint256 ethOut)
    {
        // Step 1: pull User -> Router (intermediate hop!)
        IERC20Minimal(Currency.unwrap(key.currency1)).transferFrom(seller, address(this), tokIn);
        // Step 2: swap & settle Router -> PoolManager
        bytes memory res = manager.unlock(
            abi.encode(
                uint8(1),
                abi.encode(
                    key,
                    SwapParams({
                        zeroForOne: false,
                        amountSpecified: -int256(tokIn),
                        sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
                    }),
                    recipient
                )
            )
        );
        ethOut = abi.decode(res, (uint256));
    }

    /// @dev Sequential multicall: User1 -> Router -> PM (clears transient), then User2 -> Router -> PM in SAME tx.
    function sequentialMulticallSell(
        PoolKey memory key,
        address seller1,
        uint256 amt1,
        address seller2,
        uint256 amt2
    ) external {
        this.sellViaRouter(key, amt1, seller1, seller1);
        this.sellViaRouter(key, amt2, seller2, seller2);
    }

    /// @dev Interleaved/mixed-originator spoofing: User1 -> Router AND User2 -> Router before Router -> PM.
    function mixedOriginatorSell(
        PoolKey memory key,
        address seller1,
        uint256 amt1,
        address seller2,
        uint256 amt2
    ) external {
        IERC20Minimal tok = IERC20Minimal(Currency.unwrap(key.currency1));
        tok.transferFrom(seller1, address(this), amt1);
        tok.transferFrom(seller2, address(this), amt2);
        manager.unlock(
            abi.encode(
                uint8(1),
                abi.encode(
                    key,
                    SwapParams({
                        zeroForOne: false,
                        amountSpecified: -int256(amt1 + amt2),
                        sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
                    }),
                    seller1
                )
            )
        );
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "not PM");
        (uint8 mode, bytes memory inner) = abi.decode(data, (uint8, bytes));
        if (mode == 0) {
            (PoolKey memory key, SwapParams memory params,, address recipient) =
                abi.decode(inner, (PoolKey, SwapParams, address, address));
            BalanceDelta delta = manager.swap(key, params, "");
            if (delta.amount0() < 0) manager.settle{value: uint256(uint128(-delta.amount0()))}();
            uint256 tokOut = uint256(uint128(delta.amount1()));
            // Take PoolManager -> Router, then forward Router -> User
            manager.take(key.currency1, address(this), tokOut);
            IERC20Minimal(Currency.unwrap(key.currency1)).transfer(recipient, tokOut);
            return abi.encode(tokOut);
        } else {
            (PoolKey memory key, SwapParams memory params, address recipient) =
                abi.decode(inner, (PoolKey, SwapParams, address));
            BalanceDelta delta = manager.swap(key, params, "");
            if (delta.amount1() < 0) {
                manager.sync(key.currency1);
                IERC20Minimal(Currency.unwrap(key.currency1)).transfer(address(manager), uint256(uint128(-delta.amount1())));
                manager.settle();
            }
            uint256 ethOut = uint256(uint128(delta.amount0()));
            if (ethOut > 0) manager.take(key.currency0, recipient, ethOut);
            return abi.encode(ethOut);
        }
    }
}

/// @dev Models a smart-contract wallet (Gnosis Safe / ERC-4337) holding tokens across transactions.
contract SmartContractWallet {
    receive() external payable {}

    function approveToken(address token, address spender, uint256 amount) external {
        IERC20Minimal(token).approve(spender, amount);
    }

    function buy(DirectV4Router router, PoolKey memory key, uint256 ethIn) external payable returns (BalanceDelta) {
        return router.swap{value: ethIn}(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            address(this),
            address(this)
        );
    }

    function sell(DirectV4Router router, PoolKey memory key, uint256 tokIn) external returns (BalanceDelta) {
        return router.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(tokIn), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            address(this),
            address(this)
        );
    }
}

/// @dev Models a reverting creator contract to verify pull-over-push in PPPFeeVault never blocks swaps.
contract RevertingCreator {
    function launch(PPPFactory factory, IPPPFactory.LaunchParams calldata p)
        external
        payable
        returns (address token, PoolId poolId)
    {
        return factory.launchToken{value: msg.value}(p);
    }

    receive() external payable {
        revert("creator refuses ETH push");
    }
}

/// @dev Helper to test unauthorized LP add / remove and shadow v4 pools.
contract LiquidityAndShadowHelper is IUnlockCallback {
    IPoolManager public immutable manager;

    constructor(IPoolManager m) {
        manager = m;
    }

    receive() external payable {}

    function addLiquidity(PoolKey memory key, ModifyLiquidityParams memory p) external payable {
        manager.unlock(abi.encode(uint8(0), abi.encode(key, p)));
    }

    function removeLiquidity(PoolKey memory key, ModifyLiquidityParams memory p) external {
        manager.unlock(abi.encode(uint8(1), abi.encode(key, p)));
    }

    function flashTakeAndSettle(Currency token, uint256 amount) external {
        manager.unlock(abi.encode(uint8(2), abi.encode(token, amount)));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "not PM");
        (uint8 mode, bytes memory inner) = abi.decode(data, (uint8, bytes));
        if (mode == 0 || mode == 1) {
            (PoolKey memory key, ModifyLiquidityParams memory p) = abi.decode(inner, (PoolKey, ModifyLiquidityParams));
            (BalanceDelta d,) = manager.modifyLiquidity(key, p, "");
            if (d.amount0() < 0) manager.settle{value: uint256(uint128(-d.amount0()))}();
            if (d.amount1() < 0) {
                manager.sync(key.currency1);
                IERC20Minimal(Currency.unwrap(key.currency1)).transfer(address(manager), uint256(uint128(-d.amount1())));
                manager.settle();
            }
            if (d.amount0() > 0) manager.take(key.currency0, address(this), uint256(uint128(d.amount0())));
            if (d.amount1() > 0) manager.take(key.currency1, address(this), uint256(uint128(d.amount1())));
        } else {
            (Currency token, uint256 amount) = abi.decode(inner, (Currency, uint256));
            manager.take(token, address(this), amount);
            manager.sync(token);
            IERC20Minimal(Currency.unwrap(token)).transfer(address(manager), amount);
            manager.settle();
        }
        return "";
    }
}

abstract contract PPPTestBase is Test {
    using PoolIdLibrary for PoolKey;

    IPoolManager constant POOL_MANAGER = IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951);
    IAggregatorV3 constant CHAINLINK_ETH_USD = IAggregatorV3(0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9);
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    address treasury = makeAddr("treasury");
    address creator = makeAddr("creator");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    PPPFeeVault feeVault;
    PPPHook hook;
    PPPFactory factory;
    DirectV4Router directRouter;
    IntermediateV4Router interRouter;
    LiquidityAndShadowHelper liqHelper;

    function _setUpForkAndProtocol() internal {
        vm.createSelectFork("https://rpc.mainnet.chain.robinhood.com");
        assertEq(block.chainid, 4663, "must be Robinhood Chain Mainnet 4663");

        feeVault = new PPPFeeVault(treasury, POOL_MANAGER);

        uint160 flags = uint160(
            Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
                | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        );
        bytes memory constructorArgs = abi.encode(POOL_MANAGER, feeVault, address(this));
        (address expectedHook, bytes32 salt) = HookMiner.find(address(this), flags, type(PPPHook).creationCode, constructorArgs);
        hook = new PPPHook{salt: salt}(POOL_MANAGER, feeVault, address(this));
        assertEq(address(hook), expectedHook, "CREATE2 hook address mismatch");

        factory = new PPPFactory(POOL_MANAGER, hook, CHAINLINK_ETH_USD, treasury);
        feeVault.setHook(address(hook));
        hook.setFactory(address(factory));
        feeVault.setFactory(address(factory));

        directRouter = new DirectV4Router(POOL_MANAGER);
        interRouter = new IntermediateV4Router(POOL_MANAGER);
        liqHelper = new LiquidityAndShadowHelper(POOL_MANAGER);

        vm.deal(creator, 100 ether);
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    function _launch(uint16 taxBps, IPPPHook.CreatorTaxMode mode)
        internal
        returns (PPPToken token, PoolKey memory key, PoolId poolId)
    {
        uint256 fee = factory.getLaunchFeeWei();
        vm.prank(creator);
        (address tokAddr, PoolId pid) = factory.launchToken{value: fee}(
            IPPPFactory.LaunchParams({
                name: "Player Pump Player",
                symbol: "PPP",
                metadataURI: "ipfs://ppp-test",
                creatorTaxBps: taxBps,
                taxMode: mode
            })
        );
        token = PPPToken(tokAddr);
        poolId = pid;
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(tokAddr),
            fee: 0,
            tickSpacing: PPPMath.TICK_SPACING,
            hooks: IHooks(address(hook))
        });
    }

    function _buyExactIn(address user, PoolKey memory key, uint256 ethIn) internal returns (uint256 tokOut) {
        vm.prank(user);
        BalanceDelta d = directRouter.swap{value: ethIn}(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            user,
            user
        );
        tokOut = uint256(int256(d.amount1()));
    }

    function _sellExactIn(address user, PPPToken token, PoolKey memory key, uint256 tokIn)
        internal
        returns (uint256 ethOut)
    {
        vm.startPrank(user);
        token.approve(address(directRouter), tokIn);
        BalanceDelta d = directRouter.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(tokIn), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            user,
            user
        );
        vm.stopPrank();
        ethOut = uint256(int256(d.amount0()));
    }
}
