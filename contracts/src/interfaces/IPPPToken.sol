// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IPPPToken {
    function TOTAL_SUPPLY() external view returns (uint256);
    function DAILY_WINDOW() external view returns (uint256);
    function PACE_DAYS() external view returns (uint256);
    function PACE_CAP() external view returns (uint256);
    function DUST_THRESHOLD() external view returns (uint256);
    function DEAD() external view returns (address);

    function poolManager() external view returns (address);
    function factory() external view returns (address);
    function hook() external view returns (address);

    function pumpPace(address account) external view returns (uint256);
    function pumpPaceRemaining(address account) external view returns (uint256);
    function pumpPaceDaysLeft(address account) external view returns (uint256);
    function windowResetAt(address account) external view returns (uint256);

    function getDailySellStatus(address user)
        external
        view
        returns (
            uint256 totalBalance,
            uint256 userPumpPace,
            uint256 soldInWindow,
            uint256 remainingToday,
            uint256 windowResetAt_,
            bool dustExitAvailable
        );
}
