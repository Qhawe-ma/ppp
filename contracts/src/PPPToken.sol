// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IPPPToken} from "./interfaces/IPPPToken.sol";

/// @title PPPToken
/// @notice Ownerless ERC-20 enforcing "Pump Pace: everyone DCAs out over 30 days":
///         - No per-wallet hard cap: buying X tokens from PoolManager adds X / 30 pace (30-day linear exit for every bag size), merged via balance-weighted daysLeft.
///         - Selling keeps pumpPace constant (linear exit, no geometric decay tail). When balance hits 0, pumpPace resets to 0.
///         - Wallet-to-wallet transfers are NEVER blocked and move pumpPace + active soldInWindow proportionally to sender balance.
///         - Receiving tokens merges pace via balance-weighted daysLeft: (recvBal + X) / ((recvBal*dl_recv + X*dl_in) / (recvBal + X)), clamped to <= recvPace + inPace.
///         - No 48h transfer-in lock: received coins sell immediately at their inherited Pump Pace.
///         - Dust exit: total balance <= 100 tokens can always sell 100% without touching the 24h window.
///         - EIP-1153 bidirectional same-tx transient router pass-through keeps PoolManager and routers at 0 Pump Pace.
///         - DEAD (0x...dEaD) and address(0) recipients are excluded from buy registration so hook fee burns create no bag/pace.
contract PPPToken is ERC20, IPPPToken {
    uint256 public constant TOTAL_SUPPLY = 1_000_000_000e18;
    uint256 public constant DAILY_WINDOW = 86_400; // 24 hours
    uint256 public constant PACE_DAYS = 30; // 1/30 of bought bag per 24h (~30-day linear exit)
    uint256 public constant DUST_THRESHOLD = 100e18;
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    // Sentinel stored in transient sell-originator slot when 2+ distinct users send to the same router before it settles.
    address private constant MIXED_ORIGINATOR = address(1);

    // EIP-1153 transient storage namespace salts
    bytes32 private constant TSLOT_SELL_ORIG = keccak256("ppp.token.sellOriginator");
    bytes32 private constant TSLOT_SELL_AMT = keccak256("ppp.token.sellTransitAmt");
    bytes32 private constant TSLOT_SELL_PACE = keccak256("ppp.token.sellTransitPace");
    bytes32 private constant TSLOT_SELL_SOLD = keccak256("ppp.token.sellTransitSold");
    bytes32 private constant TSLOT_SELL_START = keccak256("ppp.token.sellTransitStart");
    bytes32 private constant TSLOT_BUY_AMT = keccak256("ppp.token.buyTransitAmt");
    bytes32 private constant TSLOT_BUY_PACE = keccak256("ppp.token.buyTransitPace");
    bytes32 private constant TSLOT_BUY_APPLIED = keccak256("ppp.token.buyTransitApplied");
    // Dust-exit flags of the sell originator, captured before a full transfer-out clears its state.
    bytes32 private constant TSLOT_SELL_FLAGS = keccak256("ppp.token.sellTransitFlags");

    address public immutable poolManager;
    address public immutable factory;
    address public immutable hook;

    // Single 256-bit storage slot per wallet (replaces old SellWindow + 9 LockBuckets = 10 slots).
    // Overflow check: TOTAL_SUPPLY = 1e27 << type(uint104).max (~2.028e31), so pace and soldInWindow always fit without a cap.
    // windowStart packs two flags in its top bits (unix timestamps stay below 2^40 for ~36,000 years):
    //   bit 47 SOLD_ABOVE_DUST: this wallet has sold to the pool while its balance was > DUST_THRESHOLD.
    //   bit 46 RECEIVED_TRANSFER: this wallet received tokens by wallet-to-wallet transfer since its balance was last 0.
    // Dust full exit (balance <= 100 tokens) is allowed only if SOLD_ABOVE_DUST is set (tail of the wallet's own
    // exit) or RECEIVED_TRANSFER is clear (tokens it bought itself). Wallets filled only by transfers of <= 100
    // tokens sell at their inherited pace instead, so splitting a bag into dust wallets cannot exit on day 1.
    struct PaceState {
        uint48 windowStart;
        uint104 pace;
        uint104 soldInWindow;
    }

    mapping(address => PaceState) private _paceStates;

    uint48 private constant WINDOW_START_MASK = (uint48(1) << 46) - 1;
    uint48 private constant FLAG_RECEIVED_TRANSFER = uint48(1) << 46;
    uint48 private constant FLAG_SOLD_ABOVE_DUST = uint48(1) << 47;

    error ZeroAddress();
    error DailySellCapExceeded(address seller, uint256 attempted, uint256 remaining);
    error MixedRouterOriginator();
    error ExceedsRouterTransit();

    constructor(
        string memory name_,
        string memory symbol_,
        address poolManager_,
        address factory_,
        address hook_
    ) ERC20(name_, symbol_) {
        if (poolManager_ == address(0) || factory_ == address(0) || hook_ == address(0)) {
            revert ZeroAddress();
        }
        poolManager = poolManager_;
        factory = factory_;
        hook = hook_;

        _mint(factory_, TOTAL_SUPPLY);
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    /// @notice Current Pump Pace (tokens sellable per 24h) for an account. Always 0 when balance is 0.
    /// @dev Returns the stored pace. A stuck wallet (stored 0, balance > 100) reports 0 here until its first
    ///      sell, buy or incoming transfer starts its fresh 30-day exit; pumpPaceRemaining already shows that exit.
    function pumpPace(address account) public view returns (uint256) {
        if (balanceOf(account) == 0) return 0;
        return _paceStates[account].pace;
    }

    /// @notice Remaining tokens the account can sell to the pool right now under Pump Pace.
    function pumpPaceRemaining(address account) public view returns (uint256) {
        uint256 bal = balanceOf(account);
        if (bal == 0) return 0;
        PaceState memory st = _paceStates[account];
        if (_dustFullExitAllowed(bal, st.windowStart)) return bal;

        uint256 p = _effectivePace(bal, st.pace);
        uint256 start = _windowStart(st.windowStart);
        bool active = start != 0 && block.timestamp < start + DAILY_WINDOW;
        uint256 sold = active ? st.soldInWindow : 0;
        uint256 rem = p > sold ? p - sold : 0;
        // Sub-30-wei crumbs whose pace rounds to 0 can always leave (economically nothing).
        if (p == 0 && bal <= DUST_THRESHOLD) rem = bal;
        return rem < bal ? rem : bal;
    }

    /// @notice Whole days remaining at current Pump Pace (rounded up; 0 if balance or pace is 0).
    function pumpPaceDaysLeft(address account) public view returns (uint256) {
        uint256 bal = balanceOf(account);
        uint256 p = _effectivePace(bal, _paceStates[account].pace);
        if (bal == 0 || p == 0) return 0;
        return (bal + p - 1) / p;
    }

    /// @notice Timestamp when the account's active 24h Pump Pace window resets, or 0 if no window is active.
    function windowResetAt(address account) public view returns (uint256) {
        uint256 start = _windowStart(_paceStates[account].windowStart);
        if (start != 0 && block.timestamp < start + DAILY_WINDOW) {
            return start + DAILY_WINDOW;
        }
        return 0;
    }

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
        )
    {
        totalBalance = balanceOf(user);
        if (totalBalance == 0) {
            return (0, 0, 0, 0, 0, false);
        }

        PaceState memory st = _paceStates[user];
        userPumpPace = _effectivePace(totalBalance, st.pace);
        dustExitAvailable = _dustFullExitAllowed(totalBalance, st.windowStart);

        uint256 start = _windowStart(st.windowStart);
        bool active = start != 0 && block.timestamp < start + DAILY_WINDOW;
        if (active) {
            soldInWindow = st.soldInWindow;
            windowResetAt_ = start + DAILY_WINDOW;
        } else {
            soldInWindow = 0;
            windowResetAt_ = 0;
        }

        if (dustExitAvailable) {
            remainingToday = totalBalance;
        } else {
            uint256 capRem = userPumpPace > soldInWindow ? userPumpPace - soldInWindow : 0;
            if (userPumpPace == 0 && totalBalance <= DUST_THRESHOLD) capRem = totalBalance;
            remainingToday = capRem < totalBalance ? capRem : totalBalance;
        }
    }

    // -------------------------------------------------------------------------
    // Core Transfer / Pump Pace Hook
    // -------------------------------------------------------------------------

    function _update(address from, address to, uint256 value) internal override {
        // Mint, burn, zero-value, self-transfer, or system contracts (factory / hook) are exempt.
        if (
            value == 0 || from == address(0) || to == address(0) || from == to || from == factory || to == factory
                || from == hook || to == hook
        ) {
            super._update(from, to, value);
            return;
        }

        // 1. Pool Buy (PoolManager -> recipient): mint fresh X / 30 pace (daysLeft = 30), merged via balance-weighted daysLeft.
        //    PoolManager itself never holds pace. Hook fee burns / vault buybacks to DEAD (or address(0)) are excluded.
        if (from == poolManager) {
            if (to != DEAD) {
                uint256 incomingPace = value / PACE_DAYS;
                uint256 toBal = balanceOf(to);
                PaceState storage st = _paceStates[to];
                uint256 oldPace = st.pace;
                uint256 newPace = _mergeWeightedDaysLeft(toBal, oldPace, value, incomingPace);
                st.pace = uint104(newPace);

                // Track transient buy-transit so same-tx routers (UniversalRouter / GMGN wrappers) forward the exact
                // bought pace to the final recipient and leave 0 Pump Pace sitting on the router contract.
                if (to.code.length > 0) {
                    uint256 applied = newPace > oldPace ? newPace - oldPace : 0;
                    _tstoreUint(TSLOT_BUY_AMT, to, _tloadUint(TSLOT_BUY_AMT, to) + value);
                    _tstoreUint(TSLOT_BUY_PACE, to, _tloadUint(TSLOT_BUY_PACE, to) + incomingPace);
                    _tstoreUint(TSLOT_BUY_APPLIED, to, _tloadUint(TSLOT_BUY_APPLIED, to) + applied);
                }
            }
            super._update(from, to, value);
            return;
        }

        // Guard insufficient balance before arithmetic so OZ emits standard ERC20InsufficientBalance.
        if (value > balanceOf(from)) {
            super._update(from, to, value);
            return;
        }

        // 2. Pool Sell (seller or intermediate router -> PoolManager): enforce Pump Pace per rolling 24h window.
        //    PoolManager itself never holds pace.
        if (to == poolManager) {
            uint256 transitAmt = _tloadUint(TSLOT_SELL_AMT, from);
            if (transitAmt > 0) {
                _handleRouterSell(from, value, transitAmt);
            } else {
                _enforceDirectSell(from, value, balanceOf(from));
            }
            super._update(from, to, value);
            return;
        }

        // 3. Wallet-to-Wallet Transfer (always open, never reverts due to cap).
        // 3a. Buy-side aggregator forwarding: PoolManager -> Router -> User in same tx.
        uint256 buyTransitAvail = _tloadUint(TSLOT_BUY_AMT, from);
        uint256 buyForwarded = value <= buyTransitAvail ? value : buyTransitAvail;
        if (buyForwarded > 0) {
            uint256 buyPaceAvail = _tloadUint(TSLOT_BUY_PACE, from);
            uint256 buyAppliedAvail = _tloadUint(TSLOT_BUY_APPLIED, from);
            uint256 paceFwd = (buyForwarded == buyTransitAvail)
                ? buyPaceAvail
                : (buyPaceAvail * buyForwarded) / buyTransitAvail;
            uint256 appliedFwd = (buyForwarded == buyTransitAvail)
                ? buyAppliedAvail
                : (buyAppliedAvail * buyForwarded) / buyTransitAvail;

            _tstoreUint(TSLOT_BUY_AMT, from, buyTransitAvail - buyForwarded);
            _tstoreUint(TSLOT_BUY_PACE, from, buyPaceAvail - paceFwd);
            _tstoreUint(TSLOT_BUY_APPLIED, from, buyAppliedAvail - appliedFwd);

            // Clear/deduct router's applied pace so zero Pump Pace sits on UniversalRouter / aggregator contracts.
            PaceState storage fromSt = _paceStates[from];
            if (balanceOf(from) == buyForwarded) {
                fromSt.windowStart = 0;
                fromSt.pace = 0;
                fromSt.soldInWindow = 0;
            } else if (appliedFwd > 0) {
                uint256 cur = fromSt.pace;
                fromSt.pace = uint104(cur > appliedFwd ? cur - appliedFwd : 0);
            }

            if (to != DEAD) {
                uint256 toBal = balanceOf(to);
                PaceState storage toSt = _paceStates[to];
                uint256 toOld = toSt.pace;
                uint256 toNew = _mergeWeightedDaysLeft(toBal, toOld, buyForwarded, paceFwd);
                toSt.pace = uint104(toNew);

                if (to.code.length > 0) {
                    uint256 toApplied = toNew > toOld ? toNew - toOld : 0;
                    _tstoreUint(TSLOT_BUY_AMT, to, _tloadUint(TSLOT_BUY_AMT, to) + buyForwarded);
                    _tstoreUint(TSLOT_BUY_PACE, to, _tloadUint(TSLOT_BUY_PACE, to) + paceFwd);
                    _tstoreUint(TSLOT_BUY_APPLIED, to, _tloadUint(TSLOT_BUY_APPLIED, to) + toApplied);
                }
            }
        }

        // 3b. Standard outbound transfer: pace and active soldInWindow move proportionally; receiver merges via balance-weighted daysLeft.
        uint256 normalAmt = value - buyForwarded;
        if (normalAmt > 0) {
            uint256 fromPreBal = balanceOf(from) - buyForwarded;
            PaceState storage fromSt = _paceStates[from];
            uint256 fromPace = fromSt.pace;
            uint48 fromFlags = fromSt.windowStart & ~WINDOW_START_MASK;
            uint256 fromStoredStart = _windowStart(fromSt.windowStart);
            bool fromActive = fromStoredStart != 0 && block.timestamp < fromStoredStart + DAILY_WINDOW;
            uint256 fromSold = fromActive ? fromSt.soldInWindow : 0;
            uint256 fromStart = fromActive ? fromStoredStart : 0;

            uint256 movedPace;
            uint256 deductedSold;
            uint256 movedSold;

            if (normalAmt == fromPreBal) {
                movedPace = fromPace;
                deductedSold = fromSold;
                movedSold = fromSold;
                fromSt.windowStart = 0;
                fromSt.pace = 0;
                fromSt.soldInWindow = 0;
            } else {
                // Pace rounds down on moved slice so sum(pumpPace) never increases.
                movedPace = (fromPace * normalAmt) / fromPreBal;
                // Sold rounds down on sender deduction and up on receiver addition so sum(remaining) never increases.
                deductedSold = (fromSold * normalAmt) / fromPreBal;
                movedSold = fromSold == 0 ? 0 : (fromSold * normalAmt + fromPreBal - 1) / fromPreBal;

                fromSt.pace = uint104(fromPace - movedPace);
                if (fromActive) {
                    fromSt.soldInWindow = uint104(fromSold - deductedSold);
                } else {
                    fromSt.soldInWindow = 0;
                    fromSt.windowStart = _withWindowStart(fromSt.windowStart, 0);
                }
            }

            if (to != DEAD) {
                uint256 toBal = balanceOf(to) + buyForwarded;
                PaceState storage toSt = _paceStates[to];
                toSt.pace = uint104(_mergeWeightedDaysLeft(toBal, toSt.pace, normalAmt, movedPace));
                // Mark as transfer-received (not set for same-tx buy forwarding, which is a pool buy).
                toSt.windowStart |= FLAG_RECEIVED_TRANSFER;

                if (movedSold > 0) {
                    (uint256 mergedSold, uint256 mergedStart) =
                        _mergeActiveSold(_windowStart(toSt.windowStart), toSt.soldInWindow, fromStart, movedSold);
                    toSt.soldInWindow = uint104(mergedSold);
                    toSt.windowStart = _withWindowStart(toSt.windowStart, mergedStart);
                }
            }

            // Transient sell-transit tracking for intermediate / multi-hop sell routers.
            address orig = from;
            uint256 tPace = movedPace;
            uint256 tSold = movedSold;
            uint256 tStart = fromStart;
            uint48 tFlags = fromFlags;

            uint256 fromSellTransit = _tloadUint(TSLOT_SELL_AMT, from);
            if (fromSellTransit > 0 && normalAmt <= fromSellTransit) {
                orig = _tloadAddr(TSLOT_SELL_ORIG, from);
                uint256 trPace = _tloadUint(TSLOT_SELL_PACE, from);
                uint256 trSold = _tloadUint(TSLOT_SELL_SOLD, from);
                tStart = _tloadUint(TSLOT_SELL_START, from);
                tFlags = uint48(_tloadUint(TSLOT_SELL_FLAGS, from));

                if (normalAmt == fromSellTransit) {
                    tPace = trPace;
                    tSold = trSold;
                    _tstoreAddr(TSLOT_SELL_ORIG, from, address(0));
                    _tstoreUint(TSLOT_SELL_AMT, from, 0);
                    _tstoreUint(TSLOT_SELL_PACE, from, 0);
                    _tstoreUint(TSLOT_SELL_SOLD, from, 0);
                    _tstoreUint(TSLOT_SELL_START, from, 0);
                    _tstoreUint(TSLOT_SELL_FLAGS, from, 0);
                } else {
                    tPace = (trPace * normalAmt) / fromSellTransit;
                    tSold = (trSold * normalAmt) / fromSellTransit;
                    _tstoreUint(TSLOT_SELL_AMT, from, fromSellTransit - normalAmt);
                    _tstoreUint(TSLOT_SELL_PACE, from, trPace - tPace);
                    _tstoreUint(TSLOT_SELL_SOLD, from, trSold - tSold);
                }
            }

            if (to != DEAD && to.code.length > 0) {
                _recordSellTransit(to, orig, normalAmt, tPace, tSold, tStart, tFlags);
            }
        }

        super._update(from, to, value);
    }

    // -------------------------------------------------------------------------
    // Internal Pump Pace & Transit Helpers
    // -------------------------------------------------------------------------

    /// @notice Merge incoming (inBal, inPace) into receiver (recvBal, recvPace) using balance-weighted daysLeft:
    ///           daysLeft_new = (recvBal * dl_recv + inBal * dl_in) / (recvBal + inBal)
    ///           mergedPace   = (recvBal + inBal)^2 / (recvBal^2 / recvPace + inBal^2 / inPace)
    ///         Each denominator term rounds UP and the final division rounds DOWN so pace always rounds down.
    ///         By Cauchy-Schwarz, mergedPace <= recvPace + inPace unconditionally (enforced explicitly too),
    ///         No PACE_CAP: everyone DCAs out over 30 days regardless of bag size.
    ///         Max supply 1e27 => (1e27)^2 = 1e54 << 2^256 - 1 (overflow-free).
    function _mergeWeightedDaysLeft(uint256 recvBal, uint256 recvPace, uint256 inBal, uint256 inPace)
        internal
        pure
        returns (uint256 merged)
    {
        if (recvBal == 0) return inPace;
        if (inBal == 0) return recvPace;
        // Zero-pace lock-up fix: a balance above the dust threshold that carries 0 pace used to poison
        // every later merge (result 0), so the holder could never sell again. Such a balance now starts a
        // fresh 30-day exit (balance / 30), the slowest normal pace, and merges normally.
        // Balances <= DUST_THRESHOLD with 0 pace are ignored as before (dust remainders never brick a buyer).
        if (recvPace == 0 && recvBal > DUST_THRESHOLD) recvPace = recvBal / PACE_DAYS;
        if (inPace == 0 && inBal > DUST_THRESHOLD) inPace = inBal / PACE_DAYS;

        if (recvPace == 0) {
            // Receiver holds only dust (<= 100 tokens) with 0 pace: adopt the incoming pace.
            return inPace;
        }
        if (inPace == 0) {
            // Incoming slice is dust with 0 pace: keep the receiver's pace.
            return recvPace;
        }

        // Exact integer ceiling of recvBal^2 / recvPace and inBal^2 / inPace (both >= 1).
        uint256 wRecv = (recvBal * recvBal + recvPace - 1) / recvPace;
        uint256 wIn = (inBal * inBal + inPace - 1) / inPace;
        uint256 wSum = wRecv + wIn;
        uint256 totalBal = recvBal + inBal;

        // Floor division rounds pace down.
        merged = (totalBal * totalBal) / wSum;

        // Enforce sum clamp explicitly alongside Cauchy-Schwarz proof.
        uint256 sumCap = recvPace + inPace;
        if (merged > sumCap) merged = sumCap;
    }

    function _handleRouterSell(address router, uint256 value, uint256 transitAmt) internal {
        address orig = _tloadAddr(TSLOT_SELL_ORIG, router);
        if (orig == MIXED_ORIGINATOR) revert MixedRouterOriginator();
        if (value > transitAmt) revert ExceedsRouterTransit();

        uint256 transitPace = _tloadUint(TSLOT_SELL_PACE, router);
        uint256 transitSold = _tloadUint(TSLOT_SELL_SOLD, router);
        uint256 transitStart = _tloadUint(TSLOT_SELL_START, router);

        uint256 paceSlice = (value == transitAmt) ? transitPace : (transitPace * value) / transitAmt;
        uint256 soldSlice = (value == transitAmt) ? transitSold : (transitSold * value) / transitAmt;

        uint256 newTransitAmt = transitAmt - value;
        _tstoreUint(TSLOT_SELL_AMT, router, newTransitAmt);
        _tstoreUint(TSLOT_SELL_PACE, router, transitPace - paceSlice);
        _tstoreUint(TSLOT_SELL_SOLD, router, transitSold - soldSlice);
        if (newTransitAmt == 0) {
            _tstoreAddr(TSLOT_SELL_ORIG, router, address(0));
            _tstoreUint(TSLOT_SELL_START, router, 0);
        }

        uint256 origBal = balanceOf(orig);
        PaceState storage origSt = _paceStates[orig];
        PaceState storage routerSt = _paceStates[router];

        // Virtual pre-sell state restores the FULL transit slice so partial router sells cannot undercount pace or sold.
        uint256 preSellBal = origBal + transitAmt;
        uint256 checkPace = uint256(origSt.pace) + transitPace;
        // Stuck wallet (pace 0, balance > 100): starts a fresh 30-day exit on its first sell.
        if (checkPace == 0 && preSellBal > DUST_THRESHOLD) checkPace = preSellBal / PACE_DAYS;

        (uint256 checkSold, uint256 checkStart) =
            _mergeActiveSold(_windowStart(origSt.windowStart), origSt.soldInWindow, transitStart, transitSold);

        (uint256 newSold, uint256 newStart, bool isDustExit) =
            _checkSellCap(
                orig, value, preSellBal, checkPace, checkSold, checkStart, uint48(_tloadUint(TSLOT_SELL_FLAGS, router))
            );
        if (preSellBal > DUST_THRESHOLD && origBal > 0) origSt.windowStart |= FLAG_SOLD_ABOVE_DUST;

        uint256 routerPostBal = balanceOf(router) - value;

        if (value == transitAmt) {
            // Standard 100% aggregator settle: clear router's slice, restore full linear Pump Pace on originator.
            if (routerPostBal == 0) {
                routerSt.windowStart = 0;
                routerSt.pace = 0;
                routerSt.soldInWindow = 0;
            } else {
                uint256 rCur = routerSt.pace;
                routerSt.pace = uint104(rCur > transitPace ? rCur - transitPace : 0);
                uint256 sCur = routerSt.soldInWindow;
                routerSt.soldInWindow = uint104(sCur > transitSold ? sCur - transitSold : 0);
            }

            if (origBal == 0) {
                origSt.windowStart = 0;
                origSt.pace = 0;
                origSt.soldInWindow = 0;
            } else {
                // Keep Pump Pace constant (linear exit; daysLeft merge neutralizes rate shells).
                origSt.pace = uint104(checkPace);
                if (!isDustExit) {
                    origSt.soldInWindow = uint104(newSold);
                    origSt.windowStart = _withWindowStart(origSt.windowStart, newStart);
                }
            }
            return;
        }

        // Rare partial router settle (router keeps leftover tokens): debit newly sold `value` across
        // originator first, then router, so sum(remaining) == checkPace - (checkSold + value) with zero leak.
        if (routerPostBal == 0) {
            routerSt.windowStart = 0;
            routerSt.pace = 0;
            routerSt.soldInWindow = 0;
        }

        if (!isDustExit) {
            uint256 origStoredStart = _windowStart(origSt.windowStart);
            uint256 origActive = (origStoredStart != 0 && block.timestamp < origStoredStart + DAILY_WINDOW)
                ? origSt.soldInWindow
                : 0;
            uint256 origPace = origSt.pace;
            uint256 origRem = origPace > origActive ? origPace - origActive : 0;
            uint256 takeOrig = value < origRem ? value : origRem;

            if (takeOrig > 0 && origBal > 0) {
                (uint256 oSold, uint256 oStart) =
                    _mergeActiveSold(_windowStart(origSt.windowStart), origSt.soldInWindow, block.timestamp, takeOrig);
                origSt.soldInWindow = uint104(oSold);
                origSt.windowStart = _withWindowStart(origSt.windowStart, oStart);
                // Partial settle does not restore pace; persist the fresh-exit pace for a formerly stuck originator.
                if (origSt.pace == 0 && origBal > DUST_THRESHOLD) origSt.pace = uint104(origBal / PACE_DAYS);
            }
            uint256 takeRouter = value - takeOrig;
            if (takeRouter > 0 && routerPostBal > 0) {
                (uint256 rSold, uint256 rStart) =
                    _mergeActiveSold(_windowStart(routerSt.windowStart), routerSt.soldInWindow, block.timestamp, takeRouter);
                routerSt.soldInWindow = uint104(rSold);
                routerSt.windowStart = _withWindowStart(routerSt.windowStart, rStart);
            }
        }
    }

    function _enforceDirectSell(address seller, uint256 sellAmount, uint256 preSellBal) internal {
        PaceState storage st = _paceStates[seller];
        uint256 p = st.pace;
        // Stuck wallet (pace 0, balance > 100): starts a fresh 30-day exit on its first sell.
        if (p == 0 && preSellBal > DUST_THRESHOLD) {
            p = preSellBal / PACE_DAYS;
            st.pace = uint104(p);
        }
        uint256 postSellBal = preSellBal - sellAmount;

        (uint256 newSold, uint256 newStart, bool isDustExit) =
            _checkSellCap(seller, sellAmount, preSellBal, p, st.soldInWindow, _windowStart(st.windowStart), st.windowStart);
        if (preSellBal > DUST_THRESHOLD) st.windowStart |= FLAG_SOLD_ABOVE_DUST;

        if (postSellBal == 0) {
            st.windowStart = 0;
            st.pace = 0;
            st.soldInWindow = 0;
            return;
        }

        // Linear exit: pumpPace stays constant as you sell (no geometric decay).
        // Rate shells and dust-griefing are both neutralized by balance-weighted daysLeft merge.
        if (!isDustExit) {
            st.soldInWindow = uint104(newSold);
            st.windowStart = _withWindowStart(st.windowStart, newStart);
        }
    }

    function _checkSellCap(
        address seller,
        uint256 sellAmount,
        uint256 preSellBal,
        uint256 p,
        uint256 curSold,
        uint256 curStart,
        uint48 rawStart
    ) internal view returns (uint256 newSold, uint256 newStart, bool isDustExit) {
        // Dust exit: balance <= 100 tokens can sell 100% without touching window state, but only for the tail of
        // the wallet's own exit (it sold while above 100) or tokens it bought itself (never received by transfer).
        if (_dustFullExitAllowed(preSellBal, rawStart)) {
            return (curSold, curStart, true);
        }

        if (preSellBal <= DUST_THRESHOLD) {
            // Transfer-split dust: enforce the inherited pace like any other balance.
            p = _effectivePace(preSellBal, p);
            if (p == 0) return (curSold, curStart, true); // sub-30-wei crumbs
        }

        bool active = curStart != 0 && block.timestamp < curStart + DAILY_WINDOW;
        uint256 effectiveSold = active ? curSold : 0;
        uint256 effectiveStart = active ? curStart : block.timestamp;

        uint256 attemptedTotal = effectiveSold + sellAmount;
        if (attemptedTotal > p) {
            uint256 rem = p > effectiveSold ? p - effectiveSold : 0;
            revert DailySellCapExceeded(seller, sellAmount, rem);
        }

        return (attemptedTotal, effectiveStart, false);
    }

    // -----------------------------------------------------------------------
    // Packed windowStart / flag helpers
    // -----------------------------------------------------------------------

    function _windowStart(uint48 raw) private pure returns (uint256) {
        return uint256(raw & WINDOW_START_MASK);
    }

    /// @dev Replace the timestamp part, keeping the flags.
    function _withWindowStart(uint48 raw, uint256 start) private pure returns (uint48) {
        return (raw & ~WINDOW_START_MASK) | (uint48(start) & WINDOW_START_MASK);
    }

    /// @dev Pace used for sell limits. A balance above 100 tokens with stored pace 0 is a stuck wallet and is
    ///      treated as starting a fresh 30-day exit (balance / 30). Transfer-split dust with pace 0 likewise.
    function _effectivePace(uint256 bal, uint256 pace) private pure returns (uint256) {
        if (pace == 0 && bal > DUST_THRESHOLD) return bal / PACE_DAYS;
        if (pace == 0 && bal != 0) return bal / PACE_DAYS;
        return pace;
    }

    function _dustFullExitAllowed(uint256 bal, uint48 raw) private pure returns (bool) {
        if (bal > DUST_THRESHOLD) return false;
        if (raw & FLAG_SOLD_ABOVE_DUST != 0) return true;
        return raw & FLAG_RECEIVED_TRANSFER == 0;
    }

    function _mergeActiveSold(uint256 aStart, uint256 aSold, uint256 bStart, uint256 bSold)
        internal
        view
        returns (uint256 mergedSold, uint256 mergedStart)
    {
        uint256 ts = block.timestamp;
        bool aActive = aStart != 0 && ts < aStart + DAILY_WINDOW && aSold > 0;
        bool bActive = bStart != 0 && ts < bStart + DAILY_WINDOW && bSold > 0;

        if (!aActive && !bActive) return (0, 0);
        if (!aActive) return (bSold > TOTAL_SUPPLY ? TOTAL_SUPPLY : bSold, bStart);
        if (!bActive) return (aSold > TOTAL_SUPPLY ? TOTAL_SUPPLY : aSold, aStart);

        uint256 total = aSold + bSold;
        // Amount-weighted windowStart prevents both dust-extending and dust-shortening griefing.
        mergedStart = (aSold * aStart + bSold * bStart) / total;
        mergedSold = total > TOTAL_SUPPLY ? TOTAL_SUPPLY : total;
    }

    function _recordSellTransit(
        address router,
        address orig,
        uint256 amt,
        uint256 pacePart,
        uint256 soldPart,
        uint256 startPart,
        uint48 flagsPart
    ) internal {
        uint256 curAmt = _tloadUint(TSLOT_SELL_AMT, router);
        if (curAmt == 0) {
            _tstoreAddr(TSLOT_SELL_ORIG, router, orig);
            _tstoreUint(TSLOT_SELL_FLAGS, router, flagsPart);
            _tstoreUint(TSLOT_SELL_AMT, router, amt);
            _tstoreUint(TSLOT_SELL_PACE, router, pacePart);
            _tstoreUint(TSLOT_SELL_SOLD, router, soldPart);
            _tstoreUint(TSLOT_SELL_START, router, soldPart > 0 ? startPart : 0);
        } else {
            address curOrig = _tloadAddr(TSLOT_SELL_ORIG, router);
            if (curOrig != orig) {
                _tstoreAddr(TSLOT_SELL_ORIG, router, MIXED_ORIGINATOR);
            }
            uint256 curSold = _tloadUint(TSLOT_SELL_SOLD, router);
            uint256 curStart = _tloadUint(TSLOT_SELL_START, router);
            (uint256 mSold, uint256 mStart) = _mergeActiveSold(curStart, curSold, startPart, soldPart);

            _tstoreUint(TSLOT_SELL_AMT, router, curAmt + amt);
            _tstoreUint(TSLOT_SELL_PACE, router, _tloadUint(TSLOT_SELL_PACE, router) + pacePart);
            _tstoreUint(TSLOT_SELL_SOLD, router, mSold);
            _tstoreUint(TSLOT_SELL_START, router, mStart);
        }
    }

    // -------------------------------------------------------------------------
    // EIP-1153 Transient Storage Helpers (Cancun tstore / tload)
    // -------------------------------------------------------------------------

    function _tslot(bytes32 baseSlot, address key) private pure returns (bytes32 slot) {
        assembly ("memory-safe") {
            mstore(0x00, key)
            mstore(0x20, baseSlot)
            slot := keccak256(0x00, 0x40)
        }
    }

    function _tloadUint(bytes32 baseSlot, address key) private view returns (uint256 val) {
        bytes32 slot = _tslot(baseSlot, key);
        assembly ("memory-safe") {
            val := tload(slot)
        }
    }

    function _tstoreUint(bytes32 baseSlot, address key, uint256 val) private {
        bytes32 slot = _tslot(baseSlot, key);
        assembly ("memory-safe") {
            tstore(slot, val)
        }
    }

    function _tloadAddr(bytes32 baseSlot, address key) private view returns (address val) {
        bytes32 slot = _tslot(baseSlot, key);
        assembly ("memory-safe") {
            val := tload(slot)
        }
    }

    function _tstoreAddr(bytes32 baseSlot, address key, address val) private {
        bytes32 slot = _tslot(baseSlot, key);
        assembly ("memory-safe") {
            tstore(slot, val)
        }
    }
}
