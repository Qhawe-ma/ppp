// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IPPPFeeVault {
    event FeesDeposited(address indexed token, address indexed creator, uint256 protocolAmount, uint256 creatorAmount);
    event ProtocolFeeSplit(
        address indexed token, uint256 treasuryShare, uint256 pppBuyBurnShare, uint256 dailyPumpShare
    );
    event CreatorFeesClaimed(address indexed creator, uint256 amount);
    event TreasuryFeesWithdrawn(address indexed to, uint256 amount);
    event PppTokenSet(address indexed pppToken);
    event PppBuyAndBurnExecuted(uint256 ethSpent, uint256 tokensBurned);
    event DailyPumpExecuted(
        uint256 indexed pumpId, address indexed winningToken, uint256 ethSpent, uint256 tokensBurned
    );

    function treasury() external view returns (address);
    function hook() external view returns (address);
    function factory() external view returns (address);
    function pppToken() external view returns (address);

    function treasuryBalance() external view returns (uint256);
    function pppBuyBurnPot() external view returns (uint256);
    function dailyPumpPot() external view returns (uint256);
    function totalCreatorPending() external view returns (uint256);
    function creatorBalances(address creator) external view returns (uint256);

    function totalPppEthBurned() external view returns (uint256);
    function totalPppTokensBurned() external view returns (uint256);

    function nextPumpTime() external view returns (uint256);
    function lastPumpTime() external view returns (uint256);
    function lastPumpWinner() external view returns (address);
    function lastPumpEth() external view returns (uint256);
    function lastPumpTokensBurned() external view returns (uint256);
    function pumpCount() external view returns (uint256);

    function depositFees(address token, address creator, uint256 protocolAmount, uint256 creatorAmount) external payable;
    function claimCreatorFees() external;
    function withdrawTreasuryFees() external;
    function withdrawTreasury(address payable to, uint256 amount) external;

    function setPppToken(address token) external;
    function executePppBuyAndBurn(uint256 minTokensOut) external returns (uint256 ethSpent, uint256 tokensBurned);
    function executeDailyPump(address winningToken, uint256 minTokensOut)
        external
        returns (uint256 ethSpent, uint256 tokensBurned);
}
