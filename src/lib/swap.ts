import { encodeAbiParameters, encodePacked, type Address, type Hex } from "viem";
import { poolKeyComponents } from "./contracts";

/**
 * Builds UniversalRouter calldata pieces for a single-pool Uniswap v4 exact-input swap.
 *
 * Encoding matches the live swaps observed on Robinhood Chain in Phase 1:
 *   command  0x10 (V4_SWAP)
 *   actions  0x06 SWAP_EXACT_IN_SINGLE, 0x0c SETTLE_ALL, 0x0f TAKE_ALL
 *   ExactInputSingleParams = (PoolKey, zeroForOne, amountIn, amountOutMin, hookData)
 *
 * Phase 1 also showed direct UniversalRouter calls settle sells straight from the user
 * (Permit2 pulls User -> PoolManager) and deliver buys straight to the user (PoolManager -> User).
 */
export function buildV4ExactInSwap(args: {
  token: Address;
  hook: Address;
  zeroForOne: boolean; // true = buy (ETH in), false = sell (token in)
  amountIn: bigint;
  minOut: bigint;
}): { commands: Hex; inputs: Hex[] } {
  const key = {
    currency0: "0x0000000000000000000000000000000000000000" as Address,
    currency1: args.token,
    fee: 0,
    tickSpacing: 60,
    hooks: args.hook,
  };
  const currencyIn = args.zeroForOne ? key.currency0 : key.currency1;
  const currencyOut = args.zeroForOne ? key.currency1 : key.currency0;

  const actions = encodePacked(["uint8", "uint8", "uint8"], [0x06, 0x0c, 0x0f]);

  const swapParams = encodeAbiParameters(
    [
      {
        type: "tuple",
        components: [
          { name: "poolKey", type: "tuple", components: poolKeyComponents as any },
          { name: "zeroForOne", type: "bool" },
          { name: "amountIn", type: "uint128" },
          { name: "amountOutMinimum", type: "uint128" },
          { name: "hookData", type: "bytes" },
        ],
      },
    ],
    [{ poolKey: key, zeroForOne: args.zeroForOne, amountIn: args.amountIn, amountOutMinimum: args.minOut, hookData: "0x" }]
  );
  const settleAll = encodeAbiParameters(
    [{ type: "address" }, { type: "uint256" }],
    [currencyIn, args.amountIn]
  );
  const takeAll = encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [currencyOut, args.minOut]);

  const input = encodeAbiParameters(
    [{ type: "bytes" }, { type: "bytes[]" }],
    [actions, [swapParams, settleAll, takeAll]]
  );

  return { commands: "0x10", inputs: [input] };
}
