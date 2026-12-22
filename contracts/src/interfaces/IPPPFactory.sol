// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/types/PoolId.sol";
import {IPPPHook} from "./IPPPHook.sol";

interface IPPPFactory {
    struct LaunchParams {
        string name;
        string symbol;
        string metadataURI;
        uint16 creatorTaxBps;
        IPPPHook.CreatorTaxMode taxMode;
    }

    event TokenLaunched(
        address indexed token,
        address indexed creator,
        PoolId indexed poolId,
        string name,
        string symbol,
        string metadataURI,
        uint16 creatorTaxBps,
        IPPPHook.CreatorTaxMode taxMode,
        int24 startTick,
        uint160 startSqrtPriceX96,
        uint256 ethPriceUsd8,
        uint256 launchFeeWei
    );

    event AtomicDevBuy(address indexed token, address indexed creator, uint256 ethSpent, uint256 tokensOut);

    function launchToken(LaunchParams calldata params) external payable returns (address token, PoolId poolId);

    function launchToken(LaunchParams calldata params, uint256 devBuyEth, uint256 minDevTokensOut)
        external
        payable
        returns (address token, PoolId poolId, uint256 devTokensOut);

    function getEthPriceUsd8() external view returns (uint256);
    function getLaunchFeeWei() external view returns (uint256);
    function launchedTokensCount() external view returns (uint256);
    function isLaunchedToken(address token) external view returns (bool);
    function getPoolKey(address token) external view returns (PoolKey memory);
}
