// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/libraries/FullMath.sol";
import {IERC20Minimal} from "@uniswap/v4-core/interfaces/external/IERC20Minimal.sol";

/// @dev Shared ordered event log. Every hook callback and every token _update appends here,
///      so the sequence index is the true execution order.
contract SeqLog {
    string[] internal _log;

    function push(string memory s) external {
        _log.push(s);
    }

    function len() external view returns (uint256) {
        return _log.length;
    }

    function at(uint256 i) external view returns (string memory) {
        return _log[i];
    }

    function dump(string memory title) external view {
        console2.log(title);
        for (uint256 i = 0; i < _log.length; i++) {
            console2.log(i, _log[i]);
        }
    }
}

/// @dev Minimal ERC-20 spy that records every balance-changing transfer (mint/transfer) in order.
contract SpyToken {
    string public name = "Spike Spy Token";
    string public symbol = "SPY";
    uint8 public decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    SeqLog public immutable seq;
    address public immutable poolManager;

    constructor(SeqLog seq_, address poolManager_) {
        seq = seq_;
        poolManager = poolManager_;
    }

    function mint(address to, uint256 amt) external {
        totalSupply += amt;
        balanceOf[to] += amt;
        seq.push(string.concat("TOKEN mint -> ", _n(to)));
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        _move(msg.sender, to, a);
        return true;
    }

    function transferFrom(address from, address to, uint256 a) external returns (bool) {
        uint256 al = allowance[from][msg.sender];
        if (al != type(uint256).max) allowance[from][msg.sender] = al - a;
        _move(from, to, a);
        return true;
    }

    function _move(address from, address to, uint256 a) internal {
        balanceOf[from] -= a;
        balanceOf[to] += a;
        string memory tag = "";
        if (from == poolManager) tag = "  [TAKE: out of PoolManager]";
        if (to == poolManager) tag = "  [SETTLE: into PoolManager]";
        seq.push(string.concat("TOKEN transfer ", _n(from), " -> ", _n(to), tag));
    }

    function _n(address a) internal view returns (string memory) {
        if (a == poolManager) return "PoolManager";
        if (a == address(0)) return "0x0";
        return vm_toString(a);
    }

    function vm_toString(address a) internal pure returns (string memory) {
        bytes16 hex_ = "0123456789abcdef";
        bytes memory s = new bytes(10);
        s[0] = "0";
        s[1] = "x";
        for (uint256 i = 0; i < 4; i++) {
            uint8 b = uint8(uint160(a) >> (8 * (19 - i)));
            s[2 + i * 2] = hex_[b >> 4];
            s[3 + i * 2] = hex_[b & 0x0f];
        }
        return string.concat(string(s), "..");
    }
}

/// @dev Spy hook: logs beforeSwap / afterSwap, changes nothing.
contract SpyHook {
    SeqLog public immutable seq;
    address public immutable poolManager;

    constructor(SeqLog seq_, address poolManager_) {
        seq = seq_;
        poolManager = poolManager_;
    }

    modifier onlyPM() {
        require(msg.sender == poolManager, "not PM");
        _;
    }

    function beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        onlyPM
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        seq.push("HOOK beforeSwap");
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        onlyPM
        returns (bytes4, int128)
    {
        seq.push("HOOK afterSwap");
        return (IHooks.afterSwap.selector, 0);
    }

    fallback() external {
        revert("unsupported hook selector");
    }
}

/// @dev Test router that settles/takes inside its own unlock callback, like UniversalRouter does.
contract SpikeRouter is IUnlockCallback {
    IPoolManager public immutable manager;
    SeqLog public immutable seq;

    enum Action {
        ADD_LIQ,
        SWAP
    }

    constructor(IPoolManager m, SeqLog s) {
        manager = m;
        seq = s;
    }

    receive() external payable {}

    function addLiquidity(PoolKey memory key, ModifyLiquidityParams memory p) external returns (BalanceDelta) {
        bytes memory res = manager.unlock(abi.encode(Action.ADD_LIQ, abi.encode(key, p)));
        return abi.decode(res, (BalanceDelta));
    }

    function swap(PoolKey memory key, SwapParams memory p, address recipient) external payable returns (BalanceDelta) {
        // sells pay token1: pull the seller's tokens into the router first (router holds approval)
        if (!p.zeroForOne && p.amountSpecified < 0) {
            SpyToken(Currency.unwrap(key.currency1)).transferFrom(msg.sender, address(this), uint256(-p.amountSpecified));
        }
        bytes memory res = manager.unlock(abi.encode(Action.SWAP, abi.encode(key, p, recipient)));
        return abi.decode(res, (BalanceDelta));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "not PM");
        (Action a, bytes memory inner) = abi.decode(data, (Action, bytes));
        if (a == Action.ADD_LIQ) {
            (PoolKey memory key, ModifyLiquidityParams memory p) = abi.decode(inner, (PoolKey, ModifyLiquidityParams));
            (BalanceDelta delta,) = manager.modifyLiquidity(key, p, "");
            seq.push("ROUTER modifyLiquidity returned (LP added)");
            _resolve(key.currency0, delta.amount0());
            _resolve(key.currency1, delta.amount1());
            return abi.encode(delta);
        } else {
            (PoolKey memory key, SwapParams memory p, address recipient) =
                abi.decode(inner, (PoolKey, SwapParams, address));
            BalanceDelta delta = manager.swap(key, p, "");
            seq.push("ROUTER manager.swap() returned");
            _resolveSwap(key, delta, recipient);
            return abi.encode(delta);
        }
    }

    function _resolve(Currency c, int128 amt) internal {
        if (amt < 0) _settle(c, uint256(uint128(-amt)));
        else if (amt > 0) manager.take(c, address(this), uint256(uint128(amt)));
    }

    function _resolveSwap(PoolKey memory key, BalanceDelta delta, address recipient) internal {
        int128 a0 = delta.amount0();
        int128 a1 = delta.amount1();
        if (a0 < 0) _settle(key.currency0, uint256(uint128(-a0)));
        if (a1 < 0) _settle(key.currency1, uint256(uint128(-a1)));
        if (a0 > 0) manager.take(key.currency0, recipient, uint256(uint128(a0)));
        if (a1 > 0) manager.take(key.currency1, recipient, uint256(uint128(a1)));
    }

    function _settle(Currency c, uint256 amt) internal {
        if (c.isAddressZero()) {
            manager.settle{value: amt}();
        } else {
            manager.sync(c);
            IERC20Minimal(Currency.unwrap(c)).transfer(address(manager), amt);
            manager.settle();
        }
    }
}

contract SpikeTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    IPoolManager constant MANAGER = IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951);
    address constant UNIVERSAL_ROUTER = 0x8876789976dEcBfCbBbe364623C63652db8C0904;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant WETH = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
    address constant POSITION_MANAGER = 0x58daec3116aae6D93017bAAea7749052E8a04fA7;

    uint256 constant SUPPLY = 1_000_000_000e18;
    int24 constant SPACING = 60;
    int24 constant MIN_TICK_ALIGNED = (TickMath.MIN_TICK / SPACING) * SPACING;
    int24 constant START_TICK = 0; // arbitrary aligned start tick for the spike

    SeqLog seq;
    SpyToken token;
    SpyHook hook;
    SpikeRouter router;
    PoolKey key;
    PoolId id;
    uint256 ethBefore;
    uint128 liq;
    address buyer = address(0xB0B);

    function setUp() public {
        vm.createSelectFork("https://rpc.mainnet.chain.robinhood.com");
        assertEq(block.chainid, 4663, "not Robinhood mainnet");

        ethBefore = address(MANAGER).balance;
        console2.log("fork block", block.number);
        console2.log("PoolManager ETH balance before (wei)", ethBefore);

        seq = new SeqLog();
        token = new SpyToken(seq, address(MANAGER));
        router = new SpikeRouter(MANAGER, seq);
        hook = SpyHook(_deployHook());

        token.mint(address(router), SUPPLY);
        vm.deal(address(router), 100 ether);
        vm.deal(buyer, 100 ether);

        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(token)),
            fee: 3000,
            tickSpacing: SPACING,
            hooks: IHooks(address(hook))
        });
        id = key.toId();

        MANAGER.initialize(key, TickMath.getSqrtPriceAtTick(START_TICK));

        // liquidity sized so the single-sided token1 amount ~= SUPPLY
        uint160 sa = TickMath.getSqrtPriceAtTick(MIN_TICK_ALIGNED);
        uint160 sb = TickMath.getSqrtPriceAtTick(START_TICK);
        liq = uint128(FullMath.mulDiv(SUPPLY, 1 << 96, sb - sa) - 1e6);

        router.addLiquidity(
            key, ModifyLiquidityParams({tickLower: MIN_TICK_ALIGNED, tickUpper: START_TICK, liquidityDelta: int256(uint256(liq)), salt: 0})
        );
    }

    function _deployHook() internal returns (address) {
        uint160 flags = uint160(Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG);
        bytes memory initCode = abi.encodePacked(type(SpyHook).creationCode, abi.encode(seq, address(MANAGER)));
        bytes32 initHash = keccak256(initCode);
        for (uint256 s = 0; s < 200_000; s++) {
            address a = address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), bytes32(s), initHash)))));
            if (uint160(a) & Hooks.ALL_HOOK_MASK == flags && a.code.length == 0) {
                address deployed = _create2(s, initCode);
                require(deployed == a, "create2 mismatch");
                return deployed;
            }
        }
        revert("no salt");
    }

    function _create2(uint256 s, bytes memory initCode) internal returns (address deployed) {
        assembly {
            deployed := create2(0, add(initCode, 0x20), mload(initCode), s)
        }
    }

    function _idx(string memory needle, bool last) internal view returns (int256) {
        int256 found = -1;
        for (uint256 i = 0; i < seq.len(); i++) {
            if (_contains(seq.at(i), needle)) {
                found = int256(i);
                if (!last) return found;
            }
        }
        return found;
    }

    function _contains(string memory hay, string memory needle) internal pure returns (bool) {
        bytes memory h = bytes(hay);
        bytes memory n = bytes(needle);
        if (n.length > h.length) return false;
        for (uint256 i = 0; i <= h.length - n.length; i++) {
            bool ok = true;
            for (uint256 j = 0; j < n.length; j++) {
                if (h[i + j] != n[j]) {
                    ok = false;
                    break;
                }
            }
            if (ok) return true;
        }
        return false;
    }

    // ---------- address checks ----------
    function test_Spike_LiveAddressesHaveCode() public view {
        assertEq(block.chainid, 4663);
        assertGt(address(MANAGER).code.length, 0, "PoolManager");
        assertGt(UNIVERSAL_ROUTER.code.length, 0, "UniversalRouter");
        assertGt(PERMIT2.code.length, 0, "Permit2");
        assertGt(WETH.code.length, 0, "WETH");
        assertGt(POSITION_MANAGER.code.length, 0, "PositionManager");
        console2.log("PoolManager code bytes", address(MANAGER).code.length);
        console2.log("UniversalRouter code bytes", UNIVERSAL_ROUTER.code.length);
        console2.log("Permit2 code bytes", PERMIT2.code.length);
        console2.log("WETH code bytes", WETH.code.length);
        console2.log("PositionManager code bytes", POSITION_MANAGER.code.length);
    }

    // ---------- single-sided LP ----------
    function test_Spike_SingleSidedLP_ZeroETH_FullSupply() public {
        seq.dump("=== LP setup order ===");
        uint256 ethAfter = address(MANAGER).balance;
        uint256 tokInPM = token.balanceOf(address(MANAGER));
        console2.log("PoolManager ETH after LP add (wei)", ethAfter);
        console2.log("ETH added by LP (wei)", ethAfter - ethBefore);
        console2.log("SpyToken held by PoolManager", tokInPM);
        console2.log("router leftover token", token.balanceOf(address(router)));
        assertEq(ethAfter, ethBefore, "LP add must use 0 ETH");
        assertApproxEqRel(tokInPM, SUPPLY, 1e12, "PM should hold ~SUPPLY token"); // within 1e-6 relative
        (, int24 tick,,) = MANAGER.getSlot0(id);
        assertEq(tick, START_TICK, "initial tick");
    }

    // ---------- buy ----------
    function test_Spike_BuyOrdering_AndTickDown() public {
        uint256 start = seq.len();
        (, int24 tickBefore,,) = MANAGER.getSlot0(id);
        vm.prank(buyer, buyer);
        router.swap{value: 0}(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -1 ether, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            buyer
        );
        (, int24 tickAfter,,) = MANAGER.getSlot0(id);
        seq.dump("=== BUY 1 ETH order ===");
        console2.log("tick before buy", tickBefore);
        console2.log("tick after buy ", tickAfter);
        console2.log("buyer token balance", token.balanceOf(buyer));
        assertLt(tickAfter, tickBefore, "ETH buy must move tick DOWN");
        assertGt(token.balanceOf(buyer), 0);

        int256 iBefore = _idxFrom("HOOK beforeSwap", start);
        int256 iAfter = _idxFrom("HOOK afterSwap", start);
        int256 iSwapRet = _idxFrom("manager.swap() returned", start);
        int256 iTake = _idxFrom("[TAKE: out of PoolManager]", start);
        console2.log("idx beforeSwap", iBefore);
        console2.log("idx afterSwap", iAfter);
        console2.log("idx swap() returned", iSwapRet);
        console2.log("idx token TAKE", iTake);
        assertTrue(iBefore >= 0 && iAfter >= 0 && iTake >= 0, "missing events");
        assertLt(iBefore, iAfter);
        assertLt(iAfter, iSwapRet, "afterSwap runs inside swap()");
        assertLt(iSwapRet, iTake, "TAKE happens after swap() returns");
        assertLt(iAfter, iTake, "afterSwap happens BEFORE take");
    }

    // ---------- sell ----------
    function test_Spike_SellOrdering() public {
        // first buy so the buyer holds tokens
        router.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -1 ether, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            buyer
        );
        uint256 bal = token.balanceOf(buyer);
        vm.prank(buyer);
        token.approve(address(router), type(uint256).max);

        uint256 start = seq.len();
        (, int24 tickBefore,,) = MANAGER.getSlot0(id);
        vm.prank(buyer, buyer);
        router.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -int256(bal / 2), sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1}),
            buyer
        );
        (, int24 tickAfter,,) = MANAGER.getSlot0(id);
        seq.dump("=== SELL order ===");
        console2.log("tick before sell", tickBefore);
        console2.log("tick after sell ", tickAfter);

        int256 iBefore = _idxFrom("HOOK beforeSwap", start);
        int256 iAfter = _idxFrom("HOOK afterSwap", start);
        int256 iSwapRet = _idxFrom("manager.swap() returned", start);
        int256 iSettle = _idxFrom("[SETTLE: into PoolManager]", start);
        console2.log("idx beforeSwap", iBefore);
        console2.log("idx afterSwap", iAfter);
        console2.log("idx swap() returned", iSwapRet);
        console2.log("idx token SETTLE", iSettle);
        assertTrue(iBefore >= 0 && iAfter >= 0 && iSettle >= 0, "missing events");
        assertLt(iBefore, iAfter);
        assertLt(iSwapRet, iSettle, "SETTLE happens after swap() returns");
        assertLt(iAfter, iSettle, "afterSwap happens BEFORE settle");
    }

    function _idxFrom(string memory needle, uint256 start) internal view returns (int256) {
        for (uint256 i = start; i < seq.len(); i++) {
            if (_contains(seq.at(i), needle)) return int256(i);
        }
        return -1;
    }
}
