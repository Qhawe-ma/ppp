// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Hooks} from "@uniswap/v4-core/libraries/Hooks.sol";

/// @title HookMiner
/// @notice CREATE2 salt miner for Uniswap v4 hooks whose low 14 address bits encode permission flags.
library HookMiner {
    uint256 internal constant MAX_LOOP = 200_000;

    error HookMinerNoSaltFound();

    function find(
        address deployer,
        uint160 flags,
        bytes memory creationCode,
        bytes memory constructorArgs
    ) internal pure returns (address hookAddress, bytes32 salt) {
        bytes memory initCode = abi.encodePacked(creationCode, constructorArgs);
        bytes32 initCodeHash = keccak256(initCode);
        uint160 targetFlags = flags & Hooks.ALL_HOOK_MASK;

        for (uint256 i = 0; i < MAX_LOOP; ) {
            salt = bytes32(i);
            hookAddress = computeAddress(deployer, salt, initCodeHash);
            if (uint160(hookAddress) & Hooks.ALL_HOOK_MASK == targetFlags) {
                return (hookAddress, salt);
            }
            unchecked {
                ++i;
            }
        }
        revert HookMinerNoSaltFound();
    }

    function computeAddress(address deployer, bytes32 salt, bytes32 initCodeHash) internal pure returns (address) {
        return address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash))))
        );
    }
}
