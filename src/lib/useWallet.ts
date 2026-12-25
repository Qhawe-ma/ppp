import { useCallback, useState } from "react";
import { useAccount, useChainId, useConnect, usePublicClient, useSwitchChain, useWalletClient } from "wagmi";
import type { Address, PublicClient, WalletClient } from "viem";
import { useWalletAuth } from "./walletContext";
import { errMsg } from "./format";

export const ROBINHOOD_CHAIN_ID = 4663;

/** Minimal EIP-1193 shape supported by injected wallets and Privy embedded wallets. */
export type Eip1193Provider = {
  request: (args: { method: string; params?: unknown[] | Record<string, unknown> }) => Promise<unknown>;
};

export type AdminWallet = {
  address: Address | undefined;
  isConnected: boolean;
  chainId: number | undefined;
  isCorrectChain: boolean;
  ready: boolean;
  connecting: boolean;
  privyEnabled: boolean;
  walletClient: WalletClient | undefined;
  publicClient: PublicClient | undefined;
  provider: Eip1193Provider | undefined;
  connect: () => Promise<void>;
  disconnect: () => Promise<void>;
  switchToRobinhood: () => Promise<void>;
  error: string;
  clearError: () => void;
};

/**
 * Small wallet adapter that keeps Admin decoupled from whether Connect Wallet is
 * backed by Privy or the injected-wallet wagmi fallback.
 *
 * Security note: This adapter only supplies signer context for UI display and
 * wallet prompts. Every privileged PPPFeeVault action is enforced onchain by
 * `if (msg.sender != treasury) revert OnlyTreasury();`.
 */
export function useWallet(): AdminWallet {
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { connectors, connectAsync, isPending } = useConnect();
  const { switchChainAsync } = useSwitchChain();
  const { data: walletClient } = useWalletClient();
  const publicClient = usePublicClient({ chainId: ROBINHOOD_CHAIN_ID });
  const walletAuth = useWalletAuth();
  const [error, setError] = useState("");

  const isCorrectChain = isConnected && chainId === ROBINHOOD_CHAIN_ID;
  const provider = walletClient?.transport as unknown as Eip1193Provider | undefined;

  const connect = useCallback(async () => {
    setError("");
    if (walletAuth.privyEnabled) {
      if (!walletAuth.ready) return;
      walletAuth.login();
      return;
    }
    const connector = connectors[0];
    if (!connector) {
      setError("No browser wallet found. Install MetaMask or another EVM wallet.");
      return;
    }
    try {
      await connectAsync({ connector, chainId: ROBINHOOD_CHAIN_ID });
    } catch (e) {
      setError(errMsg(e));
    }
  }, [connectAsync, connectors, walletAuth]);

  const disconnect = useCallback(async () => {
    setError("");
    try {
      await walletAuth.logout();
    } catch (e) {
      setError(errMsg(e));
    }
  }, [walletAuth]);

  const switchToRobinhood = useCallback(async () => {
    setError("");
    try {
      await switchChainAsync({ chainId: ROBINHOOD_CHAIN_ID });
    } catch (e) {
      setError(errMsg(e));
    }
  }, [switchChainAsync]);

  return {
    address,
    isConnected,
    chainId: isConnected ? chainId : undefined,
    isCorrectChain,
    ready: walletAuth.ready,
    connecting: isPending || (walletAuth.privyEnabled && !walletAuth.ready),
    privyEnabled: walletAuth.privyEnabled,
    walletClient,
    publicClient: publicClient as PublicClient | undefined,
    provider,
    connect,
    disconnect,
    switchToRobinhood,
    error,
    clearError: () => setError(""),
  };
}
