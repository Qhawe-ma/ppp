// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/libraries/Hooks.sol";

import {PPPFeeVault} from "../src/PPPFeeVault.sol";
import {PPPHook} from "../src/PPPHook.sol";
import {PPPFactory} from "../src/PPPFactory.sol";
import {IAggregatorV3} from "../src/interfaces/IAggregatorV3.sol";
import {HookMiner} from "../src/libraries/HookMiner.sol";

/// @title DeployMainnet
/// @notice Deploys the PPP launchpad to Robinhood Chain Mainnet (4663) ONLY.
/// @dev The deployer key is read from the DEPLOYER_PRIVATE_KEY env var, or supplied by the
///      operator with --private-key / --interactive / --ledger / --trezor. Never commit a key.
///      Wiring (same as the tested suite):
///        PPPFeeVault(treasury, poolManager) -> PPPHook via CREATE2 -> feeVault.setHook(hook)
///        -> PPPFactory(poolManager, hook, chainlinkEthUsd, treasury) -> hook.setFactory(factory) -> feeVault.setFactory(factory)
contract DeployMainnet is Script {
    uint256 internal constant ROBINHOOD_MAINNET_CHAIN_ID = 4663;
    IPoolManager internal constant POOL_MANAGER = IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951);
    IAggregatorV3 internal constant CHAINLINK_ETH_USD = IAggregatorV3(0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9);
    /// @dev Foundry routes salted CREATE2 deployments in scripts through the canonical CREATE2 deployer.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    error WrongChain(uint256 chainId);
    error MissingTreasury();
    error MissingDependency(address target);
    error WiringFailed(string what);

    function run() external {
        if (block.chainid != ROBINHOOD_MAINNET_CHAIN_ID) revert WrongChain(block.chainid);

        address treasury = vm.envAddress("TREASURY_ADDRESS");
        if (treasury == address(0)) revert MissingTreasury();

        if (address(POOL_MANAGER).code.length == 0) revert MissingDependency(address(POOL_MANAGER));
        if (address(CHAINLINK_ETH_USD).code.length == 0) revert MissingDependency(address(CHAINLINK_ETH_USD));
        if (CREATE2_DEPLOYER.code.length == 0) revert MissingDependency(CREATE2_DEPLOYER);

        // Optional: DEPLOYER_PRIVATE_KEY. If unset, the operator passes the signer on the CLI.
        uint256 pk = vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0));
        address operator;
        if (pk != 0) {
            operator = vm.addr(pk);
            vm.startBroadcast(pk);
        } else {
            vm.startBroadcast();
            // Sender chosen by --sender / --interactive / --ledger / --trezor.
            operator = tx.origin;
        }
        console2.log("deployer / wiring admin:", operator);

        // 1. Fee vault (50% treasury / 30% $PPP buy-and-burn / 20% 24h hand-picked community pump)
        PPPFeeVault feeVault = new PPPFeeVault(treasury, POOL_MANAGER);

        // 2. Hook via CREATE2 with the exact permission bits PPPHook checks in its constructor
        uint160 flags = uint160(
            Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
                | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        );
        (address expectedHook, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, flags, type(PPPHook).creationCode, abi.encode(POOL_MANAGER, feeVault, operator));
        PPPHook hook = new PPPHook{salt: salt}(POOL_MANAGER, feeVault, operator);
        if (address(hook) != expectedHook) revert WiringFailed("hook CREATE2 address mismatch");

        // 3. Wire vault -> hook
        feeVault.setHook(address(hook));

        // 4. Factory
        PPPFactory factory = new PPPFactory(POOL_MANAGER, hook, CHAINLINK_ETH_USD, treasury);

        // 5. Wire hook -> factory & vault -> factory
        hook.setFactory(address(factory));
        feeVault.setFactory(address(factory));

        vm.stopBroadcast();

        // Sanity checks on the resulting state
        if (feeVault.hook() != address(hook)) revert WiringFailed("feeVault.hook");
        if (feeVault.factory() != address(factory)) revert WiringFailed("feeVault.factory");
        if (hook.factory() != address(factory)) revert WiringFailed("hook.factory");
        if (hook.deployer() != operator) revert WiringFailed("hook.deployer");
        if (feeVault.treasury() != treasury) revert WiringFailed("feeVault.treasury");

        uint256 ethPrice8 = factory.getEthPriceUsd8();
        uint256 launchFeeWei = factory.getLaunchFeeWei();

        console2.log("=== PPP deployment (Robinhood Chain Mainnet 4663) ===");
        console2.log("treasury:        ", treasury);
        console2.log("PPPFeeVault:     ", address(feeVault));
        console2.log("PPPHook:         ", address(hook));
        console2.log("PPPFactory:      ", address(factory));
        console2.log("hook CREATE2 salt:");
        console2.logBytes32(salt);
        console2.log("Chainlink ETH/USD (8d):", ethPrice8);
        console2.log("Launch fee (wei):      ", launchFeeWei);

        string memory json = "deployment";
        vm.serializeUint(json, "chainId", ROBINHOOD_MAINNET_CHAIN_ID);
        vm.serializeAddress(json, "poolManager", address(POOL_MANAGER));
        vm.serializeAddress(json, "chainlinkEthUsd", address(CHAINLINK_ETH_USD));
        vm.serializeAddress(json, "treasury", treasury);
        vm.serializeAddress(json, "feeVault", address(feeVault));
        vm.serializeAddress(json, "hook", address(hook));
        vm.serializeBytes32(json, "hookSalt", salt);
        string memory out = vm.serializeAddress(json, "factory", address(factory));
        // A real broadcast writes mainnet-4663.json; a dry run writes a clearly-labelled simulation file
        // so simulated addresses are never mistaken for a real deployment.
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) {
            vm.writeJson(out, "./deployments/mainnet-4663.json");
            console2.log("Wrote deployments/mainnet-4663.json");
        } else {
            vm.writeJson(out, "./deployments/mainnet-4663.simulated.json");
            console2.log("DRY RUN ONLY - wrote deployments/mainnet-4663.simulated.json (not a real deployment)");
        }

        console2.log("");
        console2.log("Frontend env:");
        console2.log(string.concat("NEXT_PUBLIC_FACTORY_ADDRESS=", vm.toString(address(factory))));
        console2.log(string.concat("NEXT_PUBLIC_HOOK_ADDRESS=", vm.toString(address(hook))));
        console2.log(string.concat("NEXT_PUBLIC_FEE_VAULT_ADDRESS=", vm.toString(address(feeVault))));
    }
}
