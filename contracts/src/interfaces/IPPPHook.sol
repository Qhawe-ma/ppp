// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/types/PoolId.sol";

interface IPPPHook {
    enum CreatorTaxMode {
        NONE,
        CREATOR,
        HOLDERS_BURN
    }

    struct PoolConfig {
        address token;
        address creator;
        uint16 creatorTaxBps;
        CreatorTaxMode taxMode;
        bool registered;
        bool lpInitialized;
    }

    event PoolRegistered(PoolId indexed poolId, address indexed token, address indexed creator, uint16 creatorTaxBps, CreatorTaxMode taxMode);
    event SwapFeesCollected(PoolId indexed poolId, uint256 treasuryEth, uint256 creatorEth, uint256 tokensBurned);

    function registerPool(PoolId poolId, address token, address creator, uint16 creatorTaxBps, CreatorTaxMode taxMode) external;
    function getPoolConfig(PoolId poolId) external view returns (PoolConfig memory);
}
