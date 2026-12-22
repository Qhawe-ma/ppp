// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {IERC20Minimal} from "@uniswap/v4-core/interfaces/external/IERC20Minimal.sol";
import {IAggregatorV3} from "./interfaces/IAggregatorV3.sol";
import {IPPPFactory} from "./interfaces/IPPPFactory.sol";
import {IPPPHook} from "./interfaces/IPPPHook.sol";
import {PPPToken} from "./PPPToken.sol";
import {PPPMath} from "./libraries/PPPMath.sol";

/// @title PPPFactory
/// @notice Direct-to-Uniswap-v4 memecoin launcher on Robinhood Chain Mainnet (4663).
/// @dev Reads live Chainlink ETH/USD oracle for $3 launch fee & $4,500 FDV start price,
///      deploys ownerless PPPToken, registers pool in PPPHook, and calls PoolManager.unlock() directly
///      to mint 100% single-sided LP on [MIN_TICK_ALIGNED, startTick] with 0 free creator tokens.
///      Optionally executes an Atomic Dev Buy in the exact same transaction with creator's own ETH.
contract PPPFactory is IPPPFactory, IUnlockCallback, ReentrancyGuard {
    using PoolIdLibrary for PoolKey;

    uint256 public constant MAX_ORACLE_STALENESS = 24 hours;
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IPoolManager public immutable poolManager;
    IPPPHook public immutable hook;
    IAggregatorV3 public immutable ethUsdFeed;
    address public immutable treasury;

    address[] public launchedTokens;
    mapping(address => PoolId) public tokenToPoolId;

    error ZeroAddress();
    error OnlyPoolManager();
    error EmptyNameOrSymbol();
    error InsufficientLaunchFee(uint256 sent, uint256 required);
    error InvalidOracleAnswer(int256 answer);
    error StaleOracleData(uint256 updatedAt, uint256 nowTs);
    error NonZeroEthDelta(int128 amount0);
    error EthTransferFailed();
    error InvalidDevBuyAmount();
    error SlippageExceeded(uint256 actual, uint256 minimum);
    error TokenNotLaunched(address token);

    constructor(IPoolManager poolManager_, IPPPHook hook_, IAggregatorV3 ethUsdFeed_, address treasury_) {
        if (
            address(poolManager_) == address(0) || address(hook_) == address(0) || address(ethUsdFeed_) == address(0)
                || treasury_ == address(0)
        ) {
            revert ZeroAddress();
        }
        poolManager = poolManager_;
        hook = hook_;
        ethUsdFeed = ethUsdFeed_;
        treasury = treasury_;
    }

    function launchedTokensCount() external view returns (uint256) {
        return launchedTokens.length;
    }

    function isLaunchedToken(address token) public view returns (bool) {
        return PoolId.unwrap(tokenToPoolId[token]) != bytes32(0);
    }

    function getPoolKey(address token) external view returns (PoolKey memory) {
        if (!isLaunchedToken(token)) revert TokenNotLaunched(token);
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: 0,
            tickSpacing: PPPMath.TICK_SPACING,
            hooks: IHooks(address(hook))
        });
    }

    function getEthPriceUsd8() public view returns (uint256) {
        (uint80 roundId, int256 answer,, uint256 updatedAt, uint80 answeredInRound) = ethUsdFeed.latestRoundData();
        if (answer <= 0) revert InvalidOracleAnswer(answer);
        if (updatedAt == 0 || answeredInRound < roundId || block.timestamp > updatedAt + MAX_ORACLE_STALENESS) {
            revert StaleOracleData(updatedAt, block.timestamp);
        }
        uint8 dec = ethUsdFeed.decimals();
        uint256 raw = uint256(answer);
        if (dec == 8) return raw;
        if (dec > 8) return raw / (10 ** (dec - 8));
        return raw * (10 ** (8 - dec));
    }

    function getLaunchFeeWei() public view returns (uint256) {
        return PPPMath.computeLaunchFeeWei(getEthPriceUsd8());
    }

    /// @notice Launch a PPP token with 0 dev buy (100% single-sided LP).
    function launchToken(LaunchParams calldata params)
        external
        payable
        nonReentrant
        returns (address token, PoolId poolId)
    {
        (token, poolId,) = _launchToken(params, 0, 0);
    }

    /// @notice Launch a PPP token with an optional Atomic Dev Buy in the exact same transaction.
    /// @dev Zero free creator tokens: 100% of the 1B supply seeds LP first, then devBuyEth buys from the pool.
    ///      Bought tokens are immediately eligible and strictly bound by the same rolling 24h min(10%, 200k) sell cap.
    function launchToken(LaunchParams calldata params, uint256 devBuyEth, uint256 minDevTokensOut)
        external
        payable
        nonReentrant
        returns (address token, PoolId poolId, uint256 devTokensOut)
    {
        return _launchToken(params, devBuyEth, minDevTokensOut);
    }

    function _launchToken(LaunchParams calldata params, uint256 devBuyEth, uint256 minDevTokensOut)
        internal
        returns (address token, PoolId poolId, uint256 devTokensOut)
    {
        if (bytes(params.name).length == 0 || bytes(params.symbol).length == 0) {
            revert EmptyNameOrSymbol();
        }
        if (devBuyEth > uint256(uint128(type(int128).max))) {
            revert InvalidDevBuyAmount();
        }
        if (devBuyEth == 0 && minDevTokensOut > 0) {
            revert SlippageExceeded(0, minDevTokensOut);
        }

        uint256 ethPriceUsd8 = getEthPriceUsd8();
        uint256 launchFeeWei = PPPMath.computeLaunchFeeWei(ethPriceUsd8);
        uint256 requiredValue = launchFeeWei + devBuyEth;
        if (msg.value < requiredValue) {
            revert InsufficientLaunchFee(msg.value, requiredValue);
        }

        // 1. Deploy ownerless PPPToken (mints 1,000,000,000 * 1e18 to this factory).
        PPPToken pppToken = new PPPToken(params.name, params.symbol, address(poolManager), address(this), address(hook));
        token = address(pppToken);

        // 2. Construct PoolKey (currency0 = native ETH, currency1 = PPPToken, 0% base LP fee).
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: 0,
            tickSpacing: PPPMath.TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        poolId = key.toId();

        // 3. Register immutable pool config in PPPHook.
        hook.registerPool(poolId, token, msg.sender, params.creatorTaxBps, params.taxMode);

        // 4. Initialize Uniswap v4 pool at $4,500 FDV.
        (int24 startTick, uint160 startSqrtPriceX96) = PPPMath.computeStartPrice(ethPriceUsd8);
        poolManager.initialize(key, startSqrtPriceX96);

        // 5. Seed 100% single-sided LP and (optionally) execute Atomic Dev Buy inside one PoolManager unlock.
        uint128 liquidity = PPPMath.computeSingleSidedToken1Liquidity(startTick, PPPMath.TOTAL_SUPPLY);
        bytes memory cbRes =
            poolManager.unlock(abi.encode(key, startTick, liquidity, devBuyEth, minDevTokensOut, msg.sender));
        uint256 devEthSpent;
        (devTokensOut, devEthSpent) = abi.decode(cbRes, (uint256, uint256));

        // Burn any rounding dust (a few wei out of 1e27) so 0 tokens remain in factory.
        uint256 dust = pppToken.balanceOf(address(this));
        if (dust > 0) {
            pppToken.transfer(DEAD, dust);
        }

        launchedTokens.push(token);
        tokenToPoolId[token] = poolId;

        // 6. Send $3 launch fee to treasury and refund any excess ETH (including unspent devBuyEth) to creator.
        (bool okTreasury,) = treasury.call{value: launchFeeWei}("");
        if (!okTreasury) revert EthTransferFailed();

        uint256 refund = msg.value - launchFeeWei - devEthSpent;
        if (refund > 0) {
            (bool okRefund,) = msg.sender.call{value: refund}("");
            if (!okRefund) revert EthTransferFailed();
        }

        emit TokenLaunched(
            token,
            msg.sender,
            poolId,
            params.name,
            params.symbol,
            params.metadataURI,
            params.creatorTaxBps,
            params.taxMode,
            startTick,
            startSqrtPriceX96,
            ethPriceUsd8,
            launchFeeWei
        );

        if (devEthSpent > 0 || devTokensOut > 0) {
            emit AtomicDevBuy(token, msg.sender, devEthSpent, devTokensOut);
        }
    }

    /// @notice PoolManager unlock callback that mints single-sided token1 LP and optionally executes Atomic Dev Buy.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        (
            PoolKey memory key,
            int24 startTick,
            uint128 liquidity,
            uint256 devBuyEth,
            uint256 minDevTokensOut,
            address buyer
        ) = abi.decode(data, (PoolKey, int24, uint128, uint256, uint256, address));

        (BalanceDelta delta,) = poolManager.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: PPPMath.MIN_TICK_ALIGNED,
                tickUpper: startTick,
                liquidityDelta: int256(uint256(liquidity)),
                salt: bytes32(0)
            }),
            ""
        );

        if (delta.amount0() != 0) revert NonZeroEthDelta(delta.amount0());

        int128 amt1 = delta.amount1();
        if (amt1 < 0) {
            uint256 toSettle = uint256(uint128(-amt1));
            poolManager.sync(key.currency1);
            IERC20Minimal(Currency.unwrap(key.currency1)).transfer(address(poolManager), toSettle);
            poolManager.settle();
        }

        uint256 devTokensOut = 0;
        uint256 devEthSpent = 0;
        if (devBuyEth > 0) {
            BalanceDelta swapDelta = poolManager.swap(
                key,
                SwapParams({
                    zeroForOne: true,
                    amountSpecified: -int256(devBuyEth),
                    sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
                }),
                ""
            );

            int128 s0 = swapDelta.amount0();
            int128 s1 = swapDelta.amount1();
            if (s0 < 0) {
                devEthSpent = uint256(uint128(-s0));
                poolManager.settle{value: devEthSpent}();
            }
            if (s1 > 0) {
                devTokensOut = uint256(uint128(s1));
                // Direct take from PoolManager -> buyer ensures immediate pool-origin eligibility.
                poolManager.take(key.currency1, buyer, devTokensOut);
            }
            if (devTokensOut < minDevTokensOut) {
                revert SlippageExceeded(devTokensOut, minDevTokensOut);
            }
        }

        return abi.encode(devTokensOut, devEthSpent);
    }
}
