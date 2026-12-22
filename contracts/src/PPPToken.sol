// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IPPPToken} from "./interfaces/IPPPToken.sol";

/// @title PPPToken
/// @notice Ownerless ERC-20 with on-chain rolling 24h daily sell cap min(10% eligible, 200k),
///         48h wallet-to-wallet transfer-in exclusion (O(1) bounded buckets), dust exit (<= 100 tokens total balance),
///         and EIP-1153 bidirectional same-tx transient router pass-through for aggregators.
contract PPPToken is ERC20, IPPPToken {
    uint256 public constant TOTAL_SUPPLY = 1_000_000_000e18;
    uint256 public constant DAILY_WINDOW = 86_400; // 24 hours
    uint256 public constant CAP_BPS = 1000; // 10%
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public constant HARD_CAP = 200_000e18;
    uint256 public constant DUST_THRESHOLD = 100e18;

    uint256 public constant TRANSFER_LOCK_DURATION = 172_800; // 48 hours

    // 9 rolling 6-hour buckets guarantee zero epoch collisions across any 48h (8 * 6h) transfer-lock window:
    // bucket index = floor(expiry / 6h) % 9, so a bucket is only reused by a lock whose expiry is >= 8 * 6h + 1s
    // = 48h + 1s later than the previous lock's expiry. By then the previous lock has been expired for >= 1s.
    uint256 private constant BUCKET_DURATION = 21_600; // 6 hours
    uint256 private constant NUM_BUCKETS = 9;

    // Sentinel stored in transient sell-originator slot when 2+ distinct users send to the same router before it settles.
    address private constant MIXED_ORIGINATOR = address(1);

    // EIP-1153 transient storage namespace salts
    bytes32 private constant TSLOT_SELL_ORIG = keccak256("ppp.token.sellOriginator");
    bytes32 private constant TSLOT_SELL_AMT = keccak256("ppp.token.sellTransitAmt");
    bytes32 private constant TSLOT_SELL_ELIG = keccak256("ppp.token.sellTransitElig");
    bytes32 private constant TSLOT_BUY_AMT = keccak256("ppp.token.buyTransitAmt");

    address public immutable poolManager;
    address public immutable factory;
    address public immutable hook;

    struct SellWindow {
        uint48 windowStart;
        uint104 windowCap;
        uint104 soldInWindow;
    }

    struct LockBucket {
        uint48 expiry;
        uint208 amount;
    }

    mapping(address => SellWindow) private _sellWindows;
    mapping(address => LockBucket[NUM_BUCKETS]) private _lockBuckets;

    error ZeroAddress();
    error DailySellCapExceeded(address seller, uint256 attempted, uint256 remaining);
    error InsufficientEligibleBalance(address seller, uint256 attempted, uint256 eligible);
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

    function lockedTransferInBalance(address account) public view returns (uint256 locked) {
        LockBucket[NUM_BUCKETS] storage buckets = _lockBuckets[account];
        uint256 ts = block.timestamp;
        for (uint256 i = 0; i < NUM_BUCKETS; ) {
            LockBucket memory b = buckets[i];
            if (b.amount > 0 && ts < b.expiry) {
                locked += b.amount;
            }
            unchecked {
                ++i;
            }
        }
        uint256 bal = balanceOf(account);
        if (locked > bal) locked = bal;
    }

    function eligibleBalance(address account) public view returns (uint256) {
        uint256 bal = balanceOf(account);
        uint256 locked = lockedTransferInBalance(account);
        return bal > locked ? bal - locked : 0;
    }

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
        )
    {
        totalBalance = balanceOf(user);
        lockedBal = lockedTransferInBalance(user);
        eligibleBal = totalBalance > lockedBal ? totalBalance - lockedBal : 0;

        dustExitAvailable = totalBalance > 0 && totalBalance <= DUST_THRESHOLD && eligibleBal > 0;

        SellWindow memory w = _sellWindows[user];
        bool windowActive = w.windowStart != 0 && block.timestamp < uint256(w.windowStart) + DAILY_WINDOW;

        if (windowActive) {
            windowCap = w.windowCap;
            soldInWindow = w.soldInWindow;
            windowResetAt = uint256(w.windowStart) + DAILY_WINDOW;
        } else {
            windowCap = _computeCap(eligibleBal);
            soldInWindow = 0;
            windowResetAt = 0;
        }

        if (dustExitAvailable) {
            remainingToday = eligibleBal;
        } else {
            uint256 capRem = windowCap > soldInWindow ? windowCap - soldInWindow : 0;
            remainingToday = capRem < eligibleBal ? capRem : eligibleBal;
        }
    }

    // -------------------------------------------------------------------------
    // Core Transfer / Anti-Dump Hook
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

        // 1. Pool Buy (PoolManager -> recipient): immediately eligible, no 48h transfer-in lock.
        if (from == poolManager) {
            if (to.code.length > 0) {
                uint256 curBuy = _tloadUint(TSLOT_BUY_AMT, to);
                _tstoreUint(TSLOT_BUY_AMT, to, curBuy + value);
            }
            super._update(from, to, value);
            return;
        }

        // 2. Pool Sell (seller or intermediate router -> PoolManager): enforce rolling 24h cap.
        if (to == poolManager) {
            uint256 transitAmt = _tloadUint(TSLOT_SELL_AMT, from);
            if (transitAmt > 0) {
                // Intermediate-router sell hop: User -> Router -> PoolManager
                address orig = _tloadAddr(TSLOT_SELL_ORIG, from);
                if (orig == MIXED_ORIGINATOR) revert MixedRouterOriginator();
                if (value > transitAmt) revert ExceedsRouterTransit();

                uint256 transitElig = _tloadUint(TSLOT_SELL_ELIG, from);
                uint256 preSellBal = balanceOf(orig) + transitAmt;
                uint256 preSellElig = eligibleBalance(orig) + transitElig;

                _enforceDailySellCap(orig, value, preSellBal, preSellElig);

                // Decrement & clear router transient state so sequential multicalls work cleanly.
                uint256 newTransitAmt = transitAmt - value;
                uint256 eligUsed = (value == transitAmt) ? transitElig : (transitElig * value) / transitAmt;
                _tstoreUint(TSLOT_SELL_AMT, from, newTransitAmt);
                _tstoreUint(TSLOT_SELL_ELIG, from, transitElig - eligUsed);
                if (newTransitAmt == 0) {
                    _tstoreAddr(TSLOT_SELL_ORIG, from, address(0));
                }

                // Clean up the 48h lock that was recorded on the router during the inbound User -> Router hop.
                _deductLocked(from, value);
            } else {
                // Direct sell: User (or smart-contract wallet holding across txs) -> PoolManager
                uint256 preSellBal = balanceOf(from);
                uint256 preSellElig = eligibleBalance(from);
                _enforceDailySellCap(from, value, preSellBal, preSellElig);
            }

            super._update(from, to, value);
            return;
        }

        // 3. Wallet-to-Wallet Transfer (always open, never reverts).
        // 3a. Check if sender is forwarding tokens bought from PoolManager in the same tx (buy-side aggregator).
        uint256 buyTransitAvail = _tloadUint(TSLOT_BUY_AMT, from);
        uint256 buyForwarded = value <= buyTransitAvail ? value : buyTransitAvail;
        if (buyForwarded > 0) {
            _tstoreUint(TSLOT_BUY_AMT, from, buyTransitAvail - buyForwarded);
            if (to.code.length > 0) {
                uint256 toBuy = _tloadUint(TSLOT_BUY_AMT, to);
                _tstoreUint(TSLOT_BUY_AMT, to, toBuy + buyForwarded);
            }
        }

        // 3b. Any non-buy-transit portion is a standard wallet-to-wallet transfer -> locked 48h on recipient.
        uint256 normalAmt = value - buyForwarded;
        if (normalAmt > 0) {
            address orig;
            uint256 eligPart;

            uint256 fromSellTransit = _tloadUint(TSLOT_SELL_AMT, from);
            if (fromSellTransit > 0 && normalAmt <= fromSellTransit) {
                // Multi-hop sell router forwarding: User -> R1 -> R2 -> PoolManager
                orig = _tloadAddr(TSLOT_SELL_ORIG, from);
                uint256 fromSellElig = _tloadUint(TSLOT_SELL_ELIG, from);
                eligPart = (normalAmt == fromSellTransit) ? fromSellElig : (fromSellElig * normalAmt) / fromSellTransit;

                uint256 rem = fromSellTransit - normalAmt;
                _tstoreUint(TSLOT_SELL_AMT, from, rem);
                _tstoreUint(TSLOT_SELL_ELIG, from, fromSellElig - eligPart);
                if (rem == 0) {
                    _tstoreAddr(TSLOT_SELL_ORIG, from, address(0));
                }
                _deductLocked(from, normalAmt);
            } else {
                // Standard outbound transfer from wallet
                orig = from;
                uint256 lockedDeducted = _deductLocked(from, normalAmt);
                eligPart = normalAmt - lockedDeducted;
            }

            // Lock received tokens on recipient for 48h.
            _addLocked(to, normalAmt);

            // If recipient is a contract, record transient sell-transit in case it settles to PoolManager in this tx.
            if (to.code.length > 0) {
                _recordSellTransit(to, orig, normalAmt, eligPart);
            }
        }

        super._update(from, to, value);
    }

    // -------------------------------------------------------------------------
    // Internal Cap & Lock Helpers
    // -------------------------------------------------------------------------

    function _enforceDailySellCap(address seller, uint256 sellAmount, uint256 preSellBal, uint256 preSellElig)
        internal
    {
        if (sellAmount > preSellElig) {
            revert InsufficientEligibleBalance(seller, sellAmount, preSellElig);
        }

        // Dust Exit: wallet with total balance <= 100 tokens can sell up to 100% of eligibleBal
        // without touching windowStart, windowCap, or soldInWindow.
        if (preSellBal <= DUST_THRESHOLD) {
            return;
        }

        SellWindow storage w = _sellWindows[seller];
        if (w.windowStart == 0 || block.timestamp >= uint256(w.windowStart) + DAILY_WINDOW) {
            w.windowStart = uint48(block.timestamp);
            w.windowCap = uint104(_computeCap(preSellElig));
            w.soldInWindow = 0;
        }

        uint256 newSold = uint256(w.soldInWindow) + sellAmount;
        if (newSold > uint256(w.windowCap)) {
            uint256 rem = w.windowCap > w.soldInWindow ? uint256(w.windowCap) - uint256(w.soldInWindow) : 0;
            revert DailySellCapExceeded(seller, sellAmount, rem);
        }

        w.soldInWindow = uint104(newSold);
    }

    function _computeCap(uint256 eligBal) internal pure returns (uint256) {
        uint256 tenPct = (eligBal * CAP_BPS) / BPS_DENOM;
        return tenPct < HARD_CAP ? tenPct : HARD_CAP;
    }

    function _addLocked(address account, uint256 amount) internal {
        uint256 newExpiry = block.timestamp + TRANSFER_LOCK_DURATION;
        uint256 idx = (newExpiry / BUCKET_DURATION) % NUM_BUCKETS;
        LockBucket storage b = _lockBuckets[account][idx];

        if (b.amount == 0 || block.timestamp >= b.expiry) {
            b.expiry = uint48(newExpiry);
            b.amount = uint208(amount);
        } else {
            // Amount-weighted expiry inside the same 6-hour epoch prevents both dust-extending and dust-shortening.
            uint256 oldAmt = b.amount;
            uint256 totalAmt = oldAmt + amount;
            uint256 weightedExpiry = (oldAmt * uint256(b.expiry) + amount * newExpiry) / totalAmt;
            b.expiry = uint48(weightedExpiry);
            b.amount = uint208(totalAmt);
        }
    }

    function _deductLocked(address account, uint256 amount) internal returns (uint256 deducted) {
        LockBucket[NUM_BUCKETS] storage buckets = _lockBuckets[account];
        uint256 ts = block.timestamp;
        uint256 rem = amount;

        for (uint256 i = 0; i < NUM_BUCKETS && rem > 0; ) {
            LockBucket storage b = buckets[i];
            uint256 bAmt = b.amount;
            if (bAmt > 0) {
                if (ts >= b.expiry) {
                    b.amount = 0;
                    b.expiry = 0;
                } else {
                    uint256 take = rem < bAmt ? rem : bAmt;
                    b.amount = uint208(bAmt - take);
                    if (bAmt == take) b.expiry = 0;
                    rem -= take;
                    deducted += take;
                }
            }
            unchecked {
                ++i;
            }
        }
    }

    function _recordSellTransit(address router, address orig, uint256 amt, uint256 eligPart) internal {
        uint256 curAmt = _tloadUint(TSLOT_SELL_AMT, router);
        if (curAmt == 0) {
            _tstoreAddr(TSLOT_SELL_ORIG, router, orig);
            _tstoreUint(TSLOT_SELL_AMT, router, amt);
            _tstoreUint(TSLOT_SELL_ELIG, router, eligPart);
        } else {
            address curOrig = _tloadAddr(TSLOT_SELL_ORIG, router);
            if (curOrig != orig) {
                _tstoreAddr(TSLOT_SELL_ORIG, router, MIXED_ORIGINATOR);
            }
            _tstoreUint(TSLOT_SELL_AMT, router, curAmt + amt);
            uint256 curElig = _tloadUint(TSLOT_SELL_ELIG, router);
            _tstoreUint(TSLOT_SELL_ELIG, router, curElig + eligPart);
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
