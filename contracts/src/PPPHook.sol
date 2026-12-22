// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "@uniswap/v4-core/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {FullMath} from "@uniswap/v4-core/libraries/FullMath.sol";
import {SafeCast} from "@uniswap/v4-core/libraries/SafeCast.sol";
import {IPPPHook} from "./interfaces/IPPPHook.sol";
import {IPPPFeeVault} from "./interfaces/IPPPFeeVault.sol";

/// @title PPPHook
/// @notice Singleton Uniswap v4 Hook enforcing permanent LP locks and fixed predictable swap fees:
///         - 1% (100 bps) fixed PPP launchpad fee in ETH -> PPPFeeVault (treasury)
///         - Optional immutable 0%-3% (0-300 bps) creator tax (max total swap fee 4% = 3% creator + 1% PPP):
///             * NONE: 0 bps
///             * CREATOR: ETH fee -> PPPFeeVault (pull-claimable by creator)
///             * HOLDERS_BURN: token fee burned to 0x...dEaD on every buy & sell across all 4 swap directions
contract PPPHook is IHooks, IPPPHook {
    using PoolIdLibrary for PoolKey;
    using SafeCast for uint256;

    uint16 public constant PPP_FEE_BPS = 100; // 1.00%
    uint16 public constant MAX_CREATOR_TAX_BPS = 300; // 3.00%
    uint256 public constant BPS_DENOM = 10_000;
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IPoolManager public immutable poolManager;
    IPPPFeeVault public immutable feeVault;
    address public immutable deployer;
    address public factory;

    mapping(PoolId => PoolConfig) private _poolConfigs;

    error ZeroAddress();
    error OnlyDeployer();
    error FactoryAlreadySet();
    error OnlyFactory();
    error OnlyPoolManager();
    error PoolAlreadyRegistered();
    error PoolNotRegistered();
    error InvalidCreatorTax(uint16 taxBps, CreatorTaxMode mode);
    error UnauthorizedLiquidityAdd();
    error LiquidityPermanentlyLocked();
    error UnsupportedHookCallback();

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        _;
    }

    /// @param wiringAdmin_ The ONLY address allowed to call setFactory() once. Passed explicitly because
    ///        CREATE2 deployments (e.g. via Foundry's canonical CREATE2 deployer) make msg.sender the
    ///        CREATE2 proxy, not the operator.
    constructor(IPoolManager poolManager_, IPPPFeeVault feeVault_, address wiringAdmin_) {
        if (address(poolManager_) == address(0) || address(feeVault_) == address(0) || wiringAdmin_ == address(0)) {
            revert ZeroAddress();
        }
        poolManager = poolManager_;
        feeVault = feeVault_;
        deployer = wiringAdmin_;

        // Verify deployed address encodes exact required hook permission bits.
        Hooks.validateHookPermissions(
            IHooks(address(this)),
            Hooks.Permissions({
                beforeInitialize: false,
                afterInitialize: false,
                beforeAddLiquidity: true,
                afterAddLiquidity: false,
                beforeRemoveLiquidity: true,
                afterRemoveLiquidity: false,
                beforeSwap: true,
                afterSwap: true,
                beforeDonate: false,
                afterDonate: false,
                beforeSwapReturnDelta: true,
                afterSwapReturnDelta: true,
                afterAddLiquidityReturnDelta: false,
                afterRemoveLiquidityReturnDelta: false
            })
        );
    }

    receive() external payable {}

    /// @notice One-time wiring of PPPFactory address. Permanently immutable once set.
    function setFactory(address factory_) external {
        if (msg.sender != deployer) revert OnlyDeployer();
        if (factory != address(0)) revert FactoryAlreadySet();
        if (factory_ == address(0)) revert ZeroAddress();
        factory = factory_;
    }

    /// @notice Register a newly launched PPP pool. Callable exclusively by PPPFactory.
    function registerPool(
        PoolId poolId,
        address token,
        address creator,
        uint16 creatorTaxBps,
        CreatorTaxMode taxMode
    ) external {
        if (msg.sender != factory) revert OnlyFactory();
        if (_poolConfigs[poolId].registered) revert PoolAlreadyRegistered();
        if (token == address(0) || creator == address(0)) revert ZeroAddress();

        if (taxMode == CreatorTaxMode.NONE) {
            if (creatorTaxBps != 0) revert InvalidCreatorTax(creatorTaxBps, taxMode);
        } else {
            if (creatorTaxBps == 0 || creatorTaxBps > MAX_CREATOR_TAX_BPS) {
                revert InvalidCreatorTax(creatorTaxBps, taxMode);
            }
        }

        _poolConfigs[poolId] = PoolConfig({
            token: token,
            creator: creator,
            creatorTaxBps: creatorTaxBps,
            taxMode: taxMode,
            registered: true,
            lpInitialized: false
        });

        emit PoolRegistered(poolId, token, creator, creatorTaxBps, taxMode);
    }

    function getPoolConfig(PoolId poolId) external view returns (PoolConfig memory) {
        return _poolConfigs[poolId];
    }

    // -------------------------------------------------------------------------
    // Liquidity Locks
    // -------------------------------------------------------------------------

    function beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) external onlyPoolManager returns (bytes4) {
        PoolId poolId = key.toId();
        PoolConfig storage cfg = _poolConfigs[poolId];
        if (!cfg.registered || sender != factory || cfg.lpInitialized) {
            revert UnauthorizedLiquidityAdd();
        }
        cfg.lpInitialized = true;
        return IHooks.beforeAddLiquidity.selector;
    }

    function beforeRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) external view onlyPoolManager returns (bytes4) {
        revert LiquidityPermanentlyLocked();
    }

    // -------------------------------------------------------------------------
    // 4-Way Return-Delta Fee Collection (exactIn/exactOut x buy/sell)
    // -------------------------------------------------------------------------

    function beforeSwap(address sender, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId poolId = key.toId();
        PoolConfig memory cfg = _poolConfigs[poolId];
        if (!cfg.registered) revert PoolNotRegistered();

        // Skip protocol & creator fees on PPPFeeVault's own $PPP buy-and-burn / daily pump swaps
        // to prevent recursive creditProtocolFee reentrancy and maximize chart pump impact.
        if (sender == address(feeVault)) {
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        bool exactIn = params.amountSpecified < 0;
        bool specifiedIs0 = (exactIn == params.zeroForOne);
        uint256 absSpec = exactIn ? uint256(-params.amountSpecified) : uint256(params.amountSpecified);

        if (specifiedIs0) {
            // Currency0 (ETH) is specified:
            //   - Buy ExactIn  (zeroForOne=true,  amountSpecified<0): fee = absSpec * ethFeeBps / 10000
            //   - Sell ExactOut(zeroForOne=false, amountSpecified>0): fee = absSpec * ethFeeBps / (10000 - ethFeeBps)
            uint256 ethFeeBps = _ethFeeBps(cfg);
            uint256 fee0 = exactIn
                ? FullMath.mulDiv(absSpec, ethFeeBps, BPS_DENOM)
                : FullMath.mulDiv(absSpec, ethFeeBps, BPS_DENOM - ethFeeBps);

            if (fee0 > 0) {
                poolManager.take(key.currency0, address(this), fee0);
                _forwardEthFee(poolId, cfg, fee0);
                return (IHooks.beforeSwap.selector, toBeforeSwapDelta(fee0.toInt128(), 0), 0);
            }
        } else {
            // Currency1 (PPPToken) is specified:
            //   - Sell ExactIn (zeroForOne=false, amountSpecified<0): burn = absSpec * burnBps / 10000
            //   - Buy ExactOut (zeroForOne=true,  amountSpecified>0): burn = absSpec * burnBps / (10000 - burnBps)
            if (cfg.taxMode == CreatorTaxMode.HOLDERS_BURN && cfg.creatorTaxBps > 0) {
                uint256 burnBps = cfg.creatorTaxBps;
                uint256 burnAmt = exactIn
                    ? FullMath.mulDiv(absSpec, burnBps, BPS_DENOM)
                    : FullMath.mulDiv(absSpec, burnBps, BPS_DENOM - burnBps);

                if (burnAmt > 0) {
                    poolManager.take(key.currency1, DEAD, burnAmt);
                    emit SwapFeesCollected(poolId, 0, 0, burnAmt);
                    return (IHooks.beforeSwap.selector, toBeforeSwapDelta(burnAmt.toInt128(), 0), 0);
                }
            }
        }

        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata
    ) external onlyPoolManager returns (bytes4, int128) {
        PoolId poolId = key.toId();
        PoolConfig memory cfg = _poolConfigs[poolId];
        if (!cfg.registered) revert PoolNotRegistered();

        if (sender == address(feeVault)) {
            return (IHooks.afterSwap.selector, 0);
        }

        bool exactIn = params.amountSpecified < 0;
        bool specifiedIs0 = (exactIn == params.zeroForOne);

        if (specifiedIs0) {
            // Currency1 (PPPToken) is unspecified:
            //   - Buy ExactIn  (delta.amount1() > 0): burn = amount1 * burnBps / 10000
            //   - Sell ExactOut(delta.amount1() < 0): burn = (-amount1) * burnBps / (10000 - burnBps)
            if (cfg.taxMode == CreatorTaxMode.HOLDERS_BURN && cfg.creatorTaxBps > 0) {
                int128 amt1 = delta.amount1();
                uint256 absAmt1 = amt1 >= 0 ? uint256(int256(amt1)) : uint256(-int256(amt1));
                uint256 burnBps = cfg.creatorTaxBps;
                uint256 burnAmt = amt1 >= 0
                    ? FullMath.mulDiv(absAmt1, burnBps, BPS_DENOM)
                    : FullMath.mulDiv(absAmt1, burnBps, BPS_DENOM - burnBps);

                if (burnAmt > 0) {
                    poolManager.take(key.currency1, DEAD, burnAmt);
                    emit SwapFeesCollected(poolId, 0, 0, burnAmt);
                    return (IHooks.afterSwap.selector, burnAmt.toInt128());
                }
            }
        } else {
            // Currency0 (ETH) is unspecified:
            //   - Sell ExactIn (delta.amount0() > 0): fee0 = amount0 * ethFeeBps / 10000
            //   - Buy ExactOut (delta.amount0() < 0): fee0 = (-amount0) * ethFeeBps / (10000 - ethFeeBps)
            int128 amt0 = delta.amount0();
            uint256 absAmt0 = amt0 >= 0 ? uint256(int256(amt0)) : uint256(-int256(amt0));
            uint256 ethFeeBps = _ethFeeBps(cfg);
            uint256 fee0 = amt0 >= 0
                ? FullMath.mulDiv(absAmt0, ethFeeBps, BPS_DENOM)
                : FullMath.mulDiv(absAmt0, ethFeeBps, BPS_DENOM - ethFeeBps);

            if (fee0 > 0) {
                poolManager.take(key.currency0, address(this), fee0);
                _forwardEthFee(poolId, cfg, fee0);
                return (IHooks.afterSwap.selector, fee0.toInt128());
            }
        }

        return (IHooks.afterSwap.selector, 0);
    }

    function _ethFeeBps(PoolConfig memory cfg) private pure returns (uint256) {
        if (cfg.taxMode == CreatorTaxMode.CREATOR) {
            return uint256(PPP_FEE_BPS) + uint256(cfg.creatorTaxBps);
        }
        return uint256(PPP_FEE_BPS);
    }

    function _forwardEthFee(PoolId poolId, PoolConfig memory cfg, uint256 totalEth) private {
        uint256 creatorEth = 0;
        uint256 treasuryEth = totalEth;
        if (cfg.taxMode == CreatorTaxMode.CREATOR && cfg.creatorTaxBps > 0) {
            uint256 totalBps = uint256(PPP_FEE_BPS) + uint256(cfg.creatorTaxBps);
            creatorEth = FullMath.mulDiv(totalEth, cfg.creatorTaxBps, totalBps);
            treasuryEth = totalEth - creatorEth;
        }
        feeVault.depositFees{value: totalEth}(cfg.token, cfg.creator, treasuryEth, creatorEth);
        emit SwapFeesCollected(poolId, treasuryEth, creatorEth, 0);
    }

    // -------------------------------------------------------------------------
    // Unused IHooks Callbacks
    // -------------------------------------------------------------------------

    function beforeInitialize(address, PoolKey calldata, uint160) external pure returns (bytes4) {
        revert UnsupportedHookCallback();
    }

    function afterInitialize(address, PoolKey calldata, uint160, int24) external pure returns (bytes4) {
        revert UnsupportedHookCallback();
    }

    function afterAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, BalanceDelta, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, BalanceDelta)
    {
        revert UnsupportedHookCallback();
    }

    function afterRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, BalanceDelta, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, BalanceDelta)
    {
        revert UnsupportedHookCallback();
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert UnsupportedHookCallback();
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert UnsupportedHookCallback();
    }
}
