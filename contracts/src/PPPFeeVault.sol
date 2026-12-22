// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {IPPPFeeVault} from "./interfaces/IPPPFeeVault.sol";
import {IPPPFactory} from "./interfaces/IPPPFactory.sol";

/// @title PPPFeeVault
/// @notice Holds creator pull-claimable ETH fees and enforces the immutable 50% / 30% / 20% PPP protocol fee split:
///         - 50% -> treasuryBalance (withdrawable by treasury)
///         - 30% -> pppBuyBurnPot (locked on-chain: can ONLY buy flagship $PPP on Uniswap v4 and burn to 0x...dEaD)
///         - 20% -> dailyPumpPot (locked on-chain: can ONLY buy a hand-picked PPP-launched coin every 24h and burn to 0x...dEaD)
/// @dev Zero admin withdrawal access to creatorBalances, pppBuyBurnPot, or dailyPumpPot.
contract PPPFeeVault is IPPPFeeVault, IUnlockCallback, ReentrancyGuard {
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public constant TREASURY_SPLIT_BPS = 5_000; // 50%
    uint256 public constant PPP_BURN_SPLIT_BPS = 3_000; // 30%
    uint256 public constant DAILY_PUMP_SPLIT_BPS = 2_000; // 20%
    uint256 public constant PUMP_INTERVAL = 24 hours;
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    address public immutable treasury;
    address public immutable deployer;
    IPoolManager public immutable poolManager;

    address public hook;
    address public factory;
    address public pppToken;

    uint256 public treasuryBalance;
    uint256 public pppBuyBurnPot;
    uint256 public dailyPumpPot;
    uint256 public totalCreatorPending;
    mapping(address => uint256) public creatorBalances;

    uint256 public totalPppEthBurned;
    uint256 public totalPppTokensBurned;

    uint256 public nextPumpTime;
    uint256 public lastPumpTime;
    address public lastPumpWinner;
    uint256 public lastPumpEth;
    uint256 public lastPumpTokensBurned;
    uint256 public pumpCount;
    uint256 public totalDailyPumpEth;
    uint256 public totalDailyPumpTokensBurned;

    error ZeroAddress();
    error OnlyDeployer();
    error OnlyPoolManager();
    error HookAlreadySet();
    error FactoryAlreadySet();
    error FactoryNotSet();
    error OnlyHook();
    error OnlyTreasury();
    error ValueMismatch();
    error NothingToClaim();
    error InvalidAmount();
    error EthTransferFailed();
    error PppTokenAlreadySet();
    error PppTokenNotSet();
    error NotLaunchedToken(address token);
    error EmptyPot();
    error PumpTooEarly(uint256 nowTs, uint256 nextPumpTs);
    error SlippageExceeded(uint256 actual, uint256 minimum);

    constructor(address treasury_, IPoolManager poolManager_) {
        if (treasury_ == address(0) || address(poolManager_) == address(0)) revert ZeroAddress();
        treasury = treasury_;
        poolManager = poolManager_;
        deployer = msg.sender;
        nextPumpTime = block.timestamp + PUMP_INTERVAL;
    }

    /// @notice One-time wiring of the singleton PPPHook address. Permanently immutable once set.
    function setHook(address hook_) external {
        if (msg.sender != deployer) revert OnlyDeployer();
        if (hook != address(0)) revert HookAlreadySet();
        if (hook_ == address(0)) revert ZeroAddress();
        hook = hook_;
    }

    /// @notice One-time wiring of the PPPFactory address. Permanently immutable once set.
    function setFactory(address factory_) external {
        if (msg.sender != deployer) revert OnlyDeployer();
        if (factory != address(0)) revert FactoryAlreadySet();
        if (factory_ == address(0)) revert ZeroAddress();
        factory = factory_;
    }

    /// @notice One-time locking of the flagship $PPP token for the 30% Buy & Burn pot.
    /// @dev Must be a real token launched via PPPFactory. Permanently immutable once set.
    function setPppToken(address token_) external {
        if (msg.sender != treasury) revert OnlyTreasury();
        if (pppToken != address(0)) revert PppTokenAlreadySet();
        if (factory == address(0)) revert FactoryNotSet();
        if (!IPPPFactory(factory).isLaunchedToken(token_)) revert NotLaunchedToken(token_);
        pppToken = token_;
        emit PppTokenSet(token_);
    }

    /// @notice Called by PPPHook during swaps to credit protocol (50/30/20 split) and creator ETH fees.
    function depositFees(address token, address creator, uint256 protocolAmount, uint256 creatorAmount)
        external
        payable
    {
        if (msg.sender != hook) revert OnlyHook();
        if (msg.value != protocolAmount + creatorAmount) revert ValueMismatch();

        uint256 totalProtocol = protocolAmount;
        if (creatorAmount > 0) {
            if (creator == address(0)) {
                totalProtocol += creatorAmount;
            } else {
                creatorBalances[creator] += creatorAmount;
                totalCreatorPending += creatorAmount;
            }
        }

        if (totalProtocol > 0) {
            uint256 burnShare = (totalProtocol * PPP_BURN_SPLIT_BPS) / BPS_DENOM;
            uint256 pumpShare = (totalProtocol * DAILY_PUMP_SPLIT_BPS) / BPS_DENOM;
            uint256 treasuryShare = totalProtocol - burnShare - pumpShare; // 50% + any 0-1 wei rounding dust

            treasuryBalance += treasuryShare;
            pppBuyBurnPot += burnShare;
            dailyPumpPot += pumpShare;

            emit ProtocolFeeSplit(token, treasuryShare, burnShare, pumpShare);
        }

        emit FeesDeposited(token, creator, protocolAmount, creatorAmount);
    }

    /// @notice Creators pull their accumulated ETH fees at any time.
    function claimCreatorFees() external nonReentrant {
        uint256 amount = creatorBalances[msg.sender];
        if (amount == 0) revert NothingToClaim();
        creatorBalances[msg.sender] = 0;
        totalCreatorPending -= amount;

        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert EthTransferFailed();

        emit CreatorFeesClaimed(msg.sender, amount);
    }

    /// @notice Treasury withdraws all accumulated 50% protocol treasury ETH.
    ///         Cannot touch creatorBalances, pppBuyBurnPot, or dailyPumpPot.
    function withdrawTreasuryFees() external nonReentrant {
        if (msg.sender != treasury) revert OnlyTreasury();
        uint256 amount = treasuryBalance;
        if (amount == 0) revert NothingToClaim();
        treasuryBalance = 0;

        (bool ok,) = treasury.call{value: amount}("");
        if (!ok) revert EthTransferFailed();

        emit TreasuryFeesWithdrawn(treasury, amount);
    }

    /// @notice Treasury withdraws a specific amount from its 50% treasuryBalance to a specified address.
    ///         Cannot touch creatorBalances, pppBuyBurnPot, or dailyPumpPot.
    function withdrawTreasury(address payable to, uint256 amount) external nonReentrant {
        if (msg.sender != treasury) revert OnlyTreasury();
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0 || amount > treasuryBalance) revert InvalidAmount();
        treasuryBalance -= amount;

        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert EthTransferFailed();

        emit TreasuryFeesWithdrawn(to, amount);
    }

    /// @notice Treasury-only (manual) buyback & burn: swaps the full accumulated 30% pppBuyBurnPot ETH into
    ///         flagship $PPP on Uniswap v4 and burns the bought tokens to 0x...dEaD, at a time of the treasury's choosing.
    /// @dev Only callable by the treasury. The 30% pot stays locked on-chain: it can ONLY buy $PPP and burn it,
    ///      and is never withdrawable as ETH by anyone (including the treasury).
    /// @param minTokensOut Minimum $PPP tokens that must be bought and burned (slippage protection).
    function executePppBuyAndBurn(uint256 minTokensOut)
        external
        nonReentrant
        returns (uint256 ethSpent, uint256 tokensBurned)
    {
        if (msg.sender != treasury) revert OnlyTreasury();
        address target = pppToken;
        if (target == address(0)) revert PppTokenNotSet();
        uint256 ethIn = pppBuyBurnPot;
        if (ethIn == 0) revert EmptyPot();

        pppBuyBurnPot = 0;
        (ethSpent, tokensBurned) = _swapAndBurn(target, ethIn, minTokensOut);

        if (ethSpent < ethIn) {
            pppBuyBurnPot += (ethIn - ethSpent);
        }

        totalPppEthBurned += ethSpent;
        totalPppTokensBurned += tokensBurned;

        emit PppBuyAndBurnExecuted(ethSpent, tokensBurned);
    }

    /// @notice Curator (treasury) executes the 24-hour hand-picked community pump using the 20% dailyPumpPot.
    /// @dev Locked on-chain: can ONLY buy a PPP-launched coin on Uniswap v4 and burn bought tokens to 0x...dEaD.
    function executeDailyPump(address winningToken, uint256 minTokensOut)
        external
        nonReentrant
        returns (uint256 ethSpent, uint256 tokensBurned)
    {
        if (msg.sender != treasury) revert OnlyTreasury();
        if (block.timestamp < nextPumpTime) revert PumpTooEarly(block.timestamp, nextPumpTime);
        if (factory == address(0)) revert FactoryNotSet();
        if (!IPPPFactory(factory).isLaunchedToken(winningToken)) revert NotLaunchedToken(winningToken);

        uint256 ethIn = dailyPumpPot;
        if (ethIn == 0) revert EmptyPot();

        dailyPumpPot = 0;
        (ethSpent, tokensBurned) = _swapAndBurn(winningToken, ethIn, minTokensOut);

        if (ethSpent < ethIn) {
            dailyPumpPot += (ethIn - ethSpent);
        }

        lastPumpWinner = winningToken;
        lastPumpEth = ethSpent;
        lastPumpTokensBurned = tokensBurned;
        lastPumpTime = block.timestamp;
        nextPumpTime = block.timestamp + PUMP_INTERVAL;
        pumpCount += 1;
        totalDailyPumpEth += ethSpent;
        totalDailyPumpTokensBurned += tokensBurned;

        emit DailyPumpExecuted(pumpCount, winningToken, ethSpent, tokensBurned);
    }

    function _swapAndBurn(address targetToken, uint256 ethIn, uint256 minTokensOut)
        internal
        returns (uint256 ethSpent, uint256 tokensBurned)
    {
        PoolKey memory key = IPPPFactory(factory).getPoolKey(targetToken);
        bytes memory res = poolManager.unlock(abi.encode(key, ethIn, minTokensOut));
        (ethSpent, tokensBurned) = abi.decode(res, (uint256, uint256));
    }

    /// @notice PoolManager unlock callback that buys targetToken with native ETH and sends bought tokens straight to DEAD.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        (PoolKey memory key, uint256 ethIn, uint256 minTokensOut) = abi.decode(data, (PoolKey, uint256, uint256));

        BalanceDelta delta = poolManager.swap(
            key,
            SwapParams({
                zeroForOne: true,
                amountSpecified: -int256(ethIn),
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            ""
        );

        int128 a0 = delta.amount0();
        int128 a1 = delta.amount1();

        uint256 ethSpent = a0 < 0 ? uint256(uint128(-a0)) : 0;
        uint256 tokensOut = a1 > 0 ? uint256(uint128(a1)) : 0;

        if (ethSpent > 0) {
            poolManager.settle{value: ethSpent}();
        }
        if (tokensOut > 0) {
            poolManager.take(key.currency1, DEAD, tokensOut);
        }
        if (tokensOut < minTokensOut) {
            revert SlippageExceeded(tokensOut, minTokensOut);
        }

        return abi.encode(ethSpent, tokensOut);
    }
}
