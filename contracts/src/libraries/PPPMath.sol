// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/libraries/SqrtPriceMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title PPPMath
/// @notice Exact launch fee, $4,500 FDV tick/sqrtPriceX96, and single-sided token1 LP math for PPP on Uniswap v4.
library PPPMath {
    uint256 internal constant TOTAL_SUPPLY = 1_000_000_000e18;
    uint256 internal constant LAUNCH_FEE_USD_8 = 3e8; // $3.00 in 8-decimal USD
    uint256 internal constant START_FDV_USD = 4_500; // $4,500 starting market cap
    int24 internal constant TICK_SPACING = 60;
    int24 internal constant MIN_TICK_ALIGNED = (TickMath.MIN_TICK / TICK_SPACING) * TICK_SPACING; // -887220

    uint256 internal constant MIN_ETH_PRICE_USD_8 = 100e8; // $100 floor sanity bound
    uint256 internal constant MAX_ETH_PRICE_USD_8 = 1_000_000e8; // $1M ceiling sanity bound

    error InvalidEthPrice(uint256 priceUsd8);

    /// @notice Compute the $3.00 launch fee in ETH wei from an 8-decimal ETH/USD price.
    function computeLaunchFeeWei(uint256 ethPriceUsd8) internal pure returns (uint256) {
        if (ethPriceUsd8 < MIN_ETH_PRICE_USD_8 || ethPriceUsd8 > MAX_ETH_PRICE_USD_8) {
            revert InvalidEthPrice(ethPriceUsd8);
        }
        return FullMath.mulDivRoundingUp(LAUNCH_FEE_USD_8, 1e18, ethPriceUsd8);
    }

    /// @notice Compute tick-aligned startTick and startSqrtPriceX96 for $4,500 FDV with currency0 = ETH, currency1 = PPPToken.
    /// @dev price = token1 / token0 = (1_000_000_000 * ethPriceUsd8) / (4_500 * 1e8) = ethPriceUsd8 / 450.
    function computeStartPrice(uint256 ethPriceUsd8)
        internal
        pure
        returns (int24 startTick, uint160 startSqrtPriceX96)
    {
        if (ethPriceUsd8 < MIN_ETH_PRICE_USD_8 || ethPriceUsd8 > MAX_ETH_PRICE_USD_8) {
            revert InvalidEthPrice(ethPriceUsd8);
        }
        // sqrt(price * 2^192) = sqrt((ethPriceUsd8 * 2^128) / 450) * 2^32
        uint256 priceX128 = FullMath.mulDiv(ethPriceUsd8, uint256(1) << 128, 450);
        uint160 rawSqrtPriceX96 = uint160(Math.sqrt(priceX128) << 32);

        int24 rawTick = TickMath.getTickAtSqrtPrice(rawSqrtPriceX96);
        startTick = _alignTickDown(rawTick, TICK_SPACING);
        startSqrtPriceX96 = TickMath.getSqrtPriceAtTick(startTick);
    }

    /// @notice Compute single-sided token1 (PPPToken) liquidity across [MIN_TICK_ALIGNED, startTick].
    /// @dev At currentPrice == sqrtPrice(startTick), amount0 == 0 and amount1 <= token1Amount.
    function computeSingleSidedToken1Liquidity(int24 startTick, uint256 token1Amount)
        internal
        pure
        returns (uint128 liquidity)
    {
        uint160 sqrtPriceA = TickMath.getSqrtPriceAtTick(MIN_TICK_ALIGNED);
        uint160 sqrtPriceB = TickMath.getSqrtPriceAtTick(startTick);
        uint256 rawLiq = FullMath.mulDiv(token1Amount, uint256(1) << 96, uint256(sqrtPriceB) - uint256(sqrtPriceA));
        liquidity = uint128(rawLiq);
        // Guard against PoolManager's roundUp on amount1 delta exceeding token1Amount by 1+ wei
        while (liquidity > 0 && SqrtPriceMath.getAmount1Delta(sqrtPriceA, sqrtPriceB, liquidity, true) > token1Amount) {
            unchecked {
                --liquidity;
            }
        }
    }

    function _alignTickDown(int24 tick, int24 spacing) private pure returns (int24) {
        int24 compressed = tick / spacing;
        if (tick < 0 && tick % spacing != 0) compressed -= 1;
        return compressed * spacing;
    }
}
