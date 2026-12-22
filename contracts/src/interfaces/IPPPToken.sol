// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IPPPToken {
    function TOTAL_SUPPLY() external view returns (uint256);
    function DAILY_WINDOW() external view returns (uint256);
    function CAP_BPS() external view returns (uint256);
    function HARD_CAP() external view returns (uint256);
    function DUST_THRESHOLD() external view returns (uint256);

    function poolManager() external view returns (address);
    function factory() external view returns (address);
    function hook() external view returns (address);

    function lockedTransferInBalance(address account) external view returns (uint256);
    function eligibleBalance(address account) external view returns (uint256);

    function getDailySellStatus(address user)
        external
        view
        returns (
            uint256 totalBalance,
            uint256 eligibleBal,
            uint256 lockedBal,
            uint256 windowCap,
            uint256 soldInWindow,
            uint256 remainingToday,
            uint256 windowResetAt,
            bool dustExitAvailable
        );
}
